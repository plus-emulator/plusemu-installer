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

    Assert ($ast.ParamBlock.Parameters.Name.VariablePath.UserPath -contains 'UpdateManager') 'Missing UpdateManager switch'
    $manager = "$StateDir/manager"
    Remove-Item $manager -Recurse -Force
    function Get-ManagerVersion { return $script:latest }
    function Get-ManagerPackage($Dir, $Version) {
        $script:packages += $Version
        New-Item -ItemType Directory -Force "$Dir/public" | Out-Null
        Set-Content "$Dir/plus-manager.exe" $Version
        Set-Content "$Dir/public/version" $Version
        Set-Content "$Dir/.env.example" 'APP_KEY='
    }
    function Stop-Service($Name) { $script:calls += "stop $Name" }
    function Start-Service($Name) { $script:calls += "start $Name" }
    function Run {
        $script:calls += ($args -join ' ')
        if ($script:brokenMigrate -and ($args -contains 'migrate')) { throw 'The migration failed.' }
    }
    function Sql($Query) { $script:sql += $Query }
    function Install-ManagerService($Url) { $script:calls += "service $Url" }
    function Read-Version($File) { return (Get-Content "$manager/$File" -Raw).Trim() }
    function Assert-NoLeftovers { Assert (-not (Get-ChildItem $StateDir -Directory -Filter 'manager-*')) 'The update left temporary folders' }
    $script:latest = 'v1.0.0'
    $script:packages = @()
    $script:calls = @()
    $script:sql = @()
    $script:brokenMigrate = $false
    Assert-Throws { Invoke-UpdateManager } 'Plus Manager is not installed'
    Assert ($packages.Count -eq 0) 'Downloaded without an installed Manager'

    New-Item -ItemType Directory -Force "$manager/storage/app", "$manager/public" | Out-Null
    foreach ($file in '.plusemu-installer', 'plus-manager.exe', 'public/version') { Set-Content "$manager/$file" 'v1.0.0' }
    Set-Content "$manager/storage/app/manager.sqlite" 'player-data'
    Set-Content "$manager/.env" 'APP_KEY=secret-key', 'APP_URL=http://127.0.0.1:8000', 'HOTEL_DATABASE_URL=mysql://manager_abc:database-secret@127.0.0.1:3306/plus'

    # The newest version is installed: nothing is downloaded, and missing settings and grants come back.
    Invoke-UpdateManager
    Assert ($packages.Count -eq 0) 'Downloaded the version that is already installed'
    $settings = Get-Content "$manager/.env"
    Assert ($settings -contains 'EMULATOR_SERVICE=PlusEMU' -and $settings -contains 'SERVICES=PlusEMU=Emulator') 'Missing settings were not added'
    Assert ($settings -contains 'APP_KEY=secret-key' -and $settings -contains 'APP_URL=http://127.0.0.1:8000') 'Existing settings changed'
    $granted = $sql -join "`n"
    Assert ($granted -like "*plus.roles TO 'manager_abc'@'127.0.0.1'*") 'Grants were not renewed'
    Assert ($granted -notmatch 'CREATE USER|GRANT ALL|DROP |database-secret') 'Unexpected database command'
    Assert ($calls -contains 'service http://127.0.0.1:8000') 'The service was not set up again'

    # A newer release replaces the program and keeps the settings and the data.
    $script:latest = 'v1.1.0'
    $script:calls = @()
    Invoke-UpdateManager
    Assert (($packages -join ' ') -eq 'v1.1.0') 'Did not download the new release'
    foreach ($file in '.plusemu-installer', 'plus-manager.exe', 'public/version') {
        Assert ((Read-Version $file) -eq 'v1.1.0') "The update kept the old $file"
    }
    Assert ((Read-Version 'storage/app/manager.sqlite') -eq 'player-data') 'The update changed the data'
    Assert ((Get-Content "$manager/.env") -contains 'APP_KEY=secret-key') 'The update changed the settings'
    Assert ($calls[0] -eq 'stop PlusManager') 'Changed files while Manager was running'
    Assert ($calls -like '*plus-manager.exe migrate --force') 'The new release did not migrate'
    Assert ($calls[-1] -eq 'service http://127.0.0.1:8000') 'The update did not start Manager'
    Assert-NoLeftovers

    # A release that cannot migrate leaves the previous version running with its data.
    $script:latest = 'v1.2.0'
    $script:brokenMigrate = $true
    Assert-Throws { Invoke-UpdateManager } 'The previous version is running again'
    foreach ($file in '.plusemu-installer', 'plus-manager.exe', 'public/version') {
        Assert ((Read-Version $file) -eq 'v1.1.0') "A failed update kept the new $file"
    }
    Assert ((Read-Version 'storage/app/manager.sqlite') -eq 'player-data') 'A failed update changed the data'
    Assert ($calls[-1] -eq 'start PlusManager') 'A failed update left Manager stopped'
    Assert-NoLeftovers
    Write-Host 'Manager checks passed'
} finally {
    Remove-Item $testDir -Recurse -Force
}
