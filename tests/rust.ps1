# The Rust website (Atom Nuxt and atom-rust) on a new install and on an installed PHP hotel, against fake releases, services and IIS.
# Load function definitions only; never execute the installer's entry point.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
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

$testDir = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
New-Item -ItemType Directory $testDir | Out-Null
foreach ($name in 'PLUSEMU_BACKEND', 'PLUSEMU_YES') { Remove-Item "Env:\$name" -ErrorAction SilentlyContinue }
try {
    $HotelRoot = Join-Path $testDir 'hotel'
    $StateDir = Join-Path $testDir 'state'
    $StateFile = Join-Path $StateDir 'hotel.json'
    $VersionsFile = Join-Path $StateDir 'versions.json'
    $BackupRoot = Join-Path $StateDir 'backups'
    $BackupScript = Join-Path $StateDir 'plusemu-backup.ps1'
    $UpdateLog = Join-Path $StateDir 'update.log'
    $LockFile = Join-Path $StateDir 'update.lock'
    $Downloads = Join-Path $testDir 'downloads'
    $Releases = Join-Path $testDir 'releases'
    $script:Log = $UpdateLog
    $KeepBackups = 3
    $PhpDir = 'C:\PHP'
    $EmulatorRepo = 'plus-emulator/PlusEMU'
    $ClientRepo = 'plus-emulator/Volt'
    $AtomRustRepo = 'atom-projects/atom-rust'
    $AtomNuxtRepo = 'atom-projects/atom-nuxt'
    $RustIisRules = 'PlusEMU Atom CMS', 'PlusEMU atom-rust', 'PlusEMU Atom Nuxt'
    $cms = Join-Path $HotelRoot 'cms'
    $cmsEnv = Join-Path $cms '.env'
    $rustEnv = Join-Path (Join-Path $HotelRoot 'atom-rust') '.env'
    New-Item -ItemType Directory -Force -Path $StateDir, $Downloads, $Releases | Out-Null

    # Programs, services and IIS are fakes; files, archives, snapshots and settings are real.
    $script:Calls = [Collections.Generic.List[string]]::new()
    $script:Services = [ordered]@{}
    function Run {
        $script:Calls.Add("$args")
        $exe = Split-Path $args[0] -Leaf
        if ($exe -eq 'atom-rust.exe' -and $script:MigrationFails) { throw 'The migration failed' }
        if ($exe -eq 'git' -and $args[1] -eq 'clone') {
            if ($script:CloneFails) { throw 'git clone failed' }
            New-Item -ItemType Directory -Force -Path (Join-Path $args[-1] '.git') | Out-Null
        }
        if ($exe -eq 'shawl.exe' -and $args[1] -eq 'add') { $script:Services[$args[3]] = [pscustomobject]@{ Name = $args[3]; Status = 'Stopped'; StartType = 'Manual' } }
        if ($exe -eq 'sc.exe' -and $args[1] -eq 'config') { $script:Services[$args[2]].StartType = 'Automatic' }
        if ($exe -eq 'sc.exe' -and $args[1] -eq 'delete') { $script:Services.Remove($args[2]) }
    }
    $script:EmulatorService = [pscustomobject]@{ Name = 'PlusEMU'; Status = 'Running'; StartType = 'Automatic' }
    function Get-Service([string[]]$Name) { foreach ($item in $Name) { if ($item -eq 'PlusEMU') { $script:EmulatorService } elseif ($script:Services.Contains($item)) { $script:Services[$item] } } }
    function Set-Service($Name, $StartupType) { (Get-Service $Name).StartType = "$StartupType" }
    function Get-CimInstance { return [pscustomobject]@{ ExitCode = 1 } }
    function Stop-Service([string[]]$Name) { foreach ($item in $Name) { $script:Calls.Add("Stop-Service $item"); $script:Services[$item].Status = 'Stopped' } }
    function Start-Service([string[]]$Name) {
        $script:Calls.Add("Start-Service $($Name -join ', ')")
        foreach ($item in $Name) { $script:Services[$item].Status = 'Running' }
    }
    function Test-PortAnswers($Port) {
        $name = @{ 8100 = 'AtomRust'; 3100 = 'AtomNuxt' }[[int]$Port]
        return [bool]($script:Services.Contains($name) -and $script:Services[$name].Status -eq 'Running' -and -not $script:NoAnswer)
    }
    function Start-Sleep { }
    function Get-NodeExe { return (Join-Path (Join-Path $testDir 'nodejs') 'node.exe') }
    function Get-ReleaseVersion($Repo) { return $script:Latest[$Repo] }
    function Get-CheckedDownload($Base, $Asset, $File) { Copy-Item (Join-Path $Releases "$($Base.Split('/')[-1])-$Asset") $File; return $true }
    function Invoke-Tar([string[]]$Arguments) { & tar @Arguments 2>&1 | Out-Null; return $LASTEXITCODE }
    function Sql { return '0' }
    function Invoke-DatabaseDump($File) { $script:Calls.Add('dump'); Set-Content $File (@('users', 'rooms', 'items', 'furniture' | ForEach-Object { "CREATE TABLE ``$_`` (id INT);" }) + '-- Dump completed on 2026-01-01  0:00:00') }
    function tar.exe { & tar @args }
    function Invoke-DatabaseRestore($File) { $script:Calls.Add('restore database') }
    function Move-Folder($From, $To) { Move-Item -LiteralPath $From $To }
    function Stop-EmulatorService { $script:Calls.Add('stop emulator'); $script:EmulatorService.Status = 'Stopped' }
    function Start-EmulatorService { $script:Calls.Add('start emulator'); $script:EmulatorService.Status = 'Running' }
    $script:SiteState = 'Started'
    function Get-Website { return [pscustomobject]@{ State = $script:SiteState } }
    function Stop-Website { $script:Calls.Add('stop website'); $script:SiteState = 'Stopped' }
    function Start-Website { $script:Calls.Add('start website'); $script:SiteState = 'Started' }
    $script:PoolState = 'Started'
    function Get-WebAppPoolState { return [pscustomobject]@{ Value = $script:PoolState } }
    function Stop-WebAppPool { $script:PoolState = 'Stopped' }
    function Start-WebAppPool { $script:PoolState = 'Started' }
    function Get-WebsiteCommands { return @() }
    function Test-SchedulerRuns { return $false }
    # Everything that writes to the hotel database stops before the backup and starts after $After.
    function Assert-Paused($After) {
        $order = "Wrong order: $($script:Calls -join '; ')"
        $dump = $script:Calls.IndexOf('dump')
        $done = $script:Calls.FindLastIndex([Predicate[string]] { param($call) $call -match $After })
        foreach ($call in 'stop emulator', 'stop website') { $index = $script:Calls.IndexOf($call); Assert ($index -ge 0 -and $index -lt $dump) $order }
        foreach ($call in 'start emulator', 'start website') { Assert ($done -ge 0 -and $script:Calls.LastIndexOf($call) -gt $done) $order }
        Assert (-not (Test-Path (Join-Path $StateDir 'update-record.json'))) 'The pause was not removed'
    }
    foreach ($name in 'Get-ScheduledTask', 'Assert-Administrator', 'Assert-UpdateSpace', 'Set-LogCleanup', 'Set-HotelLanguage', 'Set-AirFirewall',
                      'Write-HealthCommand', 'Write-UpdateCommand', 'Get-InstallerFiles', 'Get-Derived', 'Write-GuideFile', 'Invoke-InstallHealthCheck',
                      'Use-CurrentHabbicons', 'Sync-RestoredClientThemes', 'Update-CameraService', 'Import-Module', 'New-WebVirtualDirectory', 'Protect-HotelFolders') {
        Set-Item "function:$name" { }
    }
    function Wait-Emulator { return $true }
    function Get-PackVersion { return 'custom' }
    function Set-HotelPermissions { if ($script:PermissionsFail) { $script:PermissionsFail = $false; throw 'The permissions failed' } }
    function Select-ClientThemes { return $false }

    # IIS keeps the global rules, then the site's rules, in their order, and answers which one a request meets first.
    # A site rule is named "<site>/<rule>".
    $script:Rules = [ordered]@{}
    $script:Site = @{}
    function Get-RuleKey($Filter, $Location) {
        if ($Filter -match "^system\.webServer/rewrite/(globalRules|rules)/rule\[@name='([^']+)'\]") { if ($Location) { return "$Location/$($Matches[2])" } return $Matches[2] }
    }
    function Get-WebConfiguration($PSPath, $Filter, $Location) { if ($Filter -match "rule\[@name='[^']+'\]$") { return $script:Rules.Contains((Get-RuleKey $Filter $Location)) } }
    function Clear-WebConfiguration($PSPath, $Filter, $Location) { if ($Filter -match "rule\[@name='[^']+'\]$") { $script:Rules.Remove((Get-RuleKey $Filter $Location)) } }
    function Add-WebConfigurationProperty($PSPath, $Filter, $Name, $Value, $Location) {
        if ($Filter -match '^system\.webServer/rewrite/(globalRules|rules)$') { $script:Rules[(Get-RuleKey "$Filter/rule[@name='$($Value.name)']" $Location)] = @{ Conditions = @() } }
        elseif ($Filter -match '/conditions$') { $script:Rules[(Get-RuleKey $Filter $Location)].Conditions += $Value }
        elseif ($Filter -match '/serverVariables$') { $script:Rules[(Get-RuleKey $Filter $Location)]["$($Value.name)"] = $Value.value }
    }
    function Set-WebConfigurationProperty($PSPath, $Filter, $Name, $Value, $Location) {
        if ($Filter -match '/(match|action)$') { $script:Rules[(Get-RuleKey $Filter $Location)]["$($Matches[1]) $Name"] = $Value }
        else { $script:Site["$Location $Filter $Name"] = $Value }
    }
    function Get-WebVirtualDirectory { return $null }
    function Test-Condition($Condition, $Path, $HostName) {
        if ($Condition.matchType -eq 'IsFile') {
            $isFile = Test-Path -LiteralPath (Join-Path (Join-Path $cms 'public') $Path) -PathType Leaf
            return $isFile -ne ($Condition.negate -eq 'True')
        }
        $values = @{ '{HTTP_HOST}' = $HostName; '{HTTP_ORIGIN}' = 'https://example.com' }
        return $values[$Condition.input] -match $Condition.pattern
    }
    function Get-Route($Path, $HostName = 'example.com') {
        $Path = $Path.TrimStart('/')
        $global = @($script:Rules.Keys | Where-Object { -not $_.Contains('/') })
        $site = @($script:Rules.Keys | Where-Object { $_.StartsWith('Hotel/') })
        $siteOnly = $false
        foreach ($name in $global + $site) {
            if ($siteOnly -and $name -in $global) { continue }
            $rule = $script:Rules[$name]
            $match = [regex]::Match($Path, $rule['match url'], 'IgnoreCase')
            if (-not $match.Success) { continue }
            if (@($rule.Conditions | Where-Object { -not (Test-Condition $_ $Path $HostName) }).Count) { continue }
            # A global rule without an action stops the global rules and hands the request to the site's rules.
            if ($rule['action type'] -eq 'None') { $siteOnly = $true; continue }
            return $rule['action url'].Replace('{R:0}', $match.Value).Replace('{R:1}', $match.Groups[1].Value)
        }
        return 'IIS site'
    }

    # ---------------------------------------------------------------- the choice

    $Rust = $false
    $env:PLUSEMU_YES = '1'
    Assert ((Resolve-Backend 6> $null) -eq 'rust') 'An unattended new hotel gets the Rust website unless asked'
    Remove-Item Env:\PLUSEMU_YES
    $Rust = $true
    Assert ((Resolve-Backend) -eq 'rust') '-Rust picks the Rust website'
    $Rust = $false
    $env:PLUSEMU_BACKEND = 'RUST'
    Assert ((Resolve-Backend) -eq 'rust') 'PLUSEMU_BACKEND=rust picks the Rust website'
    $env:PLUSEMU_BACKEND = 'python'
    Assert-Throws { Resolve-Backend } 'PLUSEMU_BACKEND must be php'
    Remove-Item Env:\PLUSEMU_BACKEND
    # A rerun keeps the website without being told again, and never goes back to PHP.
    Assert ((Resolve-Backend 'rust') -eq 'rust') 'A rerun keeps the Rust website'
    $env:PLUSEMU_BACKEND = 'php'
    Assert-Throws { Resolve-Backend 'rust' } 'cannot switch it back to PHP'
    Remove-Item Env:\PLUSEMU_BACKEND
    # A PHP hotel switches only through plusemu-update -Rust.
    $Rust = $true
    Assert-Throws { Resolve-Backend 'php' } 'plusemu-update -Rust'
    $Rust = $false
    # A new install asks which website to use when no option chose it. Enter selects Rust.
    function Ask($Question, $Default) { $script:Asked += $Question; if ($script:Answer) { return $script:Answer } else { return $Default } }
    $script:Asked = @(); $script:Answer = '2'
    Assert ((Resolve-Backend 6> $null) -eq 'rust') 'Answer 2 did not pick the Rust website'
    Assert ($script:Asked.Count -eq 1) 'The website question was not asked once'
    $script:Answer = '1'
    Assert ((Resolve-Backend 6> $null) -eq 'php') 'Answer 1 did not pick the PHP website'
    $script:Answer = ''
    Assert ((Resolve-Backend 6> $null) -eq 'rust') 'Enter should select the Rust website'
    # The options and a saved hotel still choose without a question.
    $script:Asked = @(); $script:Answer = '2'
    $Rust = $true
    Assert ((Resolve-Backend) -eq 'rust') '-Rust did not pick the Rust website'
    $Rust = $false
    $env:PLUSEMU_BACKEND = 'php'
    Assert ((Resolve-Backend) -eq 'php') 'PLUSEMU_BACKEND=php did not pick the PHP website'
    Remove-Item Env:\PLUSEMU_BACKEND
    Assert ((Resolve-Backend 'php') -eq 'php') 'A saved PHP hotel changed its website'
    Assert ($script:Asked.Count -eq 0) 'The website question was asked although the choice was made'
    Remove-Item Function:\Ask

    # Housekeeping cannot switch the theme of the Rust website.
    function Ask { return '2' }
    Assert ("$(Select-Theme 'php' 6>&1)".Contains('switch later in Housekeeping')) 'A PHP hotel is not told it can switch the theme'
    $text = "$(Select-Theme 'rust' 6>&1)"
    Assert ($text.Contains('Website themes') -and -not $text.Contains('Housekeeping')) "A Rust hotel is told: $text"
    Assert ($text.Contains('plusemu-update -WebsiteTheme')) "A Rust hotel is not told how to switch the theme: $text"

    # ---------------------------------------------------------------- Atom CMS on a PHP hotel, the settings of a server

    New-Item -ItemType Directory -Force -Path (Join-Path $cms 'public\build\dusk'), (Join-Path $cms 'node_modules'), (Join-Path $HotelRoot 'emulator\service'), (Join-Path $HotelRoot 'client') | Out-Null
    Set-Content (Join-Path $HotelRoot 'emulator\service\shawl.exe') 'shawl'
    Set-Content (Join-Path $HotelRoot 'emulator\Plus Emulator.exe') 'emulator'
    $phpSettings = @('APP_KEY="base64:c2VjcmV0"', 'SESSION_DRIVER="database"', 'CACHE_STORE="database"', 'TRUSTED_PROXIES="173.245.48.0/20,2400:cb00::/32"',
                     'AIR_CLIENT_ENABLED="true"', 'AVATAR_IMAGER_URL=/avatars')
    Set-Content $cmsEnv $phpSettings
    $script:state = [pscustomobject]@{ Domain = 'example.com'; WsUrl = 'wss://example.com/ws'; HotelName = 'Example'; Local = $false; Theme = 'dusk'
                                       Language = 'de'; DbPassword = 'p@ss/word'; Backend = 'php' }
    $state | ConvertTo-Json | Set-Content $StateFile
    $script:Versions = [ordered]@{ EmulatorVersion = 'v1'; ClientVersion = 'v1'; AssetsVersion = 'custom'; AtomRust = ''; AtomNuxt = '' }
    Save-Versions

    # The releases, as the installer finds them on GitHub.
    function New-Releases($Tag) {
        $rust = Join-Path $testDir "build-rust-$Tag"
        $nuxt = Join-Path $testDir "build-nuxt-$Tag"
        New-Item -ItemType Directory -Force -Path (Join-Path $rust 'public'), (Join-Path $nuxt '.output/server'), (Join-Path $nuxt '.output/public/_nuxt') | Out-Null
        Set-Content (Join-Path $rust 'atom-rust.exe') "atom-rust $Tag"
        Set-Content (Join-Path $rust '.env.example') @('APP_ENV=local', 'SESSION_DRIVER=redis', 'CACHE_STORE=redis', 'MAIL_MAILER=log')
        Set-Content (Join-Path $nuxt '.output/server/index.mjs') "nuxt $Tag"
        [IO.Compression.ZipFile]::CreateFromDirectory($rust, (Join-Path $Releases "$Tag-atom-rust-windows-x86_64.zip"))
        & tar -czf (Join-Path $Releases "$Tag-atom-nuxt-dusk.tar.gz") -C $nuxt .output
        $script:Latest[$AtomRustRepo] = $Tag
        $script:Latest[$AtomNuxtRepo] = $Tag
    }
    $script:Latest = @{ $EmulatorRepo = 'v1'; $ClientRepo = 'v1' }
    New-Releases 'v0.1.0'

    # ---------------------------------------------------------------- the website theme of a PHP hotel

    function Get-SavedTheme { return (Get-Content $StateFile -Raw | ConvertFrom-Json).Theme }
    $sql = ${function:Sql}
    function Sql($Query) { $script:Calls.Add("sql $Query"); return '0' }
    $official = Join-Path $cms 'public/build/official'
    New-Item -ItemType Directory -Force -Path $official | Out-Null
    Set-Content (Join-Path $official 'manifest.json') '{}'
    foreach ($theme in 'atom', 'dusk', 'official') {
        New-Item -ItemType Directory -Force -Path (Join-Path $cms "resources/themes/$theme") | Out-Null
        Set-Content (Join-Path $cms "resources/themes/$theme/vite.config.js") "laravel({ buildDirectory: `"build/$theme`" })"
    }
    # A theme that is already built only needs the setting.
    $script:Calls.Clear()
    Invoke-Update -Yes -WebsiteTheme Official *> $null
    Assert ($script:Calls -contains "sql UPDATE website_settings SET value = 'official' WHERE ``key`` = 'theme'") "The theme was not set: $($script:Calls -join '; ')"
    Assert ($script:Calls -match 'artisan optimize:clear') 'The website still has the old theme in its cache'
    Assert (-not ($script:Calls -match 'npm|Service|emulator|website$|dump')) "The theme change did more than set the theme: $($script:Calls -join '; ')"
    Assert ((Get-SavedTheme) -ceq 'official') 'The theme was not saved'
    # The other themes are built first. The packages can be missing after a rollback, or incomplete after a killed run.
    $script:Calls.Clear()
    Invoke-Update -Yes -WebsiteTheme atom *> $null
    $order = foreach ($text in 'npm.cmd ci', 'npm.cmd run build:atom', 'UPDATE website_settings') { $script:Calls.FindIndex([Predicate[string]] { param($call) $call.Contains($text) }) }
    Assert ($order[0] -ge 0 -and $order[0] -lt $order[1] -and $order[1] -lt $order[2]) "Wrong order: $($script:Calls -join '; ')"
    # Complete packages are not installed again.
    $installed = Join-Path $cms 'node_modules/.package-lock.json'
    Set-Content $installed '{}'
    $script:Calls.Clear()
    Invoke-Update -Yes -WebsiteTheme atom *> $null
    Assert (($script:Calls -match 'npm.cmd run build:atom') -and -not ($script:Calls -match 'npm.cmd ci')) "Complete packages were installed again: $($script:Calls -join '; ')"
    # An older Atom CMS builds every theme over the one that visitors see, or lacks the theme. It stays as it is.
    Remove-Item $official, (Join-Path $cms 'resources/themes/official') -Recurse
    Set-Content (Join-Path $cms 'resources/themes/dusk/vite.config.js') 'laravel({})'
    $script:Calls.Clear()
    foreach ($theme in 'dusk', 'official') { Assert-Throws { Invoke-Update -Yes -WebsiteTheme $theme } '-UpdateCms' }
    Assert (-not ($script:Calls -match 'UPDATE|npm') -and (Get-SavedTheme) -eq 'atom') 'A theme that the website cannot build was switched on'
    Remove-Item $installed -Force
    Remove-Item (Join-Path $cms 'resources') -Recurse
    Set-Item function:Sql $sql
    $state.Theme = 'dusk'
    Save-State
    $script:Calls.Clear()

    # ---------------------------------------------------------------- switching an installed PHP hotel

    # A failed database update brings the PHP website back, database included.
    $script:MigrationFails = $true
    Assert-Throws { Invoke-Update -Yes -Rust } 'The migration failed'
    $script:MigrationFails = $false
    Assert ($script:Calls -contains 'restore database') 'A failed switch kept the changed database'
    Assert-Paused '^restore database$'
    Assert (-not (Test-Path (Join-Path $HotelRoot 'atom-rust'))) 'A failed switch left atom-rust behind'

    # A service that does not answer stops the switch.
    $script:NoAnswer = $true
    Assert-Throws { Invoke-Update -Yes -Rust } 'does not answer on port 8100'
    $script:NoAnswer = $false

    # A failure at the last step removes the services and the IIS rules, and Atom CMS gets its settings back.
    $script:PermissionsFail = $true
    $script:Calls.Clear()
    Assert-Throws { Invoke-Update -Yes -Rust } 'The permissions failed'
    Assert ((Get-Content $StateFile -Raw | ConvertFrom-Json).Backend -eq 'php') 'A failed switch saved the Rust website'
    Assert (-not (Test-Path (Join-Path $HotelRoot 'atom-rust')) -and -not (Test-Path (Join-Path $HotelRoot 'atom-nuxt'))) 'A failed switch left the Rust website behind'
    Assert ($script:Services.Count -eq 0) "A failed switch left services: $($script:Services.Keys -join ', ')"
    Assert ($script:Rules.Count -eq 0) "A failed switch left IIS rules: $($script:Rules.Keys -join ', ')"
    Assert (((Get-Content $cmsEnv) -join "`n") -eq ($phpSettings -join "`n")) 'A failed switch changed the settings of Atom CMS'
    Assert (@($script:Calls -match 'artisan optimize$').Count -eq 2) 'The restored settings of Atom CMS were not cached again'
    Assert (Test-Path (Join-Path $cms 'public\build\dusk')) 'A failed switch removed the PHP website themes'

    # After a kill during the switch, the settings name the website that the hotel then has.
    $completeCode = (Get-Item function:Complete-Update).ScriptBlock
    foreach ($name in 'Save-State', 'Save-Versions') {
        $code = (Get-Item "function:$name").ScriptBlock
        Set-Item "function:$name" { throw 'killed' }
        function Complete-Update { }
        Assert-Throws { Invoke-Update -Yes -Rust } 'killed'
        Set-Item "function:$name" $code
        Set-Item function:Complete-Update $completeCode
        Assert-Throws { Invoke-Update -Yes } 'plusemu-update -Rollback'
        Invoke-Update -Yes -Rollback *> $null
        Assert ((Get-Content $StateFile -Raw | ConvertFrom-Json).Backend -eq 'php') "A kill in $name left the Rust website in the settings"
        Assert (-not (Test-Path (Join-Path $HotelRoot 'atom-rust'))) "A kill in $name left the Rust website"
        Assert (-not (Test-Path (Join-Path $StateDir 'update-record.json'))) 'The next run did not undo the switch'
    }

    # The switch.
    $script:Calls.Clear()
    function Update-ManagerServices { $script:Calls.Add('Update-ManagerServices') }
    Invoke-Update -Yes -Rust *> $null
    Assert ($script:Calls -contains 'Update-ManagerServices') 'Plus Manager did not get the Rust website services'
    Assert-Paused '^icacls\.exe .*atom-rust'
    $build = $script:Calls.FindIndex([Predicate[string]] { param($call) $call -match 'npm.cmd run build:housekeeping' })
    Assert ($build -ge 0 -and $build -lt $script:Calls.IndexOf('stop emulator')) "The hotel waited for the build: $($script:Calls -join '; ')"
    $saved = Get-Content $StateFile -Raw | ConvertFrom-Json
    Assert ($saved.Backend -eq 'rust') 'The switch did not save the Rust website'
    $versions = Get-Content $VersionsFile -Raw | ConvertFrom-Json
    Assert ($versions.AtomRust -eq 'v0.1.0' -and $versions.AtomNuxt -eq 'v0.1.0' -and $versions.EmulatorVersion -eq 'v1') "The versions after the switch: $($versions | ConvertTo-Json -Compress)"
    # Housekeeping only: Atom CMS keeps its own sessions and cache, and its own session cookie, so signing in there keeps the website session.
    foreach ($line in 'ATOM_MODE="headless"', 'ATOM_FRONTEND_URL="https://example.com"', 'ATOM_CORS_ORIGINS="https://example.com"', 'SESSION_DRIVER="database"', 'CACHE_STORE="database"',
                      'SESSION_COOKIE="atom_housekeeping_session"') {
        Assert (@(Get-Content $cmsEnv) -contains $line) "Atom CMS lacks $line"
    }
    Assert ($script:Calls -match 'npm.cmd run build:housekeeping') 'Housekeeping was not built'
    Assert (-not (Test-Path (Join-Path $cms 'public\build')) -and -not (Test-Path (Join-Path $cms 'node_modules'))) 'The PHP website themes stay'

    # atom-rust shares the key and the database, keeps sessions in files and its cache in memory.
    $expected = @('APP_ENV="production"', 'APP_KEY="base64:c2VjcmV0"', 'APP_LOCALE="de"', 'DATABASE_URL="mariadb://hotel:p%40ss%2Fword@127.0.0.1:3306/plus"',
                  'SERVER_HOST="127.0.0.1"', 'SERVER_PORT="8100"', 'SESSION_DRIVER="file"', 'CACHE_STORE="memory"', 'SESSION_SECURE_COOKIE="true"',
                  'ATOM_FRONTEND_URL="https://example.com"', 'NITRO_CLIENT_PATH="https://example.com/client"', 'AIR_CLIENT_ENABLED="true"',
                  'AVATAR_IMAGER_URL="/avatars"', 'MAIL_MAILER=log')
    foreach ($line in $expected) { Assert (@(Get-Content $rustEnv) -contains $line) "atom-rust's .env lacks $line" }
    # IIS connects from 127.0.0.1 and passes the visitor's address after Cloudflare's, as Atom CMS reads it.
    Assert (@(Get-Content $rustEnv) -contains 'TRUSTED_PROXIES="127.0.0.1,173.245.48.0/20,2400:cb00::/32"') 'atom-rust does not trust IIS and Cloudflare'
    Assert ($script:Calls -match "icacls.exe .*atom-rust.\.env /inheritance:r") 'Every user can read atom-rust''s .env'
    Assert (Test-Path (Join-Path $HotelRoot 'atom-rust/storage/framework/sessions')) 'atom-rust has no session folder'
    Assert ($script:Calls -match "icacls.exe .*atom-rust.storage /grant \*S-1-5-18:\(OI\)\(CI\)M") 'The service cannot write atom-rust''s storage'

    # Both services start with Windows, and Atom Nuxt waits for atom-rust, which waits for the database.
    Assert ($script:Services.AtomRust.StartType -eq 'Automatic' -and $script:Services.AtomNuxt.StartType -eq 'Automatic') 'A service does not start with Windows'
    Assert ($script:Services.AtomRust.Status -eq 'Running' -and $script:Services.AtomNuxt.Status -eq 'Running') 'A service does not run'
    Assert ($script:Calls -match 'sc.exe config AtomRust start= auto depend= MariaDB') 'atom-rust does not wait for MariaDB'
    Assert ($script:Calls -match 'sc.exe config AtomNuxt start= auto depend= AtomRust') 'Atom Nuxt does not wait for atom-rust'
    $nuxtEnv = Get-Content (Join-Path $HotelRoot 'atom-services/nuxt.env')
    Assert (($nuxtEnv -join ';') -eq 'HOST=127.0.0.1;PORT=3100;NUXT_BACKEND_URL=http://127.0.0.1:8100;NODE_ENV=production') "Atom Nuxt's settings: $nuxtEnv"

    # A second -Rust has nothing to do, and a rollback cannot take the website back to PHP.
    $script:Calls.Clear()
    Invoke-Update -Yes -Rust *> $null
    Assert (-not ($script:Calls -match 'atom-rust.exe')) 'A second -Rust installed the Rust website again'
    Assert-Throws { Invoke-Update -Yes -Rollback } 'cannot take the website back to PHP'

    # ---------------------------------------------------------------- the routes

    # Every hotel route stays in front of the website; the AIR client turned on later too.
    $script:Rules.Clear()
    foreach ($name in 'PlusEMU websocket', 'PlusEMU endpoints') { $script:Rules[$name] = @{ Conditions = @() } }
    $script:Rules['PlusEMU websocket']['match url'] = '^ws$'; $script:Rules['PlusEMU websocket']['action url'] = 'http://127.0.0.1:2096/'
    $script:Rules['PlusEMU endpoints']['match url'] = '^api/(gamedata/furnidata|badges/leaderboard)$'; $script:Rules['PlusEMU endpoints']['action url'] = 'http://127.0.0.1:8080/api/{R:1}'
    Set-RustIisRules
    Set-AirServer *> $null
    New-Item -ItemType Directory -Force -Path (Join-Path $cms 'public\assets\images\generated-logos') | Out-Null
    Set-Content (Join-Path $cms 'public\assets\images\generated-logos\hotel.png') 'logo'
    $routes = [ordered]@{
        '/' = 'http://127.0.0.1:3100/'; '/login' = 'http://127.0.0.1:3100/login'; '/community/staff' = 'http://127.0.0.1:3100/community/staff'
        '/api/user' = 'http://127.0.0.1:8100/api/user'; '/install/setup' = 'http://127.0.0.1:8100/install/setup'; '/api' = 'http://127.0.0.1:8100/api'
        '/api/gamedata/furnidata' = 'http://127.0.0.1:8080/api/gamedata/furnidata'; '/ws' = 'http://127.0.0.1:2096/'
        '/api/client/air.json' = 'http://127.0.0.1:8080/api/client/air.json'
        '/housekeeping' = 'IIS site'; '/housekeeping/users/1/edit' = 'IIS site'; '/livewire/update' = 'IIS site'; '/livewire-3f2a9c1b/upload-file' = 'IIS site'
        # Atom CMS's own files first, then Atom Nuxt's images.
        '/assets/images/generated-logos/hotel.png' = 'IIS site'; '/assets/images/logo.png' = 'http://127.0.0.1:3100/assets/images/logo.png'
        '/assets/images/atom/icons/camera.png' = 'http://127.0.0.1:3100/assets/images/atom/icons/camera.png'; '/storage/photo.png' = 'IIS site'; '/build-housekeeping/app.css' = 'IIS site'; '/vendor/x.js' = 'IIS site'
        '/css/filament/app.css' = 'IIS site'; '/js/filament/app.js' = 'IIS site'; '/fonts/filament/inter.woff2' = 'IIS site'; '/_nuxt/entry.js' = 'IIS site'
        '/client/index.html' = 'IIS site'; '/hotel-files/gamedata/x.xml' = 'IIS site'; '/camera/1.png' = 'IIS site'
        '/housekeepingx' = 'http://127.0.0.1:3100/housekeepingx'; '/apis' = 'http://127.0.0.1:3100/apis'
    }
    foreach ($path in $routes.Keys) {
        $route = Get-Route $path
        Assert ($route -eq $routes[$path]) "$path goes to $route, not $($routes[$path])"
    }
    Assert ((Get-Route '/' 'other.example') -eq 'IIS site') 'Another host name reaches Nuxt'
    Assert ($script:Rules['PlusEMU atom-rust']['HTTP_X_FORWARDED_PROTO'] -eq 'https') 'atom-rust does not hear that the visitor used HTTPS'
    # Nuxt's hashed bundles come from disk with a year's cache.
    Assert ($script:Site["Hotel/_nuxt system.webServer/staticContent/clientCache cacheControlMaxAge"] -eq '365.00:00:00') 'The Nuxt bundles have no long cache'
    Assert ($script:Site["Hotel/_nuxt system.webServer/staticContent/clientCache cacheControlCustom"] -eq 'public, immutable') 'The Nuxt bundles are not immutable'

    # ---------------------------------------------------------------- updating a Rust hotel

    function Assert-AllRun {
        $services = @($script:EmulatorService) + @($script:Services.Values)
        Assert (@($services | Where-Object { $_.Status -ne 'Running' -or $_.StartType -ne 'Automatic' }).Count -eq 0) "Not every service runs: $($services | Out-String)"
        Assert ($script:SiteState -eq 'Started' -and $script:PoolState -eq 'Started') 'The website does not run'
        Assert (-not (Test-Path (Join-Path $StateDir 'update-record.json'))) 'The update left its record behind'
    }
    function Get-RustVersion { return Get-Content (Join-Path $HotelRoot 'atom-rust/atom-rust.exe') }
    function Get-NuxtVersion { return Get-Content (Join-Path $HotelRoot 'atom-nuxt/.output/server/index.mjs') }
    New-Releases 'v0.2.0'
    Set-EnvValue $rustEnv 'OWNER_SETTING' 'kept'
    Set-Content (Join-Path $HotelRoot 'atom-rust/storage/framework/sessions/visitor') 'session'
    # Visitors cannot use the new website while the database can still go back to the backup.
    function Wait-Emulator { $script:Calls.Add("emulator check with website $script:SiteState"); return -not $script:EmulatorFails }
    $script:EmulatorFails = $true
    $script:Calls.Clear()
    Assert-Throws { Invoke-Update -Yes } "The emulator didn't start"
    $script:EmulatorFails = $false
    Assert ((Get-RustVersion) -eq 'atom-rust v0.1.0' -and (Get-NuxtVersion) -eq 'nuxt v0.1.0') 'A failed update left the new website'
    Assert ($script:Calls -contains 'emulator check with website Stopped') "The website was open during the check: $($script:Calls -join '; ')"
    Assert ($script:Calls.IndexOf('start website') -gt $script:Calls.IndexOf('restore database')) "Visitors came in before the restore: $($script:Calls -join '; ')"
    # The previous emulator did not start either, so the next run starts it.
    $script:Latest[$AtomRustRepo] = 'v0.1.0'; $script:Latest[$AtomNuxtRepo] = 'v0.1.0'
    Invoke-Update -Yes *> $null
    Assert-AllRun
    # A website that does not start brings the previous one back.
    $script:Latest[$AtomRustRepo] = 'v0.2.0'; $script:Latest[$AtomNuxtRepo] = 'v0.2.0'
    $portAnswers = ${function:Test-PortAnswers}
    function Test-PortAnswers($Port) { return $Port -ne 3100 -or (Get-NuxtVersion) -ne 'nuxt v0.2.0' }
    $script:Calls.Clear()
    Assert-Throws { Invoke-Update -Yes } 'does not answer on port 3100'
    Set-Item function:Test-PortAnswers $portAnswers
    Assert ((Get-RustVersion) -eq 'atom-rust v0.1.0' -and (Get-NuxtVersion) -eq 'nuxt v0.1.0') 'A failed update left the new website'
    Assert ($script:Calls.IndexOf('start website') -gt $script:Calls.IndexOf('restore database')) "Visitors came in before the restore: $($script:Calls -join '; ')"
    Assert-AllRun

    $script:Calls.Clear()
    Invoke-Update -Yes *> $null
    Assert ((Get-Content (Join-Path $HotelRoot 'atom-rust/atom-rust.exe')) -eq 'atom-rust v0.2.0') 'atom-rust was not updated'
    Assert ((Get-Content (Join-Path $HotelRoot 'atom-nuxt/.output/server/index.mjs')) -eq 'nuxt v0.2.0') 'Atom Nuxt was not updated'
    Assert (@(Get-Content $rustEnv) -contains 'OWNER_SETTING="kept"') 'The update lost a setting of the owner'
    Assert (Test-Path (Join-Path $HotelRoot 'atom-rust/storage/framework/sessions/visitor')) 'The update signed every visitor out'
    Assert ((Get-Content $VersionsFile -Raw | ConvertFrom-Json).AtomRust -eq 'v0.2.0') 'The update did not save the new version'
    Assert-Paused 'atom-rust\.exe migrate --force'
    Assert ($script:Services.AtomRust.Status -eq 'Running' -and $script:Services.AtomNuxt.Status -eq 'Running') 'The update did not start the services again'
    Assert-AllRun
    # Now the newest backup has the Rust website, so a rollback works.
    Invoke-Update -Yes -Rollback *> $null
    Assert ((Get-Content (Join-Path $HotelRoot 'atom-rust/atom-rust.exe')) -eq 'atom-rust v0.1.0') 'The rollback did not bring atom-rust back'
    Assert ($script:Services.AtomRust.Status -eq 'Running' -and $script:Services.AtomNuxt.Status -eq 'Running') 'The rollback did not start the services again'

    # Atom Nuxt has no database of its own, so its update stops nothing else. A website that the owner stopped stays stopped.
    Invoke-Update -Yes *> $null
    New-Releases 'v0.3.0'
    $script:Latest[$AtomRustRepo] = 'v0.2.0'
    Stop-Service AtomNuxt, AtomRust
    $script:Calls.Clear()
    Invoke-Update -Yes *> $null
    Assert ((Get-Content (Join-Path $HotelRoot 'atom-nuxt/.output/server/index.mjs')) -eq 'nuxt v0.3.0') 'Atom Nuxt was not updated'
    Assert ($script:Calls -notcontains 'stop emulator') 'An Atom Nuxt update stopped the emulator'
    Assert ($script:Services.AtomRust.Status -eq 'Stopped' -and $script:Services.AtomNuxt.Status -eq 'Stopped') 'The update started a website that the owner had stopped'
    # Each service keeps its own state, and atom-rust is left alone.
    foreach ($case in @(@('AtomRust', 'v0.4.0'), @('AtomNuxt', 'v0.5.0'))) {
        Start-Service AtomRust, AtomNuxt
        Stop-Service $case[0]
        New-Releases $case[1]
        $script:Latest[$AtomRustRepo] = 'v0.2.0'
        $script:Calls.Clear()
        Invoke-Update -Yes *> $null
        Assert ((Get-NuxtVersion) -eq "nuxt $($case[1])") 'Atom Nuxt was not updated'
        foreach ($name in 'AtomRust', 'AtomNuxt') { Assert (($script:Services[$name].Status -eq 'Stopped') -eq ($name -eq $case[0])) "$name did not keep its state when $($case[0]) was stopped" }
        Assert (-not ($script:Calls -match '^(Start|Stop)-Service AtomRust|emulator|website$')) "The update touched more than Atom Nuxt: $($script:Calls -join '; ')"
    }
    # Its backup has only Atom Nuxt, so a rollback changes and stops nothing else. A copy that the owner made stays.
    $owned = New-Item -ItemType Directory (Join-Path $HotelRoot 'atom-nuxt.old')
    $script:Calls.Clear()
    Invoke-Update -Yes -Rollback *> $null
    Assert ((Get-NuxtVersion) -eq 'nuxt v0.4.0' -and (Get-Content $VersionsFile -Raw | ConvertFrom-Json).AtomNuxt -eq 'v0.4.0') 'The rollback did not bring Atom Nuxt back'
    Assert (-not ($script:Calls -match 'Service AtomRust|emulator|website$|dump|restore database')) "The rollback touched more than Atom Nuxt: $($script:Calls -join '; ')"
    Invoke-Update -Yes *> $null
    Assert ((Get-NuxtVersion) -eq 'nuxt v0.5.0' -and (Test-Path $owned.FullName)) 'The update removed a folder of the owner'
    Remove-Item $owned.FullName -Recurse
    # When the new Atom Nuxt does not start, only that folder goes back.
    Start-Service AtomRust, AtomNuxt
    New-Releases 'v0.6.0'
    $script:Latest[$AtomRustRepo] = 'v0.2.0'
    function Test-PortAnswers($Port) { return $Port -ne 3100 -or (Get-NuxtVersion) -ne 'nuxt v0.6.0' }
    Set-Content (Join-Path $HotelRoot 'emulator/plugin-data') 'saved meanwhile'
    $script:Calls.Clear()
    Assert-Throws { Invoke-Update -Yes } 'does not answer on port 3100'
    Set-Item function:Test-PortAnswers $portAnswers
    Assert ((Get-NuxtVersion) -eq 'nuxt v0.5.0') 'The previous Atom Nuxt did not come back'
    Assert (-not ($script:Calls -match '^(Start|Stop)-Service AtomRust|emulator|website$|restore database')) "The recovery touched more than Atom Nuxt: $($script:Calls -join '; ')"
    Assert-AllRun
    # It stays stopped after a failed update too.
    Stop-Service AtomNuxt
    $script:PermissionsFail = $true
    Assert-Throws { Invoke-Update -Yes } 'The permissions failed'
    Assert ((Get-NuxtVersion) -eq 'nuxt v0.5.0' -and $script:Services.AtomNuxt.Status -eq 'Stopped') 'The recovery started Atom Nuxt or kept the new version'
    Start-Service AtomNuxt
    Invoke-Update -Yes *> $null
    Assert-AllRun

    # ---------------------------------------------------------------- the website theme of a Rust hotel

    function New-ThemeRelease($Tag, $Theme) {
        $nuxt = Join-Path $testDir "build-nuxt-$Tag-$Theme"
        New-Item -ItemType Directory -Force -Path (Join-Path $nuxt '.output/server') | Out-Null
        Set-Content (Join-Path $nuxt '.output/server/index.mjs') "nuxt $Tag $Theme"
        & tar -czf (Join-Path $Releases "$Tag-atom-nuxt-$Theme.tar.gz") -C $nuxt .output
    }
    foreach ($theme in 'atom', 'dusk', 'official') { New-ThemeRelease 'v0.6.0' $theme }
    # Only the pages change, in the installed version. A newer release waits for the next update.
    New-Releases 'v0.7.0'
    New-ThemeRelease 'v0.7.0' 'official'
    $script:Latest[$AtomRustRepo] = 'v0.2.0'
    $script:Calls.Clear()
    Invoke-Update -Yes -WebsiteTheme official *> $null
    Assert ((Get-NuxtVersion) -eq 'nuxt v0.6.0 official' -and (Get-SavedTheme) -eq 'official') "The theme did not change: $(Get-NuxtVersion)"
    Assert ((Get-Content $VersionsFile -Raw | ConvertFrom-Json).AtomNuxt -eq 'v0.6.0') 'The theme change changed the version'
    Assert (-not ($script:Calls -match 'Service AtomRust|emulator|website$|dump|restore database')) "The theme change touched more than Atom Nuxt: $($script:Calls -join '; ')"
    Assert-AllRun
    # A rollback brings the pages and the saved theme back, so the next update does not change the theme again.
    Invoke-Update -Yes -Rollback *> $null
    Assert ((Get-NuxtVersion) -eq 'nuxt v0.6.0' -and (Get-SavedTheme) -eq 'dusk') 'The rollback did not bring the theme back'
    Invoke-Update -Yes -Rollback *> $null
    Assert ((Get-NuxtVersion) -eq 'nuxt v0.6.0 official' -and (Get-SavedTheme) -eq 'official') 'The second rollback did not undo the first'
    # When the pages do not start, the previous theme comes back.
    function Test-PortAnswers($Port) { return $Port -ne 3100 -or (Get-NuxtVersion) -ne 'nuxt v0.6.0 atom' }
    Assert-Throws { Invoke-Update -Yes -WebsiteTheme atom } 'does not answer on port 3100'
    Set-Item function:Test-PortAnswers $portAnswers
    Assert ((Get-NuxtVersion) -eq 'nuxt v0.6.0 official' -and (Get-SavedTheme) -eq 'official') 'The previous theme did not come back'
    Assert-AllRun
    Invoke-Update -Yes *> $null
    Assert ((Get-NuxtVersion) -eq 'nuxt v0.7.0 official') 'The update did not keep the theme'
    # A website that the owner stopped stays stopped.
    New-ThemeRelease 'v0.7.0' 'dusk'
    Stop-Service AtomNuxt
    Invoke-Update -Yes -WebsiteTheme dusk *> $null
    Assert ((Get-NuxtVersion) -eq 'nuxt v0.7.0 dusk' -and $script:Services.AtomNuxt.Status -eq 'Stopped') 'The theme change started a website that the owner had stopped'
    Start-Service AtomNuxt
    Assert-AllRun

    # An update of atom-rust keeps the language that the owner gave the website. A new atom-rust takes over the language of Atom CMS.
    Set-EnvValue $rustEnv 'APP_LOCALE' 'it'
    Write-AtomRustEnv (Join-Path $HotelRoot 'atom-rust')
    Assert ((Get-EnvValue $rustEnv 'APP_LOCALE') -eq 'it') 'The update changed the language of the website'
    $newRust = Join-Path $testDir 'new-rust'
    New-Item -ItemType Directory $newRust | Out-Null
    Copy-Item (Join-Path $testDir 'build-rust-v0.1.0/.env.example') $newRust
    Set-EnvValue $cmsEnv 'APP_LOCALE' 'nl'
    Write-AtomRustEnv $newRust
    Assert ((Get-EnvValue (Join-Path $newRust '.env') 'APP_LOCALE') -eq 'nl') 'A new atom-rust did not take over the language of Atom CMS'

    # ---------------------------------------------------------------- website settings on a Rust hotel

    # The AIR client and the language change atom-rust too, which reads its settings again.
    foreach ($file in $cmsEnv, $rustEnv) { Set-EnvValue $file 'AIR_CLIENT_ENABLED' 'false' }
    $script:Calls.Clear()
    Set-AirCms
    $state.Language = 'fr'
    Set-LanguageWebsite
    $state.Language = 'de'
    foreach ($file in $cmsEnv, $rustEnv) {
        foreach ($line in 'AIR_CLIENT_ENABLED="true"', 'APP_LOCALE="fr"') { Assert (@(Get-Content $file) -contains $line) "$file lacks $line" }
    }
    Assert (@($script:Calls -match '^Start-Service AtomRust').Count -eq 2) 'atom-rust did not restart with its new settings'

    # ---------------------------------------------------------------- a new install

    # A rerun keeps the installed releases and writes the hotel's settings again.
    $script:Calls.Clear()
    Set-EnvValue $rustEnv 'SESSION_DRIVER' 'redis'
    Install-RustWebsite *> $null
    Assert ((Get-Content (Join-Path $HotelRoot 'atom-rust/atom-rust.exe')) -eq 'atom-rust v0.2.0') 'A rerun replaced the installed atom-rust'
    Assert (@(Get-Content $rustEnv) -contains 'SESSION_DRIVER="file"') 'A rerun did not write the settings again'
    # A new install gets the newest releases and starts them.
    $script:Latest[$AtomNuxtRepo] = 'v0.2.0'
    Remove-Item (Join-Path $HotelRoot 'atom-rust'), (Join-Path $HotelRoot 'atom-nuxt'), (Join-Path $HotelRoot 'source') -Recurse -Force
    $script:Services.Clear()
    $script:Calls.Clear()
    Install-RustWebsite *> $null
    Assert ((Get-Content (Join-Path $HotelRoot 'atom-nuxt/.output/server/index.mjs')) -eq 'nuxt v0.2.0') 'A new install did not get the newest Atom Nuxt'
    Assert ($script:Services.AtomRust.Status -eq 'Running' -and $script:Services.AtomNuxt.Status -eq 'Running') 'A new install did not start the services'
    # The owner gets the source code of both, at the installed releases, to change it.
    $source = Join-Path $HotelRoot 'source'
    foreach ($name in 'atom-rust', 'atom-nuxt') { Assert (Test-Path (Join-Path (Join-Path $source $name) '.git')) "The $name source code is missing" }
    Assert (@($script:Calls -match '^git clone -q --branch v0\.2\.0 https://github\.com/atom-projects/atom-rust\.git ').Count -eq 1) "The atom-rust source is not the installed release: $($script:Calls -match '^git')"
    Assert (@($script:Calls -match '^git clone -q --branch v0\.2\.0 https://github\.com/atom-projects/atom-nuxt\.git ').Count -eq 1) "The Atom Nuxt source is not the installed release: $($script:Calls -match '^git')"
    Assert (-not (Test-Path (Join-Path $source 'atom-rust.new'))) 'A partial source download stayed'
    # A rerun keeps the owner's source code as it is.
    Set-Content (Join-Path $source 'atom-rust/mine') 'my change'
    $script:Calls.Clear()
    Install-RustWebsite *> $null
    Assert (Test-Path (Join-Path $source 'atom-rust/mine')) "A rerun changed the owner's source code"
    Assert (@($script:Calls -match '^git').Count -eq 0) 'A rerun downloaded the source code again'
    # Without the source code the hotel still works; the owner gets the command to download it.
    Remove-Item $source -Recurse -Force
    $script:CloneFails = $true
    $output = Install-RustWebsite 6>&1 | Out-String -Width 4096
    $script:CloneFails = $false
    Assert (-not (Test-Path (Join-Path $source 'atom-rust'))) 'A failed download left a source folder'
    Assert ($output.Contains('git clone --branch v0.2.0 https://github.com/atom-projects/atom-rust.git')) "The owner did not get the download command: $output"

    # A rerun of the installer after a killed update first starts the hotel again.
    $script:Work = $null
    New-Record
    Suspend-Hotel
    $script:Record = $null
    function Read-Answers { Assert-AllRun; throw 'far enough' }
    Assert-Throws { Install-Hotel 'token' } 'far enough'
    Assert-AllRun

    # ---------------------------------------------------------------- the guide and the health check

    Assert ((Get-StartAllCommand) -eq 'Start-Service MariaDB, W3SVC, PlusEMU, AtomRust, AtomNuxt') "The start command: $(Get-StartAllCommand)"
    $names = @(Get-HealthChecks | ForEach-Object { $_.Name })
    Assert ($names -contains 'AtomRust' -and $names -contains 'AtomNuxt') 'The health check skips the Rust website'
    $state.Backend = 'php'
    $names = @(Get-HealthChecks | ForEach-Object { $_.Name })
    Assert ($names -notcontains 'AtomRust' -and $names -notcontains 'AtomNuxt') 'The health check looks for the Rust website on a PHP hotel'
    New-Item -ItemType Directory -Force -Path (Join-Path $HotelRoot 'camera-service') | Out-Null
    Assert ((Get-StartAllCommand) -eq 'Start-Service MariaDB, W3SVC, PlusEMU, PlusEMUCamera') "The start command of a PHP hotel with the camera: $(Get-StartAllCommand)"

    Write-Host 'PowerShell Rust website checks passed'
} finally {
    Remove-Item $testDir -Recurse -Force
}
