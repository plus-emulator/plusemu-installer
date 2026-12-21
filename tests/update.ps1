# Exercise the real update mode against fake releases, without services, programs or network.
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

$testDir = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
New-Item -ItemType Directory $testDir | Out-Null
$previousTemp = $env:TEMP
$env:TEMP = $testDir

# Script-level settings the installer normally defines at the top of install.ps1.
$CmsRequested = $false
$InstallerRepo = 'plus-emulator/plusemu-installer'
$InstallerRef = 'main'
$EmulatorRepo = 'plus-emulator/PlusEMU'
$ClientRepo = 'plus-emulator/Volt'
$EmulatorUrl = ''
$ClientUrl = ''
$AssetPackUrl = 'https://github.com/plus-emulator/plusemu-installer/releases/download/hotel-files/hotel-files.tar.gz'
$HotelRoot = Join-Path $testDir 'hotel'
$StateDir = Join-Path $testDir 'state'
$StateFile = Join-Path $StateDir 'hotel.json'
$VersionsFile = Join-Path $StateDir 'versions.json'
$BackupRoot = Join-Path $StateDir 'backups'
$NightlyRoot = Join-Path $BackupRoot 'nightly'
$BackupScript = Join-Path $StateDir 'plusemu-backup.ps1'
$BackupLog = Join-Path $StateDir 'backup.log'
$KeepNightly = 7
$BackupLockWait = 3600
$UpdateCommand = Join-Path $StateDir 'plusemu-update.ps1'
$Log = Join-Path $StateDir 'install.log'
$UpdateLog = Join-Path $StateDir 'update.log'
$LockFile = Join-Path $StateDir 'update.lock'
$Downloads = Join-Path $testDir 'downloads'
$KeepBackups = 3
$Templates = Join-Path $root 'templates'
$script:Step = 0; $TotalSteps = 10
$Releases = Join-Path $testDir 'releases'
$script:Migration = 'ok'
$script:Calls = [Collections.Generic.List[string]]::new()
$PhpDir = 'C:\PHP'
$AtomRef = 'auto'
$AtomCmsRepo = 'atom-projects/atom-cms'
$AtomCmsPin = 'e9918ed69d4f255511623d69a47e9b2f8e200a28'

# External programs and Windows-only steps are replaced; everything else is the real installer code.
function Assert-Administrator { }
function New-ScheduledTaskAction { return 'action' }
function New-ScheduledTaskSettingsSet { return 'settings' }
function New-ScheduledTaskTrigger { return 'trigger' }
function Register-ScheduledTask { $Calls.Add("task $args") }
function Run($Exe, $Argument) {
    if ((Split-Path $Exe -Leaf) -ne 'Plus Emulator.exe' -or $Argument -ne '--check-runtime') { throw "Unexpected program: $Exe $Argument" }
    if ($script:RuntimeFails) { throw 'Runtime startup failed' }
}
function Get-InstallerFiles { $script:Templates = Join-Path $root 'templates' }
function Add-MachinePath($Dir) { $Calls.Add("path $Dir") }
function Invoke-WebRequest { throw 'offline' }
function Sql([string]$Query, [string]$Database = '') { $Calls.Add("sql $Query"); return '0' }
function Stop-EmulatorService { $Calls.Add('stop'); $script:Stopped['PlusEMU'] = $true }
function Start-EmulatorService { $Calls.Add('start'); $script:Stopped.Remove('PlusEMU') }
function Wait-Emulator { return $true }
# Every service and every part of the website runs until something stops it.
$script:Stopped = @{}
function Import-Module { }
function Get-StateOf($Name) { if ($script:Stopped[$Name]) { return 'Stopped' } return 'Running' }
function Get-Service([string]$Name) { if ($Name -in 'PlusEMU', 'PlusManager') { return [pscustomobject]@{ Name = $Name; Status = Get-StateOf $Name } } }
function Stop-Service([string]$Name) { $Calls.Add("stop $Name"); $script:Stopped[$Name] = $true }
function Start-Service([string]$Name) { $Calls.Add("start $Name"); $script:Stopped.Remove($Name) }
function Get-Website { return [pscustomobject]@{ State = if ($script:Stopped['website']) { 'Stopped' } else { 'Started' } } }
function Stop-Website { $Calls.Add('stop website'); $script:Stopped['website'] = $true }
function Start-Website { $Calls.Add('start website'); $script:Stopped.Remove('website') }
function Get-WebAppPoolState { return [pscustomobject]@{ Value = if ($script:Stopped['pool']) { 'Stopped' } else { 'Started' } } }
function Stop-WebAppPool { $script:Stopped['pool'] = $true }
function Start-WebAppPool { $script:Stopped.Remove('pool') }
function Get-ScheduledTask { return [pscustomobject]@{ State = if ($script:Stopped['scheduler']) { 'Disabled' } else { 'Ready' } } }
function Disable-ScheduledTask { $script:Stopped['scheduler'] = $true }
function Enable-ScheduledTask { $script:Stopped.Remove('scheduler') }
function Get-WebsiteTasks { }
# Whatever runs in the hotel writes to the database at the moments below, as players and visitors do.
$script:Database = @('CREATE TABLE users (id INT);')
$script:Played = @()
function Invoke-Players {
    foreach ($writer in 'PlusEMU', 'PlusManager', 'website', 'scheduler') {
        if ($script:Stopped[$writer]) { continue }
        $script:Played += "$writer wrote $($script:Played.Count)"
        $script:Database += $script:Played[-1]
    }
}
# Everything runs except what the owner stopped, and the database has everything that players did.
function Assert-HotelRuns([string[]]$OwnerStopped = @()) {
    $stoppedNow = (@($script:Stopped.Keys) | Sort-Object) -join ', '
    Assert ($stoppedNow -eq (($OwnerStopped | Sort-Object) -join ', ')) "Not running after the update: $stoppedNow"
    Assert (-not (Test-Path (Join-Path $StateDir 'update-paused.txt'))) 'The update left its pause behind'
    $lost = @($script:Played | Where-Object { $_ -notin $script:Database })
    Assert (-not $lost.Count) "The database lost: $($lost -join ', ')"
}
function tar.exe { & tar @args }
function Set-HotelPermissions { $Calls.Add('permissions') }
function Set-CmsPermissions { $Calls.Add('cms permissions') }
# Windows does not allow moving a folder while a program uses a file in it; the first moves of a locked folder fail.
$script:LockedMoves = @{}
function Move-Folder($From, $To) {
    $lock = @($script:LockedMoves.Keys) | Where-Object { $From -like $_ -and $script:LockedMoves[$_] -gt 0 } | Select-Object -First 1
    if ($lock) {
        $script:LockedMoves[$lock]--
        throw "Windows did not allow moving $From, because a program still uses a file in it."
    }
    Move-Item -LiteralPath $From $To
}
function Invoke-DatabaseDump($File) { $Calls.Add('dump'); Set-Content $File $script:Database; Invoke-Players }
function Invoke-DatabaseRestore($File) { $Calls.Add('restore database'); $script:RestoredSql = Get-Content $File -Raw; $script:Database = @(Get-Content $File) }
function Invoke-Migration($Dir) {
    $Calls.Add("migrate $Dir")
    Invoke-Players
    if ($script:Migration -ne 'ok') { throw 'The migration failed' }
}
# tar.exe ends with code 1 also after it skipped files. $BrokenTar is an archive that it writes with only $KeptFiles.
$script:BrokenTar = ''
function Invoke-Tar([string[]]$Arguments) {
    $archive = $Arguments | Where-Object { $script:BrokenTar -and "$_".EndsWith($script:BrokenTar) }
    if ($archive -and $Arguments -cmatch '^-c') {
        if ($script:KeptFiles) { & tar -C $HotelRoot -czf $archive @script:KeptFiles }
        return 1
    }
    # GNU tar reports kept files as errors with -k; tar.exe on Windows (bsdtar) skips them silently.
    if ($env:OS -ne 'Windows_NT') { $Arguments = $Arguments | ForEach-Object { if ($_ -eq '-k') { '--skip-old-files' } else { $_ } } }
    & tar @Arguments 2>&1 | Out-Null
    return $LASTEXITCODE
}
$tarCode = (Get-Item function:Invoke-Tar).ScriptBlock
function Invoke-Curl([string[]]$Arguments) {
    $url = $Arguments | Where-Object { $_ -like 'http*' } | Select-Object -First 1
    $outIndex = [Array]::IndexOf($Arguments, '-o')
    $out = if ($outIndex -ge 0) { $Arguments[$outIndex + 1] } else { '' }
    $wantsCode = $Arguments -contains '-w'
    $Calls.Add("curl $url")
    switch -Wildcard ($url) {
        'https://github.com/plus-emulator/PlusEMU/releases/latest' {
            return @{ Code = 0; Output = "https://github.com/plus-emulator/PlusEMU/releases/tag/$script:LatestEmulator" }
        }
        'https://github.com/plus-emulator/Volt/releases/latest' {
            return @{ Code = 0; Output = "https://github.com/plus-emulator/Volt/releases/tag/$script:LatestClient" }
        }
        'https://github.com/atom-projects/atom-cms/releases/latest' {
            if ($script:LatestAtom -eq 'offline') { return @{ Code = 6; Output = '' } }
            return @{ Code = 0; Output = "https://github.com/atom-projects/atom-cms/releases/tag/$script:LatestAtom" }
        }
        'https://github.com/*/releases/download/*' {
            $file = Join-Path $Releases ($url -replace '^https://github.com/[^/]+/[^/]+/releases/download/', '')
            if (-not (Test-Path $file)) {
                if ($wantsCode) { return @{ Code = 0; Output = '404' } }
                return @{ Code = 22; Output = '' }
            }
            if ($out) { Copy-Item $file $out -Force }
            return @{ Code = 0; Output = $(if ($wantsCode) { '200' } else { '' }) }
        }
        default { return @{ Code = 7; Output = '' } }
    }
}

