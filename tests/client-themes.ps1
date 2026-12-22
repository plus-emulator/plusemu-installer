# The client themes of a Volt release, against fake releases: the question, the opt-out memory, the owner's own themes,
# theme.choices and theme.active, unattended runs, old releases, -Themes and -Rollback.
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
$UpdateCommand = Join-Path $StateDir 'plusemu-update.ps1'
$Log = Join-Path $StateDir 'install.log'
$UpdateLog = Join-Path $StateDir 'update.log'
$LockFile = Join-Path $StateDir 'update.lock'
$Downloads = Join-Path $testDir 'downloads'
$KeepBackups = 3
$Templates = Join-Path $root 'templates'
$script:Step = 0; $TotalSteps = 10
$Releases = Join-Path $testDir 'releases'
$script:Calls = [Collections.Generic.List[string]]::new()

# External programs and Windows-only steps are replaced; everything else is the real installer code.
function Assert-Administrator { }
function Get-InstallerFiles { $script:Templates = Join-Path $root 'templates' }
function Add-MachinePath($Dir) { }
function Invoke-WebRequest { throw 'offline' }
function Sql([string]$Query, [string]$Database = '') { return '0' }
$emulatorService = [pscustomobject]@{ Name = 'PlusEMU'; Status = 'Running'; StartType = 'Automatic' }
function Stop-EmulatorService { $emulatorService.Status = 'Stopped' }
function Start-EmulatorService { $emulatorService.Status = 'Running' }
function Set-Service { }
function Wait-Emulator { return $true }
function Get-Service($Name) { if ($Name -eq 'PlusEMU') { $emulatorService } }
function tar.exe { & tar @args }
foreach ($name in 'Import-Module', 'Get-Website', 'Get-WebAppPoolState', 'Get-ScheduledTask', 'Get-WebsiteCommands', 'Test-SchedulerRuns') { Set-Item "function:$name" { } }
function Set-HotelPermissions { }
function Update-CameraService { }
function Use-CurrentHabbicons($Client) { }
function Move-Folder($From, $To) { Move-Item -LiteralPath $From $To }
function icacls.exe { $global:LASTEXITCODE = 0 }
function Invoke-DatabaseDump($File) { Set-Content $File (@('users', 'rooms', 'items', 'furniture' | ForEach-Object { "CREATE TABLE ``$_`` (id INT);" }) + '-- Dump completed on 2026-01-01  0:00:00') }
function Invoke-DatabaseRestore($File) { }
function Get-PackVersion { return 'pack1' }
function Invoke-Tar([string[]]$Arguments) {
    & tar @Arguments 2>&1 | Out-Null
    return $LASTEXITCODE
}
function Invoke-Curl([string[]]$Arguments) {
    $url = $Arguments | Where-Object { $_ -like 'http*' } | Select-Object -First 1
    $outIndex = [Array]::IndexOf($Arguments, '-o')
    $out = if ($outIndex -ge 0) { $Arguments[$outIndex + 1] } else { '' }
    $wantsCode = $Arguments -contains '-w'
    $Calls.Add("curl $url")
    switch -Wildcard ($url) {
        'https://github.com/plus-emulator/PlusEMU/releases/latest' {
            return @{ Code = 0; Output = 'https://github.com/plus-emulator/PlusEMU/releases/tag/e1' }
        }
        'https://github.com/plus-emulator/Volt/releases/latest' {
            return @{ Code = 0; Output = "https://github.com/plus-emulator/Volt/releases/tag/$script:LatestClient" }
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

# The checklist needs a real console; these runs answer the numbered question, or have no terminal at all.
function Test-ChecklistConsole { return $false }
$script:Answers = [Collections.Generic.Queue[string]]::new()
$script:Asked = [Collections.Generic.List[string]]::new()
function Ask($Question, $Default) {
    $script:Asked.Add($Question)
    if ((Get-Setting 'PLUSEMU_YES' '0') -eq '1') { return $Default }
    if (-not $script:Answers.Count) { throw "No answer for: $Question" }
    $answer = $script:Answers.Dequeue()
    if ($answer) { return $answer } else { return $Default }
}
function Set-Answers { $script:Answers.Clear(); foreach ($answer in $args) { $script:Answers.Enqueue($answer) } }

# New-ClientRelease <tag> [<id>:<name>:<css>]...: a Volt release that ships these theme folders.
function New-ClientRelease($Tag) {
    $dir = Join-Path (Join-Path $testDir 'build') $Tag
    $release = Join-Path $Releases $Tag
    New-Item -ItemType Directory -Force (Join-Path $dir 'assets'), (Join-Path $dir 'configuration'), $release | Out-Null
    Set-Content (Join-Path $dir 'index.html') "client $Tag"
    Set-Content (Join-Path (Join-Path $dir 'configuration') 'ui-config.example') '{"hotel.name": "Example Hotel"}'
    foreach ($spec in $args) {
        $id, $name, $css = $spec -split ':', 3
        $theme = Join-Path (Join-Path $dir 'themes') $id
        New-Item -ItemType Directory -Force $theme | Out-Null
        Set-Content (Join-Path $theme 'theme.json') (@{ id = $id; name = $name; contract = '1.1'; styles = @("$id.css") } | ConvertTo-Json)
        Set-Content (Join-Path $theme "$id.css") $css
    }
    # A folder without theme.json is not a theme.
    if ($args.Count) {
        New-Item -ItemType Directory -Force (Join-Path (Join-Path $dir 'themes') 'notes') | Out-Null
        Set-Content (Join-Path (Join-Path (Join-Path $dir 'themes') 'notes') 'README.txt') 'notes'
    }
    Compress-Archive -Path (Join-Path $dir '*') -DestinationPath (Join-Path $release 'volt-client.zip') -Force
}

function Get-Tree($Dir) {
    $base = (Get-Item $Dir).FullName
    return (Get-ChildItem $Dir -Recurse -Force | Sort-Object FullName | ForEach-Object {
        $entry = $_.FullName.Substring($base.Length)
        if ($_.PSIsContainer) { "$entry dir" } else { "$entry $((Get-FileHash $_.FullName -Algorithm SHA256).Hash)" }
    }) -join "`n"
}
$client = Join-Path $HotelRoot 'client'
$themes = Join-Path $client 'themes'
$shipped = Join-Path $HotelRoot 'client-themes'
$uiFile = Join-Path (Join-Path $client 'configuration') 'ui-config.json'
function Get-Ui { return Get-Content $uiFile -Raw | ConvertFrom-Json }
function Get-Choices { return (@((Get-Ui).'theme.choices') -join ',') }
function Get-Active { $active = (Get-Ui).'theme.active'; if ($active) { return $active } return 'none' }
function Get-Standard { $ui = Get-Ui; if ($ui.PSObject.Properties['theme.standard']) { return "$($ui.'theme.standard')".ToLowerInvariant() } return 'unset' }
function Get-SavedOff { $saved = Get-Content $StateFile -Raw | ConvertFrom-Json; if ($saved.PSObject.Properties['ClientThemesOff']) { return "$($saved.ClientThemesOff)" } return 'unset' }
function Get-Installed { return (@(Get-ChildItem $themes -Directory | ForEach-Object Name | Sort-Object) -join ' ') }
function Get-Css($Id) { return (Get-Content (Join-Path (Join-Path $themes $Id) "$Id.css") -Raw).Trim() }
function Invoke-TestUpdate {
    param([switch]$Check, [switch]$Yes, [switch]$Rollback, [switch]$Themes)
    $script:Terminal = ''
    $script:Asked.Clear()
    if ($Themes) { Invoke-SetClientThemes 6>&1 | ForEach-Object { $script:Terminal += "$_`n" } }
    else { Invoke-Update -Check:$Check -Yes:$Yes -Rollback:$Rollback 6>&1 | ForEach-Object { $script:Terminal += "$_`n" } }
}
function Test-UpdateFails {
    param([switch]$Themes)
    try { Invoke-TestUpdate -Themes:$Themes; return $false }
    catch { $script:LastError = "$_"; return $true }
}
function Test-Asked { return [bool]($script:Asked | Where-Object { $_ -like 'Looks to offer*' }) }

try {
    # An installed hotel from before client themes: the owner made the theme neon and lets players pick it.
    New-Item -ItemType Directory -Force $StateDir, $Downloads, (Join-Path $client 'configuration'), (Join-Path $themes 'neon'),
        (Join-Path $client 'plugins'), (Join-Path $HotelRoot 'emulator') | Out-Null
    [pscustomobject]@{
        Domain = 'example.com'; WsUrl = 'wss://example.com/ws'; HotelName = 'Example'; AdminUser = 'admin'; AdminEmail = 'admin@example.com'
        GuideMode = 'simple'; AdminPassword = 'OriginalAlpha123!'; DbPassword = 'database-secret'; DbRootPassword = 'root-secret'
    } | ConvertTo-Json | Set-Content $StateFile
    [pscustomobject]@{ EmulatorVersion = 'e1'; ClientVersion = 'c1'; AssetsVersion = 'pack1' } | ConvertTo-Json | Set-Content $VersionsFile
    Set-Content (Join-Path (Join-Path $HotelRoot 'emulator') 'Plus Emulator.exe') 'emulator'
    Set-Content (Join-Path $client 'index.html') 'client c1'
    Set-Content $uiFile '{"hotel.name": "Mine", "theme.choices": ["neon"], "theme.active": "neon"}'
    Set-Content (Join-Path (Join-Path $themes 'neon') 'theme.json') '{"id": "neon", "name": "Neon"}'
    $neon = Get-Tree (Join-Path $themes 'neon')

    # An old release without themes: no question, nothing changes.
    New-ClientRelease 'c2'
    $script:LatestClient = 'c2'
    Set-Answers 'y'
    Invoke-TestUpdate
    Assert ((Get-Content (Join-Path $client 'index.html') -Raw).Trim() -eq 'client c2') 'The old release was not installed'
    Assert (-not (Test-Asked)) 'An old release asked for client themes'
    Assert (-not (Test-Path $shipped) -and (Get-Installed) -eq 'neon' -and (Get-Choices) -eq 'neon' -and (Get-Active) -eq 'neon') "An old release changed the themes: $(Get-Content $uiFile -Raw)"
    Assert ((Get-SavedOff) -eq 'unset' -and (Get-Standard) -eq 'unset') 'An old release saved a choice of client themes'

    # The first release with themes, at the terminal: the owner keeps the standard look and liquid glass (the standard look first, then by id).
    New-ClientRelease 'c3' 'liquid-glass:Liquid glass:glass 3' 'cyberpunk:Cyberpunk:neon lights 3'
    $script:LatestClient = 'c3'
    Set-Answers 'y' '1 3'
    Invoke-TestUpdate
    Assert (Test-Asked) 'The first release with themes did not ask'
    Assert ($Terminal.Contains('Standard is the built-in look')) "The question does not explain the standard look: $Terminal"
    Assert ($Terminal.Contains('1) [x] Standard') -and $Terminal.Contains('2) [x] Cyberpunk') -and $Terminal.Contains('3) [x] Liquid glass') -and -not $Terminal.Contains('notes')) "Wrong list of looks: $Terminal"
    Assert ((Get-Css 'liquid-glass') -eq 'glass 3' -and -not (Test-Path (Join-Path $themes 'cyberpunk')) -and -not (Test-Path (Join-Path $themes 'notes'))) "Wrong themes installed: $(Get-Installed)"
    Assert ((Get-Tree (Join-Path $themes 'neon')) -ceq $neon) 'The owner''s theme changed'
    # The installed release keeps its theme folders outside the web root, so the choice can change without a download.
    Assert ((Test-Path (Join-Path (Join-Path $shipped 'cyberpunk') 'theme.json')) -and (Test-Path (Join-Path (Join-Path $shipped 'liquid-glass') 'theme.json'))) 'The release''s themes were not kept'
    Assert ((Get-Choices) -eq 'liquid-glass,neon' -and (Get-Active) -eq 'neon') "Wrong theme settings: $(Get-Content $uiFile -Raw)"
    Assert ((Get-SavedOff) -eq 'cyberpunk' -and (Get-Standard) -eq 'true') "Wrong saved choice: $(Get-SavedOff) / $(Get-Standard)"

    # Unattended: the saved choice stays, and a new theme arrives on.
    Set-Content (Join-Path (Join-Path $themes 'liquid-glass') 'liquid-glass.css') 'my edit'
    $themesBefore = Get-Tree $themes
    $uiBefore = Get-Content $uiFile -Raw
    $shippedBefore = Get-Tree $shipped
    New-ClientRelease 'c4' 'liquid-glass:Liquid glass:glass 4' 'cyberpunk:Cyberpunk:neon lights 4' 'aurora:Aurora:aurora 4'
    $script:LatestClient = 'c4'
    Invoke-TestUpdate -Yes
    Assert (-not (Test-Asked)) 'An unattended update asked for client themes'
    Assert ((Get-Css 'liquid-glass') -eq 'glass 4' -and (Get-Css 'aurora') -eq 'aurora 4' -and -not (Test-Path (Join-Path $themes 'cyberpunk'))) "Wrong themes after the unattended update: $(Get-Installed)"
    Assert ((Get-Tree (Join-Path $themes 'neon')) -ceq $neon) 'The owner''s theme changed'
    Assert ((Get-Choices) -eq 'aurora,liquid-glass,neon' -and (Get-SavedOff) -eq 'cyberpunk') "Wrong settings after the unattended update: $(Get-Choices) / $(Get-SavedOff)"

    # -Rollback brings back the theme folders, the settings and the saved choice of the backup.
    Invoke-TestUpdate -Rollback -Yes
    Assert ((Get-Tree $themes) -ceq $themesBefore) 'The rollback did not restore the themes folder'
    Assert ((Get-Content $uiFile -Raw) -ceq $uiBefore) 'The rollback did not restore the theme settings'
    Assert ((Get-Tree $shipped) -ceq $shippedBefore) 'The rollback did not restore the release''s themes'
    Assert ((Get-SavedOff) -eq 'cyberpunk') "Wrong saved choice after the rollback: $(Get-SavedOff)"
    Invoke-TestUpdate -Rollback -Yes
    Assert ((Get-Css 'aurora') -eq 'aurora 4' -and (Get-Choices) -eq 'aurora,liquid-glass,neon') 'Undoing the rollback did not bring the update back'

    # -Check reports and changes nothing.
    $beforeCheck = Get-Tree $HotelRoot
    New-ClientRelease 'c5' 'aurora:Aurora:aurora 5'
    $script:LatestClient = 'c5'
    Set-Answers '1'
    Invoke-TestUpdate -Check
    Assert (-not (Test-Asked) -and (Get-Tree $HotelRoot) -ceq $beforeCheck) 'Check asked or changed the hotel'

    # -Themes changes the choice without a download. It starts with the saved choice: the standard look, aurora and
    # liquid-glass on, cyberpunk off. The owner keeps only cyberpunk, so the standard look is off too.
    $script:LatestClient = 'c4'
    Remove-Item (Join-Path $Releases 'c4'), (Join-Path $Releases 'c5') -Recurse -Force
    $Calls.Clear()
    $ui = Get-Ui; $ui.'theme.active' = 'liquid-glass'; Write-Utf8 $uiFile ($ui | ConvertTo-Json -Depth 20)
    Set-Answers '3'
    Invoke-TestUpdate -Themes
    Assert ($Terminal.Contains('1) [x] Standard') -and $Terminal.Contains('2) [x] Aurora') -and $Terminal.Contains('3) [ ] Cyberpunk') -and $Terminal.Contains('4) [x] Liquid glass')) "-Themes did not start with the saved choice: $Terminal"
    Assert ((Test-Asked) -and $Answers.Count -eq 0) 'The numbered question was not asked'
    Assert ((Get-Installed) -eq 'cyberpunk neon' -and (Get-Css 'cyberpunk') -eq 'neon lights 4') "-Themes installed the wrong themes: $(Get-Installed)"
    Assert ((Get-Choices) -eq 'cyberpunk,neon' -and (Get-SavedOff) -eq 'aurora,liquid-glass,standard' -and (Get-Standard) -eq 'false') "-Themes saved the wrong choice: $(Get-Choices) / $(Get-SavedOff) / $(Get-Standard)"
    # The default theme is no longer installed and the standard look is off, so the first theme that is on becomes the default.
    Assert ((Get-Active) -eq 'cyberpunk' -and $Terminal.Contains('now see Cyberpunk')) "The default theme was not repaired or not reported: $Terminal"
    Assert (-not ($Calls | Where-Object { $_ -like 'curl *' })) "-Themes downloaded: $Calls"

    # A wrong answer asks again, and so does an answer that turns every look off.
    Set-Answers '7' 'none' 'liquid-glass 2 standard'
    Invoke-TestUpdate -Themes
    Assert ($Terminal.Contains('Type the numbers') -and $Terminal.Contains('At least one look must stay on')) "A wrong answer was not explained: $Terminal"
    Assert ((Get-Choices) -eq 'aurora,liquid-glass,neon' -and (Get-SavedOff) -eq 'cyberpunk' -and (Get-Standard) -eq 'true') "Wrong choice after a second answer: $(Get-Choices) / $(Get-SavedOff)"
    Assert ((Get-Active) -eq 'none') "The default theme that is no longer installed was kept: $(Get-Active)"

    # Unattended answers.
    $env:PLUSEMU_CLIENT_THEMES = 'standard'
    Invoke-TestUpdate -Themes
    Assert ((Get-Installed) -eq 'neon' -and (Get-Choices) -eq 'neon' -and (Get-SavedOff) -eq 'aurora,cyberpunk,liquid-glass' -and (Get-Standard) -eq 'true') "standard: $(Get-Installed) / $(Get-SavedOff)"
    $env:PLUSEMU_CLIENT_THEMES = 'all'
    Invoke-TestUpdate -Themes
    Assert ((Get-Installed) -eq 'aurora cyberpunk liquid-glass neon' -and (Get-SavedOff) -eq '') "all: $(Get-Installed) / $(Get-SavedOff)"
    # A list without standard turns the standard look off; with no default theme the first theme that is on becomes it.
    $env:PLUSEMU_CLIENT_THEMES = 'liquid-glass,cyberpunk'
    Invoke-TestUpdate -Themes
    Assert ((Get-Choices) -eq 'cyberpunk,liquid-glass,neon' -and (Get-SavedOff) -eq 'aurora,standard' -and (Get-Standard) -eq 'false') "a list: $(Get-Choices) / $(Get-SavedOff)"
    Assert ((Get-Active) -eq 'cyberpunk') "No default theme without the standard look: $(Get-Active)"
    $beforeUnknown = Get-Tree $HotelRoot
    $stateBefore = Get-Content $StateFile -Raw
    foreach ($value in 'cyberpunk,nope', 'none', ' , ') {
        $env:PLUSEMU_CLIENT_THEMES = $value
        Assert (Test-UpdateFails -Themes) "PLUSEMU_CLIENT_THEMES=$value was accepted"
        Assert ((Get-Tree $HotelRoot) -ceq $beforeUnknown -and (Get-Content $StateFile -Raw) -ceq $stateBefore) "PLUSEMU_CLIENT_THEMES=$value changed the hotel"
        if ($value -eq 'cyberpunk,nope') { Assert ($LastError.Contains('nope')) "An unknown theme was not named: $LastError" }
        if ($value -eq 'none') { Assert ($LastError.Contains('At least one look must stay on')) "none was not explained: $LastError" }
    }
    Remove-Item Env:\PLUSEMU_CLIENT_THEMES
    # A run without a terminal keeps the saved choice.
    $env:PLUSEMU_YES = '1'
    Invoke-TestUpdate -Themes
    Remove-Item Env:\PLUSEMU_YES
    Assert ((Get-Choices) -eq 'cyberpunk,liquid-glass,neon' -and (Get-SavedOff) -eq 'aurora,standard' -and (Get-Standard) -eq 'false') "An unattended run changed the choice: $(Get-Choices) / $(Get-SavedOff)"

    # A release that stops shipping a theme takes its folder away, and the owner's theme stays.
    New-ClientRelease 'c6' 'cyberpunk:Cyberpunk:neon lights 6'
    $script:LatestClient = 'c6'
    Invoke-TestUpdate -Yes
    Assert ((Get-Installed) -eq 'cyberpunk neon' -and (Get-Choices) -eq 'cyberpunk,neon' -and (Get-Standard) -eq 'false') "A dropped theme stayed: $(Get-Installed) / $(Get-Choices)"
    Assert ((@(Get-ChildItem $shipped | ForEach-Object Name) -join ' ') -eq 'cyberpunk') 'A dropped theme stayed with the release''s themes'
    Assert ((Get-Tree (Join-Path $themes 'neon')) -ceq $neon) 'The owner''s theme changed'

    # -Rollback brings back the standard look setting of the backup and saves it as the choice.
    New-ClientRelease 'c8' 'cyberpunk:Cyberpunk:neon lights 8'
    $script:LatestClient = 'c8'
    $env:PLUSEMU_CLIENT_THEMES = 'all'
    Invoke-TestUpdate -Yes
    Remove-Item Env:\PLUSEMU_CLIENT_THEMES
    Assert ((Get-Standard) -eq 'true' -and (Get-SavedOff) -eq 'aurora') "all did not turn the standard look on: $(Get-Standard) / $(Get-SavedOff)"
    Invoke-TestUpdate -Rollback -Yes
    Assert ((Get-Standard) -eq 'false' -and (Get-SavedOff) -eq 'aurora,standard') "The rollback did not restore the standard look setting: $(Get-Standard) / $(Get-SavedOff)"

    # A saved choice that leaves no look of this release on brings the standard look back, and the owner is told.
    $saved = Get-Content $StateFile -Raw | ConvertFrom-Json
    $saved.ClientThemesOff = 'cyberpunk,standard'
    $saved | ConvertTo-Json -Depth 20 | Set-Content $StateFile
    $env:PLUSEMU_YES = '1'
    Invoke-TestUpdate -Themes
    Remove-Item Env:\PLUSEMU_YES
    Assert ((Get-Installed) -eq 'neon' -and (Get-Standard) -eq 'true' -and (Get-SavedOff) -eq 'cyberpunk') "No look stayed on: $(Get-Installed) / $(Get-Standard) / $(Get-SavedOff)"
    Assert ($Terminal.Contains('standard look is on again')) "The owner was not told: $Terminal"

    # A new install asks after the download and saves the choice; a rerun asks nothing.
    & {
        $HotelRoot = Join-Path $testDir 'new-hotel'
        $VersionsFile = Join-Path $testDir 'new-versions.json'
        New-ClientRelease 'c7' 'liquid-glass:Liquid glass:glass 7' 'cyberpunk:Cyberpunk:neon lights 7'
        $script:LatestClient = 'c7'
        $AtomRepo = 'atom-cms/atom'; $AtomRef = 'dev'
        $script:AssumeYes = $false
        $script:state = Get-Content $StateFile -Raw | ConvertFrom-Json
        $script:state.PSObject.Properties.Remove('ClientThemesOff')
        New-Item -ItemType Directory -Force (Join-Path $HotelRoot 'emulator') | Out-Null
        function Clone($Repo, $Ref, $Dir) { New-Item -ItemType Directory -Force $Dir | Out-Null }
        # A cancelled choice leaves no client, so the next run asks again.
        $env:PLUSEMU_CLIENT_THEMES = 'liquid_glass'
        $cancelled = $false
        try { Get-Releases 6>&1 | Out-Null } catch { $cancelled = $true }
        Remove-Item Env:\PLUSEMU_CLIENT_THEMES
        Assert $cancelled 'A wrong PLUSEMU_CLIENT_THEMES was accepted on a new install'
        Assert (-not (Test-Path (Join-Path $HotelRoot 'client')) -and -not (Test-Path (Join-Path $HotelRoot 'client-themes'))) 'A cancelled choice left a client behind'
        $script:Asked.Clear()
        Set-Answers '2'
        Get-Releases 6>&1 | Out-Null
        Assert (Test-Asked) 'A new install did not ask for client themes'
        Write-ClientConfig 6>&1 | Out-Null
        Install-ClientThemes (Join-Path $HotelRoot 'client-themes') (Join-Path $HotelRoot 'client') 6>&1 | Out-Null
        $newUi = Get-Content (Join-Path (Join-Path (Join-Path $HotelRoot 'client') 'configuration') 'ui-config.json') -Raw | ConvertFrom-Json
        $installedThemes = @(Get-ChildItem (Join-Path (Join-Path $HotelRoot 'client') 'themes') | ForEach-Object Name) -join ' '
        Assert ($installedThemes -eq 'cyberpunk' -and (@($newUi.'theme.choices') -join ',') -eq 'cyberpunk') "A new install installed the wrong themes: $installedThemes"
        Assert ($newUi.'theme.standard' -eq $false -and $newUi.'theme.active' -eq 'cyberpunk') "A new install wrote the wrong look settings: $($newUi | ConvertTo-Json)"
        Assert ((Get-SavedOff) -eq 'liquid-glass,standard') "A new install saved the wrong choice: $(Get-SavedOff)"
        Assert (Test-Path (Join-Path (Join-Path (Join-Path $HotelRoot 'client-themes') 'liquid-glass') 'theme.json')) 'A new install did not keep the release''s themes'
        $script:Asked.Clear()
        Get-Releases 6>&1 | Out-Null
        Install-ClientThemes (Join-Path $HotelRoot 'client-themes') (Join-Path $HotelRoot 'client') 6>&1 | Out-Null
        Assert (-not (Test-Asked)) 'A rerun asked for client themes again'
        Assert ((@(Get-ChildItem (Join-Path (Join-Path $HotelRoot 'client') 'themes') | ForEach-Object Name) -join ' ') -eq 'cyberpunk') 'A rerun changed the themes'
    }
    Write-Host 'PowerShell client theme checks passed'
} catch {
    Write-Host "Failed: $_" -ForegroundColor Red
    Write-Host $_.ScriptStackTrace
    if (Test-Path $UpdateLog) { Write-Host '--- update.log'; Get-Content $UpdateLog -Tail 30 }
    exit 1
} finally {
    foreach ($name in 'PLUSEMU_YES', 'PLUSEMU_CLIENT_THEMES') { Remove-Item "Env:\$name" -ErrorAction SilentlyContinue }
    $env:TEMP = $previousTemp
    Remove-Item $testDir -Recurse -Force
}
