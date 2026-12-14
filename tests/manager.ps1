# Load function definitions only; never execute the installer's entry point.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$tokens = $null; $parseErrors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile("$root/install.ps1", [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw ($parseErrors | Out-String) }
foreach ($statement in $ast.EndBlock.Statements) {
    if ($statement -is [Management.Automation.Language.FunctionDefinitionAst]) {
        . ([scriptblock]::Create($statement.Extent.Text))
    }
}
function Assert($Condition, $Message) { if (-not $Condition) { throw $Message } }
function Assert-Throws($Block, $Text) {
    try { & $Block *> $null } catch { Assert ("$_".Contains($Text)) "Expected an error with '$Text', got: $_"; return }
    throw "Expected an error with '$Text'"
}


Assert ($ast.ParamBlock.Parameters.Name.VariablePath.UserPath -contains 'InstallManager') 'Missing InstallManager switch'
$testDir = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$StateDir = $testDir
$HotelRoot = Join-Path $testDir 'Hotel'
$StateFile = Join-Path $StateDir 'hotel.json'
$LockFile = Join-Path $StateDir 'update.lock'
$Downloads = Join-Path $testDir 'downloads'
$script:Log = Join-Path $StateDir 'log'
New-Item -ItemType Directory -Path "$HotelRoot/emulator/service" -Force | Out-Null
try {
    function Read-Host($Prompt) {
        Assert ($Prompt -like '*Plus Manager*') 'Missing question'
        $script:asked++
        return 'y'
    }
    $script:asked = 0
    $state = [pscustomobject]@{ Domain = 'example.com'; Local = $false; WsUrl = 'wss://example.com/ws' }
    Save-State
    Remove-Item Env:PLUSEMU_MANAGER -ErrorAction SilentlyContinue
    $env:PLUSEMU_YES = '1'
    Assert (-not (Resolve-Manager)) 'Unattended installs must opt in'
    $env:PLUSEMU_MANAGER = '1'
    Assert (Resolve-Manager) 'Unattended opt-in'
    $env:PLUSEMU_MANAGER = '0'
    Assert (-not (Resolve-Manager)) 'Explicit skip'
    Remove-Item Env:PLUSEMU_MANAGER, Env:PLUSEMU_YES
    Assert (Resolve-Manager) 'Interactive opt-in'
    Assert ($asked -eq 1) 'Expected exactly one question'
    $state | Add-Member NoteProperty Manager $false
    Assert (-not (Resolve-Manager)) 'Remember a previous no'
    $state.Manager = $true
    Assert (Resolve-Manager) 'Remember a previous yes'
    Assert ($asked -eq 1) 'Do not ask again'

    $script:ServerIp = '192.0.2.1'
    $script:records = @()
    $script:requests = @()
    function Invoke-Cloudflare($Method, $Path, $Body) {
        if ($Path -eq '/zones?name=example.com') { return @{result=@(@{id='z'})} }
        if ($Method -eq 'GET' -and $Path -like '/zones/z/dns_records?name=manager.example.com*') { return @{result=$records} }
        $script:requests += "$Method $Path"
        Assert ($Body.proxied -and $Body.content -eq $ServerIp) 'Expected a proxied address'
        if ($Method -eq 'POST') { Assert ($Body.name -eq 'manager.example.com') 'Wrong record' }
    }
    Set-ManagerDns
    $script:records = @(@{ type='A'; id='record'; content=$ServerIp; proxied=$true })
    Set-ManagerDns
    Assert ($requests.Count -eq 1 -and $requests[0] -eq 'POST /zones/z/dns_records') 'Retry changed DNS'
    $records[0].proxied = $false
    Set-ManagerDns
    Assert ($requests[1] -eq 'PATCH /zones/z/dns_records/record') 'Repair disabled proxy'
    $records[0].content = '192.0.2.2'
    Assert-Throws { Set-ManagerDns } 'manager.example.com'
    $script:records = @(@{ type='CNAME' })
    Assert-Throws { Set-ManagerDns } 'manager.example.com'
    Assert ($requests.Count -eq 2) 'Changed unrelated DNS'

    function Assert-Administrator {}
    function Get-Derived { $script:WsHost = $state.Domain }
    function Install-ManagerService($Url) { $script:urls += $Url }
    function Set-ManagerSite { $script:sites++ }
    function Test-ManagerLogin($Url) { return $true }
    function Update-Hotel { throw 'Unexpected update' }
    function Set-ManagerDns { $script:dns++ }
    $script:urls = @()
    $script:sites = $script:dns = 0
    Assert-Throws { Invoke-InstallManager } 'No hotel'
    New-Item -ItemType File -Path "$HotelRoot/emulator/service/shawl.exe","$HotelRoot/emulator/Plus Emulator.exe" | Out-Null
    $env:PLUSEMU_CLOUDFLARE_TOKEN = 'fake'
    Invoke-InstallManager
    Assert ($urls[0] -eq 'https://manager.example.com' -and $sites -eq 1 -and $dns -eq 1) 'Public add-on'
    Assert (-not $script:CloudflareToken -and -not $env:PLUSEMU_CLOUDFLARE_TOKEN) 'Token was kept'
    Assert ((Get-Content $StateFile -Raw | ConvertFrom-Json).Manager) 'Forgot add-on'
    $state.Local = $true
    Save-State
    Invoke-InstallManager
    Assert ($urls[1] -eq 'http://127.0.0.1:8000' -and $sites -eq 1 -and $dns -eq 1) 'Local setup touched IIS or DNS'
    New-Item -ItemType Directory -Force "$StateDir/manager" | Out-Null
    New-Item -ItemType File -Path "$StateDir/manager/.plusemu-installer", "$StateDir/rclone.exe" | Out-Null
    Set-Content "$StateDir/r2.conf" '# bucket = private-bucket'
    function Ask($Question, $Default) { if ($script:Link) { return 'yes' }; return $Default }
    Sync-ManagerR2
    Assert (-not (Test-Path "$StateDir/manager/r2.conf")) 'Linked without consent'
    $script:Link = $true
    Sync-ManagerR2
    $script:Link = $false
    Sync-ManagerR2
    Assert ((Get-Content "$StateDir/manager/r2.conf") -eq '# bucket = private-bucket') 'Missing R2 link'
    Assert (Test-Path "$StateDir/manager/rclone.exe") 'Missing Manager rclone'
    Remove-Item "$StateDir/r2.conf"
    Sync-ManagerR2
    Assert (-not (Test-Path "$StateDir/manager/r2.conf")) 'Old R2 link retained'
    Write-Host 'Manager checks passed'
} finally {
    Remove-Item $testDir -Recurse -Force
}