function Write-Bom($Path, $Text) {
    [IO.File]::WriteAllBytes($Path, [byte[]](0xEF, 0xBB, 0xBF) + [Text.Encoding]::UTF8.GetBytes($Text))
}
function Write-Sums($Dir, $File) {
    $hash = (Get-FileHash (Join-Path $Dir $File) -Algorithm SHA256).Hash.ToLower()
    Set-Content (Join-Path $Dir 'SHA256SUMS') "$hash  $File"
}
function New-EmulatorRelease($Tag) {
    $dir = Join-Path (Join-Path $testDir 'build') $Tag
    $release = Join-Path $Releases $Tag
    New-Item -ItemType Directory -Force (Join-Path $dir 'Config'), (Join-Path $dir 'Database'), $release | Out-Null
    Set-Content (Join-Path $dir 'Plus Emulator.exe') "emulator $Tag"
    Set-Content (Join-Path $dir 'check-runtime.cmd') 'runtime check'
    Set-Content (Join-Path $dir "new-$Tag.dll") $Tag
    # A release never brings files into the owner's plugins folder, even when it ships some.
    New-Item -ItemType Directory -Force (Join-Path $dir 'plugins') | Out-Null
    Set-Content (Join-Path (Join-Path $dir 'plugins') 'stock.dll') 'stock'
    Write-Bom (Join-Path (Join-Path $dir 'Config') 'config.json') '{"Database": {"Password": "", "Port": 3306, "Timeout": 30}, "NewSection": {"Enabled": true}}'
    Set-Content (Join-Path (Join-Path $dir 'Config') 'nlog.config') 'default nlog'
    Set-Content (Join-Path (Join-Path $dir 'Config') 'figuredata.xml') 'default figuredata'
    Set-Content (Join-Path (Join-Path $dir 'Database') 'FreshInstall.sql') "schema $Tag"
    Compress-Archive -Path (Join-Path $dir '*') -DestinationPath (Join-Path $release 'plusemu-win-x64.zip') -Force
    Write-Sums $release 'plusemu-win-x64.zip'
}
function New-ClientRelease($Tag, $HabbiconSet = '') {
    $dir = Join-Path (Join-Path $testDir 'build') $Tag
    $release = Join-Path $Releases $Tag
    New-Item -ItemType Directory -Force (Join-Path $dir 'assets'), (Join-Path $dir 'configuration'), (Join-Path $dir 'plugins'), $release | Out-Null
    if ($HabbiconSet) {
        $icons = Join-Path (Join-Path $dir 'habbicons') $HabbiconSet
        New-Item -ItemType Directory -Force $icons | Out-Null
        Set-Content (Join-Path $icons 'icons.png') 'icons'
    }
    Set-Content (Join-Path $dir 'index.html') "client $Tag"
    Set-Content (Join-Path (Join-Path $dir 'assets') "index-$Tag.js") 'bundle'
    # The release ships its own default settings; the updater adds the ones a hotel lacks.
    Set-Content (Join-Path (Join-Path $dir 'configuration') 'ui-config.example') '{"hotel.name": "Example Hotel", "collectibles.hub.enabled": true}'
    Set-Content (Join-Path (Join-Path $dir 'configuration') 'renderer-config.json.example.json') '{"socket.url": "wss://example.invalid/game", "room.planes.direct": true}'
    Set-Content (Join-Path (Join-Path $dir 'configuration') 'pets.json') '{"pets": []}'
    Set-Content (Join-Path (Join-Path $dir 'plugins') 'room-builder.js') 'builder'
    New-Item -ItemType Directory -Force (Join-Path (Join-Path $dir 'themes') 'demo') | Out-Null
    Set-Content (Join-Path (Join-Path (Join-Path $dir 'themes') 'demo') 'theme.json') '{"id": "demo"}'
    # Client releases publish no SHA256SUMS, like the releases made before checksums existed.
    Compress-Archive -Path (Join-Path $dir '*') -DestinationPath (Join-Path $release 'volt-client.zip') -Force
}
function New-HotelFilesPack($Revision, $ExtraFiles = @{}) {
    $dir = Join-Path (Join-Path $testDir 'build') "hotel-files-$Revision"
    $release = Join-Path $Releases 'hotel-files'
    New-Item -ItemType Directory -Force (Join-Path $dir 'gamedata'), (Join-Path (Join-Path $dir 'assets') 'furni'), $release | Out-Null
    Set-Content (Join-Path (Join-Path $dir 'gamedata') 'FigureData.json') "figuredata $Revision"
    Set-Content (Join-Path (Join-Path (Join-Path $dir 'assets') 'furni') "stock_$Revision.nitro") "furni $Revision"
    foreach ($file in $ExtraFiles.Keys) { Set-Content (Join-Path $dir $file) $ExtraFiles[$file] }
    & tar -C $dir -czf (Join-Path $release 'hotel-files.tar.gz') .
    Write-Sums $release 'hotel-files.tar.gz'
    return ((Get-Content (Join-Path $release 'SHA256SUMS')) -split '\s+')[0].Substring(0, 12)
}

