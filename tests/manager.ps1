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
$ManagerHelper = 'PlusManagerSystem'
$ManagerHelperPipe = '\\.\pipe\plus-manager-system'
$Downloads = Join-Path $testDir 'downloads'
$script:Log = Join-Path $StateDir 'log'
New-Item -ItemType Directory -Path "$HotelRoot/emulator/service" -Force | Out-Null
try {
    function Read-Host($Prompt) {
        Assert ($Prompt -like '*Plus Manager*') 'Missing question'
        $script:asked++
        return ''
    }
    Assert ((Get-ManagerGrants 'test') -match 'GRANT SELECT, INSERT, UPDATE ON plus.server_settings TO test') 'Manager cannot analyze server_settings'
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
    Assert (Resolve-Manager) 'Enter should include Manager'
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
    function Get-CheckedDownload($Base, $Asset, $File, [switch]$RequireHash) {
        Assert ($RequireHash -and $Asset -eq 'hab-converter-windows-amd64.exe') 'Unverified converter'
        Set-Content $File converter
        return $true
    }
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
    function Sql($Query) {
        Assert ($Query -notmatch 'IDENTIFIED BY') 'A password went to Sql, which puts it on the command line and its errors in the log'
        $script:grants += $Query
    }
    function Send-SecretSql($Text) { $script:grants += $Text }
    function Run {
        param([string]$Exe, [Parameter(ValueFromRemainingArguments = $true)][string[]]$Arguments)
        if ($Exe -eq 'sc.exe') { $null = & sc.exe @Arguments; return }
        Assert (($Arguments -join ' ') -eq 'migrate --force') "Unexpected command $Exe $Arguments"
        if ($script:failMigrate) { throw 'migrate failed' }
        $script:migrated++
    }
    $script:services = @(); $script:grants = @(); $script:access = 0; $script:migrated = 0
    function Restart-Service { $script:services += 'restart' }
    function Get-ManagerSid { return 'S-1-5-80-1111-2222-3333' }
    $ace = '(A;;CCLCSWRPWPLORC;;;S-1-5-80-1111-2222-3333)'
    $originalSddl = @{
        PlusEMU = 'D:(A;;CCLCSWRPWPDTLOCRRC;;;SY)(A;;CCDCLCSWRPWPDTLOCRSDRCWDWO;;;BA)S:(AU;FA;CCDCLCSWRPWPDTLOCRSDRCWDWO;;;WD)'
        MariaDB = 'D:(A;;CCLCSWRPWPDTLOCRRC;;;SY)(A;;CCDCLCSWRPWPDTLOCRSDRCWDWO;;;BA)(A;;CCLCSWLOCRRC;;;IU)'
    }
    $script:sddl = @{} + $originalSddl
    $script:sdset = @()
    function sc.exe {
        $global:LASTEXITCODE = 0
        $name = $args[1]
        switch ($args[0]) {
            'sdshow' {
                if ($script:sddl.ContainsKey($name)) { return '', $script:sddl[$name] }
                $global:LASTEXITCODE = 1060
                return '[SC] OpenService FAILED 1060:'
            }
            'sdset' { $script:sdset += $name; $script:sddl[$name] = $args[2]; return '[SC] SetServiceObjectSecurity SUCCESS' }
            'query' {
                if ($script:sddl.ContainsKey($name)) { return "SERVICE_NAME: $name" }
                $global:LASTEXITCODE = 1060
                return '[SC] EnumQueryServicesStatus:OpenService FAILED 1060:'
            }
        }
    }
    function Get-Service {
        param([Parameter(Position = 0)][string[]]$Name)
        foreach ($item in $Name) {
            if ($item -eq 'PlusManager' -or $script:sddl.ContainsKey($item)) { [pscustomobject]@{ Name = $item; Status = 'Running' } }
            else { Write-Error "Cannot find any service with service name '$item'." }
        }
    }
    function Get-CimInstance {
        param([Parameter(Position = 0)]$ClassName, $Filter)
        if ($Filter -match "Name='([^']+)'" -and ($Matches[1] -eq 'PlusManager' -or $script:sddl.ContainsKey($Matches[1]))) {
            return [pscustomobject]@{ Name = $Matches[1]; State = 'Running'; PathName = "`"$(Join-Path $managerDir 'shawl.exe')`" run --name $($Matches[1])" }
        }
    }
    function Get-GrantRuns { return @($script:grants | Where-Object { "$_" -like "*GRANT SELECT ON plus.catalog_page_texts TO 'manager_abc'@'127.0.0.1';*" }).Count }
    function Get-BrowserRuns { return @($script:grants | Where-Object { "$_" -like '*plus_browser*' }).Count }
    $guard = (@'
CREATE DATABASE IF NOT EXISTS plus_manager_guard;
CREATE SQL SECURITY DEFINER VIEW IF NOT EXISTS plus_manager_guard.row_tables AS
SELECT t.TABLE_SCHEMA AS db_name, t.TABLE_NAME AS table_name
FROM information_schema.TABLES t
WHERE t.TABLE_SCHEMA = 'plus' AND t.TABLE_TYPE='BASE TABLE' AND t.ENGINE='InnoDB'
AND NOT EXISTS (
    SELECT 1 FROM information_schema.TRIGGERS g
    WHERE g.EVENT_OBJECT_SCHEMA=t.TABLE_SCHEMA AND g.EVENT_OBJECT_TABLE=t.TABLE_NAME)
AND NOT EXISTS (
    SELECT 1 FROM information_schema.KEY_COLUMN_USAGE k
    WHERE k.REFERENCED_TABLE_SCHEMA=t.TABLE_SCHEMA AND k.REFERENCED_TABLE_NAME=t.TABLE_NAME);
GRANT SELECT ON plus_manager_guard.row_tables TO 'plus_browser'@'127.0.0.1';
'@) -replace "`r", ''

    $script:release = 'v0.11.0'
    Add-Content "$managerDir/.env" 'SERVICES_KEEP_RUNNING=MariaDB'
    $shown = Invoke-UpdateManager *>&1 | Out-String
    Assert ($shown -like '*already the newest version*') 'Up-to-date Manager was not reported'
    $config = Get-Content "$managerDir/.env" -Raw
    $hotel = $HotelRoot.Replace('\', '/')
    foreach ($line in 'EMULATOR_SERVICE=PlusEMU', 'SERVICES="PlusEMU=Emulator,W3SVC=Web server,MariaDB=Database"', 'SERVICES_KEEP_RUNNING=MariaDB', "EMULATOR_PLUGINS_PATH=$hotel/emulator/plugins") {
        Assert ($config -match "(?m)^$([regex]::Escape($line))\r?$") "An up-to-date Manager did not get $line"
    }
    Assert (([regex]::Matches($config, '(?m)^SERVICES_KEEP_RUNNING=')).Count -eq 1) 'A present Manager setting was overwritten'
    Assert ($config -notmatch '(?m)^(NGINX_|FIREWALL_|MAINTENANCE_|SERVICE_CONTROL_COMMAND)') 'Windows got Linux-only Manager settings'
    Assert ($config -match '(?m)^BROWSER_DATABASE_URL=mysql://plus_browser:([A-Za-z0-9]{40,})@127\.0\.0\.1:3306/plus\r?$') 'Missing the database browser setting'
    $browserPassword = $Matches[1]
    $sqlText = ($grants -join "`n") -replace "`r", ''
    foreach ($statement in "CREATE USER IF NOT EXISTS 'plus_browser'@'127.0.0.1' IDENTIFIED BY '$browserPassword' WITH MAX_USER_CONNECTIONS 3 MAX_STATEMENT_TIME 3;",
        "ALTER USER 'plus_browser'@'127.0.0.1' IDENTIFIED BY '$browserPassword';",
        'GRANT SELECT, UPDATE ON `plus`.* TO ''plus_browser''@''127.0.0.1'';', $guard.TrimEnd()) {
        Assert ($sqlText.Contains($statement)) "Missing browser account SQL: $(($statement -split ' IDENTIFIED')[0])"
    }
    Assert ((Get-GrantRuns) -eq 1) 'An up-to-date Manager did not get the Manager grants'
    Assert ((($sdset | Sort-Object) -join ',') -eq 'MariaDB,PlusEMU') "Expected one sdset for PlusEMU and MariaDB, got: $($sdset -join ',')"
    foreach ($name in 'PlusEMU', 'MariaDB') {
        $granted = $sddl[$name]
        $at = $granted.IndexOf($ace)
        $end = $granted.IndexOf('S:')
        Assert ($at -ge 2 -and $granted.LastIndexOf($ace) -eq $at -and ($end -lt 0 -or $at -lt $end) -and $granted.Remove($at, $ace.Length) -ceq $originalSddl[$name]) "Wrong Manager rights on ${name}: $granted"
    }
    Assert (@($services | Where-Object { $_ -in 'start', 'restart' }).Count -eq 1) 'The repaired Manager must restart one time'
    Assert ($config -match '(?m)^HAB_CONVERTER=(.+)\r?$' -and (Test-Path $Matches[1].Trim())) 'Missing converter'
    Assert ($config.Contains("Furniture bundles=$hotel/hotel-files/assets/furniture")) 'Missing furniture bundles'
    Assert ($access -eq 1) 'An up-to-date Manager did not get its access to the hotel files'
    Assert ($config -match "(?m)^FIGURE_XML_PATH=$([regex]::Escape("$hotel/emulator/manager/figuredata.xml"))\r?$") 'FIGURE_XML_PATH must name the copy of figuredata.xml in emulator/manager'

    $config = Get-Content "$managerDir/.env" -Raw
    $browserRuns = Get-BrowserRuns
    $script:services = @()
    $again = Invoke-UpdateManager *>&1 | Out-String
    Assert ((Get-Content "$managerDir/.env" -Raw) -ceq $config) 'A repeated up-to-date run changed the Manager settings'
    Assert ($services.Count -eq 0) 'Up-to-date Manager restarted although nothing changed'
    Assert ($sdset.Count -eq 2) 'Service rights were set again although they were there'
    Assert ((Get-BrowserRuns) -eq $browserRuns) 'The browser account was created again'
    Assert ((Get-GrantRuns) -eq 2) 'A repeated up-to-date run did not apply the Manager grants'
    Assert (-not ($shown + $again + (Get-Content $script:Log -Raw)).Contains($browserPassword)) 'The browser password was shown or logged'

    $script:access = 0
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

    $config = Get-Content "$managerDir/.env" -Raw
    Write-Utf8 "$managerDir/.env" ($config -replace '(?m)^SERVICES_KEEP_RUNNING=.*\r?\n', '')
    $script:services = @()
    $grantRuns = Get-GrantRuns
    $browserRuns = Get-BrowserRuns
    . ([scriptblock]::Create(($ast.EndBlock.Statements | Where-Object { $_.Name -eq 'Install-ManagerService' }).Extent.Text))
    Install-ManagerService 'https://manager.example.com' *> $null
    Assert ((Get-Content "$managerDir/.env" -Raw) -match '(?m)^SERVICES_KEEP_RUNNING=W3SVC,MariaDB\r?$') 'A repeated Manager install did not add a missing setting'
    Assert ((Get-GrantRuns) -eq $grantRuns + 1) 'A repeated Manager install did not apply the Manager grants'
    Assert ((Get-BrowserRuns) -eq $browserRuns) 'A repeated Manager install created the browser account again'
    Assert ($sdset.Count -eq 2) 'A repeated Manager install set service rights again'
    Assert (@($services | Where-Object { $_ -in 'start', 'restart' }).Count -eq 1) 'A repeated Manager install must start the Manager one time'
    $config = Get-Content "$managerDir/.env" -Raw
    Write-Utf8 "$managerDir/.env" ($config -replace '(?m)^FIGURE_XML_PATH=.*$', "FIGURE_XML_PATH=$hotel/emulator/Config/figuredata.xml")
    $null = Set-ManagerAccess $managerDir
    $config = Get-Content "$managerDir/.env" -Raw
    Assert ($config -match "(?m)^FIGURE_XML_PATH=$([regex]::Escape("$hotel/emulator/manager/figuredata.xml"))\r?$" -and
        ([regex]::Matches($config, '(?m)^FIGURE_XML_PATH=')).Count -eq 1) 'The old FIGURE_XML_PATH was not moved to emulator/manager'
    Write-Utf8 "$managerDir/.env" ($config -replace '(?m)^FIGURE_XML_PATH=.*$', 'FIGURE_XML_PATH=D:/own/figuredata.xml')
    $null = Set-ManagerAccess $managerDir
    Assert ((Get-Content "$managerDir/.env" -Raw) -match '(?m)^FIGURE_XML_PATH=D:/own/figuredata.xml\r?$') 'A FIGURE_XML_PATH the owner chose was replaced'
    # After the switch to the Rust website, Plus Manager gets its services.
    $config = Get-Content "$managerDir/.env" -Raw
    Write-Utf8 "$managerDir/.env" ($config -replace '(?m)^SERVICES=.*$', 'SERVICES="PlusEMU=Emulator,W3SVC=Web server,MariaDB=Database,PlusEMUCamera=Camera"')
    $managerServices = ${function:Get-ManagerServices}
    function Get-ManagerServices { [ordered]@{ PlusEMU = 'Emulator'; W3SVC = 'Web server'; MariaDB = 'Database'; PlusEMUCamera = 'Camera'; AtomRust = 'Website API'; AtomNuxt = 'Website' } }
    $null = Set-ManagerAccess $managerDir
    Set-Item function:Get-ManagerServices $managerServices
    Assert ((Get-Content "$managerDir/.env" -Raw) -match '(?m)^SERVICES="PlusEMU=Emulator,W3SVC=Web server,MariaDB=Database,PlusEMUCamera=Camera,AtomRust=Website API,AtomNuxt=Website"\r?$') 'Plus Manager did not get the Rust website services'

    . ([scriptblock]::Create(($ast.EndBlock.Statements | Where-Object { $_.Name -eq 'Grant-ManagerAccess' }).Extent.Text))
    function Run {
        param([string]$Exe, [Parameter(ValueFromRemainingArguments = $true)][string[]]$Arguments)
        Assert ($Exe -eq 'icacls.exe') "Unexpected command $Exe $Arguments"
        $script:icacls += , @($Arguments)
    }
    $emulator = Join-Path $HotelRoot 'emulator'
    New-Item -ItemType Directory -Force "$emulator/Config", "$HotelRoot/cms", "$HotelRoot/client", "$HotelRoot/hotel-files" | Out-Null
    Set-Content "$emulator/Config/figuredata.xml" '<figuredata stock/>'
    Set-Content "$emulator/Config/config.json" '{}'
    Set-Content "$HotelRoot/cms/.env" 'APP_KEY=secret'
    $identity = 'NT SERVICE\PlusManager'
    $figure = [IO.Path]::GetFullPath((Join-Path $emulator 'manager/figuredata.xml'))
    $folders = @('hotel-files/assets/furniture', 'hotel-files/assets/figure', 'hotel-files/c_images/catalogue', 'hotel-files/c_images/hof_furni',
        'hotel-files/c_images/album1584', 'hotel-files/gamedata', 'client/configuration', 'client/themes', 'client/plugins',
        'emulator/manager', 'emulator/plugins') | ForEach-Object { [IO.Path]::GetFullPath((Join-Path $HotelRoot $_)) } | Sort-Object
    function Assert-ManagerFiles($Content) {
        $link = Get-Item (Join-Path $emulator 'Config/figuredata.xml') -Force
        Assert ((Test-Path $figure -PathType Leaf) -and -not (Get-Item $figure -Force).LinkType -and (Get-Content $figure) -eq $Content) "emulator/manager/figuredata.xml must be a file with $Content"
        Assert ($link.LinkType -eq 'SymbolicLink' -and [IO.Path]::GetFullPath(@($link.Target)[0]) -eq $figure) 'The emulator must read Config/figuredata.xml through a link to the copy that Plus Manager edits'
        $modify = @($icacls | Where-Object { $_ -contains "${identity}:(OI)(CI)M" -and $_ -contains '/grant:r' } | ForEach-Object { [IO.Path]::GetFullPath($_[0]) } |
            Where-Object { $_.StartsWith([IO.Path]::GetFullPath($HotelRoot)) } | Sort-Object -Unique)
        Assert (($modify -join '|') -eq ($folders -join '|')) "Plus Manager must get Modify on exactly its folders, got: $($modify -join ', ')"
        foreach ($folder in $folders) { Assert (Test-Path $folder -PathType Container) "Missing the Manager folder $folder" }
        $other = @($icacls | Where-Object { ($_ -join ' ') -match '(?i)config[/\\]|config\.json|cms|\.env' })
        Assert ($other.Count -eq 0) "Plus Manager got rights on emulator settings or the website: $(($other | ForEach-Object { $_ -join ' ' }) -join '; ')"
    }
    $script:icacls = @()
    Grant-ManagerAccess $managerDir
    Assert-ManagerFiles '<figuredata stock/>'
    $first = ($icacls | ForEach-Object { $_ -join ' ' }) -join "`n"
    $script:icacls = @()
    Grant-ManagerAccess $managerDir
    Assert-ManagerFiles '<figuredata stock/>'
    Assert ((($icacls | ForEach-Object { $_ -join ' ' }) -join "`n") -eq $first) 'A second run granted other rights'
    Remove-Item (Join-Path $emulator 'Config/figuredata.xml') -Force
    Set-Content (Join-Path $emulator 'Config/figuredata.xml') '<figuredata release/>'
    $script:icacls = @()
    Grant-ManagerAccess $managerDir
    Assert-ManagerFiles '<figuredata release/>'

    # Plus Manager can also save in the folders that its owner added. Folders outside the hotel keep their rights.
    $sounds = Join-Path $HotelRoot 'hotel-files/sounds'
    New-Item -ItemType Directory -Force -Path $sounds, (Join-Path $testDir 'Hotel2') | Out-Null
    $savedEnv = Get-Content "$managerDir/.env" -Raw
    $music = Join-Path $HotelRoot "hotel-files/m$([char]0xFA)sica"
    New-Item -ItemType Directory -Force -Path $music, (Join-Path $testDir 'Hotel2/inside'), "$emulator/service" | Out-Null
    New-Item -ItemType SymbolicLink -Path (Join-Path $HotelRoot 'media') -Target (Join-Path $testDir 'Hotel2') | Out-Null
    foreach ($quote in '"', "'", '') {
        Write-Utf8 "$managerDir/.env" "ASSET_ROOTS=${quote}Audio=$sounds,Music=$music,Other=$testDir/Hotel2,Linked=$HotelRoot/media/inside,Gone=$HotelRoot/gone,All=$HotelRoot,Programs=$emulator/service,Wrong$quote`n"
        $script:icacls = @()
        Grant-ManagerAccess $managerDir *> $null
        $added = @($icacls | Where-Object { ($_ -join ' ') -like '*(OI)(CI)M*' } | ForEach-Object { [IO.Path]::GetFullPath($_[0]) } |
            Where-Object { $_ -notin $folders -and $_ -ne [IO.Path]::GetFullPath("$managerDir\storage") })
        Assert (($added -join '|') -eq "$([IO.Path]::GetFullPath($sounds))|$([IO.Path]::GetFullPath($music))") "Wrong extra folders: $($added -join ', ')"
    }
    Write-Utf8 "$managerDir/.env" $savedEnv

    # A linked folder gets no rights, and the other folders still get theirs.
    $plugins = Join-Path $emulator 'plugins'
    Remove-Item $plugins -Recurse -Force
    New-Item -ItemType SymbolicLink -Path $plugins -Target (Join-Path $testDir 'Hotel2') | Out-Null
    $script:icacls = @()
    Grant-ManagerAccess $managerDir *> $null
    $targets = @($icacls | ForEach-Object { [IO.Path]::GetFullPath($_[0]) })
    Assert ($targets -notcontains $plugins -and $targets -contains [IO.Path]::GetFullPath("$HotelRoot/hotel-files/gamedata")) 'A linked folder is not left alone'
    [IO.Directory]::Delete($plugins)

    # The clothing data behind a linked Manager folder stays as it is.
    $own = Join-Path $testDir 'Hotel2/figuredata.xml'
    Set-Content $own '<figuredata own/>'
    Remove-Item (Join-Path $emulator 'Config/figuredata.xml') -Force
    Set-Content (Join-Path $emulator 'Config/figuredata.xml') '<figuredata stock/>'
    Remove-Item (Join-Path $emulator 'manager') -Recurse -Force
    New-Item -ItemType SymbolicLink -Path (Join-Path $emulator 'manager') -Target (Join-Path $testDir 'Hotel2') | Out-Null
    Grant-ManagerAccess $managerDir *> $null
    Assert ((Get-Content $own) -eq '<figuredata own/>') 'The clothing data behind a link was replaced'
    [IO.Directory]::Delete((Join-Path $emulator 'manager'))

    foreach ($name in 'Install-ManagerHelper', 'Test-ManagerHelperVersion', 'Get-ManagerSettings', 'Get-ProtectedPorts') {
        . ([scriptblock]::Create(($ast.EndBlock.Statements | Where-Object { $_.Name -eq $name }).Extent.Text))
    }
    $script:helper = $null; $script:helperRuns = @(); $script:helperStarts = 0
    function Get-CimInstance { if ($script:helper) { return @{ PathName = "`"$(Join-Path $managerDir 'shawl.exe')`" run --name PlusManagerSystem" } } }
    function Get-Service($Name) { if ($Name -eq 'PlusManagerSystem' -and $script:helper) { return @{ Status = $script:helper } } }
    function Start-Service($Name) { Assert ($Name -eq 'PlusManagerSystem') "Unexpected start of $Name"; $script:helper = 'Running'; $script:helperStarts++ }
    function Get-ItemProperty { return @{ PortNumber = 3390 } }
    function Run {
        param([string]$Exe, [Parameter(ValueFromRemainingArguments = $true)][string[]]$Arguments)
        $script:helperRuns += "$Exe $($Arguments -join ' ')"
        if ($Arguments[0] -eq 'add') { $script:helper = 'Stopped' }
    }
    Set-Content "$managerDir/.plusemu-installer" 'v0.12.0'
    Install-ManagerHelper $managerDir
    Assert ($helperRuns.Count -eq 0 -and -not $helper) 'Plus Manager before 0.13.0 has no system helper, so none may be installed'
    Assert (-not ((Get-ManagerSettings) -match '^SYSTEM_HELPER_PIPE=')) 'The Manager must not use a helper that is not installed'
    Set-Content "$managerDir/.plusemu-installer" 'v0.13.0'
    Install-ManagerHelper $managerDir
    $expected = "$(Join-Path $managerDir 'shawl.exe') add --name PlusManagerSystem --cwd $managerDir --log-dir $(Join-Path $StateDir 'manager-system') -- $managerDir\plus-manager.exe system-helper --allow S-1-5-80-1111-2222-3333 --pipe \\.\pipe\plus-manager-system --state-dir $StateDir --sites-dir $(Join-Path $StateDir 'manager-sites')"
    Assert ($helperRuns[0] -eq $expected) "The helper service must run as LocalSystem with logs and sites in the installer folder, got: $($helperRuns[0])"
    Assert ($helperRuns[1] -eq 'sc.exe config PlusManagerSystem start= auto' -and $helper -eq 'Running') 'The helper service must start now and with Windows'
    $settings = Get-ManagerSettings
    foreach ($line in "SYSTEM_HELPER_PIPE='\\.\pipe\plus-manager-system'", 'MAINTENANCE_ENABLED=true', 'FIREWALL_PROTECTED_PORTS=3390') {
        Assert (@($settings | Where-Object { $_ -eq $line }).Count -eq 1) "The Manager settings miss $line"
    }
    $script:helperRuns = @()
    Install-ManagerHelper $managerDir
    Assert ($helperRuns.Count -eq 0 -and $helperStarts -eq 1) 'A second run must keep the running helper service'
    function Get-CimInstance { return @{ PathName = 'C:\other\service.exe' } }
    Assert-Throws { Install-ManagerHelper $managerDir } 'A different PlusManagerSystem service already exists'

    Remove-Item $managerDir -Recurse -Force
    Assert-Throws { Invoke-UpdateManager } 'Plus Manager is not installed'
    Assert ($ast.ParamBlock.Parameters.Name.VariablePath.UserPath -contains 'UpdateManager') 'Missing UpdateManager switch'
    Write-Host 'Manager checks passed'
} finally {
    Remove-Item $testDir -Recurse -Force
}
