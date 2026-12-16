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

    function Start-Sleep { $script:waits++ }
    function Resolve-HotelAddress { return '203.0.113.7' }
    function Get-ProbeResult([string[]]$Arguments) {
        $line = $Arguments -join ' '
        if ($script:offline) {
            if ($line -like '*-w %{http_code} *') { return @{ Code = 22; Output = '530' } }
            return @{ Code = 22; Output = '' }
        }
        if ($line -notlike '*--resolve manager.example.com:443:203.0.113.7*') {
            if ($script:staleDns) { return @{ Code = 6; Output = '' } }
        } elseif ($script:notReady -gt 0) {
            $script:notReady--
            return @{ Code = 22; Output = '' }
        }
        if ($line -like '*/login') { return @{ Code = 0; Output = '<title>Plus Manager</title>' } }
        return @{ Code = 0; Output = '302 https://manager.example.com/login' }
    }
    $script:waits = 0
    $script:offline = $false
    $script:staleDns = $true
    $script:notReady = 2
    $shown = Confirm-ManagerLogin 'https://manager.example.com' *>&1 | Out-String
    Assert ($notReady -eq 0 -and $waits -eq 2) 'Did not wait for Cloudflare to serve the new record'
    Assert ($shown -like '*30 minutes*') 'Missing the note about slow DNS'
    Assert (([regex]::Matches($shown, 'Waiting for Cloudflare')).Count -eq 1) 'Must say one time that it waits for Cloudflare'
    $script:staleDns = $false
    $shown = Confirm-ManagerLogin 'https://manager.example.com' *>&1 | Out-String
    Assert ($shown -notlike '*30 minutes*') 'Warned about slow DNS although the server resolved the name'
    $script:offline = $true
    $script:waits = 0
    Assert-Throws { Confirm-ManagerLogin 'https://manager.example.com' } 'Cloudflare answered with HTTP 530'
    Assert ($waits -ge 2 -and $waits -le 20) 'Must wait a limited time for the public login'
    $script:offline = $false
    $state.Local = $true
    $script:waits = 0
    function Resolve-HotelAddress { throw 'A local hotel must not look up a domain' }
    function Get-ProbeResult([string[]]$Arguments) { return @{ Code = 7; Output = '' } }
    Assert-Throws { Confirm-ManagerLogin 'http://127.0.0.1:8000' } 'http://127.0.0.1:8000/login'
    Assert ($waits -eq 0) 'A local hotel waited for Cloudflare'
    $state.Local = $false

    function Assert-Administrator {}
    function Get-Derived { $script:WsHost = $state.Domain }
    function Install-ManagerService($Url) { $script:urls += $Url }
    function Set-ManagerSite { $script:sites++ }
    function Confirm-ManagerLogin($Url) { $script:confirmed += $Url }
    function Update-Hotel { throw 'Unexpected update' }
    function Set-ManagerDns { $script:dns++ }
    $script:urls = @()
    $script:confirmed = @()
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
    Assert (($confirmed -join ' ') -eq 'https://manager.example.com http://127.0.0.1:8000') 'Setup skipped the login check'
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

    $UpdateLog = $script:Log
    $ManagerRepo = 'plus-emulator/plus-manager'
    $managerDir = Join-Path $StateDir 'manager'
    Remove-Item $managerDir -Recurse -Force
    New-Item -ItemType Directory -Force "$managerDir/storage/app", "$managerDir/public" | Out-Null
    Set-Content "$managerDir/.plusemu-installer" 'v0.11.0'
    Set-Content "$managerDir/.env" "APP_URL=https://manager.example.com`nHOTEL_DATABASE_URL=mysql://manager_abc:secret@127.0.0.1:3306/plus`nHOTEL_FILES_PATH=custom"
    Set-Content "$managerDir/plus-manager.exe" 'old'
    Set-Content "$managerDir/public/old.txt" 'old'
    New-Item -ItemType File "$managerDir/shawl.exe" | Out-Null
    Set-Content "$managerDir/storage/app/manager.sqlite" 'player-data'
    function Get-CimInstance { return @{ Name = 'PlusManager' } }
    function Get-ReleaseVersion($Repo) { Assert ($Repo -eq 'plus-emulator/plus-manager') 'Wrong repository'; return $script:release }
    function Expand-ManagerPackage($Version, $Dir) {
        if ($script:badDownload) { throw 'The download of plus-manager-windows-x86_64.zip does not match its published checksum.' }
        New-Item -ItemType Directory -Force "$Dir/public", "$Dir/storage/app" | Out-Null
        Set-Content "$Dir/plus-manager.exe" $Version
        Set-Content "$Dir/public/new.txt" 'new'
    }
    function Stop-Manager($Dir) { $script:services += 'stop' }
    function Stop-Service { $script:services += 'stop' }
    function Start-Manager($Dir) { $script:services += 'start' }
    function Grant-ManagerAccess($Dir) { $script:access++ }
    function Sql($Query) { $script:grants += $Query }
    function Run {
        param([string]$Exe, [Parameter(ValueFromRemainingArguments = $true)][string[]]$Arguments)
        Assert (($Arguments -join ' ') -eq 'migrate --force') "Unexpected command $Exe $Arguments"
        if ($script:failMigrate) { throw 'migrate failed' }
        $script:migrated++
    }
    $script:services = @(); $script:grants = @(); $script:access = 0; $script:migrated = 0

    $script:release = 'v0.11.0'
    $shown = Invoke-UpdateManager *>&1 | Out-String
    Assert ($shown -like '*already the newest version*') 'Up-to-date Manager was not reported'
    Assert ($services.Count -eq 0) 'Up-to-date Manager was stopped'

    $script:release = 'v0.12.0'
    $shown = Invoke-UpdateManager *>&1 | Out-String
    Assert ((Get-Content "$managerDir/.plusemu-installer" -Raw).Trim() -eq 'v0.12.0') 'Version not saved'
    Assert ((Get-Content "$managerDir/plus-manager.exe") -eq 'v0.12.0') 'New program missing'
    Assert (Test-Path "$managerDir/public/new.txt") 'New files missing'
    Assert (-not (Test-Path "$managerDir/public/old.txt")) 'Old public files kept'
    Assert ((Get-Content "$managerDir/storage/app/manager.sqlite") -eq 'player-data') 'Manager data lost'
    $config = Get-Content "$managerDir/.env" -Raw
    Assert ($config -match '(?m)^HOTEL_FILES_PATH=custom' -and $config -match '(?m)^CLIENT_UI_CONFIG=') 'Settings were not kept and completed'
    Assert ($config -match '(?m)^APP_URL=https://manager.example.com') 'Login address lost'
    Assert ($migrated -eq 1 -and ($grants -join '') -like "*plus.roles TO 'manager_abc'@'127.0.0.1'*") 'Missing migration or grants'
    Assert (($services -join ' ') -eq 'stop start' -and $access -eq 1) 'Service was not restarted with access'
    Assert ($shown -like '*updated to v0.12.0*' -and $shown -like '*https://manager.example.com/login*') 'Missing success message'
    Assert (-not (Get-ChildItem $StateDir | Where-Object { $_.Name -eq 'manager.previous' -or $_.Name -match '^manager-[0-9a-f]{8}-' })) 'Update left files behind'

    $script:services = @()
    $script:release = 'v0.13.0'
    $script:failMigrate = $true
    $shown = try { Invoke-UpdateManager *>&1 | Out-String } catch { "$_" }
    Assert ($shown -like '*migrate failed*') 'Failed migration was ignored'
    Assert ((Get-Content "$managerDir/plus-manager.exe") -eq 'v0.12.0') 'Old program was not restored'
    Assert ((Get-Content "$managerDir/.plusemu-installer" -Raw).Trim() -eq 'v0.12.0') 'Old version was not restored'
    Assert ((Get-Content "$managerDir/storage/app/manager.sqlite") -eq 'player-data') 'Manager data lost after a failure'
    Assert ($services[-1] -eq 'start') 'Old Manager was not started again'
    Assert (-not (Get-ChildItem $StateDir | Where-Object { $_.Name -eq 'manager.previous' -or $_.Name -match '^manager-[0-9a-f]{8}-' })) 'Failed update left files behind'
    $script:failMigrate = $false

    $script:services = @()
    $script:badDownload = $true
    Assert-Throws { Invoke-UpdateManager } 'published checksum'
    Assert ($services.Count -eq 0) 'Manager stopped for a failed download'
    Assert ((Get-Content "$managerDir/plus-manager.exe") -eq 'v0.12.0') 'Failed download changed the Manager'
    $script:badDownload = $false

    $shown = Show-ManagerUpdate *>&1 | Out-String
    Assert ($shown -like '*v0.12.0 -> v0.13.0*plusemu-update -UpdateManager*') 'Hotel update did not mention the new Manager'
    Remove-Item $managerDir -Recurse -Force
    Assert-Throws { Invoke-UpdateManager } 'Plus Manager is not installed'
    Assert ($ast.ParamBlock.Parameters.Name.VariablePath.UserPath -contains 'UpdateManager') 'Missing UpdateManager switch'
    Write-Host 'Manager checks passed'
} finally {
    Remove-Item $testDir -Recurse -Force
}