function Get-Tree($Dir) {
    $base = (Get-Item $Dir).FullName
    return (Get-ChildItem $Dir -Recurse -Force | Sort-Object FullName | ForEach-Object {
        $entry = $_.FullName.Substring($base.Length)
        if ($_.PSIsContainer) { "$entry dir" } else { "$entry $((Get-FileHash $_.FullName -Algorithm SHA256).Hash)" }
    }) -join "`n"
}
function Get-Text($Path) { return (Get-Content $Path -Raw).Trim() }
function Get-Json($Path) { return Get-Content $Path -Raw | ConvertFrom-Json }
function Get-Snapshots { return @(Get-ChildItem $BackupRoot -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^\d{8}-\d{6}-\d{3}$' } | Sort-Object Name) }
function Get-Versions { return Get-Json $VersionsFile }
function Invoke-TestUpdate {
    param([switch]$Check, [switch]$Yes, [switch]$Rollback, [switch]$Assets)
    $script:Terminal = ''
    Invoke-Update -Check:$Check -Yes:$Yes -Rollback:$Rollback -Assets:$Assets 6>&1 | ForEach-Object { $script:Terminal += "$_`n" }
}
function Test-UpdateFails {
    param([switch]$Check, [switch]$Yes, [switch]$Rollback, [switch]$Assets)
    try { Invoke-TestUpdate -Check:$Check -Yes:$Yes -Rollback:$Rollback -Assets:$Assets; return $false }
    catch { $script:LastError = "$_"; return $true }
}

try {
    # An installation made before update mode existed: no versions file, user edits everywhere.
    $emulator = Join-Path $HotelRoot 'emulator'
    $client = Join-Path $HotelRoot 'client'
    $hotelFiles = Join-Path $HotelRoot 'hotel-files'
    $emulatorConfig = Join-Path $emulator 'Config'
    $clientConfig = Join-Path $client 'configuration'
    New-Item -ItemType Directory -Force $StateDir, $Downloads, $emulatorConfig, (Join-Path (Join-Path $emulator 'plugins') 'MyPlugin'),
        (Join-Path $emulator 'backups'), (Join-Path $client 'assets'), $clientConfig, (Join-Path $client 'plugins'),
        (Join-Path $hotelFiles 'gamedata'), (Join-Path (Join-Path $hotelFiles 'assets') 'custom') | Out-Null
    [pscustomobject]@{
        Domain = 'example.com'; WsUrl = 'wss://example.com/ws'; HotelName = 'Example'; AdminUser = 'admin'; AdminEmail = 'admin@example.com'
        GuideMode = 'simple'; AdminPassword = 'OriginalAlpha123!'; DbPassword = 'database-secret'; DbRootPassword = 'root-secret'
    } | ConvertTo-Json | Set-Content $StateFile
    Set-Content (Join-Path $emulator 'Plus Emulator.exe') 'emulator old'
    Set-Content (Join-Path $emulator 'old.dll') 'old'
    Set-Content (Join-Path $emulatorConfig 'config.json') '{"Database": {"Password": "database-secret", "Port": 3306}, "Custom": "kept"}'
    Set-Content (Join-Path $emulatorConfig 'nlog.config') 'my nlog'
    Set-Content (Join-Path $emulatorConfig 'figuredata.xml') 'my custom clothes'
    Set-Content (Join-Path (Join-Path (Join-Path $emulator 'plugins') 'MyPlugin') 'MyPlugin.dll') 'plugin'
    Set-Content (Join-Path (Join-Path $emulator 'backups') 'before-migration.sql') 'dump'
    Set-Content (Join-Path $client 'index.html') 'client old'
    Set-Content (Join-Path (Join-Path $client 'assets') 'index-old.js') 'old bundle'
    New-Item -ItemType Directory -Force (Join-Path $client 'habbicons/habbo-225e1f8a') | Out-Null
    Set-Content (Join-Path $client 'habbicons/habbo-225e1f8a/icons.png') 'icons'
    Set-Content (Join-Path $clientConfig 'renderer-config.json') '{"habbicons.asset.hash": "default", "socket.url": "wss://custom.example.com/game", "my.setting": 1}'
    Set-Content (Join-Path $clientConfig 'ui-config.json') '{"hotel.name": "Mine"}'
    Set-Content (Join-Path $clientConfig 'client-mode.json') '{"apiBaseUrl": "https://example.com"}'
    Set-Content (Join-Path $clientConfig 'UITexts_en.jsonc') '{"text": "mine"}'
    Set-Content (Join-Path $client 'ads.txt') 'ads'
    Set-Content (Join-Path (Join-Path $client 'plugins') 'mine.js') 'mine'
    Set-Content (Join-Path (Join-Path $hotelFiles 'gamedata') 'FigureData.json') 'figuredata 0'
    Set-Content (Join-Path (Join-Path (Join-Path $hotelFiles 'assets') 'custom') 'my_furni.nitro') 'my furni'
    New-Item -ItemType File (Join-Path $hotelFiles '.complete') | Out-Null
    $original = Get-Tree $HotelRoot

    New-EmulatorRelease 'v2.0.0'
    New-ClientRelease 'client-v2.0.0'
    $pack1 = New-HotelFilesPack 1
    $script:LatestEmulator = 'v2.0.0'; $script:LatestClient = 'client-v2.0.0'

    # -Check reports the available updates, hotel files included, and changes nothing.
    Invoke-TestUpdate -Check
    Assert ($Terminal.Contains('v2.0.0') -and $Terminal.Contains('client-v2.0.0') -and $Terminal.Contains($pack1)) "Check did not name the new versions: $Terminal"
    Assert ((Get-Tree $HotelRoot) -ceq $original) 'Check changed the hotel'
    Assert ((Get-Snapshots).Count -eq 0 -and -not ($Calls -contains 'stop') -and -not (Test-Path $VersionsFile)) 'Check touched the server'

    # A download that fails its checksum stops before the hotel is touched.
    $sums = Join-Path (Join-Path $Releases 'v2.0.0') 'SHA256SUMS'
    $goodSums = Get-Content $sums -Raw
    Set-Content $sums ("$('0' * 64)  plusemu-win-x64.zip")
    Assert (Test-UpdateFails -Yes) 'A bad checksum was accepted'
    Assert ((Get-Tree $HotelRoot) -ceq $original) 'A bad checksum changed the hotel'
    Assert ((Get-Snapshots).Count -eq 0 -and -not ($Calls -contains 'stop')) 'A bad checksum stopped the emulator or made a backup'
    Set-Content $sums $goodSums -NoNewline

    $script:RuntimeFails = $true
    Assert (Test-UpdateFails -Yes) 'An emulator that cannot start was accepted'
    Assert ($LastError -like '*processor*') "Wrong runtime error: $LastError"
    Assert ((Get-Tree $HotelRoot) -ceq $original) 'A failed runtime check changed the hotel'
    Assert ((Get-Snapshots).Count -eq 0 -and -not ($Calls -contains 'stop')) 'A failed runtime check stopped the hotel or made a backup'
    $script:RuntimeFails = $false

    & {
        $HotelRoot = Join-Path $testDir 'new hotel'
        $VersionsFile = Join-Path $HotelRoot 'versions.json'
        New-Item -ItemType Directory $HotelRoot | Out-Null
        $script:RuntimeFails = $true
        try { Get-EmulatorRelease; throw 'Accepted an incompatible new install' }
        catch { Assert ("$_" -like '*x86-64-v2*') "Wrong install error: $_" }
        Assert (-not (Get-ChildItem -Force $HotelRoot)) 'A failed install left a partial emulator or saved a version'
        $script:RuntimeFails = $false
        Get-EmulatorRelease
        Assert ((Get-Versions).EmulatorVersion -eq 'v2.0.0') 'The install did not recover after the CPU check passed'
    }

    # Only one update runs at a time.
    $lock = [IO.File]::Open($LockFile, 'OpenOrCreate', 'ReadWrite', 'None')
    try { Assert (Test-UpdateFails -Check) 'A second update ran while another holds the lock' } finally { $lock.Dispose() }
    Assert ($LastError -like '*Another update*') "Wrong lock error: $LastError"

    # A failed migration restores the previous emulator, client, hotel files and database.
    $script:Migration = 'fail'
    Assert (Test-UpdateFails -Yes) 'A failed migration was reported as success'
    Assert ((Get-Tree $HotelRoot) -ceq $original) 'A failed migration left changed files'
    Assert ((Get-Snapshots).Count -eq 1) 'A failed migration did not keep its backup'
    Assert ($Calls -contains 'restore database' -and $RestoredSql.Contains('CREATE TABLE users')) 'The database was not restored from the backup'
    Assert-HotelRuns
    # What the owner stopped before the update stays stopped.
    $script:Stopped['PlusEMU'] = $true; $script:Stopped['website'] = $true
    Assert (Test-UpdateFails -Yes) 'A failed migration was reported as success'
    Assert-HotelRuns 'PlusEMU', 'website'
    $script:Stopped.Clear()
    (Get-Snapshots)[-1] | Remove-Item -Recurse -Force
    Assert (-not (Test-Path $VersionsFile)) 'A failed update recorded versions'
    Assert ($Terminal -match '(?i)restored') "The restore was not reported: $Terminal"

    # A locked emulator folder stops the update and the restore puts everything back.
    $script:Migration = 'ok'; $Calls.Clear()
    $script:LockedMoves = @{ $emulator = 1 }
    Assert (Test-UpdateFails -Yes) 'An update with a locked emulator folder was reported as success'
    Assert ($LastError -like '*program still uses*') "Wrong locked folder error: $LastError"
    Assert ((Get-Tree $HotelRoot) -ceq $original) 'A locked emulator folder left changed files'
    Assert (-not ($Calls -like 'migrate*')) 'The migration ran although the emulator was not replaced'
    # When the restore cannot move the folder either, nothing is deleted from the hotel.
    $script:LockedMoves = @{ $emulator = 2 }
    Assert (Test-UpdateFails -Yes) 'An update with a locked emulator folder was reported as success'
    Assert ($Terminal -match 'automatic restore failed') "The failed restore was not reported: $Terminal"
    Get-ChildItem $HotelRoot -Directory -Force | Where-Object Name -like '.update*' | Remove-Item -Recurse -Force
    Assert ((Get-Tree $HotelRoot) -ceq $original) 'A failed restore deleted or changed hotel files'
    Assert-HotelRuns
    $script:LockedMoves = @{}
    Get-Snapshots | Select-Object -Skip 1 | Remove-Item -Recurse -Force

    # A successful update installs both releases and the hotel files, and keeps every user file and setting.
    $script:Migration = 'ok'; $Calls.Clear(); $script:RestoredSql = ''
    Invoke-TestUpdate -Yes
    Assert ((Get-Text (Join-Path $emulator 'Plus Emulator.exe')) -eq 'emulator v2.0.0') 'The new emulator was not installed'
    Assert ((Test-Path (Join-Path $emulator 'new-v2.0.0.dll')) -and -not (Test-Path (Join-Path $emulator 'old.dll'))) 'Old emulator libraries were kept'
    Assert ((Get-Text (Join-Path (Join-Path $emulator 'Database') 'FreshInstall.sql')) -eq 'schema v2.0.0') 'The new database schema was not installed'
    $config = Get-Json (Join-Path $emulatorConfig 'config.json')
    Assert ($config.Database.Password -eq 'database-secret') 'The database password was lost'
    Assert ($config.Database.Timeout -eq 30 -and $config.NewSection.Enabled -eq $true) 'New config defaults were not added'
    Assert ($config.Custom -eq 'kept') 'A custom config setting was lost'
    Assert ((Get-Text (Join-Path $emulatorConfig 'nlog.config')) -eq 'my nlog') 'nlog.config was replaced'
    Assert ((Get-Text (Join-Path $emulatorConfig 'figuredata.xml')) -eq 'default figuredata') 'figuredata.xml was not replaced with the release file that matches the new hotel files'
    Assert ((Test-Path (Join-Path (Join-Path (Join-Path $emulator 'plugins') 'MyPlugin') 'MyPlugin.dll')) -and (Test-Path (Join-Path (Join-Path $emulator 'backups') 'before-migration.sql'))) 'Plugins or emulator backups were lost'
    Assert ($Calls -contains "migrate $emulator") 'The migration did not run in the emulator folder'
    Assert ($Calls -contains 'permissions') 'Permissions were not applied again'
    Assert ((Get-Text (Join-Path $client 'index.html')) -eq 'client client-v2.0.0') 'The new client was not installed'
    Assert ((Test-Path (Join-Path (Join-Path $client 'assets') 'index-client-v2.0.0.js')) -and -not (Test-Path (Join-Path (Join-Path $client 'assets') 'index-old.js'))) 'Old client bundles were kept'
    Assert ((Test-Path (Join-Path $client 'ads.txt')) -and (Test-Path (Join-Path (Join-Path $client 'plugins') 'mine.js'))) 'Client files were lost'
    Assert (-not (Test-Path (Join-Path (Join-Path $emulator 'plugins') 'stock.dll')) -and -not (Test-Path (Join-Path (Join-Path $client 'plugins') 'room-builder.js'))) 'A release brought files into the owner''s plugins'
    # A hotel installed before themes existed gets a themes folder with the release's themes, all on.
    Assert ((@(Get-ChildItem -Force (Join-Path $client 'themes') | ForEach-Object Name) -join ' ') -eq 'demo' -and (Test-Path (Join-Path (Join-Path (Join-Path $client 'themes') 'demo') 'theme.json'))) 'The release''s themes were not installed'
    Assert ((Test-Path (Join-Path $clientConfig 'pets.json')) -and (Test-Path (Join-Path $clientConfig 'UITexts_en.jsonc'))) 'Client configuration files were lost'
    $renderer = Get-Json (Join-Path $clientConfig 'renderer-config.json')
    Assert ($renderer.'socket.url' -eq 'wss://custom.example.com/game' -and $renderer.'my.setting' -eq 1) 'Custom renderer settings were lost'
    Assert ($renderer.'asset.url' -eq 'https://example.com/hotel-files/assets') 'New renderer settings were not added'
    Assert ($renderer.'room.planes.direct' -eq $true) 'The settings shipped with the client release were not added to renderer-config.json'
    $ui = Get-Json (Join-Path $clientConfig 'ui-config.json')
    Assert ($ui.'hotel.name' -eq 'Mine') 'Custom ui-config settings were lost'
    Assert ($ui.'collectibles.hub.enabled' -eq $true) 'The settings shipped with the client release were not added to ui-config.json'
    Assert ((Get-Text (Join-Path (Join-Path $hotelFiles 'gamedata') 'FigureData.json')) -eq 'figuredata 1') 'The hotel files were not updated'
    Assert ((Test-Path (Join-Path (Join-Path (Join-Path $hotelFiles 'assets') 'furni') 'stock_1.nitro')) -and (Test-Path (Join-Path (Join-Path (Join-Path $hotelFiles 'assets') 'custom') 'my_furni.nitro'))) 'Stock or owner-added hotel files are missing'
    $versions = Get-Versions
    Assert ($versions.EmulatorVersion -eq 'v2.0.0' -and $versions.ClientVersion -eq 'client-v2.0.0' -and $versions.AssetsVersion -eq $pack1) "Versions were not recorded: $(Get-Content $VersionsFile -Raw)"
    Assert ((Get-Snapshots).Count -eq 2) 'The update did not keep its backup'
    $latest = (Get-Snapshots)[-1].FullName
    Assert ((Get-Content (Join-Path $latest 'database.sql') -Raw).Contains('CREATE TABLE users')) 'The backup holds no database dump'
    Assert ((Test-Path (Join-Path $latest 'hotel-files.tar')) -and (Test-Path (Join-Path $latest 'files.tar.gz'))) 'The backup misses the hotel files or the program files'
    $command = Get-Content $UpdateCommand -Raw
    Assert ($command.Contains('-Update') -and $command.Contains("https://raw.githubusercontent.com/$InstallerRepo/$InstallerRef/install.ps1")) 'The update command does not run the installer in update mode'
    Assert ($Calls -contains "path $StateDir") 'The update command folder was not added to the PATH'
    Assert (-not (Test-Path (Join-Path $HotelRoot '.restore')) -and -not (Get-ChildItem $HotelRoot -Directory -Force | Where-Object Name -like '.update*')) 'Temporary folders were left behind'
    $updated = Get-Tree $HotelRoot

    # Nothing to do when every component is current.
    $Calls.Clear()
    Invoke-TestUpdate -Yes
    Assert ((Get-Snapshots).Count -eq 2 -and -not ($Calls -contains 'stop')) 'An up-to-date hotel was updated'
    Assert ($Terminal -match '(?i)up to date') "Up to date was not reported: $Terminal"
    Assert ((Get-Tree $HotelRoot) -ceq $updated) 'An up-to-date run changed files'

    # -Rollback returns to the state before the last update, database and hotel files included.
    $script:RestoredSql = ''
    Invoke-TestUpdate -Yes -Rollback
    Assert ((Get-Tree $HotelRoot) -ceq $original) 'Rollback did not restore the previous files'
    Assert ($RestoredSql.Contains('CREATE TABLE users')) 'Rollback did not restore the database'
    # A rollback takes the database back on purpose.
    $script:Played = @()
    Assert-HotelRuns
    Assert (-not (Test-Path $VersionsFile) -and (Get-Snapshots).Count -eq 3) 'Rollback kept the versions file or lost the backups'
    # The rollback saved the state it replaced, so a second rollback undoes it.
    Invoke-TestUpdate -Yes -Rollback
    Assert ((Get-Tree $HotelRoot) -ceq $updated) 'The second rollback did not return to the updated state'
    Assert ((Get-Versions).EmulatorVersion -eq 'v2.0.0') 'The second rollback did not restore the versions file'

    # Only the newest three backups are kept, and an owner's figuredata.xml survives an emulator-only update.
    Set-Content (Join-Path $emulatorConfig 'figuredata.xml') 'my custom clothes'
    foreach ($tag in 'v2.1.0', 'v2.2.0') {
        New-EmulatorRelease $tag
        $script:LatestEmulator = $tag
        Invoke-TestUpdate -Yes
    }
    Assert ((Get-Snapshots).Count -eq 3) 'More than three backups were kept'
    Assert ((Get-Text (Join-Path $emulator 'Plus Emulator.exe')) -eq 'emulator v2.2.0') 'The newest emulator was not installed'
    Assert ((Get-Text (Join-Path $client 'index.html')) -eq 'client client-v2.0.0') 'The client was replaced without a new release'
    Assert ((Get-Text (Join-Path $emulatorConfig 'figuredata.xml')) -eq 'my custom clothes') 'figuredata.xml was replaced although the hotel files did not change'
    Assert (-not (Test-Path (Join-Path (Get-Snapshots)[-1].FullName 'hotel-files.tar'))) 'The hotel files were backed up although they did not change'
    $beforeAssets = Get-Tree $HotelRoot

    # A newer pack with everything else current still updates, and -Check names it.
    $pack2 = New-HotelFilesPack 2
    Invoke-TestUpdate -Check
    Assert ($Terminal.Contains($pack2) -and $Terminal -notmatch 'Everything is up to date') "A newer pack was not reported: $Terminal"
    Assert ((Get-Tree $HotelRoot) -ceq $beforeAssets) 'Check changed the hotel files'

    # A damaged pack changes nothing.
    $sums = Join-Path (Join-Path $Releases 'hotel-files') 'SHA256SUMS'
    $goodSums = Get-Content $sums -Raw
    Set-Content $sums ("$('0' * 64)  hotel-files.tar.gz")
    Assert (Test-UpdateFails -Yes) 'A damaged pack was accepted'
    Assert ((Get-Tree $HotelRoot) -ceq $beforeAssets) 'A damaged pack changed the hotel'
    Set-Content $sums $goodSums -NoNewline

    # A failed update restores the hotel files too.
    $script:Migration = 'fail'
    Assert (Test-UpdateFails -Yes) 'A failed migration was reported as success'
    Assert ((Get-Tree $HotelRoot) -ceq $beforeAssets) 'A failed update left changed hotel files'
    $script:Migration = 'ok'

    # The new pack is installed over the hotel files, with the emulator's matching clothing data.
    Invoke-TestUpdate -Yes
    Assert ((Get-Text (Join-Path (Join-Path $hotelFiles 'gamedata') 'FigureData.json')) -eq 'figuredata 2') 'The new hotel files were not installed'
    $furni = Join-Path (Join-Path $hotelFiles 'assets') 'furni'
    Assert ((Test-Path (Join-Path $furni 'stock_2.nitro')) -and (Test-Path (Join-Path (Join-Path (Join-Path $hotelFiles 'assets') 'custom') 'my_furni.nitro'))) 'Stock or owner-added hotel files are missing'
    Assert ((Get-Text (Join-Path $emulatorConfig 'figuredata.xml')) -eq 'default figuredata') 'figuredata.xml was not replaced with the release file'
    Assert ((Get-Text (Join-Path $emulatorConfig 'nlog.config')) -eq 'my nlog') 'nlog.config was replaced'
    Assert ((Get-Json (Join-Path $emulatorConfig 'config.json')).Custom -eq 'kept') 'A custom config setting was lost'
    Assert ((Get-Text (Join-Path $emulator 'Plus Emulator.exe')) -eq 'emulator v2.2.0') 'The emulator version changed without a new release'
    $versions = Get-Versions
    Assert ($versions.AssetsVersion -eq $pack2 -and $versions.EmulatorVersion -eq 'v2.2.0') "Versions were not recorded: $(Get-Content $VersionsFile -Raw)"
    Assert (Test-Path (Join-Path (Get-Snapshots)[-1].FullName 'hotel-files.tar')) 'The backup misses the hotel files'
    $Calls.Clear()
    Invoke-TestUpdate -Yes
    Assert (-not ($Calls -contains 'stop') -and $Terminal -match '(?i)up to date') 'A current pack was installed again'

    # -Rollback also returns the hotel files.
    Invoke-TestUpdate -Yes -Rollback
    Assert ((Get-Tree $HotelRoot) -ceq $beforeAssets) 'Rollback did not restore the hotel files'

    # -Assets refreshes the hotel files in place: new stock files are added, edited files stay, gamedata is replaced.
    $pack3 = New-HotelFilesPack 3 @{ 'assets/furni/stock_1.nitro' = 'changed upstream' }
    Set-Content (Join-Path $furni 'stock_1.nitro') 'edited by owner'
    $beforeAssetsOnly = Get-Tree $HotelRoot
    $snapshotCount = (Get-Snapshots).Count
    $Calls.Clear()
    Invoke-TestUpdate -Check -Assets
    Assert ($Terminal.Contains($pack3)) "Check -Assets did not name the new pack: $Terminal"
    Assert ((Get-Tree $HotelRoot) -ceq $beforeAssetsOnly) 'Check -Assets changed the hotel'
    Invoke-TestUpdate -Assets
    Assert (Test-Path (Join-Path $furni 'stock_3.nitro')) 'A new stock file was not added'
    Assert ((Get-Text (Join-Path $furni 'stock_1.nitro')) -eq 'edited by owner') 'An edited stock file was replaced'
    Assert ((Get-Text (Join-Path (Join-Path $hotelFiles 'gamedata') 'FigureData.json')) -eq 'figuredata 3') 'gamedata was not replaced'
    Assert (Test-Path (Join-Path (Join-Path (Join-Path $hotelFiles 'assets') 'custom') 'my_furni.nitro')) 'An owner-added file was removed'
    Assert (-not (Test-Path (Join-Path $hotelFiles '.complete'))) 'The stale .complete marker was kept'
    $gamedataCopy = Join-Path $BackupRoot "gamedata-$pack1"
    Assert ((Get-Text (Join-Path $gamedataCopy 'FigureData.json')) -eq 'figuredata 1') 'The old gamedata folder was not copied to the backups folder'
    Assert (-not ($Calls -contains 'stop') -and -not ($Calls -contains 'start') -and -not ($Calls -like 'migrate*')) 'An assets-only update touched the emulator'
    Assert ((Get-Snapshots).Count -eq $snapshotCount) 'An assets-only update made a full backup'
    $versions = Get-Versions
    Assert ($versions.AssetsVersion -eq $pack3 -and $versions.EmulatorVersion -eq 'v2.2.0') "Versions were not recorded: $(Get-Content $VersionsFile -Raw)"
    Assert ($Terminal.Contains($pack3) -and $Terminal.Contains('figuredata.xml')) "The result or the clothing data hint is missing: $Terminal"
    $afterAssetsOnly = Get-Tree $HotelRoot
    Invoke-TestUpdate -Assets
    Assert ($Terminal -match '(?i)up to date' -and (Get-Tree $HotelRoot) -ceq $afterAssetsOnly) 'A current pack was installed again by -Assets'

    # On install, the hotel files step skips a current pack and refreshes an older one.
    $script:Step = 0
    $Calls.Clear()
    $output = Get-HotelFiles 6>&1 | Out-String
    Assert ($output.Contains("Already downloaded (version $pack3)")) "A current pack was not skipped: $output"
    Assert (-not ($Calls -contains "curl $AssetPackUrl")) 'A current pack was downloaded again'
    Assert ((Get-Tree $HotelRoot) -ceq $afterAssetsOnly) 'A skipped pack changed the hotel files'
    Set-Content $VersionsFile (@{ EmulatorVersion = 'v2.2.0'; ClientVersion = 'client-v2.0.0'; AssetsVersion = $pack1 } | ConvertTo-Json)
    Remove-Item (Join-Path $furni 'stock_3.nitro')
    Get-HotelFiles *> $null
    Assert (Test-Path (Join-Path $furni 'stock_3.nitro')) 'An older pack was not refreshed'
    Assert (Test-Path (Join-Path (Join-Path (Join-Path $hotelFiles 'assets') 'custom') 'my_furni.nitro')) 'The refresh removed an owner-added file'
    Assert ((Get-Versions).AssetsVersion -eq $pack3) 'The refreshed pack version was not recorded'
    # A new release with a lower or differently shaped tag still counts as new: any tag other than the installed one is installed.
    New-ClientRelease 'v1.0.0'
    $script:LatestClient = 'v1.0.0'
    Invoke-TestUpdate -Check
    Assert ($Terminal.Contains('client-v2.0.0 -> v1.0.0')) "A lower client tag was not reported: $Terminal"
    $Calls.Clear()
    Invoke-TestUpdate -Yes
    Assert ((Get-Text (Join-Path $client 'index.html')) -eq 'client v1.0.0') 'A lower client tag was not installed'
    Assert (-not ($Calls -like 'stop*') -and -not $Terminal.Contains('disconnected')) "A client update stopped the hotel: $($Calls -join '; ')"
    Assert ((Get-Text (Join-Path $emulator 'Plus Emulator.exe')) -eq 'emulator v2.2.0') 'The emulator changed without a new release'
    Assert ((Get-Versions).ClientVersion -eq 'v1.0.0') 'The lower client tag was not recorded'
    Invoke-TestUpdate -Yes
    Assert ($Terminal -match 'Everything is up to date') "The lower client tag was installed again: $Terminal"

    # The stock habbicon set "default" lacks the zombie icons, so every run moves a hotel on it to the set its client ships.
    $rendererFile = Join-Path $clientConfig 'renderer-config.json'
    function Set-Habbicons($Set) {
        $settings = Get-Json $rendererFile
        $settings | Add-Member -NotePropertyName 'habbicons.asset.hash' -NotePropertyValue $Set -Force
        Write-Utf8 $rendererFile ($settings | ConvertTo-Json -Depth 20)
    }
    function Get-Habbicons { return (Get-Json $rendererFile).'habbicons.asset.hash' }
    Remove-Item (Join-Path $client 'habbicons') -Recurse -Force
    Set-Habbicons 'default'
    Invoke-TestUpdate -Yes
    Assert ((Get-Habbicons) -eq 'default') 'The habbicon set changed although the client lacks the new set'
    $setPath = Join-Path $client 'habbicons/habbo-225e1f8a'
    New-Item -ItemType Directory -Force (Split-Path $setPath) | Out-Null
    New-Item -ItemType File $setPath | Out-Null
    Invoke-TestUpdate -Yes
    Assert ((Get-Habbicons) -ceq 'default') 'A file was accepted as an icon directory'
    Remove-Item $setPath
    New-Item -ItemType Directory -Force (Join-Path (Join-Path $client 'habbicons') 'habbo-225e1f8a') | Out-Null
    $before = Get-Content $rendererFile -Raw
    Invoke-TestUpdate -Check
    Assert ((Get-Content $rendererFile -Raw) -ceq $before) 'Check changed the habbicon set'
    $Calls.Clear()
    Invoke-TestUpdate -Yes
    Assert ((Get-Habbicons) -eq 'habbo-225e1f8a') 'An up-to-date run kept the stock habbicon set'
    $renderer = Get-Json $rendererFile
    Assert ($renderer.'socket.url' -eq 'wss://custom.example.com/game' -and $renderer.'my.setting' -eq 1) 'Custom renderer settings were lost'
    Assert ($Terminal.Contains('habbo-225e1f8a') -and $Terminal -match 'Everything is up to date') "The habbicon change or the up-to-date line is missing: $Terminal"
    Assert (-not ($Calls -contains 'stop')) 'The habbicon change stopped the emulator'
    Invoke-TestUpdate -Yes
    Assert (-not $Terminal.Contains('habbo-225e1f8a')) "A current habbicon set was reported again: $Terminal"
    # A set the owner chose stays.
    Set-Habbicons 'my-icons'
    Invoke-TestUpdate -Yes
    Invoke-TestUpdate -Assets
    Assert ((Get-Habbicons) -eq 'my-icons') 'The habbicon set the owner chose was replaced'
    foreach ($value in @('DEFAULT', @('default'))) {
        Set-Habbicons $value
        $before = [IO.File]::ReadAllText($rendererFile)
        Invoke-TestUpdate -Yes
        Assert ([IO.File]::ReadAllText($rendererFile) -ceq $before) 'The updater replaced a custom habbicon value'
    }
    # -Assets moves the stock set too.
    Set-Habbicons 'default'
    Invoke-TestUpdate -Assets
    Assert ((Get-Habbicons) -eq 'habbo-225e1f8a' -and $Terminal.Contains('habbo-225e1f8a')) "-Assets kept the stock habbicon set: $Terminal"
    # A file that is not plain JSON is kept as it is, with a note.
    $json = Get-Content $rendererFile -Raw
    Set-Content $rendererFile '{"habbicons.asset.hash": "default",'
    $before = Get-Content $rendererFile -Raw
    Invoke-TestUpdate -Yes
    Assert ((Get-Content $rendererFile -Raw) -ceq $before -and $Terminal.Contains('not plain JSON')) "A file that is not plain JSON was changed or not reported: $Terminal"
    # A client update gives the same result, also when the installed client lacks the new set.
    Write-Utf8 $rendererFile $json
    Set-Habbicons 'default'
    Remove-Item (Join-Path $client 'habbicons') -Recurse -Force
    New-ClientRelease 'v1.1.0' 'habbo-225e1f8a'
    $script:LatestClient = 'v1.1.0'
    Invoke-TestUpdate -Yes
    Assert ((Get-Text (Join-Path $client 'index.html')) -eq 'client v1.1.0') 'The client with the new habbicon set was not installed'
    Assert ((Get-Habbicons) -eq 'habbo-225e1f8a' -and (Get-Json $rendererFile).'my.setting' -eq 1) 'A client update kept the stock habbicon set or lost a setting'

    # A hotel with the AIR client keeps it on: an update brings the newest AIR texts and client, and keeps the handshake key.
    $AirManifestUrl = 'https://assets.test/air/latest.json'
    $AirPort = 30000
    $script:ServerIp = '192.0.2.10'
    $airFiles = Join-Path $testDir 'air'
    New-Item -ItemType Directory -Force $airFiles | Out-Null
    Set-Content (Join-Path $airFiles 'external_variables.txt') 'flash.client.url=40-1'
    Set-Content (Join-Path $airFiles 'external_flash_texts.txt') 'texts=40-1'
    function Get-Sha($Name) { return (Get-FileHash (Join-Path $airFiles $Name) -Algorithm SHA256).Hash.ToLower() }
    Write-Utf8 (Join-Path $airFiles 'latest.json') (@{
        version = '40-1'; client = @{ url = 'https://assets.test/air/client/40-1/HabboWin.zip' }
        externalVariables = @{ url = 'https://assets.test/air/external_variables.txt'; sha256 = Get-Sha 'external_variables.txt' }
        externalFlashTexts = @{ url = 'https://assets.test/air/external_flash_texts.txt'; sha256 = Get-Sha 'external_flash_texts.txt' }
    } | ConvertTo-Json -Depth 5)
    $releaseCurl = (Get-Item function:Invoke-Curl).ScriptBlock
    function Invoke-Curl([string[]]$Arguments) {
        $url = $Arguments | Where-Object { $_ -like 'https://assets.test/air/*' } | Select-Object -First 1
        if (-not $url) { return & $releaseCurl $Arguments }
        $file = Join-Path $airFiles ($url -replace '^.*/', '')
        if (-not (Test-Path $file)) { return @{ Code = 22; Output = '' } }
        Copy-Item $file $Arguments[[Array]::IndexOf($Arguments, '-o') + 1] -Force
        return @{ Code = 0; Output = '' }
    }
    function Set-AirServer { $Calls.Add('air server') }
    function Test-AirClient { $Calls.Add('air check'); return $null }
    $saved = Get-Json $StateFile
    $saved | Add-Member -NotePropertyName Air -NotePropertyValue $true -Force
    $saved | Add-Member -NotePropertyName AirGameHost -NotePropertyValue 'game.example.com' -Force
    # A hotel in another language gets its newest language pack after the update.
    $saved | Add-Member -NotePropertyName Language -NotePropertyValue 'de' -Force
    $saved | ConvertTo-Json | Set-Content $StateFile
    function Set-HotelLanguage([switch]$Restart) { $Calls.Add("language $(Get-HotelLanguage) $Restart") }
    $installedConfig = Join-Path $emulator 'Config'
    New-Item -ItemType Directory -Force (Join-Path $installedConfig 'air') | Out-Null
    Set-Content (Join-Path (Join-Path $installedConfig 'air') 'external_variables.txt') 'old'
    Set-Content (Join-Path (Join-Path $installedConfig 'air') 'external_flash_texts.txt') 'old'
    Set-Content (Join-Path $installedConfig 'rsa-private.pem') 'the hotel key'
    New-EmulatorRelease 'v3.0.0'
    $build = Join-Path (Join-Path $testDir 'build') 'v3.0.0'
    Write-Bom (Join-Path (Join-Path $build 'Config') 'config.json') '{"Database": {"Password": ""}, "Flash": {"Hostname": "127.0.0.1", "Port": 1232}, "Encryption": {"RsaPrivateKeyFile": ""}, "AirClient": {"GameHost": "", "GamePorts": "30000"}}'
    Compress-Archive -Path (Join-Path $build '*') -DestinationPath (Join-Path (Join-Path $Releases 'v3.0.0') 'plusemu-win-x64.zip') -Force
    Write-Sums (Join-Path $Releases 'v3.0.0') 'plusemu-win-x64.zip'
    $script:LatestEmulator = 'v3.0.0'
    $Calls.Clear()
    Invoke-TestUpdate -Yes
    $updated = Get-Json (Join-Path $installedConfig 'config.json')
    Assert ((Get-Text (Join-Path $emulator 'Plus Emulator.exe')) -eq 'emulator v3.0.0') 'The AIR hotel was not updated'
    Assert ((Get-Text (Join-Path $installedConfig 'rsa-private.pem')) -eq 'the hotel key') 'The update replaced the handshake key'
    Assert ((Get-Text (Join-Path (Join-Path $installedConfig 'air') 'external_flash_texts.txt')) -eq 'texts=40-1') 'The update kept old AIR texts'
    Assert ($updated.Flash.Hostname -eq '0.0.0.0' -and $updated.Flash.Port -eq 30000) "Flash: $($updated.Flash | ConvertTo-Json -Compress)"
    Assert ($updated.AirClient.GameHost -eq 'game.example.com' -and $updated.AirClient.ClientVersion -eq '40-1') "AirClient: $($updated.AirClient | ConvertTo-Json -Compress)"
    Assert ($updated.Database.Password -eq 'database-secret') 'The update lost the database password'
    Assert ($Calls -contains 'air server' -and $Calls -contains 'air check') "Calls: $($Calls -join '; ')"
    Assert ((Get-Json $StateFile).Air -eq $true) 'The update turned the AIR client off'
    Assert ($Calls -contains 'language de True') "Calls: $($Calls -join '; ')"

    # The owner's plugins and themes.
    $emulatorPlugins = Join-Path $emulator 'plugins'
    $levelsData = Join-Path (Join-Path $emulatorPlugins '.data') 'levels'
    New-Item -ItemType Directory -Force $levelsData, (Join-Path (Join-Path $emulatorPlugins '.data') 'empty'), (Join-Path (Join-Path $client 'plugins') 'battlepass'),
        (Join-Path (Join-Path $client 'themes') 'neon'), (Join-Path (Join-Path $client 'themes') 'empty') | Out-Null
    Set-Content (Join-Path $emulatorPlugins 'levels.dll') 'levels'
    Set-Content (Join-Path $levelsData 'state.json') '{"xp": 5}'
    Set-Content (Join-Path (Join-Path (Join-Path $client 'plugins') 'battlepass') 'plugin.json') '{"id": "battlepass"}'
    Set-Content (Join-Path (Join-Path $client 'plugins') 'room-builder.js') 'my builder'
    Set-Content (Join-Path (Join-Path (Join-Path $client 'themes') 'neon') 'theme.json') '{"id": "neon"}'
    $uiFile = Join-Path $clientConfig 'ui-config.json'
    $ui = Get-Json $uiFile
    $ui | Add-Member -NotePropertyName 'plugins.enabled' -NotePropertyValue @('battlepass') -Force
    $ui | Add-Member -NotePropertyName 'theme.active' -NotePropertyValue 'neon' -Force
    $ui | Add-Member -NotePropertyName 'theme.choices' -NotePropertyValue @('liquid-glass', 'neon') -Force
    Write-Utf8 $uiFile ($ui | ConvertTo-Json -Depth 20)
    $settings = Get-Json $rendererFile
    $settings | Add-Member -NotePropertyName 'base.locale' -NotePropertyValue 'en-GB' -Force
    Write-Utf8 $rendererFile ($settings | ConvertTo-Json -Depth 20)
    $owner = Join-Path $testDir 'owner'
    New-Item -ItemType Directory -Force (Join-Path $owner 'emulator'), (Join-Path $owner 'client') | Out-Null
    Copy-Item $emulatorPlugins (Join-Path $owner 'emulator') -Recurse
    Copy-Item (Join-Path $client 'plugins'), (Join-Path $client 'themes') (Join-Path $owner 'client') -Recurse
    # A plugin saves its data while the emulator stops, so that data comes through the update too.
    Set-Content (Join-Path (Join-Path (Join-Path (Join-Path (Join-Path $owner 'emulator') 'plugins') '.data') 'levels') 'state.json') '{"xp": 6}'
    function Stop-EmulatorService { $Calls.Add('stop'); $script:Stopped['PlusEMU'] = $true; Set-Content (Join-Path $levelsData 'state.json') '{"xp": 6}' }
    Set-Content $BackupScript 'old backup command'
    New-EmulatorRelease 'v4.0.0'
    $build = Join-Path (Join-Path $testDir 'build') 'v4.0.0'
    Write-Bom (Join-Path (Join-Path $build 'Config') 'config.json') '{"Database": {"Password": ""}, "Flash": {"Hostname": "127.0.0.1", "Port": 1232}, "Encryption": {"RsaPrivateKeyFile": ""}, "AirClient": {"GameHost": "", "GamePorts": "30000"}}'
    Compress-Archive -Path (Join-Path $build '*') -DestinationPath (Join-Path (Join-Path $Releases 'v4.0.0') 'plusemu-win-x64.zip') -Force
    Write-Sums (Join-Path $Releases 'v4.0.0') 'plusemu-win-x64.zip'
    New-ClientRelease 'v5.0.0'
    $script:LatestEmulator = 'v4.0.0'; $script:LatestClient = 'v5.0.0'
    Invoke-TestUpdate -Yes
    Assert ((Get-Text (Join-Path $emulator 'Plus Emulator.exe')) -eq 'emulator v4.0.0' -and (Get-Text (Join-Path $client 'index.html')) -eq 'client v5.0.0') 'The releases were not installed'
    # The folders come through as they were, empty folders too. The releases bring no files into the plugin folders,
    # and only their own theme folders into the themes folder.
    Assert ((Get-Tree $emulatorPlugins) -ceq (Get-Tree (Join-Path (Join-Path $owner 'emulator') 'plugins'))) "Emulator plugins changed:`n$(Get-Tree $emulatorPlugins)"
    Assert ((Get-Tree (Join-Path $client 'plugins')) -ceq (Get-Tree (Join-Path (Join-Path $owner 'client') 'plugins'))) "Client plugins changed:`n$(Get-Tree (Join-Path $client 'plugins'))"
    Remove-Item (Join-Path (Join-Path (Join-Path $owner 'client') 'themes') 'demo') -Recurse -Force -ErrorAction SilentlyContinue
    $ownThemes = (Get-Tree (Join-Path $client 'themes')) -split "`n" | Where-Object { $_ -notmatch '^[\\/]demo([\\/]|\s)' }
    Assert (($ownThemes -join "`n") -ceq (Get-Tree (Join-Path (Join-Path $owner 'client') 'themes'))) "Client themes changed:`n$(Get-Tree (Join-Path $client 'themes'))"
    $ui = Get-Json $uiFile
    Assert ((@($ui.'plugins.enabled') -join ',') -eq 'battlepass' -and $ui.'theme.active' -eq 'neon') "The plugin list or the theme was lost: $(Get-Content $uiFile -Raw)"
    Assert ((@($ui.'theme.choices') -join ',') -eq 'demo,liquid-glass,neon') "The list of themes that players can pick was lost: $(Get-Content $uiFile -Raw)"
    Assert ((Get-Json $rendererFile).'base.locale' -eq 'en-GB') 'The update replaced a client language set by hand'
    # The update brings the newest backup command, which holds the plugins and themes. -Check leaves it alone.
    Assert ($Calls | Where-Object { $_ -like 'task *PlusEMU nightly backup*' }) 'The update did not refresh the schedule'
    Assert ((Get-Content $BackupScript -Raw).Contains('client/themes')) 'The update did not bring the newest backup command'
    Set-Content $BackupScript 'old backup command'
    Invoke-TestUpdate -Check
    Assert ((Get-Text $BackupScript) -eq 'old backup command') 'Check changed the backup command'
    Invoke-TestUpdate -Yes
    Assert ($Terminal -match 'Everything is up to date' -and (Get-Content $BackupScript -Raw).Contains('client/themes')) 'An up-to-date run did not bring the newest backup command'

    # The website (Atom CMS) of a hotel an older installer made: a checkout with its build, the owner's settings, uploads and logos.
    $atomSource = Join-Path $testDir 'atom-source'
    $AtomRepo = "file:///$($atomSource.TrimStart('/').Replace('\', '/'))"
    function Invoke-Git { $ErrorActionPreference = 'Continue'; $output = & git @args 2>&1; if ($LASTEXITCODE) { throw "git $args failed: $output" } }
    # Each release has its own migration, and the first release's migration is removed later.
    function New-AtomRelease($Tag) {
        if (-not (Test-Path (Join-Path $atomSource '.git'))) {
            New-Item -ItemType Directory -Force (Join-Path $atomSource 'database/migrations'), (Join-Path $atomSource 'resources/themes/dusk'), (Join-Path $atomSource 'bootstrap/cache') | Out-Null
            Invoke-Git init -q $atomSource
            Set-Content (Join-Path $atomSource '.gitignore') ('/vendor', '/node_modules', '/public/build', '/public/build-housekeeping', '/public/assets/images/generated-logos', '/storage/*', '/bootstrap/cache/*.php', '.env')
            Set-Content (Join-Path $atomSource 'package.json') '{"scripts": {"build:dusk": "vite", "build:housekeeping": "vite"}}'
            Set-Content (Join-Path $atomSource 'artisan') 'artisan'
            Set-Content (Join-Path $atomSource 'database/migrations/old.php') 'old'
            Set-Content (Join-Path $atomSource 'bootstrap/cache/.gitignore') ''
            Set-Content (Join-Path $atomSource 'resources/themes/dusk/app.css') ''
        } else {
            Remove-Item (Join-Path $atomSource 'database/migrations/old.php') -ErrorAction SilentlyContinue
        }
        Set-Content (Join-Path $atomSource 'version.txt') $Tag
        Set-Content (Join-Path $atomSource "database/migrations/$Tag.php") $Tag
        Invoke-Git -C $atomSource add -A
        Invoke-Git -C $atomSource -c user.name=Atom -c user.email=atom@example.com commit -qm $Tag
        Invoke-Git -C $atomSource tag $Tag
    }
    # The website's tools: each records where it ran, and the release's version.txt marks what it built.
    $script:AtomBuild = 'ok'; $script:AtomMigration = 'ok'
    function Run {
        param([string]$Exe, [Parameter(ValueFromRemainingArguments = $true)][string[]]$Arguments)
        $name = Split-Path $Exe -Leaf
        $Calls.Add("$name $($Arguments -join ' ') in $((Get-Location).Path)")
        switch ($name) {
            'git' { Invoke-Git @Arguments }
            'composer.bat' { New-Item -ItemType Directory -Force vendor | Out-Null; Copy-Item version.txt (Join-Path vendor 'autoload.php') }
            'npm.cmd' {
                if ($Arguments[0] -eq 'ci') {
                    if (Test-Path node_modules) { Remove-Item node_modules -Recurse -Force }
                    New-Item -ItemType Directory node_modules | Out-Null
                } else {
                    if ($script:AtomBuild -ne 'ok') { throw 'The build failed' }
                    $out = if ($Arguments[1] -eq 'build:housekeeping') { 'public/build-housekeeping' } else { 'public/build' }
                    New-Item -ItemType Directory -Force $out | Out-Null
                    Copy-Item version.txt (Join-Path $out 'manifest.json')
                }
            }
            'php.exe' {
                if (($Arguments -join ' ') -eq 'artisan migrate --force') { Invoke-Players }
                if ($script:OptimizeFails -and $Arguments[1] -eq 'optimize') { $script:OptimizeFails = $false; throw 'The website does not start' }
                if (($Arguments -join ' ') -eq 'artisan migrate --force' -and $script:AtomMigration -ne 'ok') { throw 'The website migration failed' }
            }
            default { if ($name -ne 'Plus Emulator.exe' -or $Arguments[0] -ne '--check-runtime') { throw "Unexpected program: $Exe $Arguments" } }
        }
    }
    function Sql([string]$Query, [string]$Database = '') { $Calls.Add("sql $Query"); if ($Query -like "*'theme'*") { return 'dusk' } return '0' }
    function Get-WebsiteTree { return ((Get-Tree $HotelRoot) -split "`n" | Where-Object { $_ -notmatch 'node_modules' }) -join "`n" }
    $schema = Join-Path (Join-Path $emulator 'Database') 'FreshInstall.sql'
    Set-Content $schema 'schema v4.0.0', 'CREATE TABLE `user_currencies` (id INT);'
    New-AtomRelease 'v1.0.0'
    $cms = Join-Path $HotelRoot 'cms'
    Clone $AtomRepo 'v1.0.0' $cms
    Push-Location $cms
    try { Run composer.bat install; Run npm.cmd ci; Run npm.cmd run build:dusk } finally { Pop-Location }
    New-Item -ItemType Directory -Force (Join-Path $cms 'storage/app/public'), (Join-Path $cms 'public/assets/images/generated-logos') | Out-Null
    Set-Content (Join-Path $cms '.env') 'APP_KEY="base64:mine"'
    Set-Content (Join-Path $cms 'storage/app/public/photo.png') 'upload'
    Set-Content (Join-Path $cms 'public/assets/images/generated-logos/logo.gif') 'logo'
    Set-Content (Join-Path $cms 'bootstrap/cache/config.php') '<?php return [];'
    New-AtomRelease 'v1.1.0'
    $script:LatestAtom = 'v1.1.0'

    # Without -UpdateCms the update leaves the website alone and says how to update it.
    $beforePlain = Get-WebsiteTree
    Invoke-TestUpdate -Yes
    Assert ($Terminal.Contains('Atom CMS:           unknown -> v1.1.0 available (update with: plusemu-update -UpdateCms)')) "The update did not offer the new website: $Terminal"
    Assert ((Get-WebsiteTree) -ceq $beforePlain) 'The update changed the website without -UpdateCms'
    $script:CmsRequested = $true

    # -Check names the new release and the website files the owner changed, which the update replaces.
    Add-Content (Join-Path $cms 'artisan') 'my change'
    $beforeAtom = Get-WebsiteTree
    $Calls.Clear()
    Invoke-TestUpdate -Check
    Assert ($Terminal.Contains('Atom CMS:           unknown -> v1.1.0')) "Check did not name the new website: $Terminal"
    Assert ($Terminal.Contains('You changed 1 Atom CMS file')) "Check did not name the changed website file: $Terminal"
    Assert ($Terminal.Contains('Install the update with: plusemu-update -UpdateCms')) "Check did not name the command for the website: $Terminal"
    Assert (-not $Terminal.Contains('commit(s) of your own')) "The installer's own download counted as a commit of the owner: $Terminal"
    Assert ((Get-WebsiteTree) -ceq $beforeAtom) 'Check changed the website'
    Invoke-Git -C $cms checkout -q -- artisan
    # Commits of the owner are named too, because the new version does not have them.
    $installedCommit = & git -C $cms rev-parse HEAD
    function New-OwnerCommit($File) {
        Set-Content (Join-Path $cms $File) 'mine'
        Invoke-Git -C $cms add $File
        Invoke-Git -C $cms -c user.name=Owner -c user.email=owner@example.com commit -qm $File
    }
    New-OwnerCommit 'mine.txt'
    New-OwnerCommit 'mine-too.txt'
    Invoke-TestUpdate -Check
    Assert ($Terminal.Contains('You made 2 commit(s) of your own in Atom CMS')) "Check did not name the owner's commits: $Terminal"
    # The history that the owner downloaded is not their work.
    Invoke-Git -C $cms fetch -q --unshallow origin
    Invoke-TestUpdate -Check
    Assert ($Terminal.Contains('You made 2 commit(s) of your own in Atom CMS')) "Downloaded history counted as commits of the owner: $Terminal"
    Invoke-Git -C $cms reset -q --hard $installedCommit

    # When GitHub does not answer, a normal update goes on without Atom CMS. With -UpdateCms it stops before any change.
    $script:LatestAtom = 'offline'
    $script:CmsRequested = $false
    Invoke-TestUpdate -Yes
    Assert ($Terminal.Contains('could not check') -and $Terminal -match 'Everything is up to date') "A failed lookup stopped a normal update: $Terminal"
    $script:CmsRequested = $true
    $Calls.Clear()
    Assert (Test-UpdateFails -Yes) 'A failed lookup did not stop -UpdateCms'
    Assert ($LastError -like '*Nothing was changed*' -and -not ($Calls -like 'stop*')) "Wrong lookup error: $LastError"
    $script:LatestAtom = 'v1.1.0'
    $beforeAtom = Get-WebsiteTree
    $snapshotsBefore = (Get-Snapshots).Count

    # A website that does not build stops the update before the hotel is touched.
    $script:AtomBuild = 'failed'
    Assert (Test-UpdateFails -Yes) 'A website that did not build was accepted'
    Assert ($LastError -like '*did not build*') "Wrong build error: $LastError"
    Assert ((Get-WebsiteTree) -ceq $beforeAtom) 'A failed website build changed the hotel'
    Assert ((Get-Snapshots).Count -eq $snapshotsBefore) 'A failed website build made a backup'
    $script:AtomBuild = 'ok'

    # A failed website migration restores the previous website and the database.
    $script:AtomMigration = 'failed'; $Calls.Clear()
    Assert (Test-UpdateFails -Yes) 'A failed website migration was reported as success'
    Assert ((Get-WebsiteTree) -ceq $beforeAtom) "A failed website migration left changed files"
    Assert ($Calls -contains 'restore database') 'The database was not restored after a failed website migration'
    Assert ($Terminal -match '(?i)restored') "The restore was not reported: $Terminal"
    Assert-HotelRuns
    $script:AtomMigration = 'ok'

    # A program can use a file of the website at every move, for a moment or until after the restore.
    # The old website always comes back whole, and so does the database.
    foreach ($move in $cms, '*cms.old?.env', '*cms.old?storage', '*cms.old?public?assets?images?generated-logos', '*.update-*?cms') {
        foreach ($times in 1, 999) {
            $script:LockedMoves = @{ $move = $times }
            $Calls.Clear()
            Assert (Test-UpdateFails -Yes) "An update with a lock on $move was reported as success"
            Assert ($LastError -like '*program still uses*') "Wrong error for a lock on ${move}: $LastError"
            Assert ((Get-WebsiteTree) -ceq $beforeAtom) "A lock on $move ($times times) left another website:`n$(Get-WebsiteTree)"
            Assert ($Calls -contains 'restore database') "A lock on $move ($times times) kept the changed database"
            Assert-HotelRuns
        }
    }
    # Also when the old website cannot move back to its place.
    $script:LockedMoves = @{ '*cms.old*' = 999 }
    Assert (Test-UpdateFails -Yes) 'An update with a locked old website was reported as success'
    Assert ((Get-WebsiteTree) -ceq $beforeAtom) "A locked old website did not come back:`n$(Get-WebsiteTree)"
    Assert-HotelRuns
    # A failure after the new website took its place brings the old one back. When that is locked too, the new one keeps the settings and uploads.
    $script:LockedMoves = @{}
    $script:OptimizeFails = $true
    Assert (Test-UpdateFails -Yes) 'A website that does not start was accepted'
    Assert ((Get-WebsiteTree) -ceq $beforeAtom) 'A failure after the move left another website'
    Assert-HotelRuns
    $savedHotel = Join-Path $testDir 'saved-hotel'
    Copy-Item $HotelRoot $savedHotel -Recurse
    $script:OptimizeFails = $true
    $script:LockedMoves = @{ $cms = 0 }
    function Set-CmsStorageLink { $script:LockedMoves[$cms] = 999 }
    Assert (Test-UpdateFails -Yes) 'A website that does not start was accepted'
    Assert ($Terminal -match 'automatic restore failed') "The failed restore was not reported: $Terminal"
    foreach ($file in '.env', 'storage/app/public/photo.png', 'public/assets/images/generated-logos/logo.gif') { Assert (Test-Path (Join-Path $cms $file)) "The live website lost $file" }
    Assert-HotelRuns
    $script:LockedMoves = @{}
    . ([scriptblock]::Create(($ast.FindAll({ $args[0] -is [Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq 'Set-CmsStorageLink' }, $false)[0]).Extent.Text))
    Remove-Item $HotelRoot -Recurse -Force
    Move-Item $savedHotel $HotelRoot
    Assert ((Get-WebsiteTree) -ceq $beforeAtom) 'The test did not put the hotel back'

    # A backup that is not complete is never used.
    $backupsBefore = (Get-Snapshots).Count
    $program = 'emulator/Plus Emulator.exe', 'emulator/Config/config.json', 'client/index.html', 'cms/.env'
    foreach ($case in @(@('files.tar.gz', @()), @('files.tar.gz', @('cms/.env')), @('files.tar.gz', $program), @('cms.tar.gz', @()), @('cms.tar.gz', @('cms/.env')))) {
        $script:BrokenTar = $case[0]; $script:KeptFiles = $case[1]
        Assert (Test-UpdateFails -Yes) "An incomplete $($case[0]) was accepted"
        Assert ($LastError -like '*backup*Nothing was changed*') "Wrong error for an incomplete $($case[0]): $LastError"
        Assert ((Get-WebsiteTree) -ceq $beforeAtom) "An incomplete $($case[0]) changed the hotel"
        Assert ((Get-Snapshots).Count -eq $backupsBefore) "An incomplete $($case[0]) became a backup"
        Assert-HotelRuns
    }
    # The copy of the website that the new version is built in has the same check.
    $script:BrokenTar = 'cms.tar'; $script:KeptFiles = @('-C', $cms, './artisan', './.git')
    Assert (Test-UpdateFails -Yes) 'An incomplete copy of the website was accepted'
    Assert ($LastError -like '*copy of Atom CMS misses*Nothing was changed*') "Wrong error for an incomplete copy: $LastError"
    $script:BrokenTar = ''
    # Code 1 is fine when only a log of a running program is missing.
    New-Item -ItemType Directory -Force (Join-Path $emulator 'logs') | Out-Null
    Set-Content (Join-Path $emulator 'logs/emulator.log') 'log'
    $archive = Join-Path $testDir 'logs.tar.gz'
    function Invoke-Tar([string[]]$Arguments) { & tar --exclude=emulator.log @Arguments; return 1 }
    New-Archive $archive @('emulator') @('emulator/Plus Emulator.exe')
    . ([scriptblock]::Create("function Invoke-Tar {$tarCode}"))
    Remove-Item (Join-Path $emulator 'logs') -Recurse

    # The update installs the built release; the owner's settings, uploads and logos stay, and nothing is set up again.
    $Calls.Clear()
    Invoke-TestUpdate -Yes
    Assert ((Get-Text (Join-Path $cms 'version.txt')) -eq 'v1.1.0' -and -not (Test-Path (Join-Path $cms 'database/migrations/old.php'))) 'The new website release was not installed'
    Assert ((Get-Text (Join-Path $cms 'vendor/autoload.php')) -eq 'v1.1.0' -and (Get-Text (Join-Path $cms 'public/build/manifest.json')) -eq 'v1.1.0') 'The new website was not built'
    Assert ((Get-Text (Join-Path $cms '.env')) -eq 'APP_KEY="base64:mine"' -and (Test-Path (Join-Path $cms 'storage/app/public/photo.png')) -and (Test-Path (Join-Path $cms 'public/assets/images/generated-logos/logo.gif'))) 'The website settings, uploads or logos were lost'
    Assert (-not (Test-Path (Join-Path $cms 'bootstrap/cache/config.php'))) 'The old code''s cached settings were kept'
    Assert ((Get-Versions).AtomCms -eq 'v1.1.0') "The website version was not recorded: $(Get-Content $VersionsFile -Raw)"
    $work = [regex]::Escape((Join-Path $HotelRoot '.update-'))
    Assert ($Calls | Where-Object { $_ -match "^php\.exe artisan migrate --force in $work[0-9a-f]+[\\/]cms$" }) "The migration did not run on the staged website: $($Calls -join '; ')"
    Assert ($Calls -contains "php.exe artisan optimize in $cms" -and $Calls -contains 'cms permissions') 'The website was not optimized or did not get its permissions'
    Assert ($Calls -contains "php.exe artisan storage:link in $cms") 'The website did not get its storage link again'
    Assert (-not ($Calls | Where-Object { $_ -match 'atom:(setup|install)|db:seed' })) 'The update set the website up again'
    # A website update changes the database, so everything that writes to it stops before the backup. The slow work comes first.
    $build = $Calls.FindIndex([Predicate[string]] { param($call) $call -like 'npm.cmd run build:dusk*' })
    $dump = $Calls.IndexOf('dump')
    foreach ($call in 'stop', 'stop PlusManager', 'stop website') { Assert ($Calls.IndexOf($call) -gt $build -and $Calls.IndexOf($call) -lt $dump) "Wrong order: $($Calls -join '; ')" }
    foreach ($call in 'start', 'start PlusManager', 'start website') { Assert ($Calls.IndexOf($call) -gt $Calls.IndexOf("php.exe artisan optimize in $cms")) "Wrong order: $($Calls -join '; ')" }
    Assert ($Terminal.Contains('Players are disconnected')) "The update did not say that players are disconnected: $Terminal"
    Assert-HotelRuns
    $backup = (Get-Snapshots)[-1].FullName
    Assert (Test-Path (Join-Path $backup 'cms.tar.gz')) 'The backup misses the website'
    Invoke-TestUpdate -Yes
    Assert ($Terminal -match 'Everything is up to date') "An up-to-date website was updated again: $Terminal"
    # A rollback returns the website, and the backup it makes first holds the website too.
    $afterAtom = Get-WebsiteTree
    Invoke-TestUpdate -Yes -Rollback
    Assert ($Terminal -match 'website') "The rollback did not name the website: $Terminal"
    Assert ((Get-WebsiteTree) -ceq $beforeAtom) 'The rollback did not restore the website'
    # What the owner stopped stays stopped.
    $script:Stopped['PlusEMU'] = $true; $script:Stopped['PlusManager'] = $true
    Invoke-TestUpdate -Yes -Rollback
    Assert ((Get-WebsiteTree) -ceq $afterAtom) 'The second rollback did not return to the updated website'
    $script:Played = @()
    Assert-HotelRuns 'PlusEMU', 'PlusManager'
    $script:Stopped.Clear()

    # A rollback stops before any change when the website of the backup is missing or damaged.
    $target = (Get-Snapshots)[-1].FullName
    $archive = Join-Path $target 'cms.tar.gz'
    $bytes = [IO.File]::ReadAllBytes($archive)
    function Assert-RollbackRefused($Case) {
        $Calls.Clear()
        Assert (Test-UpdateFails -Yes -Rollback) "A rollback accepted $Case"
        Assert ($LastError -like '*cms.tar.gz*Nothing was changed*') "Wrong error for ${Case}: $LastError"
        Assert (-not ($Calls -like 'stop*') -and (Get-WebsiteTree) -ceq $afterAtom) "A rollback with $Case changed the hotel"
    }
    [IO.File]::WriteAllBytes($archive, $bytes[0..200])
    Assert-RollbackRefused 'a damaged website'
    Remove-Item $archive
    Assert-RollbackRefused 'a missing website'
    # A backup from an older installer has no list of its files. Its saved version shows that the website changed after it.
    $contents = Get-Content (Join-Path $target 'contents.txt')
    Remove-Item (Join-Path $target 'contents.txt')
    $savedVersions = Get-Content (Join-Path $target 'versions.json') -Raw
    Set-Content (Join-Path $target 'versions.json') '{"AtomCms": "v1.0.0"}'
    Assert-RollbackRefused 'an older backup without its website'
    Set-Content (Join-Path $target 'versions.json') $savedVersions -NoNewline
    Set-Content (Join-Path $target 'contents.txt') $contents
    [IO.File]::WriteAllBytes($archive, $bytes)

    # The next run starts everything that a killed update left stopped, and -Check changes nothing.
    $paused = Join-Path $StateDir 'update-paused.txt'
    Set-Content $paused 'PlusEMU', 'website', 'website pool', 'website scheduler'
    foreach ($name in 'PlusEMU', 'website', 'pool', 'scheduler') { $script:Stopped[$name] = $true }
    Invoke-TestUpdate -Check
    Assert ($script:Stopped.Count -eq 4 -and (Test-Path $paused)) 'Check started the hotel'
    Invoke-TestUpdate -Yes
    Assert-HotelRuns

    # An emulator without the user_currencies table keeps the website on the last Atom CMS commit that works with it.
    New-AtomRelease 'v1.2.0'
    $script:LatestAtom = 'v1.2.0'
    Set-Content $schema 'schema old'
    Invoke-TestUpdate -Yes
    Assert ($Terminal.Contains('Atom CMS:           v1.1.0 (kept') -and $Terminal -match 'Everything is up to date') "An old emulator's website was updated: $Terminal"
    # A new emulator without the table keeps the website too, and the rest of the update goes on.
    New-EmulatorRelease 'v4.1.0'
    $script:LatestEmulator = 'v4.1.0'
    Invoke-TestUpdate -Yes
    Assert ($Terminal.Contains('Atom CMS stays at v1.1.0') -and (Get-Text (Join-Path $cms 'version.txt')) -eq 'v1.1.0') "A website that needs a newer emulator was installed: $Terminal"
    Assert ((Get-Text (Join-Path $emulator 'Plus Emulator.exe')) -eq 'emulator v4.1.0') 'The emulator was not updated'
    Assert-HotelRuns
    # The emulator that the same run installs decides, so one run updates both.
    New-EmulatorRelease 'v4.2.0'
    $build = Join-Path (Join-Path $testDir 'build') 'v4.2.0'
    Add-Content (Join-Path $build 'Database/FreshInstall.sql') 'CREATE TABLE `user_currencies` (id INT);'
    Compress-Archive -Path (Join-Path $build '*') -DestinationPath (Join-Path (Join-Path $Releases 'v4.2.0') 'plusemu-win-x64.zip') -Force
    Write-Sums (Join-Path $Releases 'v4.2.0') 'plusemu-win-x64.zip'
    $script:LatestEmulator = 'v4.2.0'
    Invoke-TestUpdate -Yes
    Assert ((Get-Text (Join-Path $emulator 'Plus Emulator.exe')) -eq 'emulator v4.2.0' -and (Get-Text (Join-Path $cms 'version.txt')) -eq 'v1.2.0') "One run did not update the emulator and the website: $Terminal"
    Assert-HotelRuns

    # ATOM_REF follows a branch: the update comes again when the branch moved.
    Invoke-Git -C $atomSource checkout -q -b dev
    function New-DevCommit($Text) {
        Set-Content (Join-Path $atomSource 'version.txt') $Text
        Invoke-Git -C $atomSource -c user.name=Atom -c user.email=atom@example.com commit -qam $Text
    }
    New-DevCommit 'dev-1'
    $AtomRef = 'dev'
    Invoke-TestUpdate -Yes
    Assert ((Get-Text (Join-Path $cms 'version.txt')) -eq 'dev-1' -and (Get-Versions).AtomCms -eq 'dev') "ATOM_REF did not choose the website: $Terminal"
    Invoke-TestUpdate -Yes
    Assert ($Terminal -match 'Everything is up to date') "A branch that did not move was installed again: $Terminal"
    New-DevCommit 'dev-2'
    $script:CmsRequested = $false
    Invoke-TestUpdate -Check
    Assert ($Terminal.Contains("`$env:ATOM_REF = 'dev'; plusemu-update -UpdateCms")) "A moved branch was not named: $Terminal"
    $script:CmsRequested = $true
    New-OwnerCommit 'mine.txt'
    Invoke-TestUpdate -Yes
    Assert ($Terminal.Contains('You made 1 commit(s) of your own in Atom CMS') -and (Get-Text (Join-Path $cms 'version.txt')) -eq 'dev-2') "A moved branch was not installed: $Terminal"
    # A hotel on that branch gets no warning about commits that are not the owner's.
    $AtomRef = 'auto'
    Invoke-TestUpdate -Check
    Assert ($Terminal.Contains('Atom CMS:           dev -> v1.2.0') -and -not $Terminal.Contains('commit(s) of your own')) "Wrong warning for a hotel on a branch: $Terminal"
    $AtomRef = 'missing'
    Assert (Test-UpdateFails -Yes) 'An unknown ATOM_REF was accepted'
    Assert ($LastError -like '*Nothing was changed*') "Wrong error for an unknown ATOM_REF: $LastError"
    $AtomRef = 'auto'
    Invoke-Git -C $atomSource checkout -q v1.2.0

    # A new install creates the owner's folders empty, also when the releases ship files in them.
    & {
        $HotelRoot = Join-Path $testDir 'new install'
        $VersionsFile = Join-Path $HotelRoot 'versions.json'
        New-Item -ItemType Directory $HotelRoot | Out-Null
        $AtomRef = 'auto'
        $script:LatestEmulator = 'v4.0.0'
        $script:Clones = @()
        $cloneCode = (Get-Item function:Clone).ScriptBlock
        function Clone($Repo, $Ref, $Dir) { $script:Clones += $Ref }
        Get-EmulatorRelease *> $null
        # A new hotel gets the newest Atom CMS release, or the pinned commit for an emulator without user_currencies.
        Get-Releases *> $null
        Assert ($script:Clones[-1] -eq $AtomCmsPin -and (Get-Versions).AtomCms -eq $AtomCmsPin) "An old emulator did not get the pinned website: $($script:Clones -join ', ')"
        Remove-Item $VersionsFile
        Add-Content (Join-Path (Join-Path (Join-Path $HotelRoot 'emulator') 'Database') 'FreshInstall.sql') 'CREATE TABLE `user_currencies` (id INT);'
        Get-EmulatorRelease *> $null
        Get-Releases *> $null
        Assert ($script:Clones[-1] -eq 'v1.2.0' -and (Get-Versions).AtomCms -eq 'v1.2.0') "A new hotel did not get the newest website: $($script:Clones -join ', ')"
        . ([scriptblock]::Create("function Clone {$cloneCode}"))
        Get-Releases *> $null
        # A rerun keeps the website it has, with the owner's changes.
        $cms = Join-Path $HotelRoot 'cms'
        Assert ((Get-Text (Join-Path $cms 'version.txt')) -eq 'v1.2.0') 'The website was not downloaded'
        Add-Content (Join-Path $cms 'artisan') 'my change'
        Invoke-Git -C $cms -c user.name=Owner -c user.email=owner@example.com commit -qam mine
        Add-Content (Join-Path $cms 'package.json') 'my other change'
        $installedWebsite = Get-Tree $cms
        foreach ($latest in 'v1.1.0', 'offline') {
            $script:LatestAtom = $latest
            Get-Releases *> $null
            Assert ((Get-Tree $cms) -ceq $installedWebsite) 'A rerun changed the website'
        }
        # A hotel without a saved version keeps its website too, and the installer does not guess a version.
        $script:Versions.AtomCms = ''
        Get-Releases *> $null
        Assert ((Get-Tree $cms) -ceq $installedWebsite -and -not (Get-Versions).AtomCms) 'A rerun changed the website of a hotel without a saved version'
        # ATOM_REF chooses another website, but never over the owner's changes.
        $AtomRef = 'dev'
        $refused = ''
        try { Get-Releases *> $null } catch { $refused = "$_" }
        Assert ($refused.Contains("`$env:ATOM_REF = 'dev'; plusemu-update -UpdateCms") -and (Get-Tree $cms) -ceq $installedWebsite) "ATOM_REF replaced the owner's changes: $refused"
        Invoke-Git -C $cms reset -q --hard HEAD~1
        Get-Releases *> $null
        Assert ((Get-Text (Join-Path $cms 'version.txt')) -eq 'dev-2' -and (Get-Versions).AtomCms -eq 'dev') 'ATOM_REF did not choose the website'
        $AtomRef = 'auto'
        # A website without its .git folder keeps its settings and uploads.
        Remove-Item (Join-Path $cms '.git') -Recurse -Force
        Set-Content (Join-Path $cms '.env') 'settings'
        Get-Releases *> $null
        Assert ((Get-Text (Join-Path $cms '.env')) -eq 'settings') 'A rerun deleted a website without a .git folder'
        foreach ($folder in 'emulator/plugins', 'client/plugins', 'client/themes') {
            $path = Join-Path $HotelRoot $folder
            Assert ((Test-Path $path -PathType Container) -and -not (Get-ChildItem -Force $path)) "$folder is missing or not empty"
        }
        # A rerun keeps what the owner added and brings back a missing folder.
        Set-Content (Join-Path (Join-Path (Join-Path $HotelRoot 'emulator') 'plugins') 'levels.dll') 'levels'
        New-Item -ItemType Directory (Join-Path (Join-Path (Join-Path $HotelRoot 'client') 'plugins') 'battlepass') | Out-Null
        Remove-Item (Join-Path (Join-Path $HotelRoot 'client') 'themes')
        Get-EmulatorRelease *> $null
        Get-Releases *> $null
        Assert (Test-Path (Join-Path (Join-Path (Join-Path $HotelRoot 'emulator') 'plugins') 'levels.dll')) 'A rerun lost a server plugin'
        Assert (Test-Path (Join-Path (Join-Path (Join-Path $HotelRoot 'client') 'plugins') 'battlepass')) 'A rerun lost a client plugin'
        Assert (Test-Path (Join-Path (Join-Path $HotelRoot 'client') 'themes') -PathType Container) 'A rerun did not bring back the themes folder'
        # A rerun writes the installer's client settings again and keeps the owner's plugin list and theme.
        $stock = Join-Path $testDir 'stock-configuration'
        $config = Join-Path (Join-Path $HotelRoot 'client') 'configuration'
        Write-ClientConfig $stock
        Write-ClientConfig $config
        Assert ((Get-Content (Join-Path $config 'ui-config.json') -Raw) -ceq (Get-Content (Join-Path $stock 'ui-config.json') -Raw)) 'A rerun without the owner settings changed ui-config.json'
        $ui = Get-Json (Join-Path $config 'ui-config.json')
        $ui | Add-Member -NotePropertyName 'plugins.enabled' -NotePropertyValue @('battlepass', 'clock') -Force
        $ui | Add-Member -NotePropertyName 'theme.active' -NotePropertyValue 'neon' -Force
        $ui | Add-Member -NotePropertyName 'theme.choices' -NotePropertyValue @('neon') -Force
        Write-Utf8 (Join-Path $config 'ui-config.json') ($ui | ConvertTo-Json -Depth 20)
        Write-ClientConfig $config
        $ui = Get-Json (Join-Path $config 'ui-config.json')
        Assert ((@($ui.'plugins.enabled') -join ',') -eq 'battlepass,clock' -and $ui.'theme.active' -eq 'neon') "A rerun lost the plugin list or the theme: $(Get-Content (Join-Path $config 'ui-config.json') -Raw)"
        Assert ((@($ui.'theme.choices') -join ',') -eq 'neon') "A rerun lost the list of themes that players can pick: $(Get-Content (Join-Path $config 'ui-config.json') -Raw)"
        $ui.PSObject.Properties.Remove('plugins.enabled'); $ui.PSObject.Properties.Remove('theme.active'); $ui.PSObject.Properties.Remove('theme.choices')
        Assert (($ui | ConvertTo-Json -Depth 20) -ceq ((Get-Json (Join-Path $stock 'ui-config.json')) | ConvertTo-Json -Depth 20)) 'A rerun did not write the installer''s client settings'
        # It keeps the client language too, also a form set by hand. The language step that follows sets it when the language changed.
        $rendererConfig = Join-Path $config 'renderer-config.json'
        Assert ((Get-Content $rendererConfig -Raw) -ceq (Get-Content (Join-Path $stock 'renderer-config.json') -Raw)) 'A rerun without a language set by hand changed renderer-config.json'
        $settings = Get-Json $rendererConfig
        $settings | Add-Member -NotePropertyName 'base.locale' -NotePropertyValue 'de-AT' -Force
        Write-Utf8 $rendererConfig ($settings | ConvertTo-Json -Depth 20)
        Write-ClientConfig $config
        $settings = Get-Json $rendererConfig
        Assert ($settings.'base.locale' -eq 'de-AT') "A rerun lost the client language: $($settings.'base.locale')"
        $settings.PSObject.Properties.Remove('base.locale')
        $stockSettings = Get-Json (Join-Path $stock 'renderer-config.json')
        $stockSettings.PSObject.Properties.Remove('base.locale')
        Assert (($settings | ConvertTo-Json -Depth 20) -ceq ($stockSettings | ConvertTo-Json -Depth 20)) 'A rerun did not write the installer''s renderer settings'
    }
    Write-Host 'PowerShell update checks passed'
} catch {
    Write-Host "Failed: $_" -ForegroundColor Red
    Write-Host $_.ScriptStackTrace
    if (Test-Path $UpdateLog) { Write-Host '--- update.log'; Get-Content $UpdateLog -Tail 30 }
    exit 1
} finally {
    foreach ($name in 'PLUSEMU_YES') { Remove-Item "Env:\$name" -ErrorAction SilentlyContinue }
    $env:TEMP = $previousTemp
    Remove-Item $testDir -Recurse -Force
}
