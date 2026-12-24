# PlusEMU hotel installer for Windows Server 2019/2022/2025 (IIS).
#
#   Open PowerShell as Administrator and run:
#   irm https://raw.githubusercontent.com/plus-emulator/plusemu-installer/main/install.ps1 | iex
#
# To try the hotel on your own Windows 10/11 PC only, at http://localhost: .\install.ps1 -Local
# (or $env:PLUSEMU_LOCAL = '1'). A local install asks no domain and leaves the PC's own settings alone.
#
# Installs and wires together: PlusEMU (emulator, as a Windows service) and Volt
# (client) from their latest GitHub releases, Atom CMS (website), MariaDB, PHP,
# IIS and the hotel files. Everything is self-hosted on this server; Cloudflare
# sits in front. Safe to run again: settings are reused and finished steps are kept.
#
# Unattended runs can preset the answers: PLUSEMU_DOMAIN, PLUSEMU_WS_URL,
# PLUSEMU_HOTEL_NAME, PLUSEMU_ADMIN_USER, PLUSEMU_ADMIN_EMAIL, PLUSEMU_YES=1.
# PLUSEMU_GUIDE_MODE=simple|advanced selects the final instructions only.
# PLUSEMU_CLOUDFLARE_TOKEN sets up Cloudflare with that API token; it is never saved.
# PLUSEMU_DISCORD_WEBHOOK sends health alerts to that Discord webhook ("off" turns them off).
#
# Update an installed hotel (PlusEMU, the Volt client and the hotel files) later with:
#   plusemu-update [-Check] [-Yes] [-UpdateCms] [-Assets] [-Rollback]
# or, when that command is missing, with the installer itself:
#   & ([scriptblock]::Create((irm https://raw.githubusercontent.com/plus-emulator/plusemu-installer/main/install.ps1))) -Update
# -WithAssets is accepted for older instructions and ignored: the hotel files are always part of an update.
# To add Plus Manager later: plusemu-update -InstallManager
# Update Plus Manager to its newest release: plusemu-update -UpdateManager
# Atom CMS updates only with: plusemu-update -UpdateCms
# PLUSEMU_MANAGER=1 installs it during hotel setup. Use 0 to skip it.
# Choose local or Cloudflare R2 backups on an installed hotel: plusemu-update -SetupBackups
# Set up the camera on a hotel that is already installed: plusemu-update -InstallCamera
# -WithAir (or PLUSEMU_AIR=1) sets up the Habbo AIR client for players who use HabboCustomLauncher. Updates keep it on.
# Turn it on for a hotel that is already installed: plusemu-update -WithAir
# -Language <code> (or PLUSEMU_LANGUAGE) shows the client texts, furniture names and website in that language:
# en, de, nl, fr, es, it, fi, tr or br. Updates keep it. On an installed hotel: plusemu-update -Language de
# PLUSEMU_CLIENT_THEMES=all|standard,liquid-glass,cyberpunk picks the client looks without the question: "standard" is
# the built-in look, the others are themes. At least one look stays on. Updates keep the choice and turn new themes on.
# Choose again on an installed hotel: plusemu-update -Themes
# -Rust (or PLUSEMU_BACKEND=rust) makes the website with Atom Nuxt and atom-rust instead of Atom CMS. Atom CMS stays
# for housekeeping only. Switch an installed hotel with: plusemu-update -Rust. There is no way back to PHP.
# Change the website theme of an installed hotel: plusemu-update -WebsiteTheme atom|dusk|official

[CmdletBinding(PositionalBinding = $false)]
param([string]$GuideMode, [switch]$Local, [switch]$Update, [switch]$Check, [switch]$Yes, [switch]$Rollback, [switch]$Assets, [switch]$WithAssets, [switch]$InstallManager, [switch]$UpdateManager, [switch]$UpdateCms, [switch]$InstallCamera, [switch]$WithAir, [string]$Language, [switch]$Themes, [string]$WebsiteTheme, [switch]$Rust, [switch]$SetupBackups, [Parameter(ValueFromRemainingArguments = $true)][string[]]$OtherOptions)

# Options written as on Linux work too: --website-theme official is -WebsiteTheme official.
$textOptions = 'GuideMode', 'Language', 'WebsiteTheme'
$switchOptions = 'Local', 'Update', 'Check', 'Yes', 'Rollback', 'Assets', 'WithAssets', 'InstallManager', 'UpdateManager', 'UpdateCms', 'InstallCamera', 'WithAir', 'Themes', 'Rust', 'SetupBackups'
$others = @($OtherOptions | Where-Object { $null -ne $_ })
for ($index = 0; $index -lt $others.Count; $index++) {
    $name, $value = $others[$index] -split '=', 2
    $option = if ($name -match '^--[a-z]') { $name -replace '-', '' }
    if ($option -and $option -in $textOptions) {
        if ($null -eq $value) { $index++; $value = if ($index -lt $others.Count) { $others[$index] } else { '' } }
        Set-Variable $option $value
        $PSBoundParameters[$option] = $value
    } elseif ($option -and $option -in $switchOptions -and $null -eq $value) {
        Set-Variable $option ([switch]$true)
        $PSBoundParameters[$option] = [switch]$true
    } else {
        throw "Unknown option: $($others[$index]). Write options like this: plusemu-update -WebsiteTheme official"
    }
}
# The update keeps its own $updateCms, and PowerShell names ignore case.
$CmsRequested = [bool]$UpdateCms
if ($PSBoundParameters.ContainsKey('Language') -and (-not $Language -or $Language.StartsWith('-'))) {
    throw 'Give -Language a language code, for example -Language de.'
}
if ($PSBoundParameters.ContainsKey('WebsiteTheme') -and $WebsiteTheme -notin 'atom', 'dusk', 'official') {
    throw 'Give -WebsiteTheme one of the themes atom, dusk or official, for example -WebsiteTheme official.'
}
if (-not $Update -and ($Check -or $Assets -or $Rollback -or $Themes -or $WebsiteTheme -or $Yes -or $WithAssets -or $UpdateCms)) {
    throw 'Use these update options with plusemu-update or run install.ps1 -Update.'
}
if ($Update -or $InstallManager -or $UpdateManager -or $InstallCamera -or $SetupBackups) {
    if ($Local -or $GuideMode) { throw 'Use -Local and -GuideMode only when installing the hotel.' }
    $actions = @($InstallManager, $UpdateManager, $InstallCamera, $SetupBackups, $Rollback, $Assets, $Rust, $WithAir, $Themes, $WebsiteTheme, $Language | Where-Object { $_ })
    if ($actions.Count -gt 1) { throw 'Run each hotel action separately.' }
    if ($Check -and $actions.Count -and -not $Assets) { throw 'Use -Check alone or with -Assets.' }
}

function Get-Setting($Name, $Default) {
    $value = [Environment]::GetEnvironmentVariable($Name)
    if ($value) { return $value } else { return $Default }
}

function Resolve-GuideMode($SavedMode = 'simple') {
    $choice = if ($GuideMode) { $GuideMode } else { Get-Setting 'PLUSEMU_GUIDE_MODE' $SavedMode }
    if (-not $choice) { $choice = 'simple' }
    if ($choice -notin 'simple', 'advanced') {
        throw 'Guide mode must be simple or advanced (this selects instructions only).'
    }
    return $choice.ToLowerInvariant()
}

$null = Resolve-GuideMode

$InstallerRepo   = Get-Setting 'INSTALLER_REPO' 'plus-emulator/plusemu-installer'
$InstallerRef    = Get-Setting 'INSTALLER_REF' 'main'
$AssetPackUrl    = Get-Setting 'ASSET_PACK_URL' 'https://github.com/plus-emulator/plusemu-installer/releases/download/hotel-files/hotel-files.tar.gz'
$EmulatorRepo    = 'plus-emulator/PlusEMU'
$ManagerRepo     = 'plus-emulator/plus-manager'
$ClientRepo      = 'plus-emulator/Volt'
$AtomRustRepo    = 'atom-projects/atom-rust'
$AtomNuxtRepo    = 'atom-projects/atom-nuxt'
# The IIS rules of the Rust website, in their order.
$RustIisRules    = 'PlusEMU Atom CMS', 'PlusEMU atom-rust', 'PlusEMU Atom Nuxt'
# Set to install a build from another place instead of the latest release (recorded as version "custom").
$EmulatorUrl     = Get-Setting 'EMULATOR_URL' ''
$ClientUrl       = Get-Setting 'CLIENT_URL' ''
$AtomRepo        = Get-Setting 'ATOM_REPO' 'https://github.com/atom-projects/atom-cms.git'
# "auto" picks the newest Atom CMS release, or $AtomCmsPin for an older emulator (see Get-AtomCmsRef).
$AtomRef         = Get-Setting 'ATOM_REF' 'auto'
$AtomCmsRepo     = 'atom-projects/atom-cms'
$AtomCmsPin      = 'e9918ed69d4f255511623d69a47e9b2f8e200a28'

$HotelRoot  = 'C:\Hotel'
$StateDir   = 'C:\ProgramData\PlusEMU'
$StateFile  = "$StateDir\hotel.json"
$VersionsFile  = Join-Path $StateDir 'versions.json'
$BackupRoot    = Join-Path $StateDir 'backups'
$UpdateCommand = Join-Path $StateDir 'plusemu-update.ps1'
$CleanupScript = Join-Path $StateDir 'plusemu-cleanup.ps1'
$NightlyRoot   = Join-Path $BackupRoot 'nightly'
$BackupScript  = Join-Path $StateDir 'plusemu-backup.ps1'
$ManagerHelper = 'PlusManagerSystem'
$ManagerHelperPipe = '\\.\pipe\plus-manager-system'
$BackupLog     = Join-Path $StateDir 'backup.log'
$KeepNightly   = 7
$BackupLockWait = 3600
$CloudflareScript = Join-Path $StateDir 'plusemu-cloudflare-ips.ps1'
$CloudflareLog  = Join-Path $StateDir 'cloudflare-ips.log'
$HealthScript   = Join-Path $StateDir 'plusemu-health.ps1'
$HealthLog      = Join-Path $StateDir 'health.log'
$HealthState    = Join-Path $StateDir 'health.json'
$CloudflareApi  = 'https://api.cloudflare.com/client/v4'
$OriginCaRootUrl = 'https://developers.cloudflare.com/ssl/static/origin_ca_rsa_root.pem'
$UpdateLog     = Join-Path $StateDir 'update.log'
$LockFile      = Join-Path $StateDir 'update.lock'
$KeepBackups   = 3
$Downloads  = Join-Path $env:TEMP 'plusemu-downloads'
$script:Log        = "$StateDir\install.log"
$PhpDir     = 'C:\PHP'
$NodeMajor  = 22
$MariaDbSeries = '11.4'
# The patched AIR client and Habbo's AIR texts, published by tools/patch-air-client.py.
$AirManifestUrl = Get-Setting 'AIR_MANIFEST_URL' 'https://assets.plusemu.dev/air/latest.json'
# The language packs (<code>.json manifests), published by tools/language-pack.py. English is the stock hotel files.
$LanguageManifestUrl = Get-Setting 'LANGUAGE_MANIFEST_URL' 'https://assets.plusemu.dev/language'
# The AIR client's game port: the emulator's Flash listener, open to every address.
$AirPort = 30000
$script:ManagerLoginUrl = ''
$script:TotalSteps = 13
$script:Step = 0

# `irm | iex` runs in the user's own session, so these are restored at the end.
$SessionPreferences = @{ ErrorAction = $ErrorActionPreference; Progress = $ProgressPreference }
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # Invoke-WebRequest is very slow with its progress bar
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# ---------------------------------------------------------------- output

# While a step runs, a line under it shows a spinner and the time the step takes, so a long step never looks frozen.
# It runs only in a console window, and pauses for questions and download progress bars.
$script:Activity = $null

# Starts the line, or shows it again, counting from now. Prompts use -IfStarted so that questions before the first step stay plain.
function Resume-Activity([switch]$IfStarted) {
    if (-not $script:Activity) {
        if ($IfStarted) { return }
        try { if ($Host.Name -ne 'ConsoleHost' -or [Console]::IsOutputRedirected) { return } } catch { return }
        $shared = [hashtable]::Synchronized(@{ Start = [DateTime]::UtcNow; Paused = $false; Running = $true; Drawn = $false; LineOpen = $false; Lock = New-Object Object })
        $shell = [powershell]::Create()
        $null = $shell.AddScript({
            param($shared)
            $frames = '|', '/', '-', '\'
            $i = 0
            while ($shared.Running) {
                [Threading.Monitor]::Enter($shared.Lock)
                try {
                    # Never draw inside a line that the installer is still writing.
                    if (-not $shared.Paused -and -not $shared.LineOpen) {
                        $elapsed = [DateTime]::UtcNow - $shared.Start
                        $hint = if ($elapsed.TotalSeconds -ge 60) { ' Still working. This step can take a few minutes.' } else { '' }
                        $text = '      {0} {1}m {2:00}s{3}' -f $frames[$i % 4], [int][Math]::Floor($elapsed.TotalMinutes), $elapsed.Seconds, $hint
                        $width = [Math]::Max(20, [Math]::Min(78, [Console]::BufferWidth - 1))
                        [Console]::Write("`r" + $text.PadRight($width).Substring(0, $width))
                        $shared.Drawn = $true
                    }
                } catch {
                } finally { [Threading.Monitor]::Exit($shared.Lock) }
                $i++
                Start-Sleep -Milliseconds 200
            }
        }).AddArgument($shared)
        $script:Activity = @{ Shared = $shared; Shell = $shell; Handle = $shell.BeginInvoke() }
    }
    $script:Activity.Shared.Start = [DateTime]::UtcNow
    $script:Activity.Shared.Paused = $false
}

# Removes the line. The caller holds the lock.
function Hide-ActivityLine($Shared) {
    if (-not $Shared.Drawn) { return }
    $width = [Math]::Max(20, [Math]::Min(78, [Console]::BufferWidth - 1))
    [Console]::Write("`r" + (' ' * $width) + "`r")
    $Shared.Drawn = $false
}

function Suspend-Activity {
    if (-not $script:Activity) { return }
    $shared = $script:Activity.Shared
    [Threading.Monitor]::Enter($shared.Lock)
    try {
        $shared.Paused = $true
        Hide-ActivityLine $shared
    } finally { [Threading.Monitor]::Exit($shared.Lock) }
}

function Stop-Activity {
    if (-not $script:Activity) { return }
    $activity = $script:Activity
    $script:Activity = $null
    $activity.Shared.Running = $false
    $null = $activity.Handle.AsyncWaitHandle.WaitOne(2000)
    Hide-ActivityLine $activity.Shared
    $activity.Shell.Dispose()
}

# Every message first removes the live line, so the two never mix.
function Write-Host {
    $activity = $script:Activity
    if (-not $activity) { Microsoft.PowerShell.Utility\Write-Host @args; return }
    [Threading.Monitor]::Enter($activity.Shared.Lock)
    try {
        Hide-ActivityLine $activity.Shared
        Microsoft.PowerShell.Utility\Write-Host @args
        $activity.Shared.LineOpen = $args -contains '-NoNewline'
    } finally { [Threading.Monitor]::Exit($activity.Shared.Lock) }
}

function Write-Log($Text) { Add-Content -Path $script:Log -Value $Text -Encoding UTF8 }
function Say($Text, $Color = 'Gray') { Write-Host $Text -ForegroundColor $Color; Write-Log $Text }
function Step($Text) {
    $script:Step++
    $count = [Math]::Min(20, [int][Math]::Floor(20 * $script:Step / $script:TotalSteps))
    $bar = ('#' * $count).PadRight(20, '-')
    Write-Host ''
    Write-Host "[$bar] [$script:Step/$script:TotalSteps] " -ForegroundColor Cyan -NoNewline
    Write-Host $Text -ForegroundColor White
    Write-Log "`n[$script:Step/$script:TotalSteps] $Text"
    Resume-Activity
}
function Ok($Text) { Say "      + $Text" 'Green' }

function Ask($Question, $Default) {
    if ((Get-Setting 'PLUSEMU_YES' '0') -eq '1') {   # unattended: take the default
        if (-not $Default) { throw "No answer for `"$Question`". Preset the PLUSEMU_* answers for an unattended run." }
        return $Default
    }
    $prompt = "  $Question"
    if ($Default) { $prompt += " [$Default]" }
    Suspend-Activity
    try { $answer = Read-Host $prompt } finally { Resume-Activity -IfStarted }
    if ($answer) { return $answer.Trim() } else { return $Default }
}

# Runs a program, sends its output to the log and stops the installer when it fails.
function Run {
    param([string]$Exe, [Parameter(ValueFromRemainingArguments = $true)][string[]]$Arguments)
    Write-Log "> $Exe $($Arguments -join ' ')"
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'   # native stderr is not an error by itself
    & $Exe @Arguments 2>&1 | ForEach-Object { Add-Content -Path $script:Log -Value "$_" -Encoding UTF8 }
    $code = $LASTEXITCODE
    $ErrorActionPreference = $previous
    if ($code -ne 0) { throw "'$Exe $($Arguments -join ' ')' failed with exit code $code" }
}

# Runs curl.exe and returns its exit code and standard output (for -w values).
function Invoke-Curl([string[]]$Arguments) {
    Write-Log "> curl.exe $($Arguments -join ' ')"
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'   # the progress bar is written to stderr
    $output = & curl.exe @Arguments
    $code = $LASTEXITCODE
    $ErrorActionPreference = $previous
    return @{ Code = $code; Output = (@($output) -join '') }
}

# Runs tar.exe, logs its output and returns its exit code.
function Invoke-Tar([string[]]$Arguments) {
    Write-Log "> tar.exe $($Arguments -join ' ')"
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    & tar.exe @Arguments 2>&1 | ForEach-Object { Add-Content -Path $script:Log -Value "$_" -Encoding UTF8 }
    $code = $LASTEXITCODE
    $ErrorActionPreference = $previous
    return $code
}

# Runs curl.exe for a download. In a console window it shows curl's progress bar instead of the live line.
function Invoke-Download([string[]]$Arguments) {
    if (-not $script:Activity) { return Invoke-Curl (@('-fsSL') + $Arguments) }
    Suspend-Activity
    try { return Invoke-Curl (@('-fL', '--progress-bar') + $Arguments) } finally { Resume-Activity -IfStarted }
}

function Download($Url, $File) {
    if ((Invoke-Download @('--retry', '3', '-o', $File, $Url)).Code -ne 0) { throw "Download failed: $Url" }
}

function Install-Msi($File, [string[]]$Properties = @()) {
    $arguments = @('/i', "`"$File`"", '/qn', '/norestart') + $Properties
    $process = Start-Process msiexec.exe -ArgumentList $arguments -Wait -PassThru
    if ($process.ExitCode -notin 0, 1638, 3010) { throw "Installing $File failed with exit code $($process.ExitCode)" }
}

function Update-Path {
    $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
    if ($script:LocalNode) { $env:Path = "$script:LocalNode;$env:Path" }
}

function Add-MachinePath($Dir) {
    $path = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    if (($path -split ';') -notcontains $Dir) { [Environment]::SetEnvironmentVariable('Path', "$path;$Dir", 'Machine') }
    Update-Path
}

function New-Secret($Length) {
    $chars = [char[]]'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789'
    $bytes = New-Object byte[] $Length
    [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    return -join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] })
}

# Atom requires at least 12 characters, mixed case, a number and a symbol.
# Keep the 16 random characters; database passwords remain alphanumeric.
function New-AdminPassword { return (New-Secret 16) + 'Aa1!' }

function Repair-AdminPassword {
    # Only called while CMS setup is incomplete; never rotate an installed login.
    $password = $state.AdminPassword
    if ($password.Length -lt 12 -or $password -cnotmatch '[A-Z]' -or
        $password -cnotmatch '[a-z]' -or $password -notmatch '[0-9]' -or
        $password -notmatch '[^a-zA-Z0-9\s]') {
        $state.AdminPassword = New-AdminPassword
        Save-State
        Say "  Replaced the saved admin password to meet Atom's requirements. Saved in $StateFile."
    }
}

function Write-Utf8($Path, $Text) { [IO.File]::WriteAllText($Path, $Text, (New-Object Text.UTF8Encoding $false)) }

# Replaces a file as a whole, so a kill or a full disk leaves the old one. It keeps the permissions of the old one.
function Write-WholeFile($Path, $Text, $Encoding = (New-Object Text.UTF8Encoding $false)) {
    [IO.File]::WriteAllText("$Path.new", $Text, $Encoding)
    $stream = [IO.File]::Open("$Path.new", 'Open', 'Write')
    try { $stream.Flush($true) } finally { $stream.Dispose() }
    if (Test-Path $Path) { [IO.File]::Replace("$Path.new", $Path, [NullString]::Value) } else { [IO.File]::Move("$Path.new", $Path) }
}

function Render($Template, $Output, $Values, $CertificateTemplate = $null) {
    $content = [IO.File]::ReadAllText($Template)
    $certificateSteps = if ($CertificateTemplate) { [IO.File]::ReadAllText($CertificateTemplate) } else { '' }
    $content = $content.Replace('{{CERTIFICATE_STEPS}}', $certificateSteps)
    foreach ($key in $Values.Keys) { $content = $content.Replace("{{$key}}", [string]$Values[$key]) }
    Write-Utf8 $Output $content
}

function Set-EnvValue($File, $Key, $Value) {
    $line = "$Key=`"$($Value.Replace('\', '\\').Replace('"', '\"'))`""
    $lines = [Collections.Generic.List[string]]([IO.File]::ReadAllLines($File))
    $index = $lines.FindIndex([Predicate[string]] { param($l) $l.StartsWith("$Key=") })
    if ($index -ge 0) { $lines[$index] = $line } else { $lines.Add($line) }
    [IO.File]::WriteAllLines($File, $lines, (New-Object Text.UTF8Encoding $false))
}

function Get-EnvValue($File, $Key) {
    $line = Get-Content $File | Where-Object { $_.StartsWith("$Key=") } | Select-Object -Last 1
    if (-not $line) { return '' }
    return $line.Substring($Key.Length + 1).Trim('"')
}

# A setting of Atom CMS, and of atom-rust on a Rust hotel. The caller caches Atom CMS's settings.
function Set-WebsiteSetting($Key, $Value) {
    Set-EnvValue (Join-Path (Join-Path $HotelRoot 'cms') '.env') $Key $Value
    $rustEnv = Join-Path (Join-Path $HotelRoot 'atom-rust') '.env'
    if (-not (Test-Path $rustEnv)) { return }
    Set-EnvValue $rustEnv $Key $Value
    # Atom Nuxt depends on atom-rust, so both stop.
    $running = @('AtomRust', 'AtomNuxt' | Where-Object { (Get-ServiceState $_) -eq 'Running' })
    if ('AtomRust' -in $running) {
        Stop-AtomServices
        Start-Service $running
    }
}

function Clone($Repo, $Ref, $Dir) {
    # Shallow checkout of exactly that branch or commit.
    if (-not (Test-Path "$Dir\.git")) {
        if (Test-Path $Dir) { Remove-Item $Dir -Recurse -Force }
        Run git init -q $Dir
        Run git -C $Dir remote add origin $Repo
    }
    Run git -C $Dir fetch --depth 1 origin $Ref
    Run git -C $Dir reset -q --hard FETCH_HEAD
}

function Find-MariaDb {
    return Get-ChildItem "$env:ProgramFiles\MariaDB*\bin\mariadb.exe" -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName
}

function Get-MariaDb {
    if (-not $script:MariaDb) { $script:MariaDb = Find-MariaDb }
    if (-not $script:MariaDb) { throw 'MariaDB was not found. Run the installer first.' }
    return $script:MariaDb
}

function Sql([string]$Query, [string]$Database = '') {
    # Local connections skip TLS: MariaDB 11.4 verifies the certificate it generated for itself, which expires.
    $arguments = @('-uroot', '--skip-ssl', '-N', '-e', $Query)
    if ($Database) { $arguments += $Database }
    $mariadb = Get-MariaDb
    $env:MYSQL_PWD = $state.DbRootPassword
    $ErrorActionPreference = 'Continue'   # native stderr is not an error by itself
    $result = & $mariadb @arguments 2>> $script:Log
    $code = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    Remove-Item Env:\MYSQL_PWD
    if ($code -ne 0) { throw "A database command failed (exit code $code). See $script:Log" }
    return $result
}

function Import-Database($File) {
    $env:MYSQL_PWD = $state.DbRootPassword
    & cmd.exe /c "`"$(Get-MariaDb)`" -uroot --skip-ssl plus < `"$File`" 2>> `"$script:Log`""
    $code = $LASTEXITCODE
    Remove-Item Env:\MYSQL_PWD
    if ($code -ne 0) { throw "Importing the database failed (exit code $code). See $script:Log" }
}

# The versions in a file, or nothing when it is missing or damaged.
function Read-VersionsFile($File) {
    if (-not (Test-Path $File)) { return }
    try { return Get-Content $File -Raw -Encoding UTF8 | ConvertFrom-Json } catch { Write-Log "$File cannot be read, so the installed versions count as unknown: $_" }
}

function Read-Versions {
    $script:Versions = [ordered]@{ EmulatorVersion = 'unknown'; ClientVersion = 'unknown'; AssetsVersion = 'unknown'; AtomRust = ''; AtomNuxt = ''; AtomCms = ''; AtomCmsCommit = '' }
    $saved = Read-VersionsFile $VersionsFile
    foreach ($name in @($script:Versions.Keys)) {
        if ($saved.$name) { $script:Versions[$name] = [string]$saved.$name }
    }
}

function Save-Versions {
    New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
    Write-WholeFile $VersionsFile ([pscustomobject]$script:Versions | ConvertTo-Json)
}

# The tag of the newest release, read from where the "latest" page redirects to.
function Get-ReleaseVersion($Repo, $CustomUrl) {
    if ($CustomUrl) { return 'custom' }
    $headers = Join-Path $Downloads 'latest.tmp'
    $result = Invoke-Curl @('-fsSI', '--retry', '3', '-o', $headers, '-w', '%{redirect_url}', "https://github.com/$Repo/releases/latest")
    Remove-Item $headers -ErrorAction SilentlyContinue
    $marker = '/releases/tag/'
    if ($result.Code -ne 0 -or $result.Output -notlike "*$marker*") { return $null }
    return $result.Output.Substring($result.Output.LastIndexOf($marker) + $marker.Length)
}

function Get-PublishedHash($SumsFile, $Asset) {
    foreach ($line in Get-Content $SumsFile) {
        if ($line -match '^([0-9A-Fa-f]{64})\s+\*?(.+)$' -and $Matches[2] -eq $Asset) { return $Matches[1] }
    }
    return $null
}

# Downloads $Base/$Asset and checks it against the SHA256SUMS next to it, when there is one.
# Returns $false when the asset is not there, and stops on a wrong checksum.
function Get-CheckedDownload($Base, $Asset, $File, [switch]$RequireHash) {
    if ((Invoke-Download @('--retry', '3', '-o', $File, "$Base/$Asset")).Code -ne 0) { return $false }
    $sums = "$File.sums"
    $status = (Invoke-Curl @('-sSL', '--retry', '3', '-o', $sums, '-w', '%{http_code}', "$Base/SHA256SUMS")).Output
    $expected = $null
    if ($status -eq '200') { $expected = Get-PublishedHash $sums $Asset }
    Remove-Item $sums -ErrorAction SilentlyContinue
    if ($status -eq '404' -and -not $RequireHash) { return $true }   # older releases publish no checksums
    if ($status -ne '200') { throw "Could not download the checksums for $Asset. Nothing was changed. Try again later." }
    if (-not $expected -or (Get-FileHash $File -Algorithm SHA256).Hash -ne $expected.ToUpper()) {
        throw "The download of $Asset does not match its published checksum. Nothing was changed. Try again later."
    }
    return $true
}

function Get-PackLocation {
    $cut = $AssetPackUrl.LastIndexOf('/')
    return @{ Base = $AssetPackUrl.Substring(0, $cut); Name = $AssetPackUrl.Substring($cut + 1) }
}

# The start of the hotel files pack's published checksum, "custom" when it has none, or $null when it cannot be read.
function Get-PackVersion {
    $pack = Get-PackLocation
    $sums = Join-Path $Downloads 'pack.sums'
    $status = (Invoke-Curl @('-sSL', '--retry', '3', '-o', $sums, '-w', '%{http_code}', "$($pack.Base)/SHA256SUMS")).Output
    $version = $null
    if ($status -eq '200') {
        $hash = Get-PublishedHash $sums $pack.Name
        if ($hash) { $version = $hash.Substring(0, 12).ToLower() }
    } elseif ($status -eq '404') {
        $version = 'custom'
    }
    Remove-Item $sums -ErrorAction SilentlyContinue
    return $version
}

function Expand-EmulatorRelease($Version, $Dir) {
    New-Item -ItemType Directory -Force -Path $Dir | Out-Null
    $file = Join-Path $Downloads 'plusemu.zip'
    if ($EmulatorUrl) {
        Download $EmulatorUrl $file
    } elseif (-not (Get-CheckedDownload "https://github.com/$EmulatorRepo/releases/download/$Version" 'plusemu-win-x64.zip' $file)) {
        throw "Could not download PlusEMU $Version. Nothing was changed. Try again later."
    }
    Expand-Archive $file $Dir -Force
    Remove-Item $file
    if (-not (Test-Path (Join-Path $Dir 'Plus Emulator.exe'))) { throw "The PlusEMU $Version download is incomplete. Nothing was changed. Try again later." }
    # The plugins folder belongs to the hotel owner, so a release never brings files into it.
    $plugins = Join-Path $Dir 'plugins'
    if (Test-Path $plugins) { Remove-Item $plugins -Recurse -Force }
    # Older releases ignore unknown arguments and would start the hotel.
    if (Test-Path (Join-Path $Dir 'check-runtime.cmd')) {
        try { Run (Join-Path $Dir 'Plus Emulator.exe') --check-runtime }
        catch { throw "PlusEMU $Version could not start. Check the installer log. The .NET 11 release needs an x86-64-v2 processor." }
    }
}

# Unpacks the client release into $Dir, and its theme folders into $ThemesDir.
function Expand-ClientRelease($Version, $Dir, $ThemesDir = $null) {
    New-Item -ItemType Directory -Force -Path $Dir | Out-Null
    $file = Join-Path $Downloads 'volt-client.zip'
    $base = "https://github.com/$ClientRepo/releases/download/$Version"
    if ($ClientUrl) {
        Download $ClientUrl $file
    } elseif (-not ((Get-CheckedDownload $base 'volt-client.zip' $file) -or (Get-CheckedDownload $base 'octane-client.zip' $file))) {
        # Client releases made before the Volt rename ship the same build as octane-client.zip.
        throw "Could not download Volt $Version. Nothing was changed. Try again later."
    }
    Expand-Archive $file $Dir -Force
    Remove-Item $file
    if (-not (Test-Path (Join-Path $Dir 'index.html'))) { throw "The Volt $Version download is incomplete. Nothing was changed. Try again later." }
    # The plugins and themes folders belong to the hotel owner, so a release never brings files into them.
    # The release's own themes wait apart; the owner picks which of them go into the themes folder.
    $releaseThemes = Join-Path $Dir 'themes'
    if ($ThemesDir -and (Test-Path $releaseThemes)) {
        if (Test-Path $ThemesDir) { Remove-Item $ThemesDir -Recurse -Force }
        Move-Item $releaseThemes $ThemesDir
        $ids = @(Get-ClientThemeIds $ThemesDir)
        Get-ChildItem -LiteralPath $ThemesDir -Force | Where-Object { $ids -cnotcontains $_.Name } | Remove-Item -Recurse -Force
    }
    foreach ($folder in 'plugins', 'themes') {
        $path = Join-Path $Dir $folder
        if (Test-Path $path) { Remove-Item $path -Recurse -Force }
    }
}

# ---------------------------------------------------------------- client themes
# A Volt release ships theme folders. The installed release keeps them in client-themes, outside the web root,
# and the owner picks which of them go into client\themes. The looks players may pick are the standard look of Volt
# (id "standard", built in, so it has no folder) and the picked themes; at least one stays on.
# The state file keeps the looks turned off, so new themes arrive on.

# The theme folders in $Dir with an id that Volt accepts, sorted.
function Get-ClientThemeIds($Dir) {
    if (-not $Dir -or -not (Test-Path -LiteralPath $Dir)) { return }
    $ids = [string[]]@(Get-ChildItem -LiteralPath $Dir -Directory | Where-Object {
        $_.Name -cmatch '^[a-z][a-z0-9]*(-[a-z0-9]+)*$' -and $_.Name.Length -ge 3 -and $_.Name.Length -le 24 -and $_.Name -cne 'standard' -and (Test-Path -LiteralPath (Join-Path $_.FullName 'theme.json'))
    } | ForEach-Object Name)
    [Array]::Sort($ids, [StringComparer]::Ordinal)
    return $ids
}

# The name in theme.json, or the id. The standard look is "Standard", as players see it.
function Get-ClientThemeName($Folder) {
    if ((Split-Path $Folder -Leaf) -ceq 'standard') { return 'Standard' }
    try { $name = (Get-Content -LiteralPath (Join-Path $Folder 'theme.json') -Raw -Encoding UTF8 | ConvertFrom-Json).name } catch { $name = $null }
    if ($name -is [string] -and $name.Trim()) { return $name -replace '\p{Cc}', '' }
    return Split-Path $Folder -Leaf
}

function Get-ClientThemesOff {
    if (-not $state.PSObject.Properties['ClientThemesOff']) { return }
    return @("$($state.ClientThemesOff)" -split ',' | Where-Object { $_ })
}

function Test-ClientThemeOn($Id) { return @(Get-ClientThemesOff) -cnotcontains $Id }

# The looks that all, none, or numbers and ids name. $null for any other answer.
function Resolve-ClientThemes($Answer, [string[]]$Ids) {
    $text = "$Answer".ToLowerInvariant()
    $compact = $text -replace '\s', ''
    if ($compact -eq 'all') { return , [string[]]$Ids }
    if ($compact -eq 'none') { return , [string[]]@() }
    if ($compact -cnotmatch '^[a-z0-9,-]+$') { return $null }
    $named = @{}
    foreach ($word in ($text -split '[\s,]+' | Where-Object { $_ })) {
        if ($word -match '^\d+$') {
            if ($word.Length -gt 4 -or [int]$word -lt 1 -or [int]$word -gt $Ids.Count) { return $null }
            $word = $Ids[[int]$word - 1]
        }
        if ($Ids -cnotcontains $word) { return $null }
        $named[$word] = $true
    }
    return , [string[]]@($Ids | Where-Object { $named[$_] })
}

# Saves the release's themes that $Picked leaves out as turned off, and keeps the saved ones that the release lacks.
function Set-ClientThemesOff([string[]]$Ids, [string[]]$Picked) {
    $off = [string[]]@(@(Get-ClientThemesOff | Where-Object { $Ids -cnotcontains $_ }) + @($Ids | Where-Object { $Picked -cnotcontains $_ }) | Select-Object -Unique)
    [Array]::Sort($off, [StringComparer]::Ordinal)
    $state | Add-Member -NotePropertyName ClientThemesOff -NotePropertyValue ($off -join ',') -Force
}

function Test-ChecklistConsole {
    try { return $Host.Name -eq 'ConsoleHost' -and -not [Console]::IsInputRedirected -and -not [Console]::IsOutputRedirected -and [Console]::WindowWidth -gt 20 }
    catch { return $false }
}

# Arrow keys move, Space turns a look on or off, Enter continues. Returns the looks that are on.
function Read-ClientThemeChecklist($Dir, [string[]]$Ids) {
    $names = @($Ids | ForEach-Object { Get-ClientThemeName (Join-Path $Dir $_) })
    $on = @($Ids | ForEach-Object { Test-ClientThemeOn $_ })
    $width = [Console]::WindowWidth - 1
    $at = 0
    $top = -1
    $note = ''
    Write-Host ''
    while ($true) {
        if ($top -ge 0) { [Console]::SetCursorPosition(0, $top) }
        for ($i = 0; $i -lt $Ids.Count; $i++) {
            $mark = if ($on[$i]) { 'x' } else { ' ' }
            if ($i -eq $at) { Write-Host "  > [$mark] $($names[$i])".PadRight($width).Substring(0, $width) -ForegroundColor Cyan }
            else { Write-Host "    [$mark] $($names[$i])".PadRight($width).Substring(0, $width) }
        }
        if ($note) { Write-Host "  $note".PadRight($width).Substring(0, $width) -NoNewline -ForegroundColor Yellow }
        else { Write-Host '  Up and Down: move    Space: turn on or off    Enter: continue'.PadRight($width).Substring(0, $width) -NoNewline }
        if ($top -lt 0) { $top = [Console]::CursorTop - $Ids.Count }
        $note = ''
        $key = [Console]::ReadKey($true)
        if ($key.Key -eq 'Enter') { break }
        if ($key.Key -eq 'Spacebar') {
            if ($on[$at] -and @($on | Where-Object { $_ }).Count -eq 1) { $note = 'At least one look must stay on.' }
            else { $on[$at] = -not $on[$at] }
        }
        if (($key.Key -eq 'UpArrow' -or $key.KeyChar -eq 'k') -and $at -gt 0) { $at-- }
        if (($key.Key -eq 'DownArrow' -or $key.KeyChar -eq 'j') -and $at -lt $Ids.Count - 1) { $at++ }
    }
    Write-Host ''
    return , [string[]]@(for ($i = 0; $i -lt $Ids.Count; $i++) { if ($on[$i]) { $Ids[$i] } })
}

# The numbered question, for a console without the checklist. Returns the picked looks.
function Read-ClientThemeNumbers($Dir, [string[]]$Ids) {
    $numbers = @()
    for ($i = 0; $i -lt $Ids.Count; $i++) {
        $mark = ' '
        if (Test-ClientThemeOn $Ids[$i]) { $mark = 'x'; $numbers += $i + 1 }
        Say "    $($i + 1)) [$mark] $(Get-ClientThemeName (Join-Path $Dir $Ids[$i]))"
    }
    while ($true) {
        $picked = Resolve-ClientThemes (Ask 'Looks to offer: their numbers, or all' ($numbers -join ' ')) $Ids
        if ($null -eq $picked) { Say '  Type the numbers of the looks you want, for example 1 2. Or type all.' 'Yellow' }
        elseif (-not $picked.Count) { Say '  At least one look must stay on.' 'Yellow' }
        else { return , $picked }
    }
}

# Sets the saved choice from PLUSEMU_CLIENT_THEMES, the owner's answer or the saved choice. Returns $true when $Dir has themes.
function Select-ClientThemes($Dir) {
    $ids = [string[]]@(Get-ClientThemeIds $Dir)
    if (-not $ids.Count) { return $false }
    $ids = [string[]]@(@('standard') + $ids)
    $picked = [string[]]@($ids | Where-Object { Test-ClientThemeOn $_ })
    # A saved choice can leave no look of this client on, for example when a release stops shipping a theme.
    if (-not $picked.Count) {
        $picked = [string[]]@('standard')
        Set-ClientThemesOff $ids $picked
        Say '      No look of this client was on, so the standard look is on again.' 'Yellow'
    }
    $answer = Get-Setting 'PLUSEMU_CLIENT_THEMES' ''
    if ($answer) {
        $picked = Resolve-ClientThemes $answer $ids
        if ($null -eq $picked) { throw "PLUSEMU_CLIENT_THEMES=$answer names a look this client does not have. Use all, or ids separated by commas from: $($ids -join ','). Nothing was changed." }
        if (-not $picked.Count) { throw "PLUSEMU_CLIENT_THEMES=$answer turns every look off. At least one look must stay on. Nothing was changed." }
    } elseif (-not ($script:AssumeYes -or (Get-Setting 'PLUSEMU_YES' '0') -eq '1')) {
        Say ''
        Say '  Client themes change how the game windows look. Players pick one in the client settings.' 'White'
        Say '  Standard is the built-in look. At least one look must stay on.'
        Say '  Every update replaces the folders of these themes. To change a theme, copy its folder to a new name.'
        if (Test-ChecklistConsole) {
            Suspend-Activity
            try { $picked = Read-ClientThemeChecklist $Dir $ids } finally { Resume-Activity -IfStarted }
        } else { $picked = Read-ClientThemeNumbers $Dir $ids }
    }
    Set-ClientThemesOff $ids $picked
    Ok "Client looks: $(@($picked | ForEach-Object { Get-ClientThemeName (Join-Path $Dir $_) }) -join ', ')"
    return $true
}

# Copies the picked themes of $Dir into the client's themes folder and writes theme.choices and theme.active.
# Theme folders that the previous release shipped are the installer's too, so a theme that a release drops goes away.
function Install-ClientThemes($Dir, $Client, $Previous = $null) {
    $ids = [string[]]@(Get-ClientThemeIds $Dir)
    if (-not $ids.Count) { return }
    $known = [string[]]@(@($ids) + @(Get-ClientThemeIds $Previous) | Select-Object -Unique)
    $themes = Join-Path $Client 'themes'
    New-Item -ItemType Directory -Force -Path $themes | Out-Null
    foreach ($id in $known) {
        $target = Join-Path $themes $id
        if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force }
        if ($ids -ccontains $id -and (Test-ClientThemeOn $id)) { Copy-Item -LiteralPath (Join-Path $Dir $id) -Destination $target -Recurse }
    }
    $config = Join-Path (Join-Path $Client 'configuration') 'ui-config.json'
    if (-not (Test-Path -LiteralPath $config)) { return }
    try { $ui = Get-Content -LiteralPath $config -Raw -Encoding UTF8 | ConvertFrom-Json }
    catch { Say '      Kept configuration/ui-config.json as it is: it is not plain JSON, so the list of client themes was not changed.' 'Yellow'; return }
    $before = $ui | ConvertTo-Json -Depth 20
    $picked = [string[]]@($ids | Where-Object { Test-ClientThemeOn $_ })
    $standard = Test-ClientThemeOn 'standard'
    Set-JsonValue $ui 'theme.standard' $standard
    # theme.choices: the picked themes, then the owner's own themes that it already lists.
    $own = @(@($ui.'theme.choices') | Where-Object { $_ -is [string] -and $known -cnotcontains $_ })
    Set-JsonValue $ui 'theme.choices' ([object[]]@(@($picked) + $own))
    $active = $ui.'theme.active'
    # Without the standard look, a player who did not pick gets theme.active, so it must name an installed theme.
    if (-not $standard -and -not ($active -is [string] -and $active -and (Test-Path -LiteralPath (Join-Path $themes $active)))) {
        Set-JsonValue $ui 'theme.active' $picked[0]
        Say "      Players who did not pick a look now see $(Get-ClientThemeName (Join-Path $Dir $picked[0])), because the standard look is off." 'Yellow'
    } elseif ($active -is [string] -and $known -ccontains $active -and -not (Test-Path -LiteralPath (Join-Path $themes $active))) {
        $ui.PSObject.Properties.Remove('theme.active')
        Say "      The default client theme of the hotel was $active. It is not installed now, so players who did not pick a theme see the standard look." 'Yellow'
    }
    $after = $ui | ConvertTo-Json -Depth 20
    if ($after -cne $before) { Write-Utf8 $config $after }
}

# After a restore, the saved choice is what the restored client has.
function Sync-RestoredClientThemes {
    $ids = [string[]]@(Get-ClientThemeIds (Join-Path $HotelRoot 'client-themes'))
    if (-not $ids.Count) { return }
    $client = Join-Path $HotelRoot 'client'
    $picked = [string[]]@($ids | Where-Object { Test-Path -LiteralPath (Join-Path (Join-Path $client 'themes') $_) })
    try { $standard = (Get-Content -LiteralPath (Join-Path (Join-Path $client 'configuration') 'ui-config.json') -Raw -Encoding UTF8 | ConvertFrom-Json).'theme.standard' -ne $false }
    catch { $standard = $true }
    if ($standard) { $picked = [string[]]@(@('standard') + $picked) }
    Set-ClientThemesOff ([string[]]@(@('standard') + $ids)) $picked
    Save-State
}

# plusemu-update -Themes: choose the client themes again, from the theme folders of the installed release. Nothing is downloaded.
function Invoke-SetClientThemes {
    Assert-Administrator
    if (-not (Test-Path $StateFile) -or -not (Test-Path (Join-Path (Join-Path $HotelRoot 'client') 'index.html'))) {
        throw 'No hotel from the PlusEMU installer was found on this server. Install one first.'
    }
    New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
    try { $lock = [IO.File]::Open($LockFile, 'OpenOrCreate', 'ReadWrite', 'None') }
    catch { throw 'An update or a backup is running. Try again in a few minutes.' }
    try {
        Assert-FinishedUpdate
        $script:Log = $UpdateLog
        $script:state = Get-Content $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json
        $shipped = Join-Path $HotelRoot 'client-themes'
        if (-not @(Get-ClientThemeIds $shipped).Count) {
            Say ''
            Say '  Your Volt client has no themes to choose from yet. Get the newest client first: plusemu-update'
            return
        }
        $script:Step = 0
        $script:TotalSteps = 1
        Step 'Setting up Volt themes'
        Select-ClientThemes $shipped | Out-Null
        Install-ClientThemes $shipped (Join-Path $HotelRoot 'client')
        Save-State
        Say ''
        Say '  The client themes are saved. Players see the change when they reload the hotel page.' 'Green'
        Say '  Change them again at any time with: plusemu-update -Themes'
    } finally {
        $lock.Dispose()
    }
}

# Creates the owner's folders that $Dir lacks, empty. They get the rights of the folder they are in.
function Add-OwnerFolders($Dir, [string[]]$Folders) {
    foreach ($folder in $Folders) { New-Item -ItemType Directory -Force -Path (Join-Path $Dir $folder) | Out-Null }
}

function Write-UpdateCommand {
    New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
    Write-Utf8 $UpdateCommand @"
# Installed by the PlusEMU installer. Updates PlusEMU, the Volt client and the hotel files with the newest installer:
#   plusemu-update [-Check] [-Yes] [-UpdateCms] [-Assets] [-Rollback]
# Atom CMS updates only with: plusemu-update -UpdateCms
# Switch the hotel's language: plusemu-update -Language <code>
# Choose the client themes: plusemu-update -Themes
# Change the website theme: plusemu-update -WebsiteTheme atom|dusk|official
# Add Plus Manager: plusemu-update -InstallManager
# Update Plus Manager: plusemu-update -UpdateManager
# Choose local or Cloudflare R2 backups: plusemu-update -SetupBackups
# Switch the website to Atom Nuxt and atom-rust: plusemu-update -Rust
# When this file is missing, run the update once from the installer itself (Administrator PowerShell):
#   & ([scriptblock]::Create((irm https://raw.githubusercontent.com/plus-emulator/plusemu-installer/main/install.ps1))) -Update
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
`$script = Invoke-RestMethod 'https://raw.githubusercontent.com/$InstallerRepo/$InstallerRef/install.ps1'
& ([scriptblock]::Create(`$script)) -Update @args
"@
    Add-MachinePath $StateDir
}

# ---------------------------------------------------------------- steps

function Assert-Administrator {
    $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $admin) { throw 'Please run PowerShell as Administrator (right-click PowerShell > Run as administrator).' }
}

function Test-Prerequisites {
    Assert-Administrator
    if (-not [Environment]::Is64BitOperatingSystem) { throw 'A 64-bit Windows is required.' }
    if ([Environment]::OSVersion.Version.Build -lt 17763) { throw 'Windows Server 2019 or newer is required (Windows 10 version 1809 or newer, or Windows 11, for a local install).' }
    $free = (Get-PSDrive C).Free / 1GB
    if ($free -lt 15) { throw "Not enough disk space on C: ($([int]$free) GB free, at least 15 GB needed)." }
    New-Item -ItemType Directory -Force -Path $StateDir, $HotelRoot, $Downloads | Out-Null
    # Only administrators may read the passwords and the log.
    # Use well-known SIDs so this works on non-English Windows (e.g. Administrateurs).
    & icacls.exe $StateDir /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Could not protect $StateDir." }
    # An existing hotel is closed at the end of the run, after its services have their own rights.
    if (-not (Get-ChildItem $HotelRoot -Force | Select-Object -First 1)) { Close-Folder $HotelRoot }
    Set-Content -Path $script:Log -Value "PlusEMU installer log $(Get-Date -Format s)" -Encoding UTF8
}

function Get-InstallerFiles {
    # Templates ship next to this script. When run through `irm | iex` there is
    # no script folder, so the matching installer release is downloaded.
    if ($PSScriptRoot -and (Test-Path "$PSScriptRoot\templates\setup-guide.html")) {
        $script:Templates = "$PSScriptRoot\templates"
        return
    }
    $tmp = Join-Path $env:TEMP "plusemu-installer"
    if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
    New-Item -ItemType Directory -Path $tmp | Out-Null
    Resume-Activity
    Download "https://codeload.github.com/$InstallerRepo/zip/$InstallerRef" "$tmp\installer.zip"
    Expand-Archive "$tmp\installer.zip" $tmp
    $script:Templates = (Get-ChildItem $tmp -Directory | Select-Object -First 1).FullName + '\templates'
    if ($script:Step -eq 0) { Stop-Activity }
}

function Test-DiscordWebhook($Url) { return "$Url" -cmatch '^https://(discord|discordapp)\.com/api/webhooks/[A-Za-z0-9._~/?=&-]+$' }

# Reruns keep the saved webhook unless PLUSEMU_DISCORD_WEBHOOK changes it; "off" removes it.
function Select-DiscordWebhook($Saved, [bool]$Asked) {
    $url = Get-Setting 'PLUSEMU_DISCORD_WEBHOOK' ''
    if ($url -eq 'off') { return '' }
    if (-not $url -and $Asked) { return "$Saved" }
    $unattended = (Get-Setting 'PLUSEMU_YES' '0') -eq '1'
    while ($true) {
        if (-not $url -and -not $unattended) {
            Suspend-Activity
            try { $url = "$(Read-Host '  Discord webhook URL for alerts when something is wrong with your hotel (optional, press Enter to skip)')" -replace '\s', '' }
            finally { Resume-Activity -IfStarted }
        }
        if (-not $url -or (Test-DiscordWebhook $url)) { return "$url" }
        Write-Host '  That is not a Discord webhook URL. It starts with https://discord.com/api/webhooks/' -ForegroundColor Yellow
        if ($unattended) { throw 'PLUSEMU_DISCORD_WEBHOOK is not a Discord webhook URL. Copy it again in Discord, or set it to off.' }
        $url = ''
    }
}

# CrowdSec reads the visitor's address from the web server log. IIS logs Cloudflare's address instead,
# so CrowdSec on Windows would block Cloudflare and cut off every player.
function Write-CrowdSecNote($Mode) {
    if ($Mode -eq 'advanced' -or (Get-Setting 'PLUSEMU_CROWDSEC' '') -eq '1') {
        Say '  CrowdSec: the Windows installer does not install it. IIS logs show Cloudflare''s address instead of the visitor''s, so CrowdSec would block Cloudflare instead of attackers. The Linux installer can install it.'
    }
}

# A saved hotel keeps its choice. Switching it would leave half a server on a PC, or a server without its protection.
function Resolve-Local($Saved = $null) {
    $requested = if ($Local) { '1' } else { Get-Setting 'PLUSEMU_LOCAL' '' }
    $choice = switch ($requested) {
        '1' { $true }
        '0' { $false }
        '' { [bool]$Saved }
        default { throw 'PLUSEMU_LOCAL must be 1 (install on this PC only) or 0 (install a server).' }
    }
    if ($null -ne $Saved -and $choice -ne [bool]$Saved) {
        if ($Saved) { throw 'This PC has a local hotel at http://localhost, and the installer cannot turn it into a server install. Nothing was changed. For a public hotel, run the installer without -Local on your server.' }
        throw "This server has a hotel for $($state.Domain), and the installer cannot turn it into a local install. Nothing was changed. Run the installer with -Local on another PC."
    }
    return $choice
}

# A saved hotel keeps its website. A PHP hotel switches with plusemu-update -Rust, and a Rust hotel never goes back.
function Resolve-Backend($Saved = '') {
    $choice = if ($Rust) { 'rust' } else { "$(Get-Setting 'PLUSEMU_BACKEND' "$Saved")".ToLowerInvariant() }
    if (-not $choice) {
        Write-Host '  Website: 1) PHP (Atom CMS)  2) Rust (Atom Nuxt and atom-rust, with their source code to change).'
        while (-not $choice) {
            $answer = if ($env:PLUSEMU_YES -eq '1') { '2' } else { "$(Ask 'Website (1 or 2)' '2')".ToLowerInvariant() }
            if ($answer -in '1', 'php') { $choice = 'php' }
            elseif ($answer -in '2', 'rust') { $choice = 'rust' }
            else { Write-Host '  Type 1 or 2.' -ForegroundColor Yellow }
        }
    }
    if ($choice -notin 'php', 'rust') { throw 'PLUSEMU_BACKEND must be php (the Atom CMS website) or rust (the Atom Nuxt and atom-rust website).' }
    if ($Saved -and $choice -ne $Saved) {
        if ($Saved -eq 'rust') { throw 'This hotel has the Rust website, and the installer cannot switch it back to PHP. Nothing was changed.' }
        throw 'This hotel has the PHP website. Switch it to the Rust website with: plusemu-update -Rust. Nothing was changed.'
    }
    return $choice
}

function Test-RustBackend { return $state.Backend -eq 'rust' }

function Read-ServerAddresses {
    $domain = Get-Setting 'PLUSEMU_DOMAIN' ''
    while ($true) {
        if (-not $domain) { $domain = Ask "Your hotel's domain name (for example myhotel.com)" '' }
        $domain = ($domain.ToLower() -replace '^[a-z]+://', '' -replace '/.*$', '' -replace '^www\.', '')
        if ($domain -match '^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$') { break }
        Write-Host "  That doesn't look like a domain name. Type it like: myhotel.com" -ForegroundColor Yellow
        $domain = ''
    }

    Write-Host ''
    Write-Host '  The game connects through a WebSocket. Press Enter to use the recommended'
    Write-Host '  address on your own domain (no extra Cloudflare setup), or type your own,'
    Write-Host "  for example ws.$domain."
    $ws = Get-Setting 'PLUSEMU_WS_URL' ''
    while ($true) {
        if (-not $ws) { $ws = Ask 'WebSocket address' "wss://$domain/ws" }
        $ws = 'wss://' + ($ws -replace '^[a-zA-Z]+://', '')
        if ($ws -match '^wss://[A-Za-z0-9.-]+\.[A-Za-z]{2,}(/[A-Za-z0-9._/-]*)?$') { break }
        Write-Host "  Type it like wss://$domain/ws or ws.$domain (no port)." -ForegroundColor Yellow
        $ws = ''
    }
    return $domain, $ws
}

function Read-Answers {
    $selectedMode = Resolve-GuideMode
    Write-Host ''
    Write-Host 'Welcome to the PlusEMU hotel installer!' -ForegroundColor White
    Write-Host 'This sets up your emulator, client and website on this server in about 10 minutes.'
    Write-Host ''

    if (Test-Path $StateFile) {
        $script:state = Get-Content $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json
        $isLocal = Resolve-Local ([bool]$state.Local)
        $selectedMode = Resolve-GuideMode $state.GuideMode
        $air = Resolve-Air ([bool]$state.Air)
        $language = Resolve-Language "$($state.Language)"
        # A state file from before this choice has a PHP website.
        $state | Add-Member -MemberType NoteProperty -Name Backend -Value (Resolve-Backend $(if ($state.Backend) { "$($state.Backend)" } else { 'php' })) -Force
        $airChanged = $air -ne [bool]$state.Air -or $language -ne (Get-HotelLanguage)
        $state | Add-Member -MemberType NoteProperty -Name Air -Value $air -Force
        $state | Add-Member -MemberType NoteProperty -Name Language -Value $language -Force
        if ($isLocal) {
            Say 'Found the settings of an earlier run on this PC (http://localhost); continuing that installation.'
            $script:DiscordWebhookNew = $false
            if ($airChanged) { Save-State }
            return
        }
        Say "Found the settings of an earlier run for $($state.Domain); continuing that installation."
        Say "  Setup guide: $selectedMode. Selecting this guide does not change SSH, RDP, firewall, updates or backups."
        Write-CrowdSecNote $selectedMode
        $previous = "$($state.DiscordWebhook)"
        # An older state file has no answer for this, so the question is asked once.
        $webhook = Select-DiscordWebhook $state.DiscordWebhook ($null -ne $state.PSObject.Properties['DiscordWebhook'])
        $script:DiscordWebhookNew = [bool]($webhook -and $webhook -ne $previous)
        $state | Add-Member -MemberType NoteProperty -Name GuideMode -Value $selectedMode -Force
        $state | Add-Member -MemberType NoteProperty -Name DiscordWebhook -Value $webhook -Force
        Save-State
        if ($webhook) {
            Say '  Health alerts are on: they go to your Discord webhook. To change it, run the installer again with $env:PLUSEMU_DISCORD_WEBHOOK set to the new URL, or to off to turn alerts off.'
        }
        return
    }

    $isLocal = Resolve-Local
    $backend = Resolve-Backend
    # The game connects through the same IIS site as the website, so the browser sees one origin.
    if ($isLocal) { $domain = 'localhost'; $ws = 'ws://localhost/ws' } else { $domain, $ws = Read-ServerAddresses }

    $suggested = if ($isLocal) { 'PlusEMU' } else { (Get-Culture).TextInfo.ToTitleCase($domain.Split('.')[0]) }
    $mailDomain = if ($isLocal) { 'localhost.test' } else { $domain }
    $name = Get-Setting 'PLUSEMU_HOTEL_NAME' ''
    if (-not $name) { $name = Ask 'Hotel name' $suggested }
    $name = $name -replace '[<>"`$\\'']', ''

    $user = Get-Setting 'PLUSEMU_ADMIN_USER' ''
    while ($true) {
        if (-not $user) { $user = Ask 'Username for your admin account' 'admin' }
        if ($user -match '^[A-Za-z0-9._-]{3,25}$') { break }
        Write-Host '  Use 3-25 letters, numbers, dots, dashes or underscores.' -ForegroundColor Yellow
        $user = ''
    }
    $mail = Get-Setting 'PLUSEMU_ADMIN_EMAIL' ''
    while ($true) {
        if (-not $mail) { $mail = Ask 'Email for your admin account' "admin@$mailDomain" }
        if ($mail -match '^[^@\s'']+@[^@\s'']+\.[^@\s'']+$') { break }
        Write-Host "  That doesn't look like an email address." -ForegroundColor Yellow
        $mail = ''
    }
    $webhook = if ($isLocal) { '' } else { Select-DiscordWebhook '' $false }
    $script:DiscordWebhookNew = [bool]$webhook
    $air = Resolve-Air $false
    $theme = Select-Theme $backend
    $manager = Resolve-Manager -Fresh

    Write-Host ''
    Write-Host "  Website:    $(if ($isLocal) { 'http://localhost' } else { "https://$domain" })"
    Write-Host "  WebSocket:  $ws"
    Write-Host "  Hotel name: $name"
    Write-Host "  Admin:      $user ($mail)"
    Write-Host "  Theme:      $theme"
    if ($backend -eq 'rust') { Write-Host '  Backend:    Rust: Atom Nuxt and atom-rust (Atom CMS stays for housekeeping)' }
    if ($manager) { Write-Host '  Plus Manager: on' }
    if ($air) { Write-Host '  AIR client: on (players can also use HabboCustomLauncher)' }
    if ($isLocal) {
        Write-Host '  Local install: only this PC can open the hotel. There is no HTTPS and no Cloudflare.'
        Write-Host '  The firewall, Windows Update and the account settings of this PC stay as they are.'
    } else {
        Write-Host "  Setup guide: $selectedMode. Selecting this guide does not change SSH, RDP, firewall, updates or backups."
        Write-Host "  Health alerts: $(if ($webhook) { 'Discord' } else { 'log only (no Discord webhook)' })"
        Write-CrowdSecNote $selectedMode
    }
    if ((Get-Setting 'PLUSEMU_YES' '0') -ne '1') {
        $go = Ask 'Start the installation? (y/n)' 'y'
        if ($go -notmatch '^[Yy]') { throw 'Installation cancelled. Nothing was changed.' }
    }

    $script:state = [pscustomobject]@{
        Domain = $domain; WsUrl = $ws; HotelName = $name; AdminUser = $user; AdminEmail = $mail
        GuideMode = $selectedMode; DiscordWebhook = $webhook; Local = $isLocal; Manager = $manager; Air = $air; AirGameHost = ''
        Language = Resolve-Language; FurniLanguage = 'en'; Theme = $theme; Backend = $backend
        AdminPassword = New-AdminPassword; DbPassword = New-Secret 32; DbRootPassword = New-Secret 32
    }
    Save-State
}

# The program that listens on a port is the one the installer puts there. IIS listens through Windows itself (process 4).
function Test-HotelListener($Port, $Process) {
    if (-not $Process) { return $false }
    $path = "$($Process.Path)"
    switch ($Port) {
        80 { return $Process.Id -eq 4 }
        3306 { $mariadb = Find-MariaDb; return [bool]($mariadb -and $path -and $path.StartsWith($mariadb.Substring(0, $mariadb.Length - 'mariadb.exe'.Length), [StringComparison]::OrdinalIgnoreCase)) }
        8100 { return [bool]($path -and $path.StartsWith((Join-Path $HotelRoot 'atom-rust'), [StringComparison]::OrdinalIgnoreCase)) }
        3100 { return $Process.ProcessName -eq 'node' -and [bool](Get-Service AtomNuxt -ErrorAction SilentlyContinue) }
        default { return [bool]($path -and $path.StartsWith((Join-Path $HotelRoot 'emulator'), [StringComparison]::OrdinalIgnoreCase)) }
    }
}

# A PC often runs other web servers or databases. The hotel needs their ports, so the install stops before it changes anything.
function Assert-FreePorts {
    $busy = @()
    $ports = @(80, 3306, 2096, 8080, 30001)
    if (Test-RustBackend) { $ports += 8100, 3100 }
    foreach ($port in $ports) {
        $listener = Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $listener) { continue }
        $process = Get-Process -Id $listener.OwningProcess -ErrorAction SilentlyContinue
        if (Test-HotelListener $port $process) { continue }
        $busy += "port $port is used by $(if ($process) { $process.ProcessName } else { 'another program' }) (process $($listener.OwningProcess))"
    }
    if ($busy) { throw "The hotel needs ports that another program uses: $($busy -join '; '). Stop that program (for example in Services or Task Manager), then run the installer again. Nothing was changed." }
}

function Get-Derived {
    $rest = $state.WsUrl.Substring($state.WsUrl.IndexOf('://') + 3)
    $script:WsHost = $rest.Split('/')[0].ToLowerInvariant()
    $script:WsPath = if ($rest.Contains('/')) { $rest.Substring($rest.IndexOf('/') + 1) } else { '' }
    if ($state.Local) { $script:ServerIp = '127.0.0.1'; return }
    try { $script:ServerIp = (Invoke-RestMethod -Uri 'https://api.ipify.org' -TimeoutSec 10).Trim() }
    catch { $script:ServerIp = (Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -notmatch '^(127|169\.254)\.' } | Select-Object -First 1).IPAddress }
}

function Install-WebServer {
    Step 'Installing IIS with URL Rewrite, reverse proxy and WebSockets'
    # Windows 10 and 11 (product type 1) have no server roles; they offer IIS as optional features.
    if ((Get-CimInstance Win32_OperatingSystem).ProductType -eq 1) {
        $features = 'IIS-WebServerRole', 'IIS-WebServer', 'IIS-StaticContent', 'IIS-DefaultDocument', 'IIS-HttpErrors', 'IIS-HttpLogging',
                    'IIS-HttpCompressionStatic', 'IIS-HttpCompressionDynamic', 'IIS-RequestFiltering', 'IIS-CGI', 'IIS-WebSockets',
                    'IIS-ManagementConsole', 'IIS-ManagementScriptingTools'
        # The per-visitor limits need IP Security; a local install has no limits.
        if (-not $state.Local) { $features += 'IIS-IPSecurity' }
        $result = Enable-WindowsOptionalFeature -Online -FeatureName $features -All -NoRestart
        if ($result.RestartNeeded) { Say '      Windows wants a restart to finish IIS. If a later step fails, restart the PC and run the installer again.' 'Yellow' }
    } else {
        $features = 'Web-Server', 'Web-Static-Content', 'Web-Default-Doc', 'Web-Http-Errors', 'Web-Http-Logging',
                    'Web-Stat-Compression', 'Web-Dyn-Compression', 'Web-Filtering', 'Web-IP-Security', 'Web-CGI', 'Web-WebSockets', 'Web-Mgmt-Console'
        $result = Install-WindowsFeature -Name $features
        if (-not $result.Success) { throw 'Installing IIS failed.' }
    }
    Import-Module WebAdministration
    if (-not (Test-Path "$env:windir\System32\inetsrv\rewrite.dll")) {
        Download 'https://download.microsoft.com/download/1/2/8/128E2E22-C1B9-44A4-BE2A-5859ED1D4592/rewrite_amd64_en-US.msi' "$Downloads\rewrite.msi"
        Install-Msi "$Downloads\rewrite.msi"
    }
    if (-not (Test-Path "$env:ProgramFiles\IIS\Application Request Routing")) {
        Download 'https://download.microsoft.com/download/E/9/8/E9849D6A-020E-47E4-9FD0-A023E99B54EB/requestRouter_amd64.msi' "$Downloads\arr.msi"
        Install-Msi "$Downloads\arr.msi"
    }
    # The game's WebSocket is handed to the emulator through IIS's reverse proxy.
    # The emulator reads the last X-Forwarded-For entry as an address, so it carries no port.
    # Atom Nuxt and atom-rust answer only for the hotel's own host name, so the proxy keeps it.
    foreach ($setting in @(@('enabled', 'True'), @('xForwardedForHeaderName', 'X-Forwarded-For'), @('includePortInXForwardedFor', 'False'), @('preserveHostHeader', 'True'))) {
        Set-WebConfigurationProperty -PSPath 'MACHINE/WEBROOT/APPHOST' -Filter 'system.webServer/proxy' -Name $setting[0] -Value $setting[1]
    }
    Ok 'IIS, URL Rewrite, Application Request Routing and WebSockets'
}

# IIS sites cannot list C:\Windows\Temp, so PHP could not give Laravel the path of an upload saved there.
function Get-PhpTemp { return "$HotelRoot\cms\storage\framework\php-temp" }

function Write-PhpIni {
    $ini = Get-Content "$PhpDir\php.ini-production" -Raw
    foreach ($extension in 'curl', 'fileinfo', 'gd', 'intl', 'mbstring', 'openssl', 'pdo_mysql', 'sockets', 'zip', 'sodium') {
        $ini = $ini -replace ";extension=$extension\b", "extension=$extension"
    }
    $ini = $ini -replace ';extension_dir = "ext"', 'extension_dir = "ext"'
    $temp = Get-PhpTemp
    $ini += "`r`n[PlusEMU]`r`nmemory_limit = 512M`r`nupload_max_filesize = 20M`r`npost_max_size = 20M`r`nopcache.enable = 1`r`nexpose_php = Off`r`n" +
            "upload_tmp_dir = `"$temp`"`r`nsys_temp_dir = `"$temp`"`r`n" +
            "curl.cainfo = `"$PhpDir\extras\ssl\cacert.pem`"`r`nopenssl.cafile = `"$PhpDir\extras\ssl\cacert.pem`"`r`n"
    Set-Content "$PhpDir\php.ini" $ini -Encoding ASCII
}

function Install-Toolchains {
    Step "Installing Git, Node.js $NodeMajor, PHP 8.5 and Composer (for the website)"
    Update-Path

    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        $release = Invoke-RestMethod 'https://api.github.com/repos/git-for-windows/git/releases/latest'
        $asset = $release.assets | Where-Object { $_.name -match '^Git-[\d.]+-64-bit\.exe$' } | Select-Object -First 1
        Download $asset.browser_download_url "$Downloads\git.exe"
        $process = Start-Process "$Downloads\git.exe" -ArgumentList '/VERYSILENT', '/NORESTART', '/NOCANCEL', '/SP-', '/SUPPRESSMSGBOXES' -Wait -PassThru
        if ($process.ExitCode -ne 0) { throw 'Installing Git failed.' }
        Update-Path
    }
    Ok "$(& git --version)"

    Install-NodeJs

    # The installer and the website run PHP as an administrator and as SYSTEM.
    New-Item -ItemType Directory -Force -Path $PhpDir | Out-Null
    try { Close-Folder $PhpDir } catch { Write-Log "Protecting $PhpDir failed: $_ The end of this run tries again." }
    if (-not (Test-Path "$PhpDir\php-cgi.exe")) {
        # PHP needs the Visual C++ runtime.
        Download 'https://aka.ms/vs/17/release/vc_redist.x64.exe' "$Downloads\vc_redist.x64.exe"
        $process = Start-Process "$Downloads\vc_redist.x64.exe" -ArgumentList '/install', '/quiet', '/norestart' -Wait -PassThru
        if ($process.ExitCode -notin 0, 1638, 3010) { throw 'Installing the Visual C++ runtime failed.' }
        $releases = Invoke-RestMethod 'https://downloads.php.net/~windows/releases/releases.json'
        $build = $releases.'8.5'.'nts-vs17-x64'.zip
        Download "https://downloads.php.net/~windows/releases/$($build.path)" "$Downloads\php.zip"
        if ((Get-FileHash "$Downloads\php.zip" -Algorithm SHA256).Hash -ne $build.sha256.ToUpper()) { throw 'The PHP download is damaged. Run the installer again.' }
        Expand-Archive "$Downloads\php.zip" $PhpDir -Force
    }
    New-Item -ItemType Directory -Force -Path "$PhpDir\extras\ssl" | Out-Null
    if (-not (Test-Path "$PhpDir\extras\ssl\cacert.pem")) { Download 'https://curl.se/ca/cacert.pem' "$PhpDir\extras\ssl\cacert.pem" }
    Write-PhpIni
    Add-MachinePath $PhpDir
    Ok "PHP $(& "$PhpDir\php.exe" -r 'echo PHP_VERSION;')"

    if (-not (Test-Path "$PhpDir\composer.phar")) {
        Download 'https://getcomposer.org/download/latest-stable/composer.phar' "$PhpDir\composer.phar"
        $expected = ((Invoke-WebRequest 'https://getcomposer.org/download/latest-stable/composer.phar.sha256' -UseBasicParsing).Content -split '\s')[0]
        if ((Get-FileHash "$PhpDir\composer.phar" -Algorithm SHA256).Hash -ne $expected.ToUpper()) { Remove-Item "$PhpDir\composer.phar"; throw 'The Composer download is damaged. Run the installer again.' }
    }
    # Another PHP earlier on the PATH, as on many PCs, would run Composer without the hotel's extensions.
    Set-Content "$PhpDir\composer.bat" "@`"%~dp0php.exe`" `"%~dp0composer.phar`" %*" -Encoding ASCII
    Ok 'Composer'
}

function Install-NodeJs {
    if ($state.Local) {
        # The PC's own node and npm stay as they are: this copy is only on the installer's PATH.
        $script:LocalNode = Join-Path $StateDir 'node'
        Update-Path
    }
    $node = Get-Command node -ErrorAction SilentlyContinue
    if (-not $node -or -not ((& node --version) -like "v$NodeMajor.*")) {
        $base = "https://nodejs.org/dist/latest-v$NodeMajor.x"
        $sums = (Invoke-WebRequest "$base/SHASUMS256.txt" -UseBasicParsing).Content -split "`n"
        $package = if ($state.Local) { 'node-v[\d.]+-win-x64\.zip$' } else { 'node-v[\d.]+-x64\.msi$' }
        $line = $sums | Where-Object { $_ -match $package } | Select-Object -First 1
        $hash, $file = $line -split '\s+'
        Download "$base/$file" "$Downloads\$file"
        if ((Get-FileHash "$Downloads\$file" -Algorithm SHA256).Hash -ne $hash.ToUpper()) { throw 'The Node.js download is damaged. Run the installer again.' }
        if ($state.Local) {
            # Unpacked next to its final folder, because Windows moves a folder only within one drive.
            $unpacked = Join-Path $StateDir 'node-download'
            if (Test-Path $unpacked) { Remove-Item $unpacked -Recurse -Force }
            Expand-Archive "$Downloads\$file" $unpacked
            if (Test-Path $script:LocalNode) { Remove-Item $script:LocalNode -Recurse -Force }
            # The archive holds one folder, node-v<version>-win-x64.
            Move-Item ([IO.Directory]::GetDirectories($unpacked)[0]) $script:LocalNode
            Remove-Item $unpacked -Recurse -Force
        } else {
            Install-Msi "$Downloads\$file"
        }
        Update-Path
    }
    Ok "Node.js $(& node --version)"
}

function Install-Database {
    Step "Installing MariaDB $MariaDbSeries"
    $script:MariaDb = Find-MariaDb
    if (-not $MariaDb) {
        $latest = Invoke-RestMethod "https://downloads.mariadb.org/rest-api/mariadb/$MariaDbSeries/latest/"
        $release = $latest.releases.PSObject.Properties | Select-Object -First 1
        $msi = $release.Value.files | Where-Object { $_.file_name -match 'winx64\.msi$' } | Select-Object -First 1
        Download ($msi.file_download_url -replace '^http:', 'https:') "$Downloads\mariadb.msi"
        if ($msi.checksum.sha256sum -and (Get-FileHash "$Downloads\mariadb.msi" -Algorithm SHA256).Hash -ne $msi.checksum.sha256sum.ToUpper()) { throw 'The MariaDB download is damaged. Run the installer again.' }
        Install-Msi "$Downloads\mariadb.msi" @("PASSWORD=$($state.DbRootPassword)", 'SERVICENAME=MariaDB', 'PORT=3306', 'UTF8=1')
        $script:MariaDb = Find-MariaDb
        if (-not $MariaDb) { throw 'Installing MariaDB failed.' }
        # Only programs on this server may reach the database.
        $ini = Join-Path (Split-Path (Split-Path $MariaDb)) 'data\my.ini'
        $content = Get-Content $ini -Raw
        if ($content -notmatch 'bind-address') {
            Set-Content $ini ($content -replace '\[mysqld\]', "[mysqld]`r`nbind-address=127.0.0.1`r`nmax_allowed_packet=64M") -Encoding ASCII
            Restart-Service MariaDB
        }
    }
    Ok "MariaDB ($(Split-Path (Split-Path (Split-Path $MariaDb)) -Leaf))"
}

function Get-EmulatorRelease {
    Read-Versions
    $out = Join-Path $HotelRoot 'emulator'
    if (Test-Path (Join-Path $out 'Plus Emulator.exe')) { Add-OwnerFolders $out 'plugins'; return }
    $version = Get-ReleaseVersion $EmulatorRepo $EmulatorUrl
    if (-not $version) { throw "Could not find the latest PlusEMU release. Check the server's internet connection." }
    $staged = Join-Path $HotelRoot ".emulator-$([guid]::NewGuid())"
    try {
        Expand-EmulatorRelease $version $staged
        if (Test-Path $out) { Remove-Item $out -Recurse -Force }
        Move-Item $staged $out
    } finally {
        if (Test-Path $staged) { Remove-Item $staged -Recurse -Force }
    }
    $script:Versions.EmulatorVersion = $version
    Save-Versions
    Add-OwnerFolders $out 'plugins'
    Ok "PlusEMU $version"
}

function Get-Releases {
    Step 'Downloading the Volt client and Atom CMS'
    $out = Join-Path $HotelRoot 'emulator'
    $client = Join-Path $HotelRoot 'client'
    if (Test-Path (Join-Path $client 'index.html')) {
        Ok 'Volt client (already installed)'
    } else {
        $version = Get-ReleaseVersion $ClientRepo $ClientUrl
        if (-not $version) { throw "Could not find the latest Volt release. Check the server's internet connection." }
        $staged = "$client.new"
        $stagedThemes = "$client.themes"
        foreach ($path in $staged, $stagedThemes) { if (Test-Path $path) { Remove-Item $path -Recurse -Force } }
        Expand-ClientRelease $version $staged $stagedThemes
        # The owner picks before anything moves, so a cancelled choice leaves no client behind and a re-run asks again.
        $themesSelected = Select-ClientThemes $stagedThemes
        foreach ($folder in 'plugins', 'themes') {
            $path = Join-Path $client $folder
            if (Test-Path $path) { Move-Item $path (Join-Path $staged $folder) }
        }
        if (Test-Path $client) { Remove-Item $client -Recurse -Force }
        Move-Item $staged $client
        $shipped = Join-Path $HotelRoot 'client-themes'
        if (Test-Path $stagedThemes) {
            if (Test-Path $shipped) { Remove-Item $shipped -Recurse -Force }
            Move-Item $stagedThemes $shipped
        }
        $script:Versions.ClientVersion = $version
        Save-Versions
        Ok "Volt client $version"
        if ($themesSelected) { Save-State }
    }
    Add-OwnerFolders $client 'plugins', 'themes'

    if (Test-KeepInstalledCms) {
        Save-Versions
        Ok 'Atom CMS (already installed)'
        return
    }
    $atom = Get-AtomCmsRef $out
    if (-not $atom) { throw "Could not find the latest Atom CMS release. Check the server's internet connection." }
    $script:Versions.AtomCms = $atom
    Clone $AtomRepo $atom (Join-Path $HotelRoot 'cms')
    try { $script:Versions.AtomCmsCommit = "$(Invoke-CmsGit rev-parse HEAD)" } catch { $script:Versions.AtomCmsCommit = '' }
    Save-Versions
    Ok "Atom CMS $($atom.Substring(0, [Math]::Min(12, $atom.Length)))"
}

# Whether a rerun keeps the installed Atom CMS. Only another ATOM_REF moves it, and not over changes that it finds.
function Test-KeepInstalledCms {
    $cms = Join-Path $HotelRoot 'cms'
    if (-not (Test-Path (Join-Path $cms '.git'))) {
        if (-not (Test-Path (Join-Path $cms '.env'))) { return $false }
        if ($AtomRef -ne 'auto') { throw "ATOM_REF cannot change $cms, because it has no .git folder. Run the installer again without ATOM_REF." }
        return $true
    }
    # A download that did not finish has no commit yet.
    try { $null = Invoke-CmsGit rev-parse -q --verify HEAD } catch { return $false }
    if ($AtomRef -eq 'auto') { return $true }
    $commit = Get-AtomRefCommit $AtomRef
    if (-not $commit) { throw "Could not find $AtomRef in $AtomRepo. Check the name and the server's internet connection." }
    if ($commit -eq (Get-CmsBaseCommit)) {
        $script:Versions.AtomCms = $AtomRef
        return $true
    }
    # Without the commit that was installed, the owner's own commits can look like downloaded ones.
    if (-not (Test-CmsBase)) {
        Say "      Atom CMS stays as it is, because its installed version is not known. Change it with a backup: `$env:ATOM_REF = '$AtomRef'; plusemu-update -UpdateCms" 'Yellow'
        return $true
    }
    if (@(Get-CmsChangedFiles).Count -or @(Get-CmsOwnCommits).Count) {
        throw "You changed files in $cms, and ATOM_REF=$AtomRef would replace them. Run the installer again without ATOM_REF. Then update with a backup: `$env:ATOM_REF = '$AtomRef'; plusemu-update -UpdateCms"
    }
    return $false
}

function Invoke-CmsGit {
    $cms = Join-Path $HotelRoot 'cms'
    $ErrorActionPreference = 'Continue'   # native stderr is not an error by itself
    $output = @(& git -c "safe.directory=$($cms.Replace('\', '/'))" -C $cms --no-optional-locks @args 2>> $script:Log)
    if ($LASTEXITCODE -ne 0) { throw "git $args failed in $cms. See $script:Log" }
    return $output
}

function Get-CmsChangedFiles { return Invoke-CmsGit status --porcelain --untracked-files=no }

# The commits of the installed Atom CMS that the owner made, newest first.
# Whether the commit that was installed is known.
function Test-CmsBase {
    if (-not $script:Versions.AtomCmsCommit) { return $false }
    try { Invoke-CmsGit cat-file -e "$($script:Versions.AtomCmsCommit)^{commit}" | Out-Null; return $true }
    catch { Write-Log "The installed Atom CMS commit $($script:Versions.AtomCmsCommit) is gone"; return $false }
}

function Get-CmsOwnCommits {
    $shallow = Join-Path (Join-Path (Join-Path $HotelRoot 'cms') '.git') 'shallow'
    $downloaded = @(if (Test-Path $shallow) { Get-Content $shallow })
    $installed = @('--remotes', '--tags')
    # Without a saved commit, every commit on a remote branch or a tag counts as downloaded. Git lists the single commits that the installer downloads in .git\shallow.
    if (Test-CmsBase) { $installed = @($script:Versions.AtomCmsCommit) }
    return Invoke-CmsGit rev-list HEAD --not @installed | Where-Object { $_ -notin $downloaded }
}

# The Atom CMS commit that the installed website, with the owner's commits on top, comes from.
function Get-CmsBaseCommit {
    $own = @(Get-CmsOwnCommits)
    return Invoke-CmsGit rev-list HEAD | Where-Object { $_ -notin $own } | Select-Object -First 1
}

# The commit that a branch, tag or full commit is at now, or nothing.
function Get-AtomRefCommit($Ref) {
    if ($Ref -match '^[0-9a-f]{40}$') { return $Ref }
    $ErrorActionPreference = 'Continue'   # native stderr is not an error by itself
    $lines = @(& git ls-remote $AtomRepo $Ref "refs/tags/$Ref^{}" 2>> $script:Log)
    if ($LASTEXITCODE -ne 0) { return $null }
    $commits = @{}
    foreach ($line in $lines) { $commit, $name = "$line" -split '\s+', 2; $commits[$name] = $commit }
    foreach ($name in "refs/tags/$Ref^{}", "refs/tags/$Ref", "refs/heads/$Ref", $Ref) {
        if ($commits.ContainsKey($name)) { return $commits[$name] }
    }
}

function Test-UserCurrencies($Emulator) {
    $schema = Join-Path (Join-Path $Emulator 'Database') 'FreshInstall.sql'
    return (Test-Path $schema) -and [bool](Select-String -Path $schema -Pattern 'CREATE TABLE `user_currencies`' -SimpleMatch -Quiet)
}

# ATOM_REF when set, $AtomCmsPin for an emulator without user_currencies, otherwise the newest release.
function Get-AtomCmsRef($Emulator) {
    if ($AtomRef -ne 'auto') { return $AtomRef }
    # Newer Atom CMS reads user_currencies (PlusEMU migration 59); older emulator releases need the last commit before that.
    if ($Emulator -and -not (Test-UserCurrencies $Emulator)) { return $AtomCmsPin }
    return Get-ReleaseVersion $AtomCmsRepo ''
}

# The address of the website, which the client, the game connection and the website itself are built from.
function Get-SiteUrl { if ($state.Local) { return 'http://localhost' } return "https://$($state.Domain)" }

function Write-ClientConfig($Dir = (Join-Path (Join-Path $HotelRoot 'client') 'configuration')) {
    # Newer emulators build FurnitureData.json from the furniture table; older ones need the static file.
    $furnidata = '${gamedata.url}/FurnitureData.json?t=%timestamp%'
    try {
        Invoke-WebRequest 'http://127.0.0.1:8080/api/gamedata/furnidata' -UseBasicParsing -TimeoutSec 30 | Out-Null
        $furnidata = "$(Get-SiteUrl)/api/gamedata/furnidata"
    } catch { }
    $values = @{ DOMAIN = $state.Domain; SITE_URL = Get-SiteUrl; SOCKET_URL = $state.WsUrl; FURNIDATA_URL = $furnidata }
    New-Item -ItemType Directory -Force -Path $Dir | Out-Null
    foreach ($file in 'renderer-config.json', 'ui-config.json', 'client-mode.json') {
        $path = Join-Path $Dir $file
        # The owner chooses the client plugins, the themes and the form of the client language, so a rerun keeps them.
        $kept = @{}
        if (Test-Path $path) {
            try {
                $installed = Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json
                foreach ($name in 'plugins.enabled', 'theme.active', 'theme.choices', 'theme.standard', 'base.locale') {
                    if ($installed.PSObject.Properties[$name]) { $kept[$name] = $installed.$name }
                }
            } catch { }
        }
        Render (Join-Path $Templates $file) $path $values
        # The release ships the defaults of every setting it knows. The installer chooses the plugins and the themes itself.
        $example = @{ 'renderer-config.json' = 'renderer-config.json.example.json'; 'ui-config.json' = 'ui-config.example' }[$file]
        if ($example -and (Test-Path (Join-Path $Dir $example))) {
            try {
                $shipped = Get-Content (Join-Path $Dir $example) -Raw -Encoding UTF8 | ConvertFrom-Json
                foreach ($name in 'plugins.enabled', 'theme.active', 'theme.choices', 'theme.standard') { $shipped.PSObject.Properties.Remove($name) }
                $settings = Merge-Json $shipped (Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json)
                Write-Utf8 $path ($settings | ConvertTo-Json -Depth 20)
            } catch { }
        }
        if (-not $kept.Count) { continue }
        $rendered = Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json
        $before = $rendered | ConvertTo-Json -Depth 20
        foreach ($name in $kept.Keys) { Set-JsonValue $rendered $name $kept[$name] }
        $after = $rendered | ConvertTo-Json -Depth 20
        if ($after -cne $before) { Write-Utf8 $path $after }
    }
}

function Initialize-HotelDatabase {
    Step 'Creating the hotel database'
    $password = $state.DbPassword
    Sql "CREATE DATABASE IF NOT EXISTS plus CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci; CREATE USER IF NOT EXISTS 'hotel'@'localhost' IDENTIFIED BY '$password'; ALTER USER 'hotel'@'localhost' IDENTIFIED BY '$password'; GRANT ALL PRIVILEGES ON plus.* TO 'hotel'@'localhost'; FLUSH PRIVILEGES;" | Out-Null
    # The import has no accounts and the website adds the first one, so a database with accounts is a hotel and is never replaced.
    $accounts = '0'
    if ("$(Sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'plus' AND table_name = 'users'")".Trim() -eq '1') {
        $accounts = "$(Sql 'SELECT COUNT(*) FROM users' 'plus')".Trim()
    }
    if ($accounts -eq '0') {
        Sql 'DROP DATABASE plus; CREATE DATABASE plus CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;' | Out-Null
        Import-Database "$HotelRoot\emulator\Database\FreshInstall.sql"
        Ok "Imported the PlusEMU database ($("$(Sql 'SELECT COUNT(*) FROM furniture' 'plus')".Trim()) furniture types)"
    } else {
        Ok 'The database already exists; kept it as it is'
    }
}

function Get-HotelFiles {
    Step 'Downloading the hotel files (furniture, clothes, badges, texts; about 720 MB)'
    $files = Join-Path $HotelRoot 'hotel-files'
    Read-Versions
    $latest = Get-PackVersion
    if ($latest -and (Test-Path $files) -and $script:Versions.AssetsVersion -eq $latest) { Ok "Already downloaded (version $latest)"; return }
    if (-not $latest) { $latest = 'unknown' }
    New-Item -ItemType Directory -Force -Path $files | Out-Null
    $archive = Join-Path $Downloads 'hotel-files.tar.gz'
    $pack = Get-PackLocation
    if (-not (Get-CheckedDownload $pack.Base $pack.Name $archive)) { throw "Downloading the hotel files failed: $AssetPackUrl" }
    # Unpacked over the installed files, so files the owner added stay.
    if ((Invoke-Tar @('-xzf', $archive, '-C', $files)) -ne 0) { throw 'Unpacking the hotel files failed.' }
    Remove-Item $archive
    $script:Versions.AssetsVersion = $latest
    Save-Versions
    Ok 'Hotel files ready'
}

# A local hotel has one visitor address, so the per-IP limits would block the owner's own test clients.
function Disable-EmulatorLimits($Json) {
    if (-not $Json.PSObject.Properties['LoginThrottle']) { $Json | Add-Member -MemberType NoteProperty -Name LoginThrottle -Value ([pscustomobject]@{}) }
    $Json.Nitro | Add-Member -MemberType NoteProperty -Name MaxConnectionsPerIp -Value 0 -Force
    $Json.LoginThrottle | Add-Member -MemberType NoteProperty -Name MaxFailuresPerIp -Value 0 -Force
}

# A private password between the emulator and its camera service, and a photo folder that IIS serves.
function Set-CameraSettings($Json) {
    if (-not $Json.PSObject.Properties['Camera']) { $Json | Add-Member -MemberType NoteProperty -Name Camera -Value ([pscustomobject]@{}) }
    $camera = $Json.Camera
    if (-not $camera.PSObject.Properties['Bearer'] -or "$($camera.Bearer)".Length -lt 32) {
        $camera | Add-Member -MemberType NoteProperty -Name Bearer -Value (New-Secret 48) -Force
    }
    if (-not $camera.PSObject.Properties['OutputDirectory'] -or "$($camera.OutputDirectory)" -in @('', 'camera')) {
        $camera | Add-Member -MemberType NoteProperty -Name OutputDirectory -Value (Join-Path $HotelRoot 'camera') -Force
    }
}

# The emulator would take the first mysqldump on PATH, and a MySQL one cannot back up MariaDB.
function Set-DumpCommand($Json) {
    if (-not $Json.Database.PSObject.Properties['Migrations']) { $Json.Database | Add-Member -MemberType NoteProperty -Name Migrations -Value ([pscustomobject]@{}) }
    $Json.Database.Migrations | Add-Member -MemberType NoteProperty -Name DumpCommand -Value (Join-Path (Split-Path (Get-MariaDb)) 'mariadb-dump.exe') -Force
}

function Start-Emulator {
    Step 'Starting the emulator'
    $out = "$HotelRoot\emulator"
    $config = "$out\Config\config.json"
    $json = Get-Content $config -Raw -Encoding UTF8 | ConvertFrom-Json
    $json.Database.Hostname = '127.0.0.1'; $json.Database.Port = 3306; $json.Database.Username = 'hotel'
    $json.Database.Password = $state.DbPassword; $json.Database.Name = 'plus'
    $json.Flash.Hostname = '127.0.0.1'
    $json.Nitro.Hostname = '127.0.0.1'; $json.Nitro.Port = 2096; $json.Nitro.Name = 'Volt'
    $json.Rcon.Hostname = '127.0.0.1'; $json.Rcon.Port = 30001; $json.Rcon.AllowedAddresses = @('127.0.0.1', 'localhost')
    Set-DumpCommand $json
    if ($state.Local) { Disable-EmulatorLimits $json }
    Set-CameraSettings $json
    if ($script:AirReady) { Set-AirSettings $json }
    Write-Utf8 $config ($json | ConvertTo-Json -Depth 20)
    # Every packet is logged at Trace level by default, which floods the log.
    $nlog = "$out\Config\nlog.config"
    Write-Utf8 $nlog ((Get-Content $nlog -Raw) -replace 'minlevel="Trace"', 'minlevel="Info"')

    # Shawl runs the emulator as a Windows service: it starts with the server, restarts after a
    # crash, and on stop sends Ctrl+C so the emulator saves rooms and inventories before exiting.
    $shawl = "$out\service\shawl.exe"
    if (-not (Test-Path $shawl)) {
        Download 'https://github.com/mtkennerly/shawl/releases/download/v1.9.0/shawl-v1.9.0-win64.zip' "$Downloads\shawl.zip"
        Expand-Archive "$Downloads\shawl.zip" "$out\service" -Force
    }
    if (-not (Get-Service PlusEMU -ErrorAction SilentlyContinue)) {
        Run $shawl add --name PlusEMU --cwd $out --stop-timeout 30000 '--' "$out\Plus Emulator.exe"
        Run sc.exe config PlusEMU start= auto depend= MariaDB DisplayName= 'PlusEMU hotel emulator'
    }
    Restart-Service PlusEMU
    if (Wait-Emulator) { Ok 'The emulator is running (service: PlusEMU)'; return }
    throw "The emulator didn't start. See $out\service\shawl_for_PlusEMU_rCURRENT.log"
}

function Get-NodeExe {
    $local = Join-Path (Join-Path $StateDir 'node') 'node.exe'
    if (Test-Path $local) { return $local }
    return (Get-Command node -ErrorAction Stop).Source
}

# The camera service runs from its own copy of the emulator's CameraRenderer folder, so an update can move the emulator folder.
function Install-CameraService([switch]$KeepStopped) {
    $script:AvatarReady = $false
    $source = Join-Path (Join-Path $HotelRoot 'emulator') 'CameraRenderer'
    $root = Join-Path $HotelRoot 'camera-service'
    $app = Join-Path $root 'app'
    $browsers = Join-Path $root 'browsers'
    $envFile = Join-Path $root 'camera.env'
    $node = Get-NodeExe
    $bin = Split-Path $node
    $config = Get-Content (Join-Path (Join-Path (Join-Path $HotelRoot 'emulator') 'Config') 'config.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $bearer = "$($config.Camera.Bearer)"
    if ($bearer.Length -lt 32) { throw 'The emulator has no camera password.' }
    if (Get-Service PlusEMUCamera -ErrorAction SilentlyContinue) { Stop-Service PlusEMUCamera }
    New-Item -ItemType Directory -Force -Path $root | Out-Null
    if (Test-Path $app) { Remove-Item $app -Recurse -Force }
    Copy-Item $source $app -Recurse
    Push-Location $app
    $previous = $env:PLAYWRIGHT_BROWSERS_PATH
    try {
        Run (Join-Path $bin 'npm.cmd') ci --omit=dev --no-audit --no-fund
        $env:PLAYWRIGHT_BROWSERS_PATH = $browsers
        Run (Join-Path $bin 'npx.cmd') playwright install --only-shell chromium
    } finally {
        $env:PLAYWRIGHT_BROWSERS_PATH = $previous
        Pop-Location
    }
    $photos = Join-Path $HotelRoot 'camera'
    New-Item -ItemType Directory -Force -Path $photos | Out-Null
    $configuration = Join-Path (Join-Path $HotelRoot 'client') 'configuration'
    $avatars = Join-Path $HotelRoot 'avatars'
    $secret = ''
    if (Test-Path (Join-Path $app 'avatar.mjs')) {
        New-Item -ItemType Directory -Force -Path $avatars | Out-Null
        if (Test-Path $envFile) { $secret = Get-EnvValue $envFile 'AVATAR_IMAGER_SECRET' }
        if ($secret -cnotmatch '^[A-Za-z0-9]{48}$') { $secret = New-Secret 48 }
    }
    if (-not (Test-Path $envFile)) { New-Item -ItemType File -Path $envFile | Out-Null }
    Protect-File $envFile
    Write-Utf8 $envFile (@(
        if ($secret) {
            "AVATAR_IMAGER_SECRET=$secret"
            "AVATAR_IMAGER_ROOT=$avatars"
        }
        "CAMERA_RENDERER_SECRET=$bearer"
        'CAMERA_ASSET_LAYOUT=hotel-files'
        "CAMERA_ASSET_ROOT=$(Join-Path $HotelRoot 'hotel-files')"
        "CAMERA_IMAGES_ROOT=$(Join-Path (Join-Path $HotelRoot 'hotel-files') 'c_images')"
        "CAMERA_MEDIA_ROOT=$photos"
        "CAMERA_PAGE_ROOT=$(Join-Path $HotelRoot 'client')"
        "CAMERA_RENDERER_CONFIG=$(Join-Path $configuration 'renderer-config.json')"
        "CAMERA_UI_CONFIG=$(Join-Path $configuration 'ui-config.json')"
        'CAMERA_FURNIDATA_URL=http://127.0.0.1:8080/api/gamedata/furnidata'
        "PLAYWRIGHT_BROWSERS_PATH=$browsers"
    ) -join "`n")
    $shawl = Join-Path $root 'shawl.exe'
    Copy-Item (Join-Path (Join-Path (Join-Path $HotelRoot 'emulator') 'service') 'shawl.exe') $shawl -Force
    if (-not (Get-Service PlusEMUCamera -ErrorAction SilentlyContinue)) {
        Run $shawl add --name PlusEMUCamera --cwd $app '--' $node "--env-file=$envFile" server.mjs
    }
    if ($KeepStopped) { return }
    Run sc.exe config PlusEMUCamera start= auto DisplayName= 'PlusEMU camera (draws the photos)'
    Start-Service PlusEMUCamera
    for ($i = 0; $i -lt 30; $i++) {
        try { Invoke-WebRequest 'http://127.0.0.1:3921/effects' -UseBasicParsing -TimeoutSec 2 | Out-Null; $up = $true } catch { $up = $null -ne $_.Exception.Response }
        if ($up) { $script:AvatarReady = [bool]$secret; return }
        Start-Sleep 1
    }
    throw 'The camera service did not start.'
}

function Install-Camera {
    $script:AvatarReady = $false
    Step 'Setting up the camera'
    if (-not (Test-Path (Join-Path (Join-Path (Join-Path $HotelRoot 'emulator') 'CameraRenderer') 'server.mjs'))) {
        Ok 'Skipped: this PlusEMU release has no camera service yet. Get it later with: plusemu-update'
        return
    }
    try {
        Install-CameraService
        Ok 'Players can take photos (service: PlusEMUCamera)'
    } catch {
        Write-Log "Camera setup failed: $_"
        Say '      The camera could not be set up, so photos do not work yet. The rest of the hotel works.' 'Yellow'
        Say "      Details: $script:Log and $(Join-Path (Join-Path $HotelRoot 'camera-service') 'shawl_for_PlusEMUCamera_rCURRENT.log'). Run the installer again to retry." 'Yellow'
    }
}

# After an update or a restore: the camera service of the emulator that is now installed.
function Update-CameraService {
    if (-not (Test-Path (Join-Path (Join-Path (Join-Path $HotelRoot 'emulator') 'CameraRenderer') 'server.mjs'))) {
        if (Get-Service PlusEMUCamera -ErrorAction SilentlyContinue) {
            Stop-Service PlusEMUCamera
            Run sc.exe config PlusEMUCamera start= disabled
        }
        $script:AvatarReady = $false
        Set-AvatarWebsite
        return
    }
    try {
        $stopped = (Get-ServiceState 'PlusEMUCamera') -eq 'Stopped'
        Install-CameraService -KeepStopped:$stopped
        # Only a running camera draws avatars, so a stopped one leaves their address as it is.
        Set-CameraWebsite -KeepAvatars:$stopped
        if ($stopped) { Ok 'The camera was stopped before, so it stays stopped. Start it with: Start-Service PlusEMUCamera' } else { Ok 'The camera is running' }
    } catch {
        Write-Log "Camera setup failed: $_"
        Say "      The camera could not be set up, so photos do not work. See $script:Log" 'Yellow'
    }
}

function Wait-Emulator {
    # Any HTTP answer from the emulator's web server means it has started; releases differ in their routes.
    for ($i = 0; $i -lt 60; $i++) {
        try { Invoke-WebRequest 'http://127.0.0.1:8080/api/gamedata/furnidata/version' -UseBasicParsing -TimeoutSec 2 | Out-Null; $up = $true } catch { $up = $null -ne $_.Exception.Response }
        if ($up) { return $true }
        Start-Sleep 2
    }
    return $false
}

function Get-EmulatorProcesses {
    $folder = (Join-Path $HotelRoot 'emulator') + '\'
    return @(Get-CimInstance Win32_Process | Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($folder, [StringComparison]::OrdinalIgnoreCase) })
}

function Stop-EmulatorService {
    Stop-Service PlusEMU
    # The service can report "stopped" while shawl or the emulator is still closing.
    for ($i = 0; $i -lt 30 -and (Get-EmulatorProcesses).Count; $i++) { Start-Sleep 2 }
    # Shawl only starts and stops the emulator. A shawl.exe left after the service stopped holds its own file, so it is ended.
    foreach ($process in Get-EmulatorProcesses | Where-Object Name -eq 'shawl.exe') {
        Write-Log "Ending shawl.exe (process $($process.ProcessId)), which still ran after the PlusEMU service stopped"
        Stop-Process -Id $process.ProcessId -Force -ErrorAction SilentlyContinue
        Wait-Process -Id $process.ProcessId -Timeout 10 -ErrorAction SilentlyContinue
    }
    $running = Get-EmulatorProcesses
    if ($running.Count) {
        $names = ($running | ForEach-Object { "$($_.Name) (process $($_.ProcessId))" }) -join ', '
        throw "These programs still run from $(Join-Path $HotelRoot 'emulator') after the PlusEMU service stopped: $names. Close them (for example an emulator you started by hand), then run plusemu-update again."
    }
}

# Windows does not allow moving a folder while a program uses a file in it.
# A program that is still closing or a virus scanner can hold a file for a few seconds.
function Move-Folder($From, $To) {
    for ($i = 1; ; $i++) {
        try { Move-Item -LiteralPath $From $To; return }
        catch {
            Write-Log "Moving $From failed (try $i): $_"
            if ($i -ge 10) {
                throw "Windows did not allow moving $From, because a program still uses a file in it. Close every program and window that has this folder open (for example File Explorer, or a PowerShell window that is in this folder or follows the emulator log), then run plusemu-update again."
            }
            Start-Sleep 3
        }
    }
}

function Start-EmulatorService { Start-Service PlusEMU }

function Get-ThemeName($Answer) {
    switch ("$Answer".Trim().ToLowerInvariant()) {
        { $_ -in '1', 'atom' } { return 'atom' }
        { $_ -in '2', 'dusk' } { return 'dusk' }
        { $_ -in '3', 'official' } { return 'official' }
    }
    return ''
}

function Select-Theme($Backend) {
    $preset = Get-Setting 'PLUSEMU_THEME' ''
    if ($preset) {
        $theme = Get-ThemeName $preset
        if (-not $theme) { throw "Unknown theme: $preset. Choose 1 (atom), 2 (dusk) or 3 (official)." }
        return $theme
    }
    $later = if ($Backend -eq 'rust') { ' You can switch later with: plusemu-update -WebsiteTheme <theme>' } else { ' You can switch later in Housekeeping.' }
    Write-Host "  Website themes: 1) Atom  2) Dusk  3) Official (looks like Habbo).$later"
    while ($true) {
        $theme = Get-ThemeName (Ask 'Website theme (1, 2 or 3)' '2')
        if ($theme) { return $theme }
        Write-Host '  Type 1, 2 or 3.' -ForegroundColor Yellow
    }
}

# The chosen theme for a new website. A finished website keeps the theme its owner chose in housekeeping.
function Get-AtomThemeOption {
    # A new database has no Atom tables until the first atom:install.
    $table = "$(Sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'plus' AND table_name = 'website_installation'")".Trim()
    $done = if ($table -eq '1') { "$(Sql 'SELECT COUNT(*) FROM website_installation WHERE completed = 1' 'plus')".Trim() } else { '0' }
    if ($done -eq '1') { return @() }
    return "--theme=$(Get-SavedWebsiteTheme)"
}

function Get-SavedWebsiteTheme { if ("$($state.Theme)") { return "$($state.Theme)" } return 'dusk' }

function Save-WebsiteTheme($Theme) {
    $state | Add-Member -MemberType NoteProperty -Name Theme -Value $Theme -Force
    Save-State
}

# Run in the website folder. Older websites share one build folder, so the active theme builds last.
function Build-WebsiteThemes($Active) {
    $scripts = (Get-Content package.json -Raw | ConvertFrom-Json).scripts
    foreach ($theme in (Get-ChildItem (Join-Path 'resources' 'themes') -Directory).Name) {
        if ($theme -eq $Active -or -not $scripts."build:$theme") { continue }
        try { Run npm.cmd run "build:$theme" }
        catch { Say "      The $theme theme did not build, so it cannot be switched on yet. Details: $script:Log" 'Yellow' }
    }
    try { Run npm.cmd run "build:$Active" }
    catch { throw "The $Active website theme did not build. Details: $script:Log. Run the installer again to retry." }
}

function Install-Cms {
    Step 'Installing the Atom CMS website'
    $cms = Join-Path $HotelRoot 'cms'
    $envFile = Join-Path $cms '.env'
    $site = Get-SiteUrl
    Push-Location $cms
    New-Item -ItemType Directory -Force -Path (Get-PhpTemp) | Out-Null
    if (-not (Test-Path $envFile)) {
        Copy-Item .env.example $envFile
        Set-EnvValue $envFile 'APP_LOCALE' (Get-HotelLanguage)
    }
    # Laravel trusts the visitor address Cloudflare forwards, but only from Cloudflare itself.
    $proxies = if ($state.Local) { @('127.0.0.1') } else {
        try { Get-CloudflareRanges }
        catch {
            @('173.245.48.0/20', '103.21.244.0/22', '103.22.200.0/22', '103.31.4.0/22', '141.101.64.0/18', '108.162.192.0/18', '190.93.240.0/20',
              '188.114.96.0/20', '197.234.240.0/22', '198.41.128.0/17', '162.158.0.0/15', '104.16.0.0/13', '104.24.0.0/14', '172.64.0.0/13',
              '131.0.72.0/22', '2400:cb00::/32', '2606:4700::/32', '2803:f800::/32', '2405:b500::/32', '2405:8100::/32', '2a06:98c0::/29', '2c0f:f248::/32')
        }
    }
    # http://localhost has no HTTPS, so Atom must not send visitors there or keep its cookies for HTTPS only.
    $https = if ($state.Local) { 'false' } else { 'true' }
    $settings = [ordered]@{
        APP_NAME = $state.HotelName; APP_ENV = 'production'; APP_DEBUG = 'false'; APP_URL = $site; LOG_LEVEL = 'warning'
        DB_CONNECTION = 'mariadb'; DB_HOST = '127.0.0.1'; DB_PORT = '3306'; DB_DATABASE = 'plus'; DB_USERNAME = 'hotel'; DB_PASSWORD = $state.DbPassword
        EMULATOR_DRIVER = 'plus'; CLIENT_NITRO_ENABLED = 'true'; NITRO_CLIENT_PATH = "$site/client"
        RCON_HOST = '127.0.0.1'; RCON_PORT = '30001'; FORCE_HTTPS = $https; SESSION_SECURE_COOKIE = $https
        TRUSTED_PROXIES = ($proxies -join ',')
    }
    if ($script:AirReady) { $settings.AIR_CLIENT_ENABLED = 'true' }
    foreach ($key in $settings.Keys) { Set-EnvValue $envFile $key $settings[$key] }

    $env:COMPOSER_ALLOW_SUPERUSER = '1'; $env:COMPOSER_NO_INTERACTION = '1'
    Run "$PhpDir\composer.bat" install --no-dev --optimize-autoloader
    Run npm.cmd ci --no-audit --no-fund
    $themeOption = @(Get-AtomThemeOption)
    Run "$PhpDir\php.exe" artisan atom:install --emulator=plus @themeOption --skip-build --no-interaction
    if (-not (Test-RustBackend)) { Build-WebsiteThemes "$(Sql "SELECT value FROM website_settings WHERE ``key`` = 'theme'" 'plus')".Trim() }

    $done = Sql 'SELECT COUNT(*) FROM website_installation WHERE completed = 1' 'plus'
    if ("$done".Trim() -ne '1') {
        Repair-AdminPassword
        $settingsFile = Join-Path $env:TEMP 'atom-settings.json'
        Write-Utf8 $settingsFile (@{ hotel_name = $state.HotelName } | ConvertTo-Json)
        $env:ATOM_ADMIN_EMAIL = $state.AdminEmail; $env:ATOM_ADMIN_PASSWORD = $state.AdminPassword
        Run "$PhpDir\php.exe" artisan atom:setup --complete "--settings=$settingsFile" "--admin=$($state.AdminUser)" --no-interaction
        Remove-Item $settingsFile
        # Atom seeds a placeholder "Admin" with a random password, and --admin=admin
        # only promotes it, so set the admin's name, email and password explicitly.
        $env:ADMIN_USER = $state.AdminUser; $env:ADMIN_EMAIL = $state.AdminEmail; $env:ADMIN_PASSWORD = $state.AdminPassword
        $script = Join-Path $env:TEMP 'atom-admin.php'
        Write-Utf8 $script @'
<?php
require 'vendor/autoload.php';
$app = require 'bootstrap/app.php';
$app->make(Illuminate\Contracts\Console\Kernel::class)->bootstrap();
$user = App\Models\User::where('username', getenv('ADMIN_USER'))->firstOrFail();
$user->forceFill(['username' => getenv('ADMIN_USER'), 'mail' => getenv('ADMIN_EMAIL'), 'password' => getenv('ADMIN_PASSWORD')])->save();
'@
        Run "$PhpDir\php.exe" $script
        Remove-Item $script, Env:\ATOM_ADMIN_PASSWORD, Env:\ADMIN_PASSWORD
    }
    $values = @{
        nitro_path = "$site/client"; rcon_ip = '127.0.0.1'; rcon_port = '30001'
        badges_path = "$site/hotel-files/c_images/album1584"; furniture_icons_path = "$site/hotel-files/c_images/hof_furni/icons"
    }
    foreach ($key in $values.Keys) { Sql "UPDATE website_settings SET value = '$($values[$key])' WHERE ``key`` = '$key'" 'plus' | Out-Null }
    if (Test-RustBackend) { Set-PhpHeadless; Build-Housekeeping }
    Run "$PhpDir\php.exe" artisan optimize:clear
    Run "$PhpDir\php.exe" artisan optimize
    Pop-Location
    if (Test-RustBackend) { Remove-WebsiteBuilds }

    $task = Get-ScheduledTask -TaskName 'Atom CMS scheduler' -ErrorAction SilentlyContinue
    if (-not $task) {
        $action = New-ScheduledTaskAction -Execute "$PhpDir\php.exe" -Argument 'artisan schedule:run' -WorkingDirectory $cms
        $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 1)
        Register-ScheduledTask -TaskName 'Atom CMS scheduler' -Action $action -Trigger $trigger -User 'SYSTEM' -RunLevel Highest | Out-Null
    }
    Ok "Website installed (admin: $($state.AdminUser))"
}

# In a Rust hotel, Atom CMS serves housekeeping only. Its scheduler stays: atom-rust's scheduled tasks are the same ones.
function Set-PhpHeadless {
    $cms = Join-Path $HotelRoot 'cms'
    $envFile = Join-Path $cms '.env'
    Set-EnvValue $envFile 'ATOM_MODE' 'headless'
    Set-EnvValue $envFile 'ATOM_FRONTEND_URL' (Get-SiteUrl)
    Set-EnvValue $envFile 'ATOM_CORS_ORIGINS' (Get-SiteUrl)
    # atom-rust names its session cookie from APP_NAME too, so the same name would sign the owner out of one of them.
    Set-EnvValue $envFile 'SESSION_COOKIE' 'atom_housekeeping_session'
}

function Build-Housekeeping {
    $npm = Join-Path (Split-Path (Get-NodeExe)) 'npm.cmd'
    Push-Location (Join-Path $HotelRoot 'cms')
    try {
        if (-not (Test-Path 'node_modules')) { Run $npm ci --no-audit --no-fund }
        Run $npm run build:housekeeping
    } finally {
        Pop-Location
    }
}

# The PHP website themes, which a Rust hotel never shows.
function Remove-WebsiteBuilds {
    foreach ($dir in 'public\build', 'node_modules') {
        $path = Join-Path (Join-Path $HotelRoot 'cms') $dir
        if (Test-Path $path) { Remove-Item $path -Recurse -Force }
    }
}

function Optimize-Cms {
    Push-Location (Join-Path $HotelRoot 'cms')
    try {
        Run "$PhpDir\php.exe" artisan optimize:clear
        Run "$PhpDir\php.exe" artisan optimize
    } finally {
        Pop-Location
    }
}

# Uploads are served through the public/storage junction, which backups and staged copies leave out.
function Set-CmsStorageLink {
    Push-Location (Join-Path $HotelRoot 'cms')
    try { if (-not (Test-Path (Join-Path 'public' 'storage'))) { Run "$PhpDir\php.exe" artisan storage:link } } finally { Pop-Location }
}

# A copy of the installed Atom CMS at $Ref, built in $Dir while the website keeps running.
function New-StagedCms($Ref, $Dir) {
    $cms = Join-Path $HotelRoot 'cms'
    $copy = "$Dir.tar"
    New-Item -ItemType Directory -Force -Path $Dir | Out-Null
    # The running website writes in storage, and that folder moves over as a whole at the end.
    # public/storage is a junction on Windows, which tar would copy as a folder; storage:link makes it again.
    $items = @(Get-ChildItem -LiteralPath $cms -Force | Where-Object { $_.Name -notin 'node_modules', 'storage' } | ForEach-Object { "./$($_.Name)" })
    $code = Invoke-Tar (@('-C', $cms, '--exclude=./public/storage', '-cf', $copy) + $items)
    if ($code -eq 0) { $code = Invoke-Tar @('-xf', $copy, '-C', $Dir) }
    Remove-Item $copy -ErrorAction SilentlyContinue
    if ($code -ne 0 -or @('artisan', '.git' | Where-Object { -not (Test-Path (Join-Path $Dir $_)) }).Count) {
        throw "Could not copy Atom CMS (tar exit code $code). Nothing was changed. Close every program that uses a file in $cms, then run plusemu-update again. See $script:Log"
    }
    foreach ($folder in 'logs', 'framework/cache/data', 'framework/sessions', 'framework/views') { New-Item -ItemType Directory -Force -Path (Join-Path $Dir "storage/$folder") | Out-Null }
    # The old code's cached paths and packages.
    Get-ChildItem (Join-Path (Join-Path $Dir 'bootstrap') 'cache') -Filter '*.php' -ErrorAction SilentlyContinue | Remove-Item
    try { Clone $AtomRepo $Ref $Dir } catch { throw "Could not download Atom CMS $Ref. Nothing was changed. Try again later." }
    $env:COMPOSER_ALLOW_SUPERUSER = '1'; $env:COMPOSER_NO_INTERACTION = '1'
    $env:Path = "$(Split-Path (Get-NodeExe));$env:Path"
    Push-Location $Dir
    try {
        Run "$PhpDir\composer.bat" install --no-dev --optimize-autoloader
        Run npm.cmd ci --no-audit --no-fund
        if (Test-RustBackend) { Run npm.cmd run build:housekeeping }
        else { Build-WebsiteThemes "$(Sql "SELECT value FROM website_settings WHERE ``key`` = 'theme'" 'plus')".Trim() }
    } catch {
        Write-Log "Atom CMS build: $_"
        throw "Atom CMS $Ref did not build. Nothing was changed. Details: $script:Log"
    } finally {
        Pop-Location
    }
}

# The database update, then the staged website in place of the installed one. The old website leaves its place first,
# so it never runs without its settings. Then the files that change while it runs (.env, uploads, logs, logos) move into the new one.
function Install-StagedCms($New, $Old) {
    $cms = Join-Path $HotelRoot 'cms'
    Push-Location $New
    try { Run "$PhpDir\php.exe" artisan migrate --force }
    catch { throw "The Atom CMS database update failed. Details: $script:Log" }
    finally { Pop-Location }
    Move-PartAside 'cms' $Old
    $moved = @()
    try {
        foreach ($path in '.env', 'storage', 'public/assets/images/generated-logos') {
            $live = Join-Path $Old $path
            if (-not (Test-Path $live)) { continue }
            $staged = Join-Path $New $path
            if (Test-Path $staged) { Remove-Item $staged -Recurse -Force }
            New-Item -ItemType Directory -Force -Path (Split-Path $staged) | Out-Null
            Move-Folder $live $staged
            $moved += $path
        }
        Move-Folder $New $cms
    } catch {
        $reason = $_
        foreach ($path in $moved) { Undo-Move (Join-Path $New $path) (Join-Path $Old $path) }
        Undo-Move $Old $cms
        # The old website is whole again, so the restore leaves it alone.
        Remove-RecordPart 'cms'
        throw $reason
    }
    Set-CmsPermissions
    Set-CmsStorageLink
    Optimize-Cms
    if (Test-RustBackend) { Remove-WebsiteBuilds }
}

# Moves a file or folder back to its place, or copies it when a program still uses a file in it.
function Undo-Move($From, $To) {
    try { Move-Folder $From $To; return }
    catch { Write-Log "Copying $From back, because it cannot be moved" }
    Copy-Item -LiteralPath $From $To -Recurse -Force
    # The copy has the uploads twice when the source holds the public/storage junction.
    $link = Join-Path (Join-Path $To 'public') 'storage'
    if (-not (Test-Path $link)) { return }
    if ((Get-Item -LiteralPath $link -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { [IO.Directory]::Delete($link) }
    else { Remove-Item -LiteralPath $link -Recurse -Force }
    Set-CmsPermissions
    Set-CmsStorageLink
}

# ---------------------------------------------------------------- the Rust website
# Atom Nuxt shows the pages and atom-rust answers the API. Atom CMS stays for housekeeping only, on the same database.

# Downloads a release asset and unpacks it into $Dir. $Check is a file every complete release holds.
function Expand-AtomRelease($Repo, $Version, $Asset, $Dir, $Check) {
    New-Item -ItemType Directory -Force -Path $Dir | Out-Null
    $file = Join-Path $Downloads $Asset
    if (-not (Get-CheckedDownload "https://github.com/$Repo/releases/download/$Version" $Asset $file)) {
        throw "Could not download $Asset $Version. Nothing was changed. Try again later."
    }
    $code = 0
    if ($Asset.EndsWith('.zip')) { Expand-Archive $file $Dir -Force } else { $code = Invoke-Tar @('-xzf', $file, '-C', $Dir) }
    Remove-Item $file
    if ($code -ne 0 -or -not (Test-Path (Join-Path $Dir $Check))) { throw "The $Asset $Version download is incomplete. Nothing was changed. Try again later." }
}

function Expand-AtomRust($Version, $Dir) { Expand-AtomRelease $AtomRustRepo $Version 'atom-rust-windows-x86_64.zip' $Dir 'atom-rust.exe' }

function Expand-AtomNuxt($Version, $Dir, $Theme = (Get-SavedWebsiteTheme)) {
    Expand-AtomRelease $AtomNuxtRepo $Version "atom-nuxt-$Theme.tar.gz" $Dir (Join-Path (Join-Path '.output' 'server') 'index.mjs')
}

# atom-rust's .env, from the release's example, with the hotel's settings and the website's key.
function Write-AtomRustEnv($Dir) {
    $cmsEnv = Join-Path (Join-Path $HotelRoot 'cms') '.env'
    $envFile = Join-Path $Dir '.env'
    $logos = Join-Path (Join-Path (Join-Path (Join-Path (Join-Path $HotelRoot 'cms') 'public') 'assets') 'images') 'generated-logos'
    $site = Get-SiteUrl
    $https = if ($state.Local) { 'false' } else { 'true' }
    # IIS connects from 127.0.0.1 and adds the address it got the request from, so atom-rust trusts the proxies Atom CMS trusts, too.
    $proxies = Get-EnvValue $cmsEnv 'TRUSTED_PROXIES'
    if ($proxies -ne '127.0.0.1') { $proxies = "127.0.0.1,$proxies" }
    if (Test-Path $envFile) {
        $locale = Get-EnvValue $envFile 'APP_LOCALE'
    } else {
        Copy-Item (Join-Path $Dir '.env.example') $envFile
        $locale = Get-EnvValue $cmsEnv 'APP_LOCALE'
    }
    if (-not $locale) { $locale = Get-HotelLanguage }
    # Sessions live in files: atom-rust's database sessions do not fit the tables it shares with Atom CMS.
    $settings = [ordered]@{
        APP_NAME = $state.HotelName; APP_ENV = 'production'; APP_DEBUG = 'false'; APP_URL = $site
        APP_KEY = Get-EnvValue $cmsEnv 'APP_KEY'; APP_LOCALE = $locale
        DATABASE_URL = "mariadb://hotel:$([Uri]::EscapeDataString($state.DbPassword))@127.0.0.1:3306/plus"; DB_CONNECTION = 'mariadb'
        SERVER_HOST = '127.0.0.1'; SERVER_PORT = '8100'; SESSION_DRIVER = 'file'; CACHE_STORE = 'memory'; SESSION_SECURE_COOKIE = $https
        TRUSTED_PROXIES = $proxies; ATOM_FRONTEND_URL = $site; ATOM_CORS_ORIGINS = $site; NITRO_CLIENT_PATH = "$site/client"
        RCON_HOST = '127.0.0.1'; RCON_PORT = '30001'; GENERATED_LOGO_PATH = $logos; LOG_LEVEL = 'warning'
    }
    foreach ($key in 'AIR_CLIENT_ENABLED', 'AVATAR_IMAGER_SECRET', 'AVATAR_IMAGER_URL') {
        $value = Get-EnvValue $cmsEnv $key
        if ($value) { $settings[$key] = $value }
    }
    foreach ($key in $settings.Keys) { Set-EnvValue $envFile $key $settings[$key] }
    # Only administrators and the service, which runs as SYSTEM, may read the database password and the key.
    Protect-File $envFile
    $storage = Join-Path $Dir 'storage'
    New-Item -ItemType Directory -Force -Path (Join-Path (Join-Path $storage 'framework') 'sessions'), $logos | Out-Null
    Run icacls.exe $storage /grant '*S-1-5-18:(OI)(CI)M' /Q
}

# Puts the unpacked release $New in place of the installed folder $Name. The items in $Keep move over from the installed one.
function Install-Folder($New, $Name, [string[]]$Keep = @()) {
    $dir = Join-Path $HotelRoot $Name
    $old = if ($script:Work) { Join-Path $script:Work "$Name.old" } else { "$dir.old-$([guid]::NewGuid().ToString('N').Substring(0, 8))" }
    if ($Name -ne 'atom-nuxt') { Stop-AtomServices } elseif (Get-Service AtomNuxt -ErrorAction SilentlyContinue) { Stop-Service AtomNuxt }
    if (Test-Path $dir) { Move-PartAside $Name $old }
    foreach ($item in $Keep) {
        if (Test-Path (Join-Path $old $item)) { Move-Item (Join-Path $old $item) (Join-Path $New $item) }
    }
    Move-Item $New $dir
    if (Test-Path $old) { Remove-Item $old -Recurse -Force }
}

# The release in place of the installed one with its .env and sessions, then the settings and the database.
function Install-AtomRust($New) {
    $dir = Join-Path $HotelRoot 'atom-rust'
    if ($New) { Install-Folder $New 'atom-rust' '.env', 'storage' }
    Write-AtomRustEnv $dir
    Push-Location $dir
    try { Run (Join-Path $dir 'atom-rust.exe') migrate --force } finally { Pop-Location }
}

function Stop-AtomServices {
    foreach ($name in 'AtomNuxt', 'AtomRust') {
        if (Get-Service $name -ErrorAction SilentlyContinue) { Stop-Service $name }
    }
}

# Shawl runs both programs as services that start with Windows. Its copy stays outside the folders an update replaces.
function Start-AtomServices {
    $service = Join-Path $HotelRoot 'atom-services'
    $shawl = Join-Path $service 'shawl.exe'
    $rust = Join-Path $HotelRoot 'atom-rust'
    $nuxtEnv = Join-Path $service 'nuxt.env'
    New-Item -ItemType Directory -Force -Path $service | Out-Null
    if (-not (Test-Path $shawl)) { Copy-Item (Join-Path (Join-Path (Join-Path $HotelRoot 'emulator') 'service') 'shawl.exe') $shawl }
    Write-Utf8 $nuxtEnv "HOST=127.0.0.1`nPORT=3100`nNUXT_BACKEND_URL=http://127.0.0.1:8100`nNODE_ENV=production`n"
    if (-not (Get-Service AtomRust -ErrorAction SilentlyContinue)) {
        Run $shawl add --name AtomRust --cwd $rust '--' (Join-Path $rust 'atom-rust.exe')
        Run sc.exe config AtomRust start= auto depend= MariaDB DisplayName= 'atom-rust (the website API)'
    }
    if (-not (Get-Service AtomNuxt -ErrorAction SilentlyContinue)) {
        Run $shawl add --name AtomNuxt --cwd (Join-Path $HotelRoot 'atom-nuxt') '--' (Get-NodeExe) "--env-file=$nuxtEnv" '.output\server\index.mjs'
        Run sc.exe config AtomNuxt start= auto depend= AtomRust DisplayName= 'Atom Nuxt (the website pages)'
    }
    Stop-AtomServices
    Start-Service AtomRust, AtomNuxt
    foreach ($name in 'AtomRust', 'AtomNuxt') { Wait-AtomService $name }
}

function Wait-AtomService($Name) {
    $port = if ($Name -eq 'AtomRust') { 8100 } else { 3100 }
    for ($i = 0; $i -lt 60; $i++) {
        if (Test-PortAnswers $port) { return }
        Start-Sleep 1
    }
    throw "The $Name service does not answer on port $port. See $(Join-Path $HotelRoot 'atom-services')\shawl_for_${Name}_rCURRENT.log"
}

# A new install, or a rerun that keeps the installed releases.
function Install-RustWebsite {
    Step 'Installing the Rust website (Atom Nuxt and atom-rust)'
    $new = $null
    if (-not (Test-Path (Join-Path (Join-Path $HotelRoot 'atom-rust') 'atom-rust.exe'))) {
        $script:Versions.AtomRust = Get-ReleaseVersion $AtomRustRepo ''
        if (-not $script:Versions.AtomRust) { throw "Could not find the latest atom-rust release. Check the server's internet connection." }
        $new = Join-Path $HotelRoot 'atom-rust.new'
        if (Test-Path $new) { Remove-Item $new -Recurse -Force }
        Expand-AtomRust $script:Versions.AtomRust $new
    }
    Install-AtomRust $new
    Save-Versions
    if (-not (Test-Path (Join-Path (Join-Path (Join-Path (Join-Path $HotelRoot 'atom-nuxt') '.output') 'server') 'index.mjs'))) {
        $script:Versions.AtomNuxt = Get-ReleaseVersion $AtomNuxtRepo ''
        if (-not $script:Versions.AtomNuxt) { throw "Could not find the latest Atom Nuxt release. Check the server's internet connection." }
        $new = Join-Path $HotelRoot 'atom-nuxt.new'
        if (Test-Path $new) { Remove-Item $new -Recurse -Force }
        Expand-AtomNuxt $script:Versions.AtomNuxt $new
        Install-Folder $new 'atom-nuxt'
        Save-Versions
    }
    Start-AtomServices
    Ok "The website runs on Atom Nuxt $($script:Versions.AtomNuxt) and atom-rust $($script:Versions.AtomRust) (services AtomNuxt and AtomRust)"
    Get-WebsiteSource
}

# The owner's copy to change: cloned once, then later runs and updates never touch it.
function Get-WebsiteSource {
    $root = Join-Path $HotelRoot 'source'
    New-Item -ItemType Directory -Force -Path $root | Out-Null
    foreach ($item in @(@('atom-rust', $AtomRustRepo, $script:Versions.AtomRust), @('atom-nuxt', $AtomNuxtRepo, $script:Versions.AtomNuxt))) {
        $name, $repo, $version = $item
        $dir = Join-Path $root $name
        if (Test-Path (Join-Path $dir '.git')) { continue }
        $new = "$dir.new"
        if (Test-Path $new) { Remove-Item $new -Recurse -Force }
        $branch = if ($version) { @('--branch', $version) } else { @() }
        try {
            Run git clone -q @branch "https://github.com/$repo.git" $new
            Move-Item $new $dir
        } catch {
            if (Test-Path $new) { Remove-Item $new -Recurse -Force }
            Say "      Could not download the $name source code. Get it later with: git clone $(if ($version) { "--branch $version " })https://github.com/$repo.git $dir" 'Yellow'
        }
    }
    if ((Test-Path (Join-Path $root 'atom-rust\.git')) -and (Test-Path (Join-Path $root 'atom-nuxt\.git'))) { Ok "Your copy of the source code is in $root. How to build and use it: see `"Change the Rust website`" in the installer README" }
}

function Set-AvatarWebsite {
    $cms = Join-Path $HotelRoot 'cms'
    $envFile = Join-Path $cms '.env'
    if (-not (Test-Path $envFile)) { return }
    $secret = ''
    $current = Get-EnvValue $envFile 'AVATAR_IMAGER_SECRET'
    if ($script:AvatarReady -and (Test-Path (Join-Path $cms 'app/Http/Controllers/Api/AvatarImageController.php'))) {
        $secret = Get-EnvValue (Join-Path $HotelRoot 'camera-service/camera.env') 'AVATAR_IMAGER_SECRET'
    }
    if (-not $secret -and -not $current) { return }

    Import-Module WebAdministration
    $apphost = 'MACHINE/WEBROOT/APPHOST'
    $rules = 'system.webServer/rewrite/globalRules'
    $rule = "$rules/rule[@name='PlusEMU avatars']"
    if (Get-WebConfiguration -PSPath $apphost -Filter $rule) { Clear-WebConfiguration -PSPath $apphost -Filter $rule }
    if ($secret) {
        # The camera verifies each signature and caches the image. Its rule must run before Nuxt.
        Add-WebConfigurationProperty -PSPath $apphost -Filter $rules -Name '.' -AtIndex 0 -Value @{ name = 'PlusEMU avatars'; stopProcessing = 'True' }
        Set-WebConfigurationProperty -PSPath $apphost -Filter "$rule/match" -Name 'url' -Value '^avatars/v[0-9]+/[a-z0-9.-]+/[a-f0-9]{16}\.[a-z0-9-]+\.png$'
        Add-WebConfigurationProperty -PSPath $apphost -Filter "$rule/conditions" -Name '.' -Value @{ input = '{HTTP_HOST}'; pattern = "^$([regex]::Escape($state.Domain))$" }
        Add-WebConfigurationProperty -PSPath $apphost -Filter "$rule/conditions" -Name '.' -Value @{ input = '{HTTP_REFERER}'; pattern = "^($|$([regex]::Escape((Get-SiteUrl)))/)" }
        Set-WebConfigurationProperty -PSPath $apphost -Filter "$rule/action" -Name 'type' -Value 'Rewrite'
        Set-WebConfigurationProperty -PSPath $apphost -Filter "$rule/action" -Name 'url' -Value 'http://127.0.0.1:3921/{R:0}'
    }
    $official = 'https://www.habbo.com/habbo-imaging/avatarimage?figure='
    $route = "$(Get-SiteUrl)/api/avatar-image?figure="
    $imager = "$(Sql "SELECT value FROM website_settings WHERE ``key`` = 'avatar_imager'" 'plus')".Trim()
    Push-Location $cms
    try {
        $rust = Join-Path $HotelRoot 'atom-rust/.env'
        if ($current -cne $secret -or ((Test-Path $rust) -and (Get-EnvValue $rust 'AVATAR_IMAGER_SECRET') -cne $secret)) {
            Set-WebsiteSetting 'AVATAR_IMAGER_SECRET' $secret
            if (Test-Path 'bootstrap/cache/config.php') { Run "$PhpDir\php.exe" artisan config:cache }
        }
        if (($secret -and $imager -eq $official) -or (-not $secret -and $imager -eq $route)) {
            $value = if ($secret) { $route } else { $official }
            Sql "UPDATE website_settings SET value = '$value' WHERE ``key`` = 'avatar_imager'" 'plus' | Out-Null
            Run "$PhpDir\php.exe" artisan cache:forget website_settings
        }
    } finally { Pop-Location }
}

# Camera photos and room thumbnails, written by the emulator, at /camera/. Only PNG files are served.
function Set-CameraWebsite([switch]$KeepAvatars) {
    Import-Module WebAdministration
    $photos = Join-Path $HotelRoot 'camera'
    New-Item -ItemType Directory -Force -Path $photos | Out-Null
    if (-not (Get-WebVirtualDirectory -Site 'Hotel' -Name 'camera')) { New-WebVirtualDirectory -Site 'Hotel' -Name 'camera' -PhysicalPath $photos | Out-Null }
    Write-Utf8 (Join-Path $photos 'web.config') @'
<?xml version="1.0" encoding="UTF-8"?>
<configuration>
  <system.webServer>
    <staticContent><clientCache cacheControlMode="DisableCache" /></staticContent>
    <security><requestFiltering><fileExtensions allowUnlisted="false"><add fileExtension=".png" allowed="true" /></fileExtensions></requestFiltering></security>
    <httpProtocol><customHeaders><remove name="X-Content-Type-Options" /><add name="X-Content-Type-Options" value="nosniff" /></customHeaders></httpProtocol>
  </system.webServer>
</configuration>
'@
    Run icacls.exe $photos /grant '*S-1-5-32-568:(OI)(CI)RX' '*S-1-5-17:(OI)(CI)RX' /Q
    if (-not $KeepAvatars) { Set-AvatarWebsite }
}

# The website part of a Rust hotel, after the hotel's own rules. Global rules run before Atom's web.config and IIS's
# default document, so "/" reaches Nuxt although the site's folder is cms\public.
function Set-RustIisRules {
    Import-Module WebAdministration
    $apphost = 'MACHINE/WEBROOT/APPHOST'
    $rules = 'system.webServer/rewrite/globalRules'
    Remove-RustIisRules
    $nuxt = Join-Path (Join-Path (Join-Path (Join-Path $HotelRoot 'atom-nuxt') '.output') 'public') '_nuxt'
    if (-not (Get-WebVirtualDirectory -Site 'Hotel' -Name '_nuxt')) { New-WebVirtualDirectory -Site 'Hotel' -Name '_nuxt' -PhysicalPath $nuxt | Out-Null }
    $cache = 'system.webServer/staticContent/clientCache'
    Set-WebConfigurationProperty -PSPath $apphost -Location 'Hotel/_nuxt' -Filter $cache -Name 'cacheControlMode' -Value 'UseMaxAge'
    Set-WebConfigurationProperty -PSPath $apphost -Location 'Hotel/_nuxt' -Filter $cache -Name 'cacheControlMaxAge' -Value '365.00:00:00'
    Set-WebConfigurationProperty -PSPath $apphost -Location 'Hotel/_nuxt' -Filter $cache -Name 'cacheControlCustom' -Value 'public, immutable'
    $variables = 'system.webServer/rewrite/allowedServerVariables'
    if (-not (Get-WebConfiguration -PSPath $apphost -Filter "$variables/add[@name='HTTP_X_FORWARDED_PROTO']")) {
        Add-WebConfigurationProperty -PSPath $apphost -Filter $variables -Name '.' -Value @{ name = 'HTTP_X_FORWARDED_PROTO' }
    }
    $proto = if ($state.Local) { 'http' } else { 'https' }
    # The site itself serves the virtual folders, Atom CMS's files, housekeeping and Livewire; atom-rust the API; Nuxt the rest.
    $targets = @(
        @('^((client|hotel-files|camera|_nuxt|assets|storage|build-housekeeping|vendor|housekeeping|livewire(-[a-z0-9]+)?)(/.*)?|(css|js|fonts)/filament/.*)$', ''),
        @('^((api|install)(/.*)?)$', 'http://127.0.0.1:8100/{R:1}'),
        @('^(.*)$', 'http://127.0.0.1:3100/{R:1}')
    )
    for ($i = 0; $i -lt $RustIisRules.Count; $i++) {
        $rule = "$rules/rule[@name='$($RustIisRules[$i])']"
        Add-WebConfigurationProperty -PSPath $apphost -Filter $rules -Name '.' -Value @{ name = $RustIisRules[$i]; stopProcessing = 'True' }
        Set-WebConfigurationProperty -PSPath $apphost -Filter "$rule/match" -Name 'url' -Value $targets[$i][0]
        Add-WebConfigurationProperty -PSPath $apphost -Filter "$rule/conditions" -Name '.' -Value @{ input = '{HTTP_HOST}'; pattern = "^$([regex]::Escape($state.Domain))$" }
        if (-not $targets[$i][1]) { Set-WebConfigurationProperty -PSPath $apphost -Filter "$rule/action" -Name 'type' -Value 'None'; continue }
        Add-WebConfigurationProperty -PSPath $apphost -Filter "$rule/serverVariables" -Name '.' -Value @{ name = 'HTTP_X_FORWARDED_PROTO'; value = $proto }
        Set-WebConfigurationProperty -PSPath $apphost -Filter "$rule/action" -Name 'type' -Value 'Rewrite'
        Set-WebConfigurationProperty -PSPath $apphost -Filter "$rule/action" -Name 'url' -Value $targets[$i][1]
    }
    # Atom Nuxt ships images under /assets/ too, so a file Atom CMS does not have comes from Nuxt. Only site rules can
    # check for a file, and they run before Atom's web.config.
    $rule = "system.webServer/rewrite/rules/rule[@name='PlusEMU Atom Nuxt assets']"
    Add-WebConfigurationProperty -PSPath $apphost -Location 'Hotel' -Filter 'system.webServer/rewrite/rules' -Name '.' -Value @{ name = 'PlusEMU Atom Nuxt assets'; stopProcessing = 'True' }
    Set-WebConfigurationProperty -PSPath $apphost -Location 'Hotel' -Filter "$rule/match" -Name 'url' -Value '^assets/.*$'
    Add-WebConfigurationProperty -PSPath $apphost -Location 'Hotel' -Filter "$rule/conditions" -Name '.' -Value @{ input = '{REQUEST_FILENAME}'; matchType = 'IsFile'; negate = 'True' }
    Set-WebConfigurationProperty -PSPath $apphost -Location 'Hotel' -Filter "$rule/action" -Name 'type' -Value 'Rewrite'
    Set-WebConfigurationProperty -PSPath $apphost -Location 'Hotel' -Filter "$rule/action" -Name 'url' -Value 'http://127.0.0.1:3100/{R:0}'
}

function Remove-RustIisRules {
    Import-Module WebAdministration
    $apphost = 'MACHINE/WEBROOT/APPHOST'
    foreach ($name in $RustIisRules) {
        $rule = "system.webServer/rewrite/globalRules/rule[@name='$name']"
        if (Get-WebConfiguration -PSPath $apphost -Filter $rule) { Clear-WebConfiguration -PSPath $apphost -Filter $rule }
    }
    $rule = "system.webServer/rewrite/rules/rule[@name='PlusEMU Atom Nuxt assets']"
    if (Get-WebConfiguration -PSPath $apphost -Location 'Hotel' -Filter $rule) { Clear-WebConfiguration -PSPath $apphost -Location 'Hotel' -Filter $rule }
}

function Set-IisSite {
    $isLocal = [bool]$state.Local
    if ($isLocal) { Step 'Configuring the IIS website for http://localhost' } else { Step 'Configuring the IIS website, HTTPS and the firewall' }
    Import-Module WebAdministration
    $domain = $state.Domain
    $site = 'Hotel'
    $pool = 'Hotel'
    $apphost = 'MACHINE/WEBROOT/APPHOST'

    # PHP through FastCGI.
    $cgi = "$PhpDir\php-cgi.exe"
    if (-not (Get-WebConfiguration -PSPath $apphost -Filter "system.webServer/fastCgi/application[@fullPath='$cgi']")) {
        Add-WebConfiguration -PSPath $apphost -Filter 'system.webServer/fastCgi' -Value @{ fullPath = $cgi; maxInstances = 0; instanceMaxRequests = 10000; activityTimeout = 600; requestTimeout = 600 }
    }
    if (-not (Get-WebConfiguration -PSPath $apphost -Filter "system.webServer/handlers/add[@name='PHP_via_FastCGI']")) {
        Add-WebConfiguration -PSPath $apphost -Filter 'system.webServer/handlers' -AtIndex 0 -Value @{ name = 'PHP_via_FastCGI'; path = '*.php'; verb = '*'; modules = 'FastCgiModule'; scriptProcessor = $cgi; resourceType = 'Either' }
    }
    foreach ($type in @(@('.hab', 'application/octet-stream'), @('.nitro', 'application/octet-stream'), @('.jsonc', 'application/json'), @('.wasm', 'application/wasm'),
                        @('.ogg', 'audio/ogg'), @('.webp', 'image/webp'), @('.json', 'application/json'))) {
        if (-not (Get-WebConfiguration -PSPath $apphost -Filter "system.webServer/staticContent/mimeMap[@fileExtension='$($type[0])']")) {
            Add-WebConfiguration -PSPath $apphost -Filter 'system.webServer/staticContent' -Value @{ fileExtension = $type[0]; mimeType = $type[1] }
        }
    }
    if (Get-WebConfiguration -PSPath $apphost -Filter "system.webServer/httpProtocol/customHeaders/add[@name='X-Powered-By']") {
        Remove-WebConfigurationProperty -PSPath $apphost -Filter 'system.webServer/httpProtocol/customHeaders' -Name 'collection' -AtElement @{ name = 'X-Powered-By' }
    }

    # Without a site for bare IP requests, IIS answers them with an error instead of a page.
    # On a PC, IIS's own welcome site would answer every address on the network. A site the owner changed stays.
    $default = Get-Website -Name 'Default Web Site' -ErrorAction SilentlyContinue
    if ($default -and (-not $isLocal -or (Test-StockIisSite $default))) { Remove-Website -Name 'Default Web Site' }

    if (-not (Test-Path "IIS:\AppPools\$pool")) { New-WebAppPool -Name $pool | Out-Null }
    Set-ItemProperty "IIS:\AppPools\$pool" -Name managedRuntimeVersion -Value ''
    if (-not (Get-Website -Name $site -ErrorAction SilentlyContinue)) {
        if ($isLocal) { New-Website -Name $site -PhysicalPath "$HotelRoot\cms\public" -ApplicationPool $pool -IPAddress '127.0.0.1' -HostHeader $domain -Port 80 | Out-Null }
        else { New-Website -Name $site -PhysicalPath "$HotelRoot\cms\public" -ApplicationPool $pool -HostHeader $domain -Port 80 | Out-Null }
    }
    if (-not (Get-WebConfiguration -PSPath $apphost -Location $site -Filter "system.webServer/defaultDocument/files/add[@value='index.php']")) {
        Add-WebConfigurationProperty -PSPath $apphost -Location $site -Filter 'system.webServer/defaultDocument/files' -Name '.' -Value @{ value = 'index.php' } -AtIndex 0
    }
    # Built website files get a new name when they change, so browsers keep them for a year. Images and fonts for a day,
    # because the website writes some, such as its logo, again under the same name.
    $cache = 'system.webServer/staticContent/clientCache'
    foreach ($folder in @(@('build', '365.00:00:00', 'public, immutable'), @('assets', '1.00:00:00', ''))) {
        Set-WebConfigurationProperty -PSPath $apphost -Location "$site/$($folder[0])" -Filter $cache -Name 'cacheControlMode' -Value 'UseMaxAge'
        Set-WebConfigurationProperty -PSPath $apphost -Location "$site/$($folder[0])" -Filter $cache -Name 'cacheControlMaxAge' -Value $folder[1]
        if ($folder[2]) { Set-WebConfigurationProperty -PSPath $apphost -Location "$site/$($folder[0])" -Filter $cache -Name 'cacheControlCustom' -Value $folder[2] }
    }
    if ($isLocal) {
        # Only this PC: browsers try ::1 for localhost before 127.0.0.1.
        foreach ($binding in '127.0.0.1:80:localhost', '[::1]:80:localhost') {
            if (-not (Get-WebBinding -Name $site | Where-Object { $_.bindingInformation -eq $binding })) {
                New-ItemProperty "IIS:\Sites\$site" -Name bindings -Value @{ protocol = 'http'; bindingInformation = $binding } | Out-Null
            }
        }
    } else {
        $hosts = @($domain, "www.$domain")
        if ($WsHost -ne $domain) { $hosts += $WsHost }
        $cert = Get-ChildItem Cert:\LocalMachine\My | Where-Object { $_.Subject -eq "CN=$domain" } | Select-Object -First 1
        if (-not $cert) {
            $cert = New-SelfSignedCertificate -DnsName $domain, "*.$domain" -CertStoreLocation Cert:\LocalMachine\My -NotAfter (Get-Date).AddYears(10)
        }
        foreach ($name in $hosts) {
            if (-not (Get-WebBinding -Name $site -Protocol http -HostHeader $name -Port 80)) { New-WebBinding -Name $site -Protocol http -Port 80 -HostHeader $name }
            if (-not (Get-WebBinding -Name $site -Protocol https -HostHeader $name -Port 443)) {
                New-WebBinding -Name $site -Protocol https -Port 443 -HostHeader $name -SslFlags 1
                (Get-WebBinding -Name $site -Protocol https -HostHeader $name -Port 443).AddSslCertificate($cert.Thumbprint, 'My')
            }
        }
    }
    foreach ($dir in @(@('client', "$HotelRoot\client"), @('hotel-files', "$HotelRoot\hotel-files"))) {
        if (-not (Get-WebVirtualDirectory -Site $site -Name $dir[0])) { New-WebVirtualDirectory -Site $site -Name $dir[0] -PhysicalPath $dir[1] | Out-Null }
    }
    Set-CameraWebsite
    Write-Utf8 "$HotelRoot\hotel-files\web.config" @'
<?xml version="1.0" encoding="UTF-8"?>
<configuration>
  <system.webServer>
    <staticContent><clientCache cacheControlMode="UseMaxAge" cacheControlMaxAge="7.00:00:00" /></staticContent>
  </system.webServer>
</configuration>
'@
    Write-Utf8 "$HotelRoot\client\web.config" @'
<?xml version="1.0" encoding="UTF-8"?>
<configuration>
  <system.webServer>
    <defaultDocument><files><clear /><add value="index.html" /></files></defaultDocument>
    <staticContent><clientCache cacheControlMode="DisableCache" /></staticContent>
  </system.webServer>
  <location path="assets"><system.webServer><staticContent><clientCache cacheControlMode="UseMaxAge" cacheControlMaxAge="365.00:00:00" /></staticContent></system.webServer></location>
  <location path="src/assets"><system.webServer><staticContent><clientCache cacheControlMode="UseMaxAge" cacheControlMaxAge="365.00:00:00" /></staticContent></system.webServer></location>
</configuration>
'@

    # Global rules run before Atom's own web.config rules: send www to the main
    # domain, and hand the game's WebSocket and the emulator's two web endpoints
    # (furnidata built from the furniture table, badge rarity) to the emulator.
    $rules = 'system.webServer/rewrite/globalRules'
    foreach ($name in 'PlusEMU www', 'PlusEMU websocket', 'PlusEMU endpoints') {
        if (Get-WebConfiguration -PSPath $apphost -Filter "$rules/rule[@name='$name']") { Clear-WebConfiguration -PSPath $apphost -Filter "$rules/rule[@name='$name']" }
    }
    if (-not $isLocal) {
        Add-WebConfigurationProperty -PSPath $apphost -Filter $rules -Name '.' -Value @{ name = 'PlusEMU www'; stopProcessing = 'True' }
        Set-WebConfigurationProperty -PSPath $apphost -Filter "$rules/rule[@name='PlusEMU www']/match" -Name 'url' -Value '(.*)'
        Add-WebConfigurationProperty -PSPath $apphost -Filter "$rules/rule[@name='PlusEMU www']/conditions" -Name '.' -Value @{ input = '{HTTP_HOST}'; pattern = "^www\.$([regex]::Escape($domain))$" }
        $action = "$rules/rule[@name='PlusEMU www']/action"
        Set-WebConfigurationProperty -PSPath $apphost -Filter $action -Name 'type' -Value 'Redirect'
        Set-WebConfigurationProperty -PSPath $apphost -Filter $action -Name 'url' -Value "https://$domain/{R:1}"
        Set-WebConfigurationProperty -PSPath $apphost -Filter $action -Name 'redirectType' -Value 'Permanent'
    }

    Add-WebConfigurationProperty -PSPath $apphost -Filter $rules -Name '.' -Value @{ name = 'PlusEMU websocket'; stopProcessing = 'True' }
    Set-WebConfigurationProperty -PSPath $apphost -Filter "$rules/rule[@name='PlusEMU websocket']/match" -Name 'url' -Value "^$([regex]::Escape($WsPath))$"
    Add-WebConfigurationProperty -PSPath $apphost -Filter "$rules/rule[@name='PlusEMU websocket']/conditions" -Name '.' -Value @{ input = '{HTTP_HOST}'; pattern = "^$([regex]::Escape($WsHost))$" }
    Add-WebConfigurationProperty -PSPath $apphost -Filter "$rules/rule[@name='PlusEMU websocket']/conditions" -Name '.' -Value @{ input = '{HTTP_ORIGIN}'; pattern = "^$([regex]::Escape((Get-SiteUrl)))$" }
    $action = "$rules/rule[@name='PlusEMU websocket']/action"
    Set-WebConfigurationProperty -PSPath $apphost -Filter $action -Name 'type' -Value 'Rewrite'
    Set-WebConfigurationProperty -PSPath $apphost -Filter $action -Name 'url' -Value 'http://127.0.0.1:2096/'
    # The emulator sees IIS as the peer, so it reads the visitor's address from X-Real-IP. Cloudflare sends it as CF-Connecting-IP.
    $variables = 'system.webServer/rewrite/allowedServerVariables'
    if (-not (Get-WebConfiguration -PSPath $apphost -Filter "$variables/add[@name='HTTP_X_REAL_IP']")) {
        Add-WebConfigurationProperty -PSPath $apphost -Filter $variables -Name '.' -Value @{ name = 'HTTP_X_REAL_IP' }
    }
    $visitor = if ($isLocal) { '{REMOTE_ADDR}' } else { '{HTTP_CF_CONNECTING_IP}' }
    Add-WebConfigurationProperty -PSPath $apphost -Filter "$rules/rule[@name='PlusEMU websocket']/serverVariables" -Name '.' -Value @{ name = 'HTTP_X_REAL_IP'; value = $visitor }

    Add-WebConfigurationProperty -PSPath $apphost -Filter $rules -Name '.' -Value @{ name = 'PlusEMU endpoints'; stopProcessing = 'True' }
    Set-WebConfigurationProperty -PSPath $apphost -Filter "$rules/rule[@name='PlusEMU endpoints']/match" -Name 'url' -Value '^api/(gamedata/furnidata|badges/leaderboard)$'
    Add-WebConfigurationProperty -PSPath $apphost -Filter "$rules/rule[@name='PlusEMU endpoints']/conditions" -Name '.' -Value @{ input = '{HTTP_HOST}'; pattern = "^$([regex]::Escape($domain))$" }
    $action = "$rules/rule[@name='PlusEMU endpoints']/action"
    Set-WebConfigurationProperty -PSPath $apphost -Filter $action -Name 'type' -Value 'Rewrite'
    Set-WebConfigurationProperty -PSPath $apphost -Filter $action -Name 'url' -Value 'http://127.0.0.1:8080/api/{R:1}'
    if ($script:AirReady) { Set-AirWebsite }
    if (Test-RustBackend) { Set-RustIisRules }

    Set-CmsPermissions
    Set-HotelPermissions
    Set-IisLimits $site $isLocal
    Start-Website -Name $site -ErrorAction SilentlyContinue
    if ((Get-WebAppPoolState -Name $pool).Value -eq 'Started') { Restart-WebAppPool -Name $pool } else { Start-WebAppPool -Name $pool }
    Ok "IIS serves $(Get-SiteUrl)"
    # A local install opens no port in the firewall and leaves its rules as they are.
    if ($isLocal) { return }

    # A new rule lets every address in until Update-CloudflareFirewall has limited it to Cloudflare.
    foreach ($port in 80, 443) {
        if (-not (Get-NetFirewallRule -Name "PlusEMU-$port" -ErrorAction SilentlyContinue)) {
            New-NetFirewallRule -Name "PlusEMU-$port" -DisplayName "Hotel website (TCP $port)" -Direction Inbound -Protocol TCP -LocalPort $port -Action Allow | Out-Null
        }
    }
    Ok 'Firewall allows HTTP and HTTPS (the database and emulator stay private)'
    if ($script:AirReady) {
        Set-AirFirewall
        Ok "Firewall allows the AIR client's game port $AirPort from every address (rule plusemu-air-$AirPort)"
    }
    Write-CloudflareCommand
    # The health check reads the result from the Cloudflare log.
    $installLog = $script:Log
    $script:Log = $CloudflareLog
    try {
        try { Update-CloudflareFirewall } finally { $script:Log = $installLog }
        Ok "HTTP and HTTPS are accepted only from Cloudflare's addresses, refreshed every Sunday at 03:00 (task: PlusEMU Cloudflare addresses)"
    } catch {
        Write-Log "$_"
        Say "      Could not download Cloudflare's addresses, so the website firewall was left as it is. Try again later: Start-ScheduledTask 'PlusEMU Cloudflare addresses'" 'Yellow'
    }
}

# Cloudflare's published address ranges. Throws unless both lists download and every entry is a range of the right kind.
function Get-CloudflareRanges {
    $ranges = @()
    foreach ($version in 4, 6) {
        $text = (Invoke-WebRequest "https://www.cloudflare.com/ips-v$version" -UseBasicParsing -TimeoutSec 20).Content
        $list = @("$text" -split '\s+' | Where-Object { $_ })
        if (-not $list) { throw "Cloudflare's IPv$version list is empty." }
        $shape = if ($version -eq 4) { '^\d{1,3}(\.\d{1,3}){3}/\d{1,2}$' } else { '^[0-9a-fA-F:]*:[0-9a-fA-F:]*/\d{1,3}$' }
        $bits = if ($version -eq 4) { 32 } else { 128 }
        foreach ($range in $list) {
            $address = $null
            $parts = $range -split '/'
            if ($range -notmatch $shape -or -not [Net.IPAddress]::TryParse($parts[0], [ref]$address) -or [int]$parts[1] -gt $bits) {
                throw "Cloudflare's IPv$version list has an entry that is not an address range: $range"
            }
        }
        $ranges += $list
    }
    return $ranges
}

# Lets only Cloudflare reach the website. Nothing changes unless both lists downloaded and passed the checks.
function Update-CloudflareFirewall {
    $ranges = Get-CloudflareRanges
    foreach ($port in 80, 443) { Set-NetFirewallRule -Name "PlusEMU-$port" -RemoteAddress $ranges -ErrorAction Stop }
    # IIS adds its own rules that let every address in, and any one allow rule is enough for Windows.
    Disable-NetFirewallRule -Name 'IIS-WebServerRole-HTTP-In-TCP', 'IIS-WebServerRole-HTTPS-In-TCP' -ErrorAction SilentlyContinue
    Write-Log "$(Get-Date -Format s) The website accepts only Cloudflare's $($ranges.Count) address ranges."
}

# Writes plusemu-cloudflare-ips.ps1 from the installer's own functions and runs it every Sunday at 03:00.
function Write-CloudflareCommand {
    $text = "# Installed by the PlusEMU installer. The `"PlusEMU Cloudflare addresses`" task runs this every Sunday at 03:00.`r`n"
    $text += "`$ErrorActionPreference = 'Stop'`r`n"
    $text += "`$ProgressPreference = 'SilentlyContinue'`r`n"
    $text += "[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12`r`n"
    $text += "`$script:Log = '$CloudflareLog'`r`n"
    foreach ($name in 'Write-Log', 'Get-CloudflareRanges', 'Update-CloudflareFirewall') {
        $text += "function $name {$((Get-Item "function:$name").Definition)}`r`n"
    }
    $text += "try { Update-CloudflareFirewall } catch { Write-Log `"`$(Get-Date -Format s) Cloudflare's addresses were not updated, so the firewall was left as it is: `$_`"; exit 1 }`r`n"
    Write-Utf8 $CloudflareScript $text
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$CloudflareScript`""
    $trigger = New-ScheduledTaskTrigger -Weekly -DaysOfWeek Sunday -At '03:00'
    Register-ScheduledTask -TaskName 'PlusEMU Cloudflare addresses' -Action $action -Trigger $trigger -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
}

function Test-StockIisSite($Site) {
    $bindings = @($Site.bindings.Collection | ForEach-Object { "$($_.protocol) $($_.bindingInformation)" }) -join ';'
    return $Site.physicalPath -eq '%SystemDrive%\inetpub\wwwroot' -and $bindings -eq 'http *:80:'
}

# Per-visitor limits and security headers for the hotel site.
function Set-IisLimits($Site, [bool]$IsLocal = $false) {
    $apphost = 'MACHINE/WEBROOT/APPHOST'
    $requestLimits = 'system.webServer/security/requestFiltering/requestLimits'
    Set-WebConfigurationProperty -PSPath $apphost -Location $Site -Filter $requestLimits -Name 'maxAllowedContentLength' -Value 20971520
    Set-WebConfigurationProperty -PSPath $apphost -Location $Site -Filter $requestLimits -Name 'maxUrl' -Value 4096
    Set-WebConfigurationProperty -PSPath $apphost -Location $Site -Filter $requestLimits -Name 'maxQueryString' -Value 2048
    $headers = 'system.webServer/httpProtocol/customHeaders'
    $added = @(, @('Permissions-Policy', 'camera=(), microphone=(), geolocation=(), usb=()'))
    # Every local visitor is 127.0.0.1, so per-visitor limits would only lock out the owner and their test clients.
    # The header timeout is a setting of the whole PC, and HSTS on localhost would send the browser to https:// for every other project.
    if (-not $IsLocal) {
        # Visitors arrive through Cloudflare, so the visitor's address is read from X-Forwarded-For.
        # The game client loads hundreds of hotel files at once, so the request rate stays high.
        $dynamic = 'system.webServer/security/dynamicIpSecurity'
        Set-WebConfigurationProperty -PSPath $apphost -Location $Site -Filter $dynamic -Name 'enableProxyMode' -Value 'True'
        Set-WebConfigurationProperty -PSPath $apphost -Location $Site -Filter $dynamic -Name 'denyAction' -Value 'Forbidden'
        Set-WebConfigurationProperty -PSPath $apphost -Location $Site -Filter "$dynamic/denyByConcurrentRequests" -Name 'enabled' -Value 'True'
        Set-WebConfigurationProperty -PSPath $apphost -Location $Site -Filter "$dynamic/denyByConcurrentRequests" -Name 'maxConcurrentRequests' -Value 50
        Set-WebConfigurationProperty -PSPath $apphost -Location $Site -Filter "$dynamic/denyByRequestRate" -Name 'enabled' -Value 'True'
        Set-WebConfigurationProperty -PSPath $apphost -Location $Site -Filter "$dynamic/denyByRequestRate" -Name 'maxRequests' -Value 1500
        Set-WebConfigurationProperty -PSPath $apphost -Location $Site -Filter "$dynamic/denyByRequestRate" -Name 'requestIntervalInMilliseconds' -Value 10000
        # Slow clients that never finish sending their request headers are dropped after 10 seconds.
        & cmd.exe /c 'netsh http delete timeout timeouttype=headerwaittimeout >nul 2>&1'
        try { Run netsh.exe http add timeout timeouttype=headerwaittimeout value=10 }
        catch { Say "      Could not set the 10 second header timeout ($_). The website works without it." 'Yellow' }
        $added = @(, @('Strict-Transport-Security', 'max-age=31536000')) + $added
    }

    foreach ($header in $added) {
        if (Get-WebConfiguration -PSPath $apphost -Location $Site -Filter "$headers/add[@name='$($header[0])']") {
            Remove-WebConfigurationProperty -PSPath $apphost -Location $Site -Filter $headers -Name 'collection' -AtElement @{ name = $header[0] }
        }
        Add-WebConfigurationProperty -PSPath $apphost -Location $Site -Filter $headers -Name '.' -Value @{ name = $header[0]; value = $header[1] }
    }
}

# Only administrators and SYSTEM may use this file or folder.
function Protect-File($File) { Run icacls.exe $File /inheritance:r /grant:r '*S-1-5-32-544:F' '*S-1-5-18:F' /Q }
function Protect-Folder($Dir) { Run icacls.exe $Dir /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' /Q }

# Folders in C:\ let every account of this PC change files. This keeps the other rights of a folder, but such groups can only read it.
# The administrator who runs this can still edit the files without "Run as administrator".
# A list in $StateDir says what is done, so rights that the owner of the hotel changes later stay.
function Close-Folder($Dir) {
    $folder = Get-Item $Dir
    $list = Join-Path $StateDir 'closed-folders.txt'
    $done = @(if (Test-Path $list) { Get-Content $list })
    $id = Get-FolderId $folder
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $isSystem = $user -eq 'S-1-5-18'
    if ($id -in $done) {
        if ($isSystem -or "$id $user" -in $done) { return }
        Run icacls.exe $Dir /grant "*${user}:(OI)(CI)M" /Q
        Add-Content $list "$id $user" -Encoding ASCII
        return
    }
    $current = $folder.GetAccessControl('Access')
    $raw = New-Object Security.AccessControl.RawSecurityDescriptor -ArgumentList $current.GetSecurityDescriptorBinaryForm(), 0
    $readOnly = 0x1200A9
    $genericRead = -1610612736
    $denied = @(); $allowed = @()
    $defaults = Get-InheritedRights (Split-Path $folder.FullName -Parent)
    foreach ($ace in $raw.DiscretionaryAcl) {
        # 0x10 marks an inherited rule.
        $inherited = [int]$ace.AceFlags -band 0x10
        $ace.AceFlags = [Security.AccessControl.AceFlags]([int]$ace.AceFlags -band 0xEF)
        if ("$($ace.AceQualifier)" -ne 'AccessAllowed') { $denied += $ace; continue }
        $sid = $ace.SecurityIdentifier.Value
        # A right that is not a copy of one of the drive was given by hand, so it stays. Close-OldFiles reports it.
        if ((Test-BroadGroup $sid) -and ($inherited -or "$sid $(Get-FullMask $ace.AccessMask)" -in $defaults)) {
            $ace.AccessMask = if ($ace.AccessMask -band 0x10000000) { $readOnly } else { $ace.AccessMask -band ($readOnly -bor $genericRead) }
            if (-not $ace.AccessMask) { continue }
        }
        $allowed += $ace
    }
    foreach ($sid in @('S-1-5-32-544', 'S-1-5-18') + @(if (-not $isSystem) { $user })) {
        $mask = if ($sid -eq $user -and -not $isSystem) { 0x1301BF } else { 0x1F01FF }
        $flags = [Security.AccessControl.AceFlags]'ObjectInherit, ContainerInherit'
        $allowed += New-Object Security.AccessControl.CommonAce -ArgumentList $flags, 'AccessAllowed', $mask, ([Security.Principal.SecurityIdentifier]$sid), $false, $null
    }
    $rules = New-Object Security.AccessControl.RawAcl -ArgumentList 2, 16
    foreach ($ace in $denied + $allowed) { $rules.InsertAce($rules.Count, $ace) }
    $raw.DiscretionaryAcl = $rules
    $bytes = New-Object byte[] $raw.BinaryLength
    $raw.GetBinaryForm($bytes, 0)
    $closed = New-Object Security.AccessControl.DirectorySecurity
    $closed.SetSecurityDescriptorBinaryForm($bytes, 'Access')
    $closed.SetAccessRuleProtection($true, $false)
    $folder.SetAccessControl($closed)
    Close-OldFiles $folder $user
    Add-Content $list (@($id) + @(if (-not $isSystem) { "$id $user" })) -Encoding ASCII
    Write-Log "Only administrators and the hotel's services can change files in $Dir now."
}

# Windows also stores rights in a short form, such as "write".
function Get-FullMask([int]$Mask) {
    $full = $Mask -band 0x1FFFFF
    if ($Mask -band 0x10000000) { $full = $full -bor 0x1F01FF }
    if ($Mask -band 0x20000000) { $full = $full -bor 0x1200A0 }
    if ($Mask -band 0x40000000) { $full = $full -bor 0x120116 }
    if ($Mask -band [int]::MinValue) { $full = $full -bor 0x120089 }
    return $full
}

# The rights that a new folder gets from this one, as "account mask".
function Get-InheritedRights($Dir) {
    $raw = New-Object Security.AccessControl.RawSecurityDescriptor -ArgumentList (Get-Item $Dir -Force).GetAccessControl('Access').GetSecurityDescriptorBinaryForm(), 0
    foreach ($ace in $raw.DiscretionaryAcl) {
        # 2 marks a rule for the folders in this one.
        if ("$($ace.AceQualifier)" -eq 'AccessAllowed' -and ([int]$ace.AceFlags -band 2)) { "$($ace.SecurityIdentifier.Value) $(Get-FullMask $ace.AccessMask)" }
    }
}

# A folder that is made again is another folder.
function Get-FolderId($Folder) { return "$($Folder.FullName) $($Folder.CreationTimeUtc.Ticks)" }

# Everyone, Interactive, Authenticated Users, Users, Power Users and Domain Users.
function Test-BroadGroup($Sid) { return $Sid -in 'S-1-1-0', 'S-1-5-4', 'S-1-5-11', 'S-1-5-32-545', 'S-1-5-32-547' -or $Sid -match '^S-1-5-21-.*-513$' }

# The owner of a file can always change its rights, so files of normal accounts go to Administrators.
function Close-OldFiles($Folder, $User) {
    # Administrators, SYSTEM and the accounts of services and of IIS.
    $trusted = '^S-1-5-(18|19|20|17|32-544|80-.*|82-.*)$'
    # Creator Owner, the built-in Administrator and Domain Admins.
    $known = '^S-1-(3-.*|5-21-.*-(500|512))$'
    $own = @(); $failed = @()
    $waiting = New-Object 'Collections.Generic.Stack[object]'
    $waiting.Push($Folder)
    while ($waiting.Count) {
        $item = $waiting.Pop()
        try {
            try { $rights = $item.GetAccessControl('Access, Owner') }
            catch {
                # An administrator can take a folder whose rights leave administrators out.
                Run takeown.exe /F $item.FullName /A
                $rule = if ($item -is [IO.DirectoryInfo]) { '*S-1-5-32-544:(OI)(CI)F' } else { '*S-1-5-32-544:F' }
                Run icacls.exe $item.FullName /grant $rule /Q
                $rights = $item.GetAccessControl('Access, Owner')
            }
            $owner = $rights.GetOwner([Security.Principal.SecurityIdentifier]).Value
            if ($owner -ne $User -and $owner -notmatch $trusted) { Run icacls.exe $item.FullName /setowner '*S-1-5-32-544' /Q }
            foreach ($rule in $rights.GetAccessRules($true, $false, [Security.Principal.SecurityIdentifier])) {
                $sid = $rule.IdentityReference.Value
                if ("$($rule.AccessControlType)" -eq 'Allow' -and ([int]$rule.FileSystemRights -band 0x500D0156) -and $sid -ne $User -and $sid -notmatch $trusted -and $sid -notmatch $known) {
                    $own += "$($item.FullName) ($sid)"
                }
            }
            if ($item -is [IO.DirectoryInfo]) {
                foreach ($child in $item.GetFileSystemInfos()) { if (-not ($child.Attributes -band [IO.FileAttributes]::ReparsePoint)) { $waiting.Push($child) } }
            }
        } catch { $failed += "$($item.FullName): $_" }
    }
    if ($own) {
        Say "  $($own.Count) right(s) that somebody gave by hand let other accounts of this PC change files, such as $($own[0]). They stay as they are. See $script:Log" 'Yellow'
        foreach ($path in $own) { Write-Log "Another account can change: $path" }
    }
    if ($failed) {
        Say "  The rights of $($failed.Count) file(s) or folder(s) could not be checked, so another account may still be able to change them. See $script:Log" 'Yellow'
        foreach ($path in $failed) { Write-Log "Rights not checked: $path" }
    }
}

function Test-ManagerInstalled { return (Test-Path "$StateDir/manager/.plusemu-installer") -and (Get-Service PlusManager -ErrorAction SilentlyContinue) }

# The website and Plus Manager get their own rights before the rights of every account end.
function Protect-HotelFolders {
    try {
        $list = Join-Path $StateDir 'closed-folders.txt'
        if (-not (Test-Path $list) -or (Get-FolderId (Get-Item $HotelRoot)) -notin @(Get-Content $list)) {
            Say "  Closing $HotelRoot and $PhpDir for the other accounts of this PC. This is done once and can take a few minutes."
            Set-HotelPermissions
            # Without these rights the folder stays open, and the next update tries again.
            Grant-WebsiteFolders
            if (Test-ManagerInstalled) { Grant-ManagerAccess (Join-Path $StateDir 'manager') }
        }
        foreach ($dir in $HotelRoot, $PhpDir) { if (Test-Path $dir) { Close-Folder $dir } }
    } catch {
        Write-Log "Protecting the hotel folders failed: $_"
        Say "  Other accounts of this PC may still be able to change files in $HotelRoot. The hotel works as before. See $script:Log" 'Yellow'
    }
}

# The owner can name other folders of the hotel in the settings of the website and of Plus Manager.
# Folders outside the hotel keep their own rights, and folders with programs never become writable this way.
function Grant-AddedFolder($Identity, $Folder) {
    try {
        if (-not $Folder -or -not [IO.Path]::IsPathRooted($Folder)) { return }
        $root = [IO.Path]::GetFullPath($HotelRoot)
        $path = [IO.Path]::GetFullPath($Folder).TrimEnd('\', '/')
        $separator = [IO.Path]::DirectorySeparatorChar
        if (-not "$path$separator".StartsWith("$root$separator", 'OrdinalIgnoreCase')) { return }
        $inside = $path.Substring($root.Length).Trim('\', '/').Replace('\', '/')
        # Of the website, only storage and the folders in public can have uploads.
        if ($inside -match '^($|client$|cms($|/(?!public/.|storage(/|$)))|(emulator|atom-rust|atom-nuxt|atom-services|camera-service|client-themes|manager-proxy|source)(/|$))') {
            Write-Once "  $path has programs of the hotel, so $Identity gets no extra rights there. Use a folder in $HotelRoot\hotel-files for uploads."
            return
        }
        if (-not (Test-Path -LiteralPath $path -PathType Container)) { Write-Log "$Identity has a folder in its settings that does not exist: $path"; return }
        if (-not (Test-LinkedFolder $path)) { Run icacls.exe $path /grant:r "${Identity}:(OI)(CI)M" /Q }
    } catch {
        Write-Log "Rights on ${Folder}: $_"
        Write-Once "  $Identity got no rights on $Folder, so it may not be able to save files there. See $script:Log"
    }
}

# The folders outside hotel-files where housekeeping saves badges, ads and texts.
function Grant-WebsiteFolders {
    if (-not (Test-Path (Join-Path $HotelRoot 'cms'))) { return }
    # As hex, because the text of a console has no fixed encoding.
    $rows = Sql "SELECT CONCAT(``key``, ' ', HEX(CONVERT(value USING utf8mb4))) FROM website_settings WHERE ``key`` IN ('badge_path_filesystem', 'ads_path_filesystem', 'nitro_external_texts_file', 'flash_external_texts_file')" 'plus'
    foreach ($row in $rows) {
        $key, $hex = "$row".Trim() -split ' '
        if (-not $hex) { continue }
        $path = [Text.Encoding]::UTF8.GetString([byte[]]@([regex]::Matches($hex, '..') | ForEach-Object { [Convert]::ToByte($_.Value, 16) })).Trim()
        if ($key -like '*_file') { $path = $path -replace '[\\/][^\\/]*$', '' }
        $files = [IO.Path]::GetFullPath((Join-Path $HotelRoot 'hotel-files'))
        if ("$path/".Replace('\', '/') -notlike "$($files.Replace('\', '/'))/*") { Grant-AddedFolder 'IIS AppPool\Hotel' $path }
    }
}

# The folders in ASSET_ROOTS="Name=folder,Name=folder".
function Get-ManagerRoots($EnvFile) {
    if (-not (Test-Path $EnvFile)) { return }
    $line = [IO.File]::ReadAllLines($EnvFile) | Where-Object { $_ -match '^\s*(export\s+)?ASSET_ROOTS\s*=' } | Select-Object -Last 1
    if (-not $line) { return }
    $value = $line.Substring($line.IndexOf('=') + 1).Trim()
    if ($value -match '^(["''])(.*?)\1') { $value = $Matches[2] } else { $value = $value -replace '\s+#.*$', '' }
    foreach ($entry in $value.Split(',')) { if ($entry.Contains('=')) { $entry.Substring($entry.IndexOf('=') + 1).Trim().Replace('\\', '\') } }
}

# A folder behind a link can be anywhere on the PC, so its rights stay as they are.
function Test-LinkedFolder($Path) {
    $root = [IO.Path]::GetFullPath($HotelRoot)
    for ($dir = [IO.Path]::GetFullPath($Path); $dir -and $dir -ne $root; $dir = Split-Path $dir -Parent) {
        if ((Get-Item -LiteralPath $dir -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) {
            Write-Once "  $dir is a link to another folder, so its rights stay as they are."
            return $true
        }
    }
    return $false
}

# The same rights are given more than once in a run.
function Write-Once($Text) {
    if ($Text -in $script:Told) { return }
    $script:Told = @($script:Told) + $Text
    Say $Text 'Yellow'
}

# IIS needs to read the website, and write Atom's storage and cache.
# Well-known SIDs: IIS_IUSRS, IUSR, Administrators, SYSTEM (locale-independent).
function Set-CmsPermissions {
    Run icacls.exe "$HotelRoot\cms" /grant '*S-1-5-32-568:(OI)(CI)RX' '*S-1-5-17:(OI)(CI)RX' /Q
    foreach ($dir in "$HotelRoot\cms\storage", "$HotelRoot\cms\bootstrap\cache") { Run icacls.exe $dir /grant 'IIS AppPool\Hotel:(OI)(CI)M' /T /Q }
    Run icacls.exe "$HotelRoot\cms\.env" /inheritance:r /grant:r '*S-1-5-32-544:F' '*S-1-5-18:F' 'IIS AppPool\Hotel:R'
}

function Set-HotelPermissions {
    # IIS needs to read the client and the hotel files; only administrators may read the emulator's passwords.
    # Well-known SIDs stay valid when built-in group names are localized.
    foreach ($dir in 'client', 'hotel-files', 'camera', 'atom-nuxt') {
        $path = Join-Path $HotelRoot $dir
        if (Test-Path $path) { Run icacls.exe $path /grant '*S-1-5-32-568:(OI)(CI)RX' '*S-1-5-17:(OI)(CI)RX' /Q }
    }
    Protect-Folder (Join-Path (Join-Path $HotelRoot 'emulator') 'Config')
    # Housekeeping saves badges, ads and texts in the folders of hotel-files that its settings name.
    $files = Join-Path $HotelRoot 'hotel-files'
    if (Test-Path $files) { Run icacls.exe $files /grant 'IIS AppPool\Hotel:(OI)(CI)M' /Q }
    try { Grant-WebsiteFolders } catch { Write-Log "The folders in the settings of the website: $_" }
    # The logo generator saves new logos there as the site.
    $images = "$HotelRoot\cms\public\assets\images"
    if (Test-Path $images) {
        New-Item -ItemType Directory -Force -Path "$images\generated-logos" | Out-Null
        Run icacls.exe "$images\generated-logos" /grant 'IIS AppPool\Hotel:(OI)(CI)M' /T /Q
    }
    Restore-ManagerAccess
}

# Folders that an update or a restore replaced lost the rights of Plus Manager.
function Restore-ManagerAccess {
    if (-not (Test-ManagerInstalled)) { return }
    try { Grant-ManagerAccess (Join-Path $StateDir 'manager') } catch { Write-Log "Plus Manager rights: $_" }
}

# Windows Update policy: install every day at 05:00 and restart only when an update needs it.
# Windows ships security fixes inside cumulative updates, so they cannot be installed alone.
function Set-WindowsUpdates {
    $policy = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
    $au = "$policy\AU"
    # New-Item -Force on an existing registry key would remove its other values.
    if (-not (Test-Path $au)) { New-Item -Path $au -Force | Out-Null }
    $values = [ordered]@{
        NoAutoUpdate = 0; AUOptions = 4; ScheduledInstallDay = 0; ScheduledInstallTime = 5
        AlwaysAutoRebootAtScheduledTime = 1; AlwaysAutoRebootAtScheduledTimeMinutes = 15
    }
    foreach ($name in $values.Keys) { New-ItemProperty -Path $au -Name $name -Value $values[$name] -PropertyType DWord -Force | Out-Null }
    New-ItemProperty -Path $policy -Name ExcludeWUDriversInQualityUpdate -Value 1 -PropertyType DWord -Force | Out-Null
    Ok 'Windows updates install every day at 05:00; the server restarts only when an update needs it'
}

# The emulator's service log, the website log and the IIS logs are removed after 14 days.
function Set-LogCleanup {
    # A PC may serve other IIS sites, so a local install cleans up the hotel site's logs only.
    $iisLogs = if ($state.Local) { "W3SVC$((Get-Website -Name 'Hotel').id)" } else { '*' }
    Write-Utf8 $CleanupScript @"
# Installed by the PlusEMU installer. The "PlusEMU log cleanup" task runs this every day.
`$limit = (Get-Date).AddDays(-14)
foreach (`$pattern in '$HotelRoot\emulator\service\*.log', '$HotelRoot\atom-services\*.log', '$HotelRoot\cms\storage\logs\*.log', "`$env:SystemDrive\inetpub\logs\LogFiles\$iisLogs\*.log") {
    Get-ChildItem `$pattern -File -ErrorAction SilentlyContinue | Where-Object LastWriteTime -lt `$limit | Remove-Item -Force -ErrorAction SilentlyContinue
}
Get-ChildItem '$HotelRoot\avatars\v*\*\*.png' -File -ErrorAction SilentlyContinue | Where-Object LastAccessTime -lt ((Get-Date).AddDays(-60)) | Remove-Item -Force -ErrorAction SilentlyContinue
"@
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$CleanupScript`""
    $trigger = New-ScheduledTaskTrigger -Daily -At '03:30'
    Register-ScheduledTask -TaskName 'PlusEMU log cleanup' -Action $action -Trigger $trigger -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
    Ok 'Logs older than 14 days are removed every day at 03:30 (task: PlusEMU log cleanup)'
}

function Install-Rclone {
    $package = 'rclone-v1.76.1-windows-amd64'
    $zip = Join-Path $StateDir 'rclone.zip'
    $folder = Join-Path $StateDir $package
    try {
        Download "https://downloads.rclone.org/v1.76.1/$package.zip" $zip
        if ((Get-FileHash $zip -Algorithm SHA256).Hash -ne 'dd427474e0cdb8bf1461c742340c893f153ec7bede92e5c1c80659248ec1dfa8') {
            throw 'The rclone download failed its checksum.'
        }
        Expand-Archive $zip $StateDir -Force
        Move-Item (Join-Path $folder 'rclone.exe') $StateDir -Force
    } finally {
        Remove-Item $zip, $folder -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Invoke-Rclone($Config, [string[]]$Arguments) {
    $exe = Join-Path $StateDir 'rclone.exe'
    if (-not (Test-Path $exe -PathType Leaf)) { throw 'Missing rclone. Run plusemu-update -SetupBackups.' }
    $previous = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        & $exe --config $Config @Arguments *> $null
        if ($LASTEXITCODE -ne 0) { throw 'R2 request failed. Check the bucket and the keys.' }
    } finally { $ErrorActionPreference = $previous }
}

function Confirm-R2Backup {
    Say '  Backups run every six hours and contain passwords. R2 adds a private off-site copy locked for seven days.'
    return (Ask 'Set up Cloudflare R2 backups automatically? (yes/no)' 'no') -in 'y', 'yes'
}

function Read-SetupToken {
    if ($env:PLUSEMU_CLOUDFLARE_TOKEN) {
        try { ConvertTo-SecureString $env:PLUSEMU_CLOUDFLARE_TOKEN -AsPlainText -Force }
        finally { Remove-Item Env:\PLUSEMU_CLOUDFLARE_TOKEN -ErrorAction SilentlyContinue }
    }
}

function Select-BackupDestination($Token = (Read-SetupToken)) {
    $config = Join-Path $StateDir 'r2.conf'
    $previous = $null
    if (Test-Path $config) {
        $choice = Ask 'Keep R2, switch to local only, or create a new bucket? (keep/local/new)' 'keep'
        if ($choice -eq 'keep') { return }
        if ($choice -notin 'local', 'new') { throw 'Choose keep, local or new.' }
        $previous = if ((Get-Content $config -TotalCount 1) -cmatch '^# bucket = ([a-z0-9-]{3,63})$') { $Matches[1] } else { 'backup' }
        if ($choice -eq 'local') {
            Remove-Item $config
            Say "  Revoke the previous $previous account token in Cloudflare. Existing backups stay in R2."
            return
        }
    } elseif (-not (Confirm-R2Backup)) { return }

    Say '  Enable R2 first. For one account, give the setup token Workers R2 Storage and Account API Tokens edit permissions.'
    try {
        $script:CloudflareToken = if ($Token) { $Token } else { Read-Secret 'Paste the temporary Cloudflare API token' }
        if (-not $script:CloudflareToken.Length) { throw 'A Cloudflare API token is required.' }
        $accounts = (Invoke-Cloudflare GET '/accounts?per_page=2').result
        if ($accounts.Count -ne 1) { throw 'Limit the setup token to one Cloudflare account.' }
        Enable-R2Backup $accounts[0].id
        if ($previous) { Say "  Revoke the previous $previous account token in Cloudflare. Existing backups stay in R2." }
    } finally { $script:CloudflareToken = $null }
}

function Enable-R2Backup($Account) {
    if ($Account -notmatch '^[a-f0-9]{32}\z') { throw 'Could not identify your Cloudflare account.' }
    $base = "/accounts/$Account"
    $groups = (Invoke-Cloudflare GET "$base/tokens/permission_groups?name=Workers%20R2%20Storage%20Bucket%20Item%20Write").result
    $group = $groups | Where-Object { $_.name -ceq 'Workers R2 Storage Bucket Item Write' }
    if (@($group).Count -ne 1 -or $group.id -notmatch '^[a-f0-9]{32}\z') { throw 'Could not find the R2 bucket write permission.' }
    Install-Rclone
    $bucket = 'plusemu-backups-' + [guid]::NewGuid().ToString('N').Substring(0, 12)
    $created = (Invoke-Cloudflare POST "$base/r2/buckets" @{ name = $bucket }).result
    if ($created.name -cne $bucket) { throw 'Could not confirm R2 bucket creation.' }
    $config = Join-Path $StateDir 'r2.conf'
    $temp = "$config.new"
    $key = $null
    try {
        Say "  Created private R2 bucket $bucket."
        $rule = @{ id = 'PlusEMU backups'; enabled = $true; prefix = 'plusemu/'; condition = @{ type = 'Age'; maxAgeSeconds = 604800 } }
        $null = Invoke-Cloudflare PUT "$base/r2/buckets/$bucket/lock" @{ rules = @($rule) }
        $policy = @{
            effect = 'allow'
            resources = @{ "com.cloudflare.edge.r2.bucket.${Account}_default_$bucket" = '*' }
            permission_groups = @(@{ id = $group.id })
        }
        $token = (Invoke-Cloudflare POST "$base/tokens" @{ name = $bucket; policies = @($policy) }).result
        if ($token.id -notmatch '^[a-f0-9]{32}\z') { throw "Check the $bucket token in Cloudflare. No key ID was returned." }
        $key = $token.id
        if (-not $token.value) { throw 'Cloudflare did not return the bucket token.' }
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $secret = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($token.value))).Replace('-', '').ToLowerInvariant() }
        finally { $sha.Dispose() }
        Write-Utf8 $temp @"
# bucket = $bucket
[r2]
type = s3
provider = Cloudflare
endpoint = https://$Account.r2.cloudflarestorage.com
region = auto
no_check_bucket = true
access_key_id = $key
secret_access_key = $secret
"@
        Invoke-Rclone $temp @('lsf', "r2:$bucket", '--max-depth', '1', '--retries', '3', '--retries-sleep', '2s')
        Move-Item $temp $config -Force
    } catch {
        if ($key) {
            try { $null = Invoke-Cloudflare DELETE "$base/tokens/$key" }
            catch { Say "  Delete the unused $bucket API token in Cloudflare." 'Yellow' }
        }
        try { $null = Invoke-Cloudflare DELETE "$base/r2/buckets/$bucket" }
        catch { Say "  Could not remove $bucket. Check it in Cloudflare." 'Yellow' }
        throw
    } finally { Remove-Item $temp -ErrorAction SilentlyContinue }
    Ok "Backups will upload to $bucket/plusemu. Delete the temporary setup token in Cloudflare. Keep the $bucket token."
}

function Send-BackupToR2($Target, [switch]$Retry) {
    $config = Join-Path $StateDir 'r2.conf'
    if (-not (Test-Path $config)) { return }
    if ((Get-Content $config -TotalCount 1) -cnotmatch '^# bucket = ([a-z0-9][a-z0-9-]{1,61}[a-z0-9])$') {
        throw 'Invalid R2 bucket name.'
    }
    $bucket = $Matches[1]
    $pending = Join-Path $Target 'r2.pending'
    if ((Test-Path $pending) -and (Get-Content $pending -TotalCount 1) -cne $bucket) { return }
    Set-Content $pending $bucket -Encoding ASCII
    $archive = Join-Path $NightlyRoot 'upload.tar'
    $id = Split-Path $Target -Leaf
    $size = (Get-ChildItem $Target -File | Measure-Object Length -Sum).Sum
    if ((New-Object IO.DriveInfo $NightlyRoot).AvailableFreeSpace -lt $size + 2GB) {
        throw 'Not enough free space to pack the backup for R2.'
    }
    try {
        $parts = @('database.sql.gz', 'hotel.tar.gz', 'settings.tar.gz') + @(if (Test-Path (Join-Path $Target 'missing.txt')) { 'missing.txt' })
        if ((Invoke-Tar (@('-C', $Target, '-cf', $archive) + $parts)) -ne 0) {
            throw 'Could not pack the backup for R2.'
        }
        Invoke-Rclone $config @('copyto', $archive, "r2:$bucket/plusemu/$id.tar", '--immutable')
        Remove-Item $pending
        if (-not $Retry) { Set-Content (Join-Path $StateDir 'r2.last') $id }
        Write-Log "$(Get-Date -Format s) Uploaded $id to R2"
    } finally { Remove-Item $archive -ErrorAction SilentlyContinue }
}

function Copy-ManagerDatabase($Source, $Destination) {
    $snapshot = '$db = new PDO(''sqlite:'' . $argv[1]); $db->prepare(''VACUUM INTO ?'')->execute([$argv[2]]);'
    & "$PhpDir\php.exe" -n -d "extension_dir=$PhpDir\ext" -d extension=pdo_sqlite -r $snapshot -- $Source $Destination
    if ($LASTEXITCODE -or -not (Test-Path $Destination)) { throw 'Could not back up the Manager database.' }
}

# A copy of the drive at one moment (a Windows shadow copy), so files that a program keeps open can be read. Returns the hotel folder in it.
function Open-DriveCopy {
    Close-DriveCopy
    $link = Join-Path $StateDir 'backup-drive'
    $drive = [IO.Path]::GetPathRoot($HotelRoot)
    $made = Invoke-CimMethod -ClassName Win32_ShadowCopy -MethodName Create -Arguments @{ Volume = $drive; Context = 'ClientAccessible' } -OperationTimeoutSec 300 -ErrorAction Stop
    if ($made.ReturnValue -ne 0) { throw "Windows made no shadow copy (code $($made.ReturnValue))." }
    try { Set-Content "$link.id" $made.ShadowID -Encoding ASCII -ErrorAction Stop }
    catch { Get-CimInstance Win32_ShadowCopy | Where-Object { $_.ID -eq $made.ShadowID } | Remove-CimInstance; throw }
    $copy = Get-CimInstance Win32_ShadowCopy -ErrorAction Stop | Where-Object { $_.ID -eq $made.ShadowID }
    & cmd.exe /c mklink /d $link "$($copy.DeviceObject)\" | Out-Null
    if ($LASTEXITCODE) { throw 'Windows could not open the shadow copy.' }
    return Join-Path $link $HotelRoot.Substring($drive.Length)
}

# Also removes the copy of a backup that was killed.
function Close-DriveCopy {
    $link = Join-Path $StateDir 'backup-drive'
    # This removes the link only, never the files behind it.
    try { [IO.Directory]::Delete($link) } catch [IO.DirectoryNotFoundException] { }
    if (-not (Test-Path "$link.id")) { return }
    $id = Get-Content "$link.id" -TotalCount 1
    Get-CimInstance Win32_ShadowCopy -ErrorAction Stop | Where-Object { $_.ID -eq $id } | Remove-CimInstance -ErrorAction Stop
    Remove-Item "$link.id"
}

# The files in these parts of the hotel, without the content of linked folders. Folders that cannot be read are in the list too.
function Get-BackupFiles([string[]]$Parts) {
    $waiting = New-Object 'Collections.Generic.Stack[string]'
    foreach ($part in $Parts) { if ($part) { $waiting.Push($part) } }
    while ($waiting.Count) {
        $name = $waiting.Pop()
        if ($name -eq 'emulator/plugins/.staging') { continue }
        $path = Join-Path $HotelRoot $name
        if (-not (Test-Path -LiteralPath $path -PathType Container)) { $name; continue }
        try { $items = (New-Object IO.DirectoryInfo $path).GetFileSystemInfos() } catch { $name; continue }
        foreach ($item in $items) {
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
            if ($item -is [IO.DirectoryInfo]) { $waiting.Push("$name/$($item.Name)") } else { "$name/$($item.Name)" }
        }
    }
}

# Writes the archive and returns the files that it misses.
function Save-HotelFiles($Archive, [string[]]$Parts) {
    # The staged plugin copies (.staging) are the emulator's own cache.
    try {
        if ((Invoke-Tar (@('-C', (Open-DriveCopy), '--exclude=emulator/plugins/.staging', '-czf', $Archive) + $Parts)) -eq 0) { return }
        Write-Log 'The shadow copy could not be read to its end. The backup uses the open files.'
    } catch {
        Write-Log "No shadow copy: $_ The backup uses the open files."
    } finally {
        try { Close-DriveCopy } catch { Write-Log "The shadow copy could not be removed: $_ The next backup tries again." }
    }
    # The unfinished archive of the shadow copy takes space.
    Remove-Item $Archive -ErrorAction SilentlyContinue
    # tar leaves out the rest of a folder after a file that it cannot open, so such files are left out by name.
    # Some versions of tar cannot open a file that a program writes in, so the second try leaves out the ones that the first try missed.
    $locked = @(Select-LockedFiles (Get-BackupFiles $Parts) 'ReadWrite, Delete')
    $best = $null
    foreach ($try in 1, 2) {
        if ($null -ne $best -and (Get-FreeSpace) -lt (Get-Item $Archive).Length + 2GB) { Write-Log 'There is no space for a second try.'; break }
        # A command line has a limited length. ^ is the start of the path and $ is its end, so files with a similar path stay in.
        $skip = @($locked | Select-Object -First 100 | ForEach-Object { "--exclude=^$($_ -replace '([\\*?\[\]])', '\$1')$" })
        $code = Invoke-Tar (@('-C', $HotelRoot) + $skip + @('--exclude=emulator/plugins/.staging', '-czf', "$Archive.try") + $Parts)
        if ($code -notin 0, 1) {
            Remove-Item "$Archive.try" -ErrorAction SilentlyContinue
            if ($null -ne $best) { Write-Log "The second try failed (tar exit code $code)."; break }
            throw "Backing up the hotel files failed (tar exit code $code)."
        }
        $missing = $locked
        if ($code -eq 1) {
            $entries = New-Object 'Collections.Generic.HashSet[string]'
            try { foreach ($entry in Get-ArchiveEntries "$Archive.try") { [void]$entries.Add($entry) } }
            catch {
                Remove-Item "$Archive.try"
                if ($null -eq $best) { throw }
                Write-Log "The second try failed: $_"
                break
            }
            # tar can write a name with special characters in its own way. Then the list names a file that may be in the backup.
            $missing = @(Get-BackupFiles $Parts | Where-Object { -not $entries.Contains($_) -and (Test-Path -LiteralPath (Join-Path $HotelRoot $_)) })
        }
        if ($null -eq $best -or $missing.Count -lt $best.Count) {
            Move-Item "$Archive.try" $Archive -Force
            $best = $missing
        } else { Remove-Item "$Archive.try" }
        if ($code -eq 0 -or -not $missing.Count) { break }
        $locked = @(Select-LockedFiles $missing 'Read')
    }
    return $best
}

# The files that cannot be opened while others may use them in the ways that $Share names.
function Select-LockedFiles([string[]]$Files, $Share) {
    foreach ($file in $Files) {
        if (-not $file) { continue }
        $path = Join-Path $HotelRoot $file
        try { [IO.File]::Open($path, 'Open', 'Read', $Share).Dispose() } catch { if (Test-Path -LiteralPath $path) { $file } }
    }
}

function Get-FreeSpace { return (New-Object IO.DriveInfo $NightlyRoot).AvailableFreeSpace }

function Invoke-NightlyBackup {
    $nightly = $NightlyRoot
    New-Item -ItemType Directory -Force -Path $nightly | Out-Null
    # plusemu-update holds this lock while it changes the hotel.
    $deadline = (Get-Date).AddSeconds([int]$BackupLockWait)
    $lock = $null
    while (-not $lock) {
        try { $lock = [IO.File]::Open($LockFile, 'OpenOrCreate', 'ReadWrite', 'None') }
        catch {
            if ((Get-Date) -ge $deadline) { throw 'An update is still running; no backup was made.' }
            Start-Sleep 1
        }
    }
    try {
        # A backup that was killed left its copy, which takes space.
        try { Close-DriveCopy } catch { Write-Log "The old shadow copy could not be removed: $_" }
        Get-ChildItem $nightly -Directory -Filter '*.partial' | Remove-Item -Recurse -Force
        $script:state = Get-Content $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json
        $databaseMb = [int]"$(Sql "SELECT COALESCE(ROUND(SUM(data_length + index_length) / 1048576), 0) FROM information_schema.tables WHERE table_schema = 'plus'")".Trim()
        $freeMb = [int]((Get-FreeSpace) / 1MB)
        if ($freeMb -lt $databaseMb + 2048) { throw "Only $freeMb MB free for $nightly; no backup was made." }
        $target = Join-Path $nightly (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmss-fff')
        $partial = "$target.partial"
        New-Item -ItemType Directory -Force -Path $partial | Out-Null
        $sql = Join-Path $partial 'database.sql'
        Invoke-DatabaseDump $sql
        $in = [IO.File]::OpenRead($sql)
        $out = [IO.File]::Create("$sql.gz")
        $zip = New-Object IO.Compression.GZipStream($out, [IO.Compression.CompressionMode]::Compress)
        try { $in.CopyTo($zip) } finally { $zip.Dispose(); $out.Dispose(); $in.Dispose() }
        Remove-Item $sql
        $files = @('emulator/Config', 'emulator/manager', 'emulator/plugins', 'client/configuration', 'client/plugins', 'client/themes', 'cms/.env', 'cms/storage/app', 'atom-rust/.env', 'hotel-files/gamedata', 'camera') |
            Where-Object { Test-Path (Join-Path $HotelRoot $_) }
        $missing = @(Save-HotelFiles (Join-Path $partial 'hotel.tar.gz') $files)
        if ($missing.Count) {
            Set-Content (Join-Path $partial 'missing.txt') $missing -Encoding UTF8
            Write-Log "This backup misses $($missing.Count) file(s) that another program keeps open, such as $($missing[0]). missing.txt in the backup lists them."
        }
        $settings = @('hotel.json', 'versions.json') | Where-Object { Test-Path (Join-Path $StateDir $_) }
        $db = Join-Path $StateDir 'manager/storage/app/manager.sqlite'
        if ((Test-Path "$StateDir/manager/.plusemu-installer") -and (Test-Path $db)) {
            New-Item -ItemType Directory "$partial/manager" | Out-Null
            Copy-Item "$StateDir/manager/.env" "$partial/manager/.env"
            Copy-ManagerDatabase $db "$partial/manager/manager.sqlite"
            $settings = @($settings) + @('-C', $partial, 'manager')
        }
        if ((Invoke-Tar (@('-C', $StateDir, '-czf', (Join-Path $partial 'settings.tar.gz')) + $settings)) -ne 0) { throw 'Backing up the settings failed.' }
        if (Test-Path "$partial/manager") { Remove-Item "$partial/manager" -Recurse -Force }
        Move-Item $partial $target
        $backups = @(Get-ChildItem $nightly -Directory | Where-Object { $_.Name -match '^\d{8}-\d{6}-\d{3}$' })
        $limit = [datetime]::UtcNow.AddDays(-7)
        $backups | Sort-Object Name -Descending | Select-Object -Skip $KeepNightly |
            Where-Object { $_.LastWriteTimeUtc -le $limit } | Remove-Item -Recurse -Force
        Write-Log "$(Get-Date -Format s) Backup saved in $target"
        Send-BackupToR2 $target
        foreach ($backup in $backups) {
            if (Test-Path (Join-Path $backup.FullName 'r2.pending')) { Send-BackupToR2 $backup.FullName -Retry }
        }
    } finally {
        $lock.Dispose()
    }
}

# Writes plusemu-backup.ps1 from the installer's own functions and runs it every six hours.
function Write-BackupCommand {
    $text = "# Installed by the PlusEMU installer. The `"PlusEMU nightly backup`" task runs this every six hours.`r`n"
    $text += "`$ErrorActionPreference = 'Stop'`r`n"
    $text += "`$PhpDir = '$PhpDir'`r`n"
    foreach ($name in 'HotelRoot', 'StateDir', 'StateFile', 'NightlyRoot', 'LockFile', 'KeepNightly', 'BackupLockWait') {
        $text += "`$$name = '$((Get-Variable $name).Value)'`r`n"
    }
    $text += "`$script:Log = '$BackupLog'`r`n"
    foreach ($name in 'Write-Log', 'Find-MariaDb', 'Get-MariaDb', 'Sql', 'Invoke-DatabaseDump', 'Invoke-Tar', 'Invoke-Rclone', 'Send-BackupToR2', 'Copy-ManagerDatabase', 'Get-ArchiveEntries',
                      'Open-DriveCopy', 'Close-DriveCopy', 'Get-BackupFiles', 'Select-LockedFiles', 'Save-HotelFiles', 'Get-FreeSpace', 'Invoke-NightlyBackup') {
        $text += "function $name {$((Get-Item "function:$name").Definition)}`r`n"
    }
    $text += "try { Invoke-NightlyBackup } catch { Write-Log `"`$(Get-Date -Format s) Backup failed: `$_`"; exit 1 }`r`n"
    Write-Utf8 $BackupScript $text
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$BackupScript`""
    $trigger = foreach ($time in '04:00', '10:00', '16:00', '22:00') { New-ScheduledTaskTrigger -Daily -At $time }
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable
    Register-ScheduledTask -TaskName 'PlusEMU nightly backup' -Settings $settings -Action $action -Trigger $trigger -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
    Ok "Backups every six hours in $NightlyRoot (kept for at least seven days)"
}

function Protect-Server {
    # A local install changes nothing on the PC outside the hotel: no account lockout and no Windows Update policy.
    if ($state.Local) {
        Step "Setting up the hotel's log cleanup, backups and health checks"
        Set-LogCleanup
        Write-BackupCommand
        Write-HealthCommand
        return
    }
    Step 'Securing the server (failed logins, Windows updates, logs, backups and health checks)'
    # A domain controller would apply this to the whole domain, so its own policy is left alone.
    if ((Get-CimInstance Win32_ComputerSystem).DomainRole -ge 4) {
        Say '      This server is a domain controller: the account lockout policy was left as it is.' 'Yellow'
    } else {
        # Windows refuses a counting window longer than the lockout, so the window shrinks first
        # when it can, and the lockout is set before the window when it cannot.
        Run net.exe accounts /lockoutthreshold:10
        & net.exe accounts /lockoutwindow:10 *> $null
        Run net.exe accounts /lockoutduration:10
        Run net.exe accounts /lockoutwindow:10
        Ok 'An account locks for 10 minutes after 10 wrong passwords in 10 minutes (RDP and SSH were not opened or changed)'
    }
    Set-WindowsUpdates
    Set-LogCleanup
    Write-BackupCommand
    Write-HealthCommand
}

# ---------------------------------------------------------------- AIR client

# Once on, the AIR client stays on: players' launchers keep the hotel's game address and handshake key.
function Resolve-Air($Saved) { return [bool]($WithAir -or (Get-Setting 'PLUSEMU_AIR' '') -eq '1' -or $Saved) }

# The release has the AirClient settings, so it serves the AIR client.
function Test-AirSupport($Emulator) {
    try { $json = Get-Content (Join-Path (Join-Path $Emulator 'Config') 'config.json') -Raw -Encoding UTF8 | ConvertFrom-Json } catch { return $false }
    return [bool]($json -and $json.PSObject.Properties['AirClient'])
}

function Test-AirFiles($ConfigDir) {
    foreach ($name in 'external_variables.txt', 'external_flash_texts.txt') {
        $file = Join-Path (Join-Path $ConfigDir 'air') $name
        if (-not (Test-Path $file) -or (Get-Item $file).Length -eq 0) { return $false }
    }
    return $true
}

# The list for the emulator's AIR build, because only that client can connect. An emulator that does not name its
# build gets the newest list.
function Get-AirManifestUrl($Emulator) {
    $file = Join-Path $Emulator 'air-build.txt'
    $build = if (Test-Path $file) { "$(Get-Content $file -Raw)".Trim() } else { '' }
    if ($build -match '^[A-Za-z0-9]+(-[A-Za-z0-9]+)*\z') { return ($AirManifestUrl -replace '/[^/]*\z', "/builds/$build.json") }
    return $AirManifestUrl
}

# Downloads Habbo's AIR texts from the published list into <ConfigDir>\air. Returns $false, with the reason in
# $script:AirError, when a download fails or does not match its checksum; the old files then stay.
function Get-AirFiles($ConfigDir) {
    $tmp = Join-Path $Downloads "air-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    try {
        $list = Join-Path $tmp 'latest.json'
        $listUrl = Get-AirManifestUrl (Split-Path $ConfigDir -Parent)
        $manifest = $null
        if ((Invoke-Curl @('-fsSL', '--retry', '3', '--max-time', '60', '-o', $list, $listUrl)).Code -eq 0) {
            try { $manifest = Get-Content $list -Raw -Encoding UTF8 | ConvertFrom-Json } catch { }
        }
        $entries = @(@{ Key = 'externalVariables'; Name = 'external_variables.txt' }, @{ Key = 'externalFlashTexts'; Name = 'external_flash_texts.txt' })
        $valid = [bool]($manifest -and "$($manifest.version)" -and "$($manifest.client.url)".StartsWith('https://'))
        foreach ($entry in $entries) {
            $item = if ($manifest) { $manifest.($entry.Key) }
            if (-not $item -or -not "$($item.url)".StartsWith('https://') -or "$($item.sha256)" -cnotmatch '^[0-9a-f]{64}$') { $valid = $false }
        }
        if (-not $valid) { $script:AirError = "Could not read the AIR client list at $listUrl."; return $false }
        foreach ($entry in $entries) {
            $item = $manifest.($entry.Key)
            $file = Join-Path $tmp $entry.Name
            if ((Invoke-Curl @('-fsSL', '--retry', '3', '--max-time', '300', '-o', $file, $item.url)).Code -ne 0 -or
                -not (Test-Path $file) -or (Get-FileHash $file -Algorithm SHA256).Hash -ne $item.sha256.ToUpper()) {
                $script:AirError = "The download of $($entry.Name) for the AIR client failed, or it does not match its published checksum."
                return $false
            }
        }
        $air = Join-Path $ConfigDir 'air'
        New-Item -ItemType Directory -Force -Path $air | Out-Null
        foreach ($entry in $entries) { Move-Item (Join-Path $tmp $entry.Name) (Join-Path $air $entry.Name) -Force }
        $script:AirVersion = "$($manifest.version)"
        $script:AirClientUrl = "$($manifest.client.url)"
        return $true
    } finally {
        Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# Habbo's AIR texts. A new setup stops without them; one that has them keeps them; an update goes on without the AIR client.
# Returns $true when the AIR client has its texts.
function Get-AirTexts($Emulator, [switch]$Update) {
    $configDir = Join-Path $Emulator 'Config'
    if (Get-AirFiles $configDir) { Ok "AIR client $($script:AirVersion): Habbo's AIR texts downloaded and checked"; return $true }
    if (Test-AirFiles $configDir) { Say "      $script:AirError The AIR client keeps the texts it had. Try again later: plusemu-update -WithAir" 'Yellow'; return $true }
    if ($Update) { Say "      $script:AirError The AIR client was not set up. Try again later: plusemu-update -WithAir" 'Yellow'; return $false }
    throw "$script:AirError Check the server's internet connection, then run the installer again."
}

# The handshake key, made once. An existing key is never replaced, because players' clients carry its modulus.
function New-AirKey($Emulator) {
    $configDir = Join-Path $Emulator 'Config'
    $json = Get-Content (Join-Path $configDir 'config.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $name = if ($json.PSObject.Properties['Encryption']) { "$($json.Encryption.RsaPrivateKeyFile)" } else { '' }
    if (-not $name) { $name = 'rsa-private.pem' }
    $file = if ([IO.Path]::IsPathRooted($name)) { $name } else { Join-Path $configDir $name }
    if ((Test-Path $file) -and (Get-Item $file).Length -gt 0) { return }
    Run (Join-Path $Emulator 'Plus Emulator.exe') --generate-rsa-key $file
    if (-not (Test-Path $file)) { throw "Could not create the AIR client's handshake key in $file. See $script:Log" }
}

# The address the AIR client connects to: game.<domain> once Cloudflare has its DNS-only record, otherwise the server's IPv4 address.
function Get-AirGameHost {
    if ($state.Local) { return '127.0.0.1' }
    if ("$($state.AirGameHost)") { return "$($state.AirGameHost)" }
    return $ServerIp
}

# The Flash listener, the handshake key and the AirClient section. Every other setting stays.
function Set-AirSettings($Json) {
    $site = Get-SiteUrl
    $gamedata = Join-Path (Join-Path $HotelRoot 'hotel-files') 'gamedata'
    foreach ($section in 'Flash', 'Encryption', 'AirClient') {
        if (-not $Json.PSObject.Properties[$section]) { $Json | Add-Member -MemberType NoteProperty -Name $section -Value ([pscustomobject]@{}) }
    }
    # A local hotel is for this PC only, so its game port stays private too.
    $listen = if ($state.Local) { '127.0.0.1' } else { '0.0.0.0' }
    $Json.Flash | Add-Member -NotePropertyName Hostname -NotePropertyValue $listen -Force
    $Json.Flash | Add-Member -NotePropertyName Port -NotePropertyValue $AirPort -Force
    if (-not "$($Json.Encryption.RsaPrivateKeyFile)") { $Json.Encryption | Add-Member -NotePropertyName RsaPrivateKeyFile -NotePropertyValue 'rsa-private.pem' -Force }
    $air = $Json.AirClient
    $variables = if ($air.Variables -is [Management.Automation.PSCustomObject]) { $air.Variables } else { [pscustomobject]@{} }
    $ours = [ordered]@{
        'external.texts.txt' = "$site/gamedata/external_flash_texts/1"
        'external.override.texts.txt' = "$site/gamedata/external_flash_texts/1"
        'badge.image.path' = "$site/hotel-files/c_images/album1584"
        'image.library.catalogue.url' = "$site/hotel-files/c_images/catalogue/"
    }
    foreach ($key in $ours.Keys) { $variables | Add-Member -NotePropertyName $key -NotePropertyValue $ours[$key] -Force }
    $variablesFiles = @('air/external_variables.txt')
    $textsFiles = @('air/external_flash_texts.txt', (Join-Path $gamedata 'ExternalTexts.json'))
    # Add-Member -Force moves a setting to the end, so every run sets the same settings in the same order.
    $values = [ordered]@{
        UrlPrefix = $site
        ExternalVariablesFiles = @($variablesFiles + @($air.ExternalVariablesFiles | Where-Object { $_ -and $_ -notin $variablesFiles }))
        ExternalTextsFiles = @($textsFiles + @($air.ExternalTextsFiles | Where-Object { $_ -and $_ -notin $textsFiles }))
        ProductDataFile = Join-Path $gamedata 'ProductData.json'
        Variables = $variables
        GameHost = Get-AirGameHost
        GamePorts = "$AirPort"
        ClientUrl = if ($script:AirClientUrl) { $script:AirClientUrl } else { "$($air.ClientUrl)" }
        ClientVersion = if ($script:AirClientUrl) { $script:AirVersion } else { "$($air.ClientVersion)" }
    }
    foreach ($key in $values.Keys) { $air | Add-Member -NotePropertyName $key -NotePropertyValue $values[$key] -Force }
    Set-LanguageAirSettings $Json
}

# A global rule, like the installer's other rules: Atom's own web.config is reset on every run.
# It hands the AIR client's launcher settings, login tickets and game data to the emulator.
function Set-AirWebsite {
    Import-Module WebAdministration
    $apphost = 'MACHINE/WEBROOT/APPHOST'
    $rules = 'system.webServer/rewrite/globalRules'
    $name = 'PlusEMU AIR client'
    if (Get-WebConfiguration -PSPath $apphost -Filter "$rules/rule[@name='$name']") { Clear-WebConfiguration -PSPath $apphost -Filter "$rules/rule[@name='$name']" }
    $variables = 'system.webServer/rewrite/allowedServerVariables'
    foreach ($variable in 'HTTP_X_FORWARDED_PROTO', 'HTTP_X_REAL_IP') {
        if (-not (Get-WebConfiguration -PSPath $apphost -Filter "$variables/add[@name='$variable']")) {
            Add-WebConfigurationProperty -PSPath $apphost -Filter $variables -Name '.' -Value @{ name = $variable }
        }
    }
    Add-WebConfigurationProperty -PSPath $apphost -Filter $rules -Name '.' -Value @{ name = $name; stopProcessing = 'True' }
    Set-WebConfigurationProperty -PSPath $apphost -Filter "$rules/rule[@name='$name']/match" -Name 'url' -Value '^(api/client/(air\.json|air-ticket|air-launcher-token)|gamedata/(hashes|(external_flash_texts|external_variables|furnidata_xml|productdata)/[^/]+))$'
    Add-WebConfigurationProperty -PSPath $apphost -Filter "$rules/rule[@name='$name']/conditions" -Name '.' -Value @{ input = '{HTTP_HOST}'; pattern = "^$([regex]::Escape($state.Domain))$" }
    $proto = if ($state.Local) { 'http' } else { 'https' }
    Add-WebConfigurationProperty -PSPath $apphost -Filter "$rules/rule[@name='$name']/serverVariables" -Name '.' -Value @{ name = 'HTTP_X_FORWARDED_PROTO'; value = $proto }
    # The same visitor address as the game connection, so a visitor cannot pick their own for the login limits.
    $visitor = if ($state.Local) { '{REMOTE_ADDR}' } else { '{HTTP_CF_CONNECTING_IP}' }
    Add-WebConfigurationProperty -PSPath $apphost -Filter "$rules/rule[@name='$name']/serverVariables" -Name '.' -Value @{ name = 'HTTP_X_REAL_IP'; value = $visitor }
    $action = "$rules/rule[@name='$name']/action"
    Set-WebConfigurationProperty -PSPath $apphost -Filter $action -Name 'type' -Value 'Rewrite'
    Set-WebConfigurationProperty -PSPath $apphost -Filter $action -Name 'url' -Value 'http://127.0.0.1:8080/{R:1}'
}

function Test-AirFirewallRule {
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'   # native stderr is not an error by itself
    & netsh.exe advfirewall firewall show rule "name=plusemu-air-$AirPort" *> $null
    $code = $LASTEXITCODE
    $ErrorActionPreference = $previous
    return $code -eq 0
}

# The game port is open to every address, because the AIR client connects directly, not through Cloudflare.
# netsh works where New-NetFirewallRule fails, for example on a renamed administrator account.
function Set-AirFirewall {
    if (Test-AirFirewallRule) { return }
    Run netsh.exe advfirewall firewall add rule "name=plusemu-air-$AirPort" dir=in action=allow protocol=TCP "localport=$AirPort"
}

# The website's "Open AIR client" button.
function Set-AirCms {
    $cms = Join-Path $HotelRoot 'cms'
    $envFile = Join-Path $cms '.env'
    if (@(Get-Content $envFile) -contains 'AIR_CLIENT_ENABLED="true"') { return }
    Set-WebsiteSetting 'AIR_CLIENT_ENABLED' 'true'
    Push-Location $cms
    try {
        Run "$PhpDir\php.exe" artisan optimize:clear
        Run "$PhpDir\php.exe" artisan optimize
    } finally {
        Pop-Location
    }
}

# On an installed hotel: the web route, the firewall and the website button.
function Set-AirServer {
    Set-AirWebsite
    # The AIR rule goes in front of the Rust website's catch-all rule.
    if (Test-RustBackend) { Set-RustIisRules }
    Ok 'IIS passes the AIR client''s launcher and game data requests to the emulator'
    if (-not $state.Local) {
        Set-AirFirewall
        Ok "Firewall: port $AirPort is open for the AIR client's game connection (rule plusemu-air-$AirPort)"
    }
    Set-AirCms
    Ok 'The website shows the "Open AIR client" button (AIR_CLIENT_ENABLED=true)'
}

# Returns $null when the launcher settings, the game data and the game port answer, or what does not.
function Test-AirClient {
    $problems = @()
    for ($i = 0; $i -lt 15; $i++) {
        $problems = @(foreach ($name in 'AirLauncher', 'AirGamedata', 'AirPort') { & "Test-Health$name" }) | Where-Object { $_ }
        if (-not $problems) { return $null }
        Start-Sleep 2
    }
    return ($problems -join ' ')
}

# The AIR client's game connection is plain TCP, which Cloudflare's proxy does not carry, so this record is DNS only.
function Set-CloudflareGameDns {
    $name = "game.$($state.Domain)"
    if ($WsHost -eq $name) {
        $state | Add-Member NoteProperty AirGameHost '' -Force
        Save-State
        Say "  $name stays proxied for the WebSocket. AIR will use the server IP."
        return
    }
    $records = @((Invoke-Cloudflare GET "/zones/$CloudflareZone/dns_records?name=$name&per_page=100").result | Where-Object { $_ })
    if ($records | Where-Object { $_.type -eq 'CNAME' }) { Stop-Cloudflare "$name has a CNAME record. Delete it in Cloudflare (DNS > Records) and run the installer again." }
    $a = @($records | Where-Object { $_.type -eq 'A' })
    if ($a.Count -eq 0) {
        $null = Invoke-Cloudflare POST "/zones/$CloudflareZone/dns_records" @{ type = 'A'; name = $name; content = $ServerIp; proxied = $false; ttl = 1 }
    } elseif ($a.Count -gt 1) {
        Stop-Cloudflare "$name has more than one A record. Keep only one in Cloudflare (DNS > Records) and run the installer again."
    } elseif ($a[0].content -ne $ServerIp -or $a[0].proxied) {
        $null = Invoke-Cloudflare PATCH "/zones/$CloudflareZone/dns_records/$($a[0].id)" @{ content = $ServerIp; proxied = $false }
    }
    $state | Add-Member -MemberType NoteProperty -Name AirGameHost -Value $name -Force
    Save-State
    Ok "DNS: $name points to $ServerIp without Cloudflare's proxy (the AIR client's game port)"
}

# With $env:PLUSEMU_CLOUDFLARE_TOKEN on an installed hotel: the game.<domain> DNS record. Without it, players use the server's IP address.
function Set-AirCloudflare {
    $script:CloudflareToken = ConvertTo-SecureString $env:PLUSEMU_CLOUDFLARE_TOKEN -AsPlainText -Force
    Remove-Item Env:\PLUSEMU_CLOUDFLARE_TOKEN -ErrorAction SilentlyContinue
    try {
        $zones = @((Invoke-Cloudflare GET "/zones?name=$($state.Domain)").result | Where-Object { $_ })
        if (-not $zones) { throw "no site $($state.Domain) for this token" }
        $script:CloudflareZone = $zones[0].id
        Set-CloudflareGameDns
    } catch {
        Say "      Could not add game.$($state.Domain) in Cloudflare ($_). Players connect to $ServerIp instead." 'Yellow'
    } finally {
        $script:CloudflareToken = $null
    }
}

function Initialize-AirClient {
    Step 'Preparing the AIR client'
    $emulator = Join-Path $HotelRoot 'emulator'
    $script:AirReady = $false
    if (-not (Test-AirSupport $emulator)) {
        Say '      This PlusEMU version has no AIR client yet, so it was skipped. Run plusemu-update: it installs the newest PlusEMU and sets up the AIR client.' 'Yellow'
        return
    }
    $null = Get-AirTexts $emulator
    New-AirKey $emulator
    $script:AirReady = $true
    Ok 'Handshake key ready (an existing key is never replaced)'
}

# The last install step: the game address Cloudflare may have just given, and a check from this server.
function Complete-AirClient {
    Step 'Checking the AIR client'
    if (-not $script:AirReady) { Ok 'Skipped: this PlusEMU version has no AIR client yet. Get it with: plusemu-update'; return }
    $emulator = Join-Path $HotelRoot 'emulator'
    $config = Join-Path (Join-Path $emulator 'Config') 'config.json'
    $json = Get-Content $config -Raw -Encoding UTF8 | ConvertFrom-Json
    if ("$($json.AirClient.GameHost)" -ne (Get-AirGameHost)) {
        Set-AirSettings $json
        Write-Utf8 $config ($json | ConvertTo-Json -Depth 20)
        Restart-Service PlusEMU
        if (-not (Wait-Emulator)) { throw "The emulator didn't start. See $(Join-Path (Join-Path $emulator 'service') 'shawl_for_PlusEMU_rCURRENT.log')" }
        Ok "The AIR client now connects to $(Get-AirGameHost)"
    }
    $problem = Test-AirClient
    if ($problem) { Say "      The AIR client does not work yet: $problem" 'Yellow' } else { Ok "air.json, the game data and port $AirPort answer" }
}

# On an update: the newest AIR texts and client in the staged emulator. Sets $script:AirReady when it serves the AIR client.
function Update-AirSettings($Emulator) {
    $script:AirReady = $false
    if (-not (Test-AirSupport $Emulator)) { Say '      This PlusEMU version has no AIR client yet, so the AIR client stays off.' 'Yellow'; return }
    if (-not $script:ServerIp) { Get-Derived }
    if (-not (Get-AirTexts $Emulator -Update)) { return }
    New-AirKey $Emulator
    $config = Join-Path (Join-Path $Emulator 'Config') 'config.json'
    $json = Get-Content $config -Raw -Encoding UTF8 | ConvertFrom-Json
    Set-AirSettings $json
    Write-Utf8 $config ($json | ConvertTo-Json -Depth 20)
    $script:AirReady = $true
}

function Write-AirSummary {
    $version = try { "$((Get-Content (Join-Path (Join-Path (Join-Path $HotelRoot 'emulator') 'Config') 'config.json') -Raw -Encoding UTF8 | ConvertFrom-Json).AirClient.ClientVersion)" } catch { '' }
    if (-not $version) { $version = 'unknown' }
    Write-Host ''
    Write-Host "  The AIR client is on (client version $version, game address $(Get-AirGameHost):$AirPort). What players do:"
    Write-Host '      1. Install HabboCustomLauncher: https://github.com/DennisObject/HabboCustomLauncher/releases'
    Write-Host "      2. Open $(Get-SiteUrl), sign in and press `"Open AIR client`" (or type $($state.Domain) as the hotel domain in the launcher)."
    if (-not $state.Local -and -not "$($state.AirGameHost)") {
        Write-Host "  The AIR client connects to the server's IP address. To give it the name game.$($state.Domain) in Cloudflare instead, run in Administrator PowerShell:"
        Write-Host '      $env:PLUSEMU_CLOUDFLARE_TOKEN = ''<your token>''; plusemu-update -WithAir'
    }
}

# plusemu-update -WithAir: turn on the AIR client on a hotel that is already installed. Later updates keep it on.
function Invoke-InstallAir {
    Assert-Administrator
    $emulator = Join-Path $HotelRoot 'emulator'
    if (-not (Test-Path $StateFile) -or -not (Test-Path (Join-Path $emulator 'Plus Emulator.exe'))) {
        throw 'No hotel from the PlusEMU installer was found on this server. Install one first.'
    }
    New-Item -ItemType Directory -Force -Path $StateDir, $Downloads | Out-Null
    try { $lock = [IO.File]::Open($LockFile, 'OpenOrCreate', 'ReadWrite', 'None') }
    catch { throw 'An update or a backup is running. Try again in a few minutes.' }
    try {
        Assert-FinishedUpdate
        $script:state = Get-Content $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json
        $state | Add-Member -MemberType NoteProperty -Name Air -Value $true -Force
        Save-State
        if (-not (Test-AirSupport $emulator)) {
            throw 'Your PlusEMU version has no AIR client yet. The AIR client is now saved as on: run plusemu-update, which installs the newest PlusEMU and sets up the AIR client.'
        }
        Get-Derived
        $script:TotalSteps = 3
        $script:Step = 0
        Step 'Setting up the AIR client'
        $null = Get-AirTexts $emulator
        New-AirKey $emulator
        Ok 'Handshake key ready (an existing key is never replaced)'
        if (-not $state.Local -and $env:PLUSEMU_CLOUDFLARE_TOKEN) { Set-AirCloudflare }
        $config = Join-Path (Join-Path $emulator 'Config') 'config.json'
        $json = Get-Content $config -Raw -Encoding UTF8 | ConvertFrom-Json
        $before = $json | ConvertTo-Json -Depth 20
        Set-AirSettings $json
        if (($json | ConvertTo-Json -Depth 20) -ne $before) {
            Write-Utf8 $config ($json | ConvertTo-Json -Depth 20)
            # The emulator reads these settings when it starts.
            Restart-Service PlusEMU
            if (-not (Wait-Emulator)) { throw "The emulator didn't start. See $(Join-Path (Join-Path $emulator 'service') 'shawl_for_PlusEMU_rCURRENT.log')" }
            Ok 'The emulator restarted with the AIR client settings (players were disconnected)'
        }
        Step 'Opening the AIR client to players'
        Set-AirServer
        Write-HealthCommand
        Step 'Checking the AIR client'
        $problem = Test-AirClient
        if ($problem) { throw "The AIR client does not work yet: $problem" }
        Ok "air.json, the game data and port $AirPort answer"
        Write-AirSummary
        Write-Host ''
    } finally {
        $lock.Dispose()
    }
}

# ---------------------------------------------------------------- language

function Get-LanguageCodes { return @('en', 'de', 'nl', 'fr', 'es', 'it', 'fi', 'tr', 'br') }

function Resolve-Language($Saved) {
    $choice = if ($Language) { $Language } else { Get-Setting 'PLUSEMU_LANGUAGE' "$Saved" }
    if (-not $choice) { $choice = 'en' }
    $choice = "$choice".ToLowerInvariant()
    if ($choice -notin (Get-LanguageCodes)) { throw "Unknown language: $choice. Choose one of: $((Get-LanguageCodes) -join ' ')." }
    return $choice
}

function Get-LanguageName($Code) {
    switch ($Code) {
        'de' { 'German' } 'nl' { 'Dutch' } 'fr' { 'French' } 'es' { 'Spanish' } 'it' { 'Italian' }
        'fi' { 'Finnish' } 'tr' { 'Turkish' } 'br' { 'Brazilian Portuguese' } default { 'English' }
    }
}

function Get-HotelLanguage { if ("$($state.Language)") { return "$($state.Language)" } return 'en' }
function Get-FurniLanguage { if ("$($state.FurniLanguage)") { return "$($state.FurniLanguage)" } return 'en' }
function Get-LanguageDir { return Join-Path (Join-Path $HotelRoot 'hotel-files') 'language' }

function Save-State { Write-WholeFile $StateFile ($state | ConvertTo-Json) (New-Object Text.UTF8Encoding $true) }

# The language the client shows: the chosen one once its pack is in place, English until then.
function Get-ActiveLanguage {
    $code = Get-HotelLanguage
    $marker = Join-Path (Get-LanguageDir) '.language'
    if ($code -ne 'en' -and (Test-Path $marker) -and "$(Get-Content $marker -Raw)".Trim() -eq $code) { return $code }
    return 'en'
}

# Downloads the chosen language's pack into hotel-files\language. Returns $false, with the reason in
# $script:LanguageError, when the download fails or does not match its checksum; the old files then stay.
function Get-LanguagePack {
    $code = Get-HotelLanguage
    $name = Get-LanguageName $code
    $tmp = Join-Path $Downloads "language-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    New-Item -ItemType Directory -Force -Path (Join-Path $tmp 'pack') | Out-Null
    try {
        $list = Join-Path $tmp 'manifest.json'
        $manifest = $null
        if ((Invoke-Curl @('-fsSL', '--retry', '3', '--max-time', '60', '-o', $list, "$LanguageManifestUrl/$code.json")).Code -eq 0) {
            try { $manifest = Get-Content $list -Raw -Encoding UTF8 | ConvertFrom-Json } catch { }
        }
        if (-not $manifest -or "$($manifest.language)" -cne $code -or -not "$($manifest.url)".StartsWith('https://') -or "$($manifest.sha256)" -cnotmatch '^[0-9a-f]{64}$') {
            $script:LanguageError = "Could not read the $name language pack at $LanguageManifestUrl/$code.json."
            return $false
        }
        $archive = Join-Path $tmp 'pack.tar.gz'
        $pack = Join-Path $tmp 'pack'
        $complete = (Invoke-Curl @('-fsSL', '--retry', '3', '--max-time', '300', '-o', $archive, $manifest.url)).Code -eq 0 -and
            (Test-Path $archive) -and (Get-FileHash $archive -Algorithm SHA256).Hash -eq $manifest.sha256.ToUpper() -and
            (Invoke-Tar @('-xzf', $archive, '-C', $pack)) -eq 0
        foreach ($file in 'ExternalTexts.json', 'furni-names.json', 'product-names.json') {
            if ($complete -and -not (Test-Path (Join-Path $pack $file))) { $complete = $false }
        }
        if (-not $complete) {
            $script:LanguageError = "The download of the $name language pack failed, or it does not match its published checksum."
            return $false
        }
        Write-Utf8 (Join-Path $pack '.language') "$code`n"
        $dir = Get-LanguageDir
        if (Test-Path $dir) { Remove-Item $dir -Recurse -Force }
        Move-Item $pack $dir
        return $true
    } finally {
        Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# Node.js reads the large gamedata files, which Windows PowerShell's ConvertFrom-Json cannot.
function Invoke-LanguageNode([string[]]$Arguments) {
    $node = Get-NodeExe
    $result = @'
const fs = require('node:fs');
const [command, ...args] = process.argv.slice(2);
const read = (file) => JSON.parse(fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, ''));
const write = (file, value, indent) => fs.writeFileSync(file, JSON.stringify(value, null, indent) + (indent ? '\n' : ''));
if (command === 'products') {
    const [stock, names, out] = args;
    const data = read(stock), translated = read(names);
    data.productdata.product = data.productdata.product.map((product) => ({ ...product, ...(translated[product.code] || {}) }));
    write(out, data, 0);
} else if (command === 'renderer') {
    const [file, base, on, ui, products, locale] = args;
    let settings;
    try {
        const text = new TextDecoder('utf-8', { fatal: true }).decode(fs.readFileSync(file));
        settings = JSON.parse(text, (key, value, context) => typeof value === 'number' ? JSON.rawJSON(context.source) : value);
    } catch (error) {
        if (!(error instanceof SyntaxError) && error.code !== 'ERR_ENCODING_INVALID_ENCODED_DATA') throw error;
        console.log('invalid');
        process.exit(0);
    }
    const before = JSON.stringify(settings);
    const ours = (url) => typeof url === 'string' && url.includes('/hotel-files/language/');
    const after = (list, pattern, add) => {
        const out = [];
        for (const url of list) { out.push(url); if (pattern.test(url)) out.push(...add); }
        return out.length === list.length ? out.concat(add) : out;
    };
    let texts = (settings['external.texts.url'] || []).filter((url) => !ours(url));
    if (on === '1') {
        texts = after(texts, /\/ExternalTexts\.json/, [`${base}/ExternalTexts.json?t=%timestamp%`]);
        texts = after(texts, /\/UITexts\.jsonc/, ui === '1' ? [`${base}/UITexts.jsonc?t=%timestamp%`] : []);
    }
    settings['external.texts.url'] = texts;
    if (on === '1' && products === '1') settings['productdata.url'] = `${base}/ProductData.json?t=%timestamp%`;
    else if (ours(settings['productdata.url'])) settings['productdata.url'] = '${gamedata.url}/ProductData.json?t=%timestamp%';
    // Client plugins read base.locale. A regional form of the active language set by hand, such as de-AT, stays.
    const current = settings['base.locale'];
    if (typeof current !== 'string' || current.toLowerCase().split(/[-_]/)[0] !== locale.toLowerCase().split('-')[0]) settings['base.locale'] = locale;
    if (JSON.stringify(settings) !== before) write(file, settings, 4);
    console.log('ok');
} else if (command === 'sql') {
    const [source, kind, out] = args;
    let names = read(source);
    if (kind === 'stock') {
        const entries = [...(names.roomitemtypes?.furnitype || []), ...(names.wallitemtypes?.furnitype || [])];
        names = Object.fromEntries(entries.filter((entry) => typeof entry.classname === 'string')
            .map((entry) => [entry.classname, { name: entry.name ?? '', description: entry.description ?? '' }]));
    }
    const sql = (value) => "'" + String(value ?? '').replace(/\\/g, '\\\\').replace(/'/g, "''") + "'";
    const rows = Object.entries(names).map(([key, value]) => `(${sql(key)}, ${sql(value.name)}, ${sql(value.description)})`);
    const lines = ['CREATE TEMPORARY TABLE language_furni_names (classname VARCHAR(255) NOT NULL PRIMARY KEY, name TEXT NOT NULL, description TEXT NOT NULL) CHARACTER SET utf8mb4;'];
    for (let start = 0; start < rows.length; start += 500) lines.push(`INSERT IGNORE INTO language_furni_names VALUES ${rows.slice(start, start + 500).join(', ')};`);
    lines.push('UPDATE furniture f INNER JOIN language_furni_names n ON n.classname = f.item_name SET f.name = LEFT(n.name, 255), f.description = LEFT(n.description, 1024);');
    fs.writeFileSync(out, lines.join('\n') + '\n');
}
'@ | & $node - @Arguments
    if ($LASTEXITCODE -ne 0) { throw "Could not prepare the language files. See $script:Log" }
    return $result
}

# hotel-files\language\ProductData.json: the stock products with the pack's names.
function Write-LanguageProductData {
    $dir = Get-LanguageDir
    $out = Join-Path $dir 'ProductData.json'
    $stock = Join-Path (Join-Path (Join-Path $HotelRoot 'hotel-files') 'gamedata') 'ProductData.json'
    Remove-Item $out -ErrorAction SilentlyContinue
    if (-not (Test-Path $stock)) { return }
    try { $null = Invoke-LanguageNode @('products', $stock, (Join-Path $dir 'product-names.json'), $out) }
    catch { Remove-Item $out -ErrorAction SilentlyContinue }
}

# The client loads the active language's texts after the stock ones, so the hotel's own texts still win.
function Set-LanguageClientConfig($File) {
    if (-not (Test-Path $File)) { return }
    $dir = Get-LanguageDir
    # Windows PowerShell 5.1 drops empty arguments to a program, so a flag that is off is '0', never ''.
    $on = if ((Get-ActiveLanguage) -ne 'en') { '1' } else { '0' }
    $ui = if (Test-Path (Join-Path $dir 'UITexts.jsonc')) { '1' } else { '0' }
    $products = if (Test-Path (Join-Path $dir 'ProductData.json')) { '1' } else { '0' }
    # The hotel code br is Brazilian Portuguese; as a language tag br is Breton.
    $locale = if ((Get-ActiveLanguage) -eq 'br') { 'pt-BR' } else { Get-ActiveLanguage }
    $result = Invoke-LanguageNode @('renderer', $File, "$(Get-SiteUrl)/hotel-files/language", $on, $ui, $products, $locale)
    if ("$result" -eq 'invalid') {
        Say '      Kept configuration/renderer-config.json as it is: it is not plain JSON, so the client language was not set in it.' 'Yellow'
    }
}

# Changes a setting where it is, so an unchanged run writes the same file.
function Set-JsonValue($Object, $Name, $Value) {
    if ($Object.PSObject.Properties[$Name]) { $Object.$Name = $Value } else { $Object | Add-Member -NotePropertyName $Name -NotePropertyValue $Value }
}

# The AIR client's texts and products in the active language. Every other setting stays.
function Set-LanguageAirSettings($Json) {
    if (-not $Json.PSObject.Properties['AirClient']) { return }
    $air = $Json.AirClient
    $dir = Get-LanguageDir
    $ours = { param($path) "$path".StartsWith("$dir$([IO.Path]::DirectorySeparatorChar)") }
    $on = (Get-ActiveLanguage) -ne 'en'
    $texts = @($air.ExternalTextsFiles | Where-Object { $_ -and -not (& $ours $_) })
    if ($on) { $texts += Join-Path $dir 'ExternalTexts.json' }
    Set-JsonValue $air ExternalTextsFiles @($texts)
    $products = Join-Path $dir 'ProductData.json'
    if ($on -and (Test-Path $products)) {
        Set-JsonValue $air ProductDataFile $products
    } elseif (& $ours $air.ProductDataFile) {
        Set-JsonValue $air ProductDataFile (Join-Path (Join-Path (Join-Path $HotelRoot 'hotel-files') 'gamedata') 'ProductData.json')
    }
}

# The furniture table's names in the active language, only when it changed, so names the owner edited stay.
# Returns $true when the names were written.
function Set-LanguageFurniNames {
    $active = Get-ActiveLanguage
    if ((Get-FurniLanguage) -eq $active) { return $false }
    if ($active -eq 'en') {
        $source = Join-Path (Join-Path (Join-Path $HotelRoot 'hotel-files') 'gamedata') 'FurnitureData.json'; $kind = 'stock'
    } else {
        $source = Join-Path (Get-LanguageDir) 'furni-names.json'; $kind = 'pack'
    }
    if (-not (Test-Path $source)) { return $false }
    $statements = Join-Path $Downloads "furni-names-$([guid]::NewGuid().ToString('N').Substring(0, 8)).sql"
    try {
        $null = Invoke-LanguageNode @('sql', $source, $kind, $statements)
        Import-Database $statements
    } finally {
        Remove-Item $statements -ErrorAction SilentlyContinue
    }
    $state | Add-Member -MemberType NoteProperty -Name FurniLanguage -Value $active -Force
    Save-State
    return $true
}

# The website's default language. A visitor still gets their browser's language when the website has it.
function Set-LanguageWebsite {
    $cms = Join-Path $HotelRoot 'cms'
    $envFile = Join-Path $cms '.env'
    if (-not (Test-Path $envFile)) { return }
    $code = Get-HotelLanguage
    $files = @($envFile, (Join-Path (Join-Path $HotelRoot 'atom-rust') '.env') | Where-Object { Test-Path $_ })
    if (-not ($files | Where-Object { (Get-EnvValue $_ 'APP_LOCALE') -ne $code })) { return }
    Set-WebsiteSetting 'APP_LOCALE' $code
    Push-Location $cms
    try {
        Run "$PhpDir\php.exe" artisan optimize:clear
        Run "$PhpDir\php.exe" artisan optimize
    } finally {
        Pop-Location
    }
}

# The client, the emulator and the furniture names in the hotel's language. With -Restart a running emulator restarts when its settings or names changed.
function Set-HotelLanguage([switch]$Restart) {
    $code = Get-HotelLanguage
    $name = Get-LanguageName $code
    if ($code -eq 'en') {
        $dir = Get-LanguageDir
        if (Test-Path $dir) { Remove-Item $dir -Recurse -Force }
    } elseif (Get-LanguagePack) {
        Ok "$name language pack downloaded and checked"
    } elseif ((Get-ActiveLanguage) -eq $code) {
        Say "      $script:LanguageError The hotel keeps the $name texts it had. Try again later: plusemu-update -Language $code" 'Yellow'
    } else {
        Say "      $script:LanguageError The client stays English for now. Try again later: plusemu-update -Language $code" 'Yellow'
    }
    if ((Get-ActiveLanguage) -ne 'en') { Write-LanguageProductData }
    Set-LanguageClientConfig (Join-Path (Join-Path (Join-Path $HotelRoot 'client') 'configuration') 'renderer-config.json')
    $changed = $false
    $config = Join-Path (Join-Path (Join-Path $HotelRoot 'emulator') 'Config') 'config.json'
    if (Test-Path $config) {
        $json = Get-Content $config -Raw -Encoding UTF8 | ConvertFrom-Json
        $before = $json | ConvertTo-Json -Depth 20
        Set-LanguageAirSettings $json
        if (($json | ConvertTo-Json -Depth 20) -ne $before) {
            Write-Utf8 $config ($json | ConvertTo-Json -Depth 20)
            $changed = $true
        }
    }
    if (Set-LanguageFurniNames) {
        $changed = $true
        Ok "Furniture names are now $(Get-LanguageName (Get-FurniLanguage)) (names you edited were replaced)"
    }
    if ($Restart -and $changed -and (Get-Service PlusEMU -ErrorAction SilentlyContinue).Status -eq 'Running') {
        # The emulator reads these settings and builds the furniture data when it starts.
        Restart-Service PlusEMU
        if (-not (Wait-Emulator)) { throw "The emulator didn't start. See $(Join-Path (Join-Path (Join-Path $HotelRoot 'emulator') 'service') 'shawl_for_PlusEMU_rCURRENT.log')" }
        Ok 'The emulator restarted with the new language (players were disconnected)'
    }
}

# plusemu-update -Language <code>: switch the language of a hotel that is already installed. Later updates keep it.
function Invoke-SetLanguage {
    Assert-Administrator
    if (-not (Test-Path $StateFile) -or -not (Test-Path (Join-Path (Join-Path $HotelRoot 'emulator') 'Plus Emulator.exe'))) {
        throw 'No hotel from the PlusEMU installer was found on this server. Install one first.'
    }
    New-Item -ItemType Directory -Force -Path $StateDir, $Downloads | Out-Null
    try { $lock = [IO.File]::Open($LockFile, 'OpenOrCreate', 'ReadWrite', 'None') }
    catch { throw 'An update or a backup is running. Try again in a few minutes.' }
    try {
        Assert-FinishedUpdate
        $script:state = Get-Content $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json
        $state | Add-Member -MemberType NoteProperty -Name Language -Value (Resolve-Language (Get-HotelLanguage)) -Force
        Save-State
        $script:TotalSteps = 1
        $script:Step = 0
        Step "Switching the hotel to $(Get-LanguageName (Get-HotelLanguage))"
        Set-LanguageWebsite
        Set-HotelLanguage -Restart
        Say ''
        if ((Get-ActiveLanguage) -eq (Get-HotelLanguage)) {
            Say "Your hotel is now $(Get-LanguageName (Get-HotelLanguage)). Players see it when they reload the hotel page." 'Green'
        } else {
            Say "The language is saved as $(Get-LanguageName (Get-HotelLanguage)), but the client texts are not in place yet." 'Yellow'
        }
        Say '  Updates keep this language. Catalogue pages and emulator messages stay as they are.'
        Say ''
    } finally {
        $lock.Dispose()
    }
}

# ---------------------------------------------------------------- health check

# Manager and the camera can be installed after the health script is written.
function Get-HealthChecks([switch]$IncludeOptional) {
    return @(
        @{ Name = 'Emulator'; Label = 'The emulator service'; Look = "Get-Content $HotelRoot\emulator\service\shawl_for_PlusEMU_rCURRENT.log -Tail 100" }
        if ($IncludeOptional -or (Test-Path "$HotelRoot/emulator/CameraRenderer/server.mjs")) {
            @{ Name = 'Camera'; Label = 'The camera service'; Look = 'Get-Service PlusEMUCamera' }
        }
        if ($IncludeOptional -or (Test-Path "$StateDir/manager/.plusemu-installer")) {
            @{ Name = 'Manager'; Label = 'Plus Manager'; Look = 'Get-Service PlusManager' }
        }
        @{ Name = 'GamePort'; Label = 'The game connection (port 2096)'; Look = "Get-Content $HotelRoot\emulator\service\shawl_for_PlusEMU_rCURRENT.log -Tail 100" }
        @{ Name = 'ApiPort'; Label = 'The emulator API (port 8080)'; Look = "Get-Content $HotelRoot\emulator\service\shawl_for_PlusEMU_rCURRENT.log -Tail 100" }
        @{ Name = 'WebServer'; Label = 'The web server (IIS)'; Look = 'Get-Service W3SVC' }
        @{ Name = 'Website'; Label = 'The website'; Look = "Get-ChildItem $env:SystemDrive\inetpub\logs\LogFiles -Recurse | Sort-Object LastWriteTime | Select-Object -Last 1 | Get-Content -Tail 50" }
        @{ Name = 'Database'; Label = 'The database (MariaDB)'; Look = 'Get-Service MariaDB' }
        @{ Name = 'Disk'; Label = 'Free disk space'; Look = 'Get-PSDrive C' }
        @{ Name = 'Backup'; Label = 'Backups'; Look = "Get-Content $BackupLog -Tail 20" }
        @{ Name = 'Certificate'; Label = 'The HTTPS certificate'; Look = "Get-ChildItem Cert:\LocalMachine\My | Select-Object Subject, NotAfter"; Server = $true }
        @{ Name = 'Cloudflare'; Label = 'The Cloudflare address refresh'; Look = "Get-Content $CloudflareLog -Tail 20"; Server = $true }
        @{ Name = 'AirLauncher'; Label = 'The AIR client settings (air.json)'; Look = "Get-Content $HotelRoot\emulator\service\shawl_for_PlusEMU_rCURRENT.log -Tail 100"; Air = $true }
        @{ Name = 'AirGamedata'; Label = 'The AIR client game data'; Look = "Get-Content $HotelRoot\emulator\service\shawl_for_PlusEMU_rCURRENT.log -Tail 100"; Air = $true }
        @{ Name = 'AirPort'; Label = 'The AIR client game port (30000)'; Look = "Get-Content $HotelRoot\emulator\service\shawl_for_PlusEMU_rCURRENT.log -Tail 100"; Air = $true }
        @{ Name = 'AtomRust'; Label = 'The website API (atom-rust, port 8100)'; Look = "Get-Content $HotelRoot\atom-services\shawl_for_AtomRust_rCURRENT.log -Tail 100"; Rust = $true }
        @{ Name = 'AtomNuxt'; Label = 'The website pages (Atom Nuxt, port 3100)'; Look = "Get-Content $HotelRoot\atom-services\shawl_for_AtomNuxt_rCURRENT.log -Tail 100"; Rust = $true }
    ) | Where-Object { -not ($state.Local -and $_.Server) -and -not ($_.Air -and -not $state.Air) -and -not ($_.Rust -and $state.Backend -ne 'rust') }
}

# Runs curl.exe without logging and returns its exit code and output.
function Get-ProbeResult([string[]]$Arguments) {
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $output = & curl.exe @Arguments 2> $null
    $code = $LASTEXITCODE
    $ErrorActionPreference = $previous
    return @{ Code = $code; Output = (@($output) -join '') }
}

# A program on this server accepts connections on the port.
function Test-PortAnswers($Port) {
    $client = New-Object Net.Sockets.TcpClient
    try { return $client.ConnectAsync('127.0.0.1', $Port).Wait(5000) } catch { return $false } finally { $client.Dispose() }
}

function Get-FreeMegabytes($Path) { return [int64]((New-Object IO.DriveInfo ([IO.Path]::GetPathRoot($Path))).AvailableFreeSpace / 1MB) }

function Test-HealthEmulator { if ((Get-Service PlusEMU -ErrorAction SilentlyContinue).Status -ne 'Running') { return 'The PlusEMU service is not running.' } }
function Test-HealthService($Name, $Port) {
    $service = Get-Service $Name -ErrorAction SilentlyContinue
    if ($service.Status -ne 'Running') { return "The $Name service is not running." }
    if ($service.StartType -ne 'Automatic') { return "$Name will not start automatically after a restart." }
    if (-not (Test-PortAnswers $Port)) { return "The $Name service does not answer on port $Port." }
}
function Test-HealthCamera { Test-HealthService PlusEMUCamera 3921 }
function Test-HealthManager { Test-HealthService PlusManager 8000 }
function Test-HealthGamePort { if (-not (Test-PortAnswers 2096)) { return 'Nothing answers on port 2096.' } }
function Test-HealthApiPort { if (-not (Test-PortAnswers 8080)) { return 'Nothing answers on port 8080.' } }
function Test-HealthWebServer { if ((Get-Service W3SVC -ErrorAction SilentlyContinue).Status -ne 'Running') { return 'The IIS service (W3SVC) is not running.' } }

function Test-HealthWebsite {
    $domain = $state.Domain
    $code = (Get-ProbeResult @('-s', '-o', 'NUL', '-w', '%{http_code}', '--max-time', '10', '--resolve', "$($domain):80:127.0.0.1", "http://$domain/")).Output
    if ($code -match '^[234]\d\d$') { return }
    if (-not $code -or $code -eq '000') { return "$(Get-SiteUrl) does not answer on this server." }
    return "$(Get-SiteUrl) answers with error $code on this server."
}

function Test-HealthDatabase {
    try { if ("$(Sql 'SELECT 1')".Trim() -eq '1') { return } } catch { }
    return 'MariaDB does not answer.'
}

function Test-HealthDisk {
    $free = Get-FreeMegabytes $HotelRoot
    if ($free -le 2048) { return "Only $free MB is free on the disk of $HotelRoot. Keep more than 2048 MB free." }
}

function Test-HealthBackup {
    $backups = @(Get-ChildItem $NightlyRoot -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^\d{8}-\d{6}-\d{3}$' })
    $limit = (Get-Date).AddHours(-12)
    $dir = Split-Path $StateFile
    $config = Join-Path $dir 'r2.conf'
    if ((Test-Path $config) -and (Get-Item $config).LastWriteTime -le $limit -and
        (Get-Item (Join-Path $dir 'r2.last') -ErrorAction SilentlyContinue).LastWriteTime -le $limit) {
        return 'No successful R2 upload in the last 12 hours.'
    }
    if ($backups | Where-Object { $_.LastWriteTime -gt $limit }) {
        $missing = Join-Path ($backups | Sort-Object Name | Select-Object -Last 1).FullName 'missing.txt'
        if (Test-Path $missing) { return "The newest backup misses $(@(Get-Content $missing).Count) file(s) that another program kept open. $missing lists them." }
        return
    }
    if (-not $backups -and (Test-Path $BackupScript) -and (Get-Item $BackupScript).LastWriteTime -gt $limit) { return }
    return "The newest backup in $NightlyRoot is older than 12 hours."
}

function Test-HealthCertificate {
    $certificate = Get-HotelCertificate
    if (-not $certificate -or $certificate.NotAfter -lt (Get-Date).AddDays(30)) {
        return "The certificate on the HTTPS binding of $($state.Domain) expires within 30 days, or is missing."
    }
}

function Test-HealthCloudflare {
    $line = $null
    if (Test-Path $CloudflareLog) { $line = Get-Content $CloudflareLog | Where-Object { "$_".Trim() } | Select-Object -Last 1 }
    if (-not $line) { return 'The refresh never ran.' }
    if ("$line" -notmatch "The website accepts only Cloudflare's") { return "The last refresh did not work: $line" }
    if ((Get-Item $CloudflareLog).LastWriteTime -lt (Get-Date).AddDays(-8)) { return 'The last refresh that worked is older than 8 days.' }
}

function Test-HealthAirLauncher {
    $domain = $state.Domain
    $result = Get-ProbeResult @('-s', '--max-time', '10', '--resolve', "$($domain):80:127.0.0.1", "http://$domain/api/client/air.json")
    $contract = try { $result.Output | ConvertFrom-Json } catch { $null }
    if ($contract -and "$($contract.game.host)" -and "$($contract.rsa.modulus)" -and "$($contract.client.url)") { return }
    return "$(Get-SiteUrl)/api/client/air.json does not give the game address, handshake key and client."
}

function Test-HealthAirGamedata {
    $domain = $state.Domain
    $code = (Get-ProbeResult @('-s', '-o', 'NUL', '-w', '%{http_code}', '--max-time', '10', '--resolve', "$($domain):80:127.0.0.1", "http://$domain/gamedata/hashes")).Output
    if ($code -ne '200') { return "$(Get-SiteUrl)/gamedata/hashes answers with HTTP $code." }
}

function Test-HealthAirPort { if (-not (Test-PortAnswers 30000)) { return 'Nothing answers on port 30000.' } }
function Test-HealthAtomRust { if ((Get-Service AtomRust -ErrorAction SilentlyContinue).Status -ne 'Running' -or -not (Test-PortAnswers 8100)) { return 'The AtomRust service does not answer on port 8100.' } }
function Test-HealthAtomNuxt { if ((Get-Service AtomNuxt -ErrorAction SilentlyContinue).Status -ne 'Running' -or -not (Test-PortAnswers 3100)) { return 'The AtomNuxt service does not answer on port 3100.' } }

# Returns $null when Discord took the message, or the reason when it did not.
function Send-Discord($Webhook, $Text) {
    $body = @{ username = 'PlusEMU'; content = $Text; allowed_mentions = @{ parse = @() } } | ConvertTo-Json -Compress
    try {
        $null = Invoke-RestMethod -Method Post -Uri $Webhook -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($body)) -TimeoutSec 15
        return $null
    } catch {
        if ($_.Exception.Response) { return "Discord answered with HTTP status $([int]$_.Exception.Response.StatusCode). Check that the webhook still exists." }
        return "Discord could not be reached ($($_.Exception.Message))."
    }
}

function Write-HealthLine($Text) { Write-Host $Text; Add-Content -Path $HealthLog -Value $Text -Encoding UTF8 }

# The plusemu-health.ps1 command. Discord hears about every check that starts or stops failing, once.
# Returns $true when every check passed; $script:HealthProblems lists the others.
function Invoke-HealthCheck {
    $now = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $script:HealthProblems = @()
    $script:state = Get-Content $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json
    if ((Test-Path $HealthLog) -and (Get-Item $HealthLog).Length -gt 5MB) {
        $keep = Get-Content $HealthLog -Tail 20000
        Set-Content $HealthLog $keep -Encoding UTF8
    }
    # An update stops the emulator for a while, and an installer run restarts services.
    try { ([IO.File]::Open($LockFile, 'OpenOrCreate', 'ReadWrite', 'None')).Dispose() }
    catch { Write-HealthLine "$now Skipped: an update, a backup or the installer is running."; return $true }
    $was = @()
    if (Test-Path $HealthState) { $was = @(Get-Content $HealthState -Raw | ConvertFrom-Json) }
    $failed = @()
    $changes = ''
    $short = ''
    $checks = @(Get-HealthChecks)
    foreach ($check in $checks) {
        $reason = & "Test-Health$($check.Name)"
        if (-not $reason) {
            if ($was -contains $check.Name) {
                $changes += "$([char]::ConvertFromUtf32(0x2705)) $($check.Label) works again.`n"
                $short += "$([char]::ConvertFromUtf32(0x2705)) $($check.Label) works again.`n"
            }
            continue
        }
        $failed += $check.Name
        $script:HealthProblems += "$($check.Label): $reason Look at it with: $($check.Look)"
        Write-HealthLine "$now PROBLEM: $($check.Label): $reason Look at it with: $($check.Look)"
        if ($was -notcontains $check.Name) {
            $changes += "$([char]::ConvertFromUtf32(0x274C)) $($check.Label) does not work. $reason Look at it with: ``$($check.Look)```n"
            $short += "$([char]::ConvertFromUtf32(0x274C)) $($check.Label) does not work.`n"
        }
    }
    if ($failed.Count -eq 0) { Write-HealthLine "$now OK: all $($checks.Count) checks passed." }
    else { Write-HealthLine "$now $($failed.Count) of $($checks.Count) checks failed." }
    # Discord takes at most 2000 characters, so a long list names the checks only.
    if ($changes.Length -gt 1800) { $changes = "$short`nRun $HealthScript on the server to see why." }
    $sent = $true
    if ($changes -and $state.DiscordWebhook) {
        $reason = Send-Discord $state.DiscordWebhook "**$($state.HotelName)** health check`n$changes"
        if ($reason) {
            $sent = $false
            Write-HealthLine "$now Could not tell Discord what changed: $reason The next run tries again."
        } else {
            Write-HealthLine "$now Told Discord what changed."
        }
    }
    # After a failed message, the old state stays, so the next run sends the same changes.
    if ($sent) { Write-Utf8 $HealthState (ConvertTo-Json -InputObject @($failed) -Compress) }
    return ($failed.Count -eq 0)
}

function Write-HealthScript {
    $text = "# Installed by the PlusEMU installer. The `"PlusEMU health check`" task runs this every 5 minutes. Run it by hand in Administrator PowerShell: & '$HealthScript'`r`n"
    $text += "`$ErrorActionPreference = 'Stop'`r`n"
    $text += "`$ProgressPreference = 'SilentlyContinue'`r`n"
    $text += "[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12`r`n"
    foreach ($name in 'HotelRoot', 'StateDir', 'StateFile', 'NightlyRoot', 'BackupScript', 'BackupLog', 'CloudflareLog', 'LockFile', 'HealthScript', 'HealthLog', 'HealthState') {
        $text += "`$$name = '$((Get-Variable $name).Value)'`r`n"
    }
    $text += "`$script:Log = '$HealthLog'`r`n"
    $text += "Import-Module WebAdministration -ErrorAction SilentlyContinue`r`n"
    $functions = @('Write-Log', 'Write-Utf8', 'Find-MariaDb', 'Get-MariaDb', 'Sql', 'Get-SiteUrl', 'Get-HotelCertificate', 'Get-ProbeResult', 'Test-PortAnswers', 'Get-FreeMegabytes',
                   'Get-HealthChecks', 'Test-HealthService', 'Send-Discord', 'Write-HealthLine', 'Invoke-HealthCheck') + @(Get-HealthChecks -IncludeOptional | ForEach-Object { "Test-Health$($_.Name)" })
    foreach ($name in $functions) {
        $text += "function $name {$((Get-Item "function:$name").Definition)}`r`n"
    }
    $text += "if (-not (Invoke-HealthCheck)) { exit 1 }`r`n"
    Write-Utf8 $HealthScript $text
}

function Write-HealthCommand {
    Write-HealthScript
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$HealthScript`""
    $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 5)
    Register-ScheduledTask -TaskName 'PlusEMU health check' -Action $action -Trigger $trigger -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
    Ok "Health check every 5 minutes (task: PlusEMU health check, log: $HealthLog)"
    if ($state.Local) { return }
    if (-not $state.DiscordWebhook) {
        Say '      Discord alerts are off. To turn them on, run the installer again with $env:PLUSEMU_DISCORD_WEBHOOK set to the webhook URL.'
        return
    }
    if ($script:DiscordWebhookNew) {
        $reason = Send-Discord $state.DiscordWebhook "$([char]::ConvertFromUtf32(0x2705)) Health alerts for **$($state.HotelName)** are on. You get a message here when something is wrong with your hotel, and when it works again."
        if ($reason) { Say "      Could not send the first message to Discord: $reason The health check still runs. Check the webhook, then run the installer again." 'Yellow' }
        else { $script:DiscordWebhookNew = $false }
    }
    Ok 'Discord alerts are on. To change the webhook, run the installer again with $env:PLUSEMU_DISCORD_WEBHOOK set to the new URL (or off)'
}

# ---------------------------------------------------------------- Cloudflare API setup

# Calls the Cloudflare API with the token. On failure it throws Cloudflare's own message and sets CloudflareStatus.
function Invoke-Cloudflare($Method, $Path, $Body = $null) {
    $script:CloudflareStatus = 0
    # The token stays a SecureString until it goes into the request, so a trace never shows it.
    $request = @{
        Method = $Method; Uri = "$CloudflareApi$Path"; ContentType = 'application/json'; TimeoutSec = 30
        Headers = @{ Authorization = 'Bearer ' + ([Net.NetworkCredential]::new('', $script:CloudflareToken).Password).Trim() }
    }
    if ($null -ne $Body) { $request.Body = $Body | ConvertTo-Json -Depth 10 -Compress }
    try {
        $response = Invoke-RestMethod @request
    } catch {
        if ($_.Exception.Response) { $script:CloudflareStatus = [int]$_.Exception.Response.StatusCode }
        $message = try { (@(($_.ErrorDetails.Message | ConvertFrom-Json).errors) | ForEach-Object { $_.message }) -join ' ' } catch { '' }
        if (-not $message) { $message = $_.Exception.Message }
        Write-Log "Cloudflare: $Method $Path -> $script:CloudflareStatus"
        if ($Path -like '/accounts*') { throw "Cloudflare request failed (HTTP $script:CloudflareStatus). Check R2 and both account permissions." }
        throw $message
    }
    $script:CloudflareStatus = 200
    Write-Log "Cloudflare: $Method $Path -> 200"
    if (-not $response.success -and $Path -like '/accounts*') { throw 'Cloudflare rejected the R2 setup request.' }
    if (-not $response.success) { throw ((@($response.errors) | ForEach-Object { $_.message }) -join ' ') }
    return $response
}

# A failure on this server, not in Cloudflare.
function Stop-Cloudflare($Message) { $script:CloudflareStatus = 'local'; throw $Message }

function Set-CloudflareDns {
    $domain = $state.Domain
    $names = @($domain, "www.$domain")
    if ($WsHost -notin $names) { $names += $WsHost }
    # Registrars point a new domain's www at their parking page. Cloudflare copies that record when it scans the domain.
    $parking = @('parkingpage.namecheap.com', 'pixie.porkbun.com', 'uixie.porkbun.com', $domain)
    foreach ($name in $names) {
        $records = @((Invoke-Cloudflare GET "/zones/$CloudflareZone/dns_records?name=$name&per_page=100").result | Where-Object { $_ })
        $replaced = $records | Where-Object { $_.type -eq 'CNAME' -and "$($_.content)".TrimEnd('.').ToLowerInvariant() -in $parking } | Select-Object -First 1
        if ($replaced) {
            $null = Invoke-Cloudflare DELETE "/zones/$CloudflareZone/dns_records/$($replaced.id)"
            Ok "Replaced the CNAME record of $name ($($replaced.content)) with an A record"
            $records = @($records | Where-Object { $_.id -ne $replaced.id })
        }
        if ($records | Where-Object { $_.type -eq 'CNAME' }) { Stop-Cloudflare "$name has a CNAME record. Delete it in Cloudflare (DNS > Records) and run the installer again." }
        if ($records | Where-Object { $_.type -eq 'AAAA' }) {
            Say "      $name also has an AAAA (IPv6) record. If it does not point to this server, delete it in Cloudflare (DNS > Records)." 'Yellow'
        }
        $a = @($records | Where-Object { $_.type -eq 'A' })
        if ($a.Count -eq 0) {
            $null = Invoke-Cloudflare POST "/zones/$CloudflareZone/dns_records" @{ type = 'A'; name = $name; content = $ServerIp; proxied = $true; ttl = 1 }
        } elseif ($a.Count -gt 1) {
            Stop-Cloudflare "$name has more than one A record. Keep only one in Cloudflare (DNS > Records) and run the installer again."
        } elseif ($a[0].content -ne $ServerIp -or -not $a[0].proxied) {
            $null = Invoke-Cloudflare PATCH "/zones/$CloudflareZone/dns_records/$($a[0].id)" @{ content = $ServerIp; proxied = $true }
        }
    }
    # Plus Manager needs only Zone Read and DNS Edit, so a later failed step must not cost it this working token.
    $script:ManagerToken = $script:CloudflareToken
    Ok "DNS: $($names -join ' ') point to $ServerIp through Cloudflare (proxied)"
    if ($script:AirReady) { Set-CloudflareGameDns }
}

# Cloudflare's Origin CA root, which signs every origin certificate.
function Get-OriginRoot {
    $file = Join-Path $Downloads 'origin_ca_rsa_root.pem'
    try {
        Invoke-WebRequest $OriginCaRootUrl -OutFile $file -UseBasicParsing -TimeoutSec 20
        $root = New-Object Security.Cryptography.X509Certificates.X509Certificate2 (, [IO.File]::ReadAllBytes($file))
    } catch { Stop-Cloudflare "Could not download Cloudflare's Origin CA root certificate. Try again later." }
    if ($root.Subject -ne $root.Issuer -or $root.Subject -notmatch 'CloudFlare') { Stop-Cloudflare "The download of Cloudflare's Origin CA root certificate is not that certificate." }
    return $root
}

# The DNS names in a certificate's subject alternative name extension, read from its DER bytes.
function Get-CertificateNames($Certificate) {
    $extension = $Certificate.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.17' } | Select-Object -First 1
    if (-not $extension) { return @() }
    $bytes = $extension.RawData
    $names = @()
    $at = 0
    while ($at -lt $bytes.Length) {
        $tag = $bytes[$at]
        $length = [int]$bytes[$at + 1]
        $start = $at + 2
        if ($length -ge 0x80) {
            $start += $length - 0x80
            $length = 0
            for ($k = $at + 2; $k -lt $start; $k++) { $length = $length * 256 + $bytes[$k] }
        }
        # Step into the outer SEQUENCE; collect each dNSName ([2] IA5String).
        if ($tag -eq 0x30) { $at = $start; continue }
        if ($tag -eq 0x82) { $names += [Text.Encoding]::ASCII.GetString($bytes, $start, $length).ToLowerInvariant() }
        $at = $start + $length
    }
    return $names
}

# Signed by the Origin CA root, for every hotel name, with its private key and valid 30 more days.
function Test-OriginCertificate($Certificate, $Root) {
    if (-not $Certificate -or -not $Certificate.HasPrivateKey -or $Certificate.NotAfter -lt (Get-Date).AddDays(30)) { return $false }
    $chain = New-Object Security.Cryptography.X509Certificates.X509Chain
    $chain.ChainPolicy.RevocationMode = 'NoCheck'
    $chain.ChainPolicy.VerificationFlags = 'AllowUnknownCertificateAuthority'
    [void]$chain.ChainPolicy.ExtraStore.Add($Root)
    if (-not $chain.Build($Certificate) -or $chain.ChainElements[$chain.ChainElements.Count - 1].Certificate.Thumbprint -ne $Root.Thumbprint) { return $false }
    $names = @(Get-CertificateNames $Certificate)
    foreach ($name in @($state.Domain, "www.$($state.Domain)", $WsHost)) {
        $parent = $name.Substring($name.IndexOf('.') + 1)
        if ($name -notin $names -and "*.$parent" -notin $names) { return $false }
    }
    return $true
}

# The certificate on the hotel's HTTPS binding.
function Get-HotelCertificate {
    $binding = Get-WebBinding -Name 'Hotel' -Protocol https -HostHeader $state.Domain -Port 443
    if (-not $binding -or -not $binding.certificateHash) { return $null }
    return Get-Item "Cert:\LocalMachine\My\$($binding.certificateHash)" -ErrorAction SilentlyContinue
}

# certreq makes the private key in the machine's key store, where it stays; Cloudflare only signs the request.
function New-OriginRequest {
    $dir = Join-Path $StateDir 'origin'
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $inf = Join-Path $dir 'request.inf'
    $csr = Join-Path $dir 'request.csr'
    Remove-Item $csr -ErrorAction SilentlyContinue
    Write-Utf8 $inf @"
[Version]
Signature = "`$Windows NT`$"

[NewRequest]
Subject = "CN=$($state.Domain)"
KeyAlgorithm = RSA
KeyLength = 2048
HashAlgorithm = sha256
MachineKeySet = TRUE
Exportable = TRUE
KeyUsage = 0xa0
ProviderName = "Microsoft RSA SChannel Cryptographic Provider"
RequestType = PKCS10

[EnhancedKeyUsageExtension]
OID = 1.3.6.1.5.5.7.3.1
"@
    try { Run certreq.exe -new -q -machine $inf $csr } catch { Stop-Cloudflare 'certreq could not create the certificate request.' }
    return [IO.File]::ReadAllText($csr)
}

# Installs Cloudflare's certificate with the pending key and moves the HTTPS bindings to it.
# When a binding refuses it, every binding gets its previous certificate back.
function Install-OriginCertificate($Pem, $Root) {
    $dir = Join-Path $StateDir 'origin'
    $file = Join-Path $dir 'certificate.cer'
    Write-Utf8 $file $Pem
    $issued = New-Object Security.Cryptography.X509Certificates.X509Certificate2 (, [IO.File]::ReadAllBytes($file))
    # certreq accepts a certificate only when Windows trusts its root.
    if (-not (Test-Path "Cert:\LocalMachine\Root\$($Root.Thumbprint)")) {
        $store = New-Object Security.Cryptography.X509Certificates.X509Store 'Root', 'LocalMachine'
        $store.Open('ReadWrite')
        $store.Add($Root)
        $store.Close()
    }
    try { Run certreq.exe -accept -q -machine $file } catch { Stop-Cloudflare 'Windows did not accept the certificate from Cloudflare, so the current certificate stays.' }
    $certificate = Get-Item "Cert:\LocalMachine\My\$($issued.Thumbprint)" -ErrorAction SilentlyContinue
    if (-not (Test-OriginCertificate $certificate $Root)) { Stop-Cloudflare 'The certificate from Cloudflare did not pass the checks, so the current certificate stays.' }
    $certificate.FriendlyName = 'PlusEMU Cloudflare Origin'
    Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
    $names = @($state.Domain, "www.$($state.Domain)")
    if ($WsHost -notin $names) { $names += $WsHost }
    $previous = @{}
    try {
        foreach ($name in $names) {
            $binding = Get-WebBinding -Name 'Hotel' -Protocol https -HostHeader $name -Port 443
            if (-not $binding) { continue }
            $previous[$name] = "$($binding.certificateHash)"
            if ($binding.certificateHash) { $binding.RemoveSslCertificate() }
            $binding.AddSslCertificate($certificate.Thumbprint, 'My')
        }
    } catch {
        $reason = "$_"
        foreach ($name in $previous.Keys) {
            $binding = Get-WebBinding -Name 'Hotel' -Protocol https -HostHeader $name -Port 443
            try { $binding.RemoveSslCertificate() } catch { }
            if ($previous[$name]) { $binding.AddSslCertificate($previous[$name], 'My') }
        }
        Stop-Cloudflare "IIS did not accept the new certificate ($reason), so the previous one is back."
    }
    return $certificate
}

function Set-CloudflareCertificate {
    $domain = $state.Domain
    $hosts = @($domain, "*.$domain")
    # The wildcard covers one level below the domain only.
    if ($WsHost.EndsWith(".$domain") -and $WsHost.Substring(0, $WsHost.Length - $domain.Length - 1).Contains('.')) { $hosts += $WsHost }
    $root = Get-OriginRoot
    $certificate = Get-HotelCertificate
    if (Test-OriginCertificate $certificate $root) {
        $script:CloudflareCertExpires = $certificate.NotAfter.ToUniversalTime().ToString('yyyy-MM-dd')
        Ok "Origin certificate: already installed, valid until $script:CloudflareCertExpires"
        return
    }
    $csr = New-OriginRequest
    $response = Invoke-Cloudflare POST '/certificates' @{ hostnames = $hosts; requested_validity = 5475; request_type = 'origin-rsa'; csr = $csr }
    $certificate = Install-OriginCertificate $response.result.certificate $root
    $script:CloudflareCertExpires = $certificate.NotAfter.ToUniversalTime().ToString('yyyy-MM-dd')
    Ok "Origin certificate installed, valid until $script:CloudflareCertExpires"
}

function Set-CloudflareSettings {
    # Full (strict) comes after the certificate step, so Cloudflare never meets the self-signed one.
    foreach ($setting in @(@('ssl', 'strict'), @('always_use_https', 'on'), @('websockets', 'on'), @('min_tls_version', '1.2'), @('browser_check', 'on'))) {
        $null = Invoke-Cloudflare PATCH "/zones/$CloudflareZone/settings/$($setting[0])" @{ value = $setting[1] }
    }
    # The security level also switches Under Attack mode, which the owner may have turned on.
    if ((Invoke-Cloudflare GET "/zones/$CloudflareZone/settings/security_level").result.value -ne 'under_attack') {
        $null = Invoke-Cloudflare PATCH "/zones/$CloudflareZone/settings/security_level" @{ value = 'medium' }
    }
    Ok 'SSL/TLS: Full (strict), Always Use HTTPS, TLS 1.2 or newer, WebSockets, Browser Integrity Check, security level medium'
}

function Set-CloudflareBotFightMode {
    $null = Invoke-Cloudflare PUT "/zones/$CloudflareZone/bot_management" @{ fight_mode = $true }
    Ok 'Bot Fight Mode on'
}

# Adds each rule to the phase, or updates the rule with the same description.
function Set-CloudflareRules($Phase, $Rules) {
    try {
        $entry = (Invoke-Cloudflare GET "/zones/$CloudflareZone/rulesets/phases/$Phase/entrypoint").result
    } catch {
        if ($script:CloudflareStatus -ne 404) { throw }
        $null = Invoke-Cloudflare PUT "/zones/$CloudflareZone/rulesets/phases/$Phase/entrypoint" @{ rules = @($Rules) }
        return
    }
    foreach ($rule in $Rules) {
        $existing = @($entry.rules) | Where-Object { $_ -and $_.description -eq $rule.description } | Select-Object -First 1
        if ($existing) {
            $null = Invoke-Cloudflare PATCH "/zones/$CloudflareZone/rulesets/$($entry.id)/rules/$($existing.id)" $rule
        } else {
            $null = Invoke-Cloudflare POST "/zones/$CloudflareZone/rulesets/$($entry.id)/rules" $rule
        }
    }
}

function Set-CloudflareRateLimit {
    # The Free plan counts by path and IP only, over 10 seconds, so opening these pages counts too.
    Set-CloudflareRules 'http_ratelimit' @(@{
        description = 'PlusEMU: limit sign-in and registration'; action = 'block'; enabled = $true
        expression = '(http.request.uri.path in {"/login" "/register" "/forgot-password" "/two-factor-challenge" "/housekeeping/login"} or http.request.uri.path wildcard "/reset-password/*")'
        ratelimit = @{ characteristics = @('cf.colo.id', 'ip.src'); period = 10; requests_per_period = 10; mitigation_timeout = 10 }
    })
    Ok 'Rate limit: 10 sign-in, registration and password reset requests per 10 seconds per visitor'
}

function Set-CloudflareFirewallRules {
    $domain = $state.Domain
    Set-CloudflareRules 'http_request_firewall_custom' @(
        @{ description = 'PlusEMU: game connection only from the hotel website'; action = 'block'; enabled = $true
           expression = "(http.host eq `"$WsHost`" and http.request.uri.path eq `"/$WsPath`" and not any(http.request.headers[`"origin`"][*] eq `"https://$domain`"))" },
        @{ description = 'PlusEMU: check visitors before housekeeping'; action = 'managed_challenge'; enabled = $true
           expression = "(http.host eq `"$domain`" and (http.request.uri.path eq `"/housekeeping`" or http.request.uri.path wildcard `"/housekeeping/*`"))" }
    )
    Ok "Firewall rules: the game connects only from https://$domain, and housekeeping visitors get a Cloudflare check first"
}

# Runs every step with the token. Returns $false and sets CloudflareError when a step fails.
function Invoke-CloudflareSetup {
    $domain = $state.Domain
    # Each step: the function, the token permission it needs, and its name in messages.
    $steps = @(
        @{ Name = 'Set-CloudflareDns'; Permission = 'Zone / DNS / Edit'; Label = 'DNS records' },
        @{ Name = 'Set-CloudflareCertificate'; Permission = 'Zone / SSL and Certificates / Edit'; Label = 'origin certificate' },
        @{ Name = 'Set-CloudflareSettings'; Permission = 'Zone / Zone Settings / Edit'; Label = 'SSL/TLS and security settings' },
        @{ Name = 'Set-CloudflareBotFightMode'; Permission = 'Zone / Bot Management / Edit'; Label = 'Bot Fight Mode' },
        @{ Name = 'Set-CloudflareRateLimit'; Permission = 'Zone / Zone WAF / Edit'; Label = 'rate limiting rule' },
        @{ Name = 'Set-CloudflareFirewallRules'; Permission = 'Zone / Zone WAF / Edit'; Label = 'firewall rules' }
    )
    if ($WsHost -ne $domain -and -not $WsHost.EndsWith(".$domain")) {
        $script:CloudflareError = "The game connection uses another domain ($WsHost), so the installer cannot set it up. Follow the manual steps in the guide."
        return $false
    }
    try { $null = Invoke-Cloudflare GET '/user/tokens/verify' }
    catch { $script:CloudflareError = "Cloudflare did not accept the token. Copy it again from My Profile > API Tokens. Cloudflare said: $_"; return $false }
    try { $zones = @((Invoke-Cloudflare GET "/zones?name=$domain").result | Where-Object { $_ }) }
    catch { $script:CloudflareError = "Could not look up $domain. The token needs the permission Zone / Zone / Read. Cloudflare said: $_"; return $false }
    if (-not $zones) {
        $script:CloudflareError = "Cloudflare has no site $domain that this token can use. Add the site to Cloudflare and change the nameservers (guide steps 1 and 2). Check that the token's Zone Resources include $domain."
        return $false
    }
    $script:CloudflareZone = $zones[0].id
    $script:CloudflareAccount = $zones[0].account.id
    if ($zones[0].status -ne 'active') {
        Say "      Cloudflare still waits for the nameserver change of $domain. The settings work as soon as Cloudflare shows the site as Active." 'Yellow'
    }
    foreach ($step in $steps) {
        try { & $step.Name }
        catch {
            $reason = "$_"
            $script:CloudflareError = if ("$script:CloudflareStatus" -in '401', '403') {
                "The $($step.Label) step failed: the token lacks the permission $($step.Permission). Add it in My Profile > API Tokens > Edit, then try again. Cloudflare said: $reason"
            } elseif ($script:CloudflareStatus -eq 'local') {
                "The $($step.Label) step failed: $reason"
            } else {
                "The $($step.Label) step failed. Cloudflare said: $reason"
            }
            return $false
        }
    }
    return $true
}

# A hidden answer from the console, as a SecureString.
function Read-Secret($Question) {
    Suspend-Activity
    try { return Read-Host "  $Question" -AsSecureString } finally { Resume-Activity -IfStarted }
}

function Connect-Cloudflare([switch]$OfferR2, $Token = (Read-SetupToken)) {
    Step 'Connecting your hotel to Cloudflare'
    $interactive = (Get-Setting 'PLUSEMU_YES' '0') -ne '1'
    $script:CloudflareError = ''
    $script:ManagerToken = $null
    Open-SetupGuide
    Say '  To let the installer set up Cloudflare for you, follow the guide''s section "Connect Cloudflare automatically".'
    $useR2 = $OfferR2 -and $interactive -and (Confirm-R2Backup)
    if ($useR2) { Say '  Include the optional R2 permissions in the same setup token. See the setup guide.' }
    $question = 'Paste your Cloudflare API token, or press Enter to skip and follow the manual steps in the guide'
    if ($state.CloudflareSetup -eq 'done') {
        Say '  Cloudflare is already connected.'
        $question = 'Press Enter to keep it, or paste a token to run it again'
    }
    try {
        while ($true) {
            if (-not $token -and $interactive) { $token = Read-Secret $question }
            if (-not $token -or $token.Length -eq 0) { break }
            $script:CloudflareToken = $token
            $script:CloudflareError = ''
            if (Invoke-CloudflareSetup) {
                $state | Add-Member -MemberType NoteProperty -Name CloudflareSetup -Value 'done' -Force
                $state | Add-Member -MemberType NoteProperty -Name CloudflareCertExpires -Value $script:CloudflareCertExpires -Force
                Save-State
                if ($useR2) {
                    try { Enable-R2Backup $script:CloudflareAccount }
                    catch { Say "  R2 setup failed. $_" 'Yellow' }
                }
                Ok 'Cloudflare is connected. Reload the setup guide to see what was set up.'
                break
            }
            Say "      $script:CloudflareError" 'Yellow'
            if (-not $interactive) { break }
            $retry = Read-Secret 'Fix it and press Enter to try again, paste a new token, or type skip'
            if ($retry.Length -eq 0) { continue }
            if ([Net.NetworkCredential]::new('', $retry).Password.Trim() -eq 'skip') { break }
            $token = $retry
        }
    } finally {
        $script:CloudflareToken = if ($state.Manager) { $script:ManagerToken } else { $null }
        $script:ManagerToken = $null
    }
    if ($useR2 -and -not (Test-Path (Join-Path $StateDir 'r2.conf'))) {
        Say '  Backups stay local. Run plusemu-update -SetupBackups to try again.' 'Yellow'
    }
    if ($script:CloudflareError -and $state.CloudflareSetup -eq 'done') {
        Say '      The earlier Cloudflare setup stays as it was.' 'Yellow'
    } elseif ($script:CloudflareError) {
        Say '      The installer did not finish the Cloudflare setup. Follow the manual steps in the guide.' 'Yellow'
    } elseif ($state.CloudflareSetup -ne 'done') {
        Say '      Skipped. Follow the manual steps in the guide.'
    }
    Write-GuideFile
}

function Write-Guide {
    Step 'Writing your setup guide'
    Write-GuideFile
    Ok 'Guide written (also on your desktop)'
}

# The command that starts every service of the hotel by hand.
function Get-StartAllCommand([switch]$Stop) {
    $names = @('MariaDB', 'W3SVC', 'PlusEMU')
    if (Test-Path (Join-Path $HotelRoot 'camera-service')) { $names += 'PlusEMUCamera' }
    if (Test-RustBackend) { $names += 'AtomRust', 'AtomNuxt' }
    if ($state.Manager) { $names += 'PlusManager' }
    if ($Stop) {
        [array]::Reverse($names)
        return "Stop-Service $($names -join ', ')"
    }
    return "Start-Service $($names -join ', ')"
}

# The guide for this PC, in place of the server's Cloudflare guide.
function Write-LocalGuide($Guide) {
    Render (Join-Path $Templates 'guide-local.html') $Guide ([ordered]@{
        HOTEL_NAME = $state.HotelName; SITE_URL = Get-SiteUrl; ADMIN_USER = $state.AdminUser; LOCAL_FLAG = '-Local'
        CREDENTIALS_FILE = $StateFile; CREDENTIALS_COMMAND = "Get-Content $StateFile"
        START_COMMAND = 'Start-Service PlusEMU'; STOP_COMMAND = 'Stop-Service PlusEMU'; RESTART_COMMAND = 'Restart-Service PlusEMU'
        LOG_COMMAND = "Get-Content $HotelRoot\emulator\service\shawl_for_PlusEMU_rCURRENT.log -Tail 50 -Wait"
        START_ALL_COMMAND = Get-StartAllCommand
        STOP_ALL_COMMAND = Get-StartAllCommand -Stop; HEALTH_RUN = "& '$HealthScript'"; UPDATE_RUN = 'plusemu-update'
        BACKUP_RUN = "Start-ScheduledTask 'PlusEMU nightly backup'"; BACKUP_DIR = $NightlyRoot
        SERVER_INSTALL = "irm https://raw.githubusercontent.com/$InstallerRepo/main/install.ps1 | iex"
    })
}

# The guide in its manual form, or in its connected form after the Cloudflare step.
function Write-GuideFile {
    $guide = Join-Path (Join-Path $HotelRoot 'setup-guide') 'index.html'
    New-Item -ItemType Directory -Force -Path (Split-Path $guide) | Out-Null
    if ($state.Local) {
        Write-LocalGuide $guide
        Copy-Item $guide "$([Environment]::GetFolderPath('Desktop'))\Hotel setup guide.html" -Force
        return
    }
    $mode = if ($state.GuideMode) { $state.GuideMode } else { 'simple' }
    $status = ''; $manualStart = ''; $manualEnd = ''; $gameAddress = ''
    $intro = 'Now connect <b>{{DOMAIN}}</b> through Cloudflare and install its origin certificate.'
    if ($state.CloudflareSetup -eq 'done') {
        $intro = 'Cloudflare is connected. Check your hotel below.'
        $status = [IO.File]::ReadAllText((Join-Path $Templates 'cloudflare-connected.html'))
        $manualStart = '<details class="card manual"><summary>If you need to do this by hand</summary>'
        $manualEnd = '</details>'
    }
    if ($script:CloudflareError) { $status += [IO.File]::ReadAllText((Join-Path $Templates 'cloudflare-failed.html')) }
    if ($WsHost -notin $state.Domain, "www.$($state.Domain)") { $gameAddress = ", the game address <code>$WsHost</code>" }
    $wsRow = ''
    if ($WsHost -notin $state.Domain, "www.$($state.Domain)") {
        $label = if ($WsHost.EndsWith(".$($state.Domain)")) { $WsHost.Substring(0, $WsHost.Length - $state.Domain.Length - 1) } else { $WsHost }
        $wsRow = "<tr><td>A</td><td><code>$label</code></td><td><code>$ServerIp</code></td><td>Proxied (orange cloud)</td></tr>"
    }
    # The fragments come first, so the placeholders inside them are filled too.
    Render (Join-Path $Templates 'setup-guide.html') $guide ([ordered]@{
        CLOUDFLARE_STATUS = $status; MANUAL_START = $manualStart; MANUAL_END = $manualEnd; GUIDE_INTRO = $intro; GAME_ADDRESS_ITEM = $gameAddress
        CERTIFICATE_EXPIRES = $state.CloudflareCertExpires; CLOUDFLARE_ERROR_HTML = [Net.WebUtility]::HtmlEncode("$script:CloudflareError")
        DOMAIN = $state.Domain; SERVER_IP = $ServerIp; HOTEL_NAME = $state.HotelName; WS_DNS_ROW = $wsRow; WS_HOST = $WsHost
        GUIDE_MODE_TITLE = (Get-Culture).TextInfo.ToTitleCase($mode)
        GUIDE_MODE_DETAILS = [IO.File]::ReadAllText((Join-Path $Templates "guide-$mode.html"))
        CREDENTIALS_FILE = $StateFile; RESTART_COMMAND = 'Restart-Service PlusEMU'; START_ALL_COMMAND = Get-StartAllCommand
        LOG_COMMAND = "Get-Content $HotelRoot\emulator\service\shawl_for_PlusEMU_rCURRENT.log -Tail 50 -Wait"
    }) (Join-Path $Templates 'certificate-windows.html')
    Copy-Item $guide "$([Environment]::GetFolderPath('Desktop'))\Hotel setup guide.html" -Force
}

# Runs the health check once; it skips its run while the installer holds the lock.
function Invoke-InstallHealthCheck {
    if (-not $HealthScript -or -not (Test-Path $HealthScript)) { return }
    if ($script:InstallLock) { $script:InstallLock.Dispose(); $script:InstallLock = $null }
    try { $passed = Invoke-HealthCheck 6> $null } catch { $passed = $false; $script:HealthProblems = @("$_") }
    if ($passed) { Write-Host '  Health check: all checks passed.'; return }
    Write-Host '  Health check: something does not work yet:' -ForegroundColor Yellow
    foreach ($problem in $script:HealthProblems) { Write-Host "    $problem" }
}

function Open-SetupGuide {
    $guide = Join-Path $HotelRoot 'setup-guide/index.html'
    Say "  Your setup guide: $guide"
    if ((Get-Setting 'PLUSEMU_YES' '0') -ne '1') {
        try { Start-Process $guide -ErrorAction Stop }
        catch { Say "  Open $guide in your browser." 'Yellow' }
    }
}

function Complete-Install {
    Write-Host ''
    Write-Host 'Your hotel is installed!' -ForegroundColor Green
    Write-Host ''
    Invoke-InstallHealthCheck
    Write-Host ''
    $where = 'on this server, or through an SSH tunnel'
    if ($state.Local) {
        $where = 'on this PC'
        Write-Host '  Open your hotel on this PC: http://localhost (housekeeping: http://localhost/housekeeping).'
        Write-Host '  Your guide explains how to start, stop, update and back up the hotel (also on your desktop: "Hotel setup guide").'
    } elseif ($state.CloudflareSetup -eq 'done') {
        Write-Host "  Cloudflare is connected. Open https://$($state.Domain), log in and enter the hotel to check it."
        Write-Host '  The setup guide shows what the installer set up and what to check (also on your desktop: "Hotel setup guide").'
    } else {
        Write-Host '  One last part: connect your domain and install your Cloudflare origin certificate.'
        Write-Host '  Follow the setup guide (also on your desktop: "Hotel setup guide").'
    }
    Write-Host ''
    Write-Host "  Your admin login for $(Get-SiteUrl) (also saved in $StateFile):"
    Write-Host '      Username: ' -NoNewline; Write-Host $state.AdminUser -ForegroundColor White
    Write-Host '      Password: ' -NoNewline; Write-Host $state.AdminPassword -ForegroundColor White
    Write-Host ''
    Write-Host "  MariaDB connection ($($where)):"
    Write-Host '      Host: 127.0.0.1    Port: 3306    Database: plus    Username: hotel'
    Write-Host '      Password: ' -NoNewline; Write-Host $state.DbPassword -ForegroundColor White
    Write-Host '      Connect locally with mariadb.exe from the MariaDB bin folder:'
    Write-Host '        mariadb.exe --host=127.0.0.1 --port=3306 --user=hotel --password plus'
    Write-Host '      Database root username: root'
    Write-Host '      Database root password: ' -NoNewline; Write-Host $state.DbRootPassword -ForegroundColor White
    Write-Host ''
    Write-Host "  Retrieve saved passwords (Administrator PowerShell): Get-Content $StateFile"
    Write-Host '  Update the emulator, client and hotel files later (Administrator PowerShell): plusemu-update'
    if ($script:ManagerLoginUrl) {
        Write-Host "  Plus Manager: $script:ManagerLoginUrl (first login in $StateDir\manager-login.txt)"
    } else {
        Write-Host '  Add or repair Plus Manager later (Administrator PowerShell): plusemu-update -InstallManager'
    }
    if (@(Get-ClientThemeIds (Join-Path $HotelRoot 'client-themes')).Count) { Write-Host '  Choose other client themes later: plusemu-update -Themes' }
    Write-Host "  Backups every six hours: $NightlyRoot"
    Write-Host "  Check the hotel now (Administrator PowerShell): & '$HealthScript' (it runs every 5 minutes; log: $HealthLog)"
    Write-Host "  Everything starts by itself when the $(if ($state.Local) { 'PC' } else { 'server' }) starts. Start it all again (Administrator PowerShell): $(Get-StartAllCommand)"
    if ($state.Local) { Write-Host '  This hotel works on this PC only. For a public hotel, run the installer without -Local on a server.' }
    if ($script:AirReady) { Write-AirSummary }
    Write-Host '  Store passwords somewhere safe. Change the initial admin password after logging in;'
    Write-Host '  the saved file retains the initial password. Keep passwords out of shared logs and screenshots.'
    Write-Host ''
}

# ---------------------------------------------------------------- update

# Copies the files of the installed folder that the new release lacks. Paths matching $Skip are not copied.
function Copy-MissingFiles($Old, $New, $Skip) {
    $base = (Get-Item -LiteralPath $Old).FullName.TrimEnd([IO.Path]::DirectorySeparatorChar)
    foreach ($file in Get-ChildItem -LiteralPath $Old -Recurse -File -Force) {
        $relative = $file.FullName.Substring($base.Length + 1).Replace([IO.Path]::DirectorySeparatorChar, '/')
        if ($Skip -and $relative -match $Skip) { continue }
        $target = Join-Path $New $relative
        if (Test-Path -LiteralPath $target) { continue }
        New-Item -ItemType Directory -Force -Path (Split-Path $target) | Out-Null
        Copy-Item -LiteralPath $file.FullName -Destination $target
    }
}

# Deep merge like jq's "*": every value in $Overrides wins, nested objects are merged.
function Merge-Json($Defaults, $Overrides) {
    foreach ($property in $Overrides.PSObject.Properties) {
        $current = $Defaults.PSObject.Properties[$property.Name]
        if ($current -and $current.Value -is [Management.Automation.PSCustomObject] -and $property.Value -is [Management.Automation.PSCustomObject]) {
            Merge-Json $current.Value $property.Value | Out-Null
        } else {
            $Defaults | Add-Member -NotePropertyName $property.Name -NotePropertyValue $property.Value -Force
        }
    }
    return $Defaults
}

function Copy-EmulatorSettings($Old, $New) {
    $oldConfig = Join-Path $Old 'Config'
    $newConfig = Join-Path $New 'Config'
    $defaults = Get-Content (Join-Path $newConfig 'config.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    # The release's own libraries replace the old ones; the other files it lacks are the hotel's.
    # The emulator's backups and the owner's plugins move over after the emulator stops.
    Copy-MissingFiles $Old $New '^([^/]+\.(dll|so|pdb|json)|(backups|plugins)/.*)$'
    if (Test-Path $oldConfig) { Copy-Item -Path (Join-Path $oldConfig '*') -Destination $newConfig -Recurse -Force }
    try { $installed = Get-Content (Join-Path $oldConfig 'config.json') -Raw -Encoding UTF8 | ConvertFrom-Json }
    catch { throw "Could not read $(Join-Path $oldConfig 'config.json'). Fix the file, then run the update again. Nothing was changed." }
    # Keep every installed setting and add the settings this release introduced.
    $merged = Merge-Json $defaults $installed
    Set-CameraSettings $merged
    Write-Utf8 (Join-Path $newConfig 'config.json') ($merged | ConvertTo-Json -Depth 20)
}

function Copy-ClientSettings($Old, $New) {
    # Hashed bundles belong to one release; the other files the release lacks are the hotel's.
    # The owner's plugins and themes move over as whole folders when the client is installed.
    Copy-MissingFiles $Old $New '^((src/)?assets|plugins|themes)/'
    $oldConfig = Join-Path $Old 'configuration'
    $newConfig = Join-Path $New 'configuration'
    New-Item -ItemType Directory -Force -Path $newConfig | Out-Null
    # The release ships the defaults of every setting it knows; the hotel's own files replace them below.
    $shipped = @{}
    foreach ($pair in @{ 'renderer-config.json' = 'renderer-config.json.example.json'; 'ui-config.json' = 'ui-config.example' }.GetEnumerator()) {
        $example = Join-Path $newConfig $pair.Value
        if (Test-Path $example) {
            try { $shipped[$pair.Key] = Get-Content $example -Raw -Encoding UTF8 | ConvertFrom-Json } catch { }
        }
    }
    if (Test-Path $oldConfig) { Copy-Item -Path (Join-Path $oldConfig '*') -Destination $newConfig -Recurse -Force }
    $rendered = Join-Path $Downloads 'client-configuration'
    if (Test-Path $rendered) { Remove-Item $rendered -Recurse -Force }
    Write-ClientConfig $rendered
    foreach ($file in 'renderer-config.json', 'ui-config.json', 'client-mode.json') {
        $target = Join-Path $newConfig $file
        $defaults = Get-Content (Join-Path $rendered $file) -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($shipped.ContainsKey($file)) { $defaults = Merge-Json $shipped[$file] $defaults }
        if (-not (Test-Path $target)) { Write-Utf8 $target ($defaults | ConvertTo-Json -Depth 20); continue }
        $renderer = $null
        if ($file -eq 'renderer-config.json') { try { $renderer = Invoke-RendererHabbicons $target } catch { } }
        if ($renderer -eq 'invalid') {
            Say "      Kept configuration/$file as it is: it is not plain JSON, so no new settings were added." 'Yellow'
            continue
        }
        try { $merged = Merge-Json $defaults (Get-Content $target -Raw -Encoding UTF8 | ConvertFrom-Json) }
        catch { Say "      Kept configuration/$file as it is: it is not plain JSON, so no new settings were added." 'Yellow'; continue }
        Write-Utf8 $target ($merged | ConvertTo-Json -Depth 20)
    }
    Remove-Item $rendered -Recurse -Force
    Use-CurrentHabbicons $New
}

function Invoke-RendererHabbicons($Config, $Set) {
    $node = Get-NodeExe
    $arguments = @('-', $Config)
    if ($Set) { $arguments += $Set }
    @'
const fs = require('node:fs');
const [file, set] = process.argv.slice(2);
const bytes = fs.readFileSync(file);
let settings;
try {
    const text = new TextDecoder('utf-8', { fatal: true }).decode(bytes);
    settings = JSON.parse(text, (key, value, context) =>
        typeof value === 'number' ? JSON.rawJSON(context.source) : value);
} catch (error) {
    if (!(error instanceof SyntaxError) && error.code !== 'ERR_ENCODING_INVALID_ENCODED_DATA') throw error;
    console.log('invalid');
    process.exit(0);
}
if (set && settings?.['habbicons.asset.hash'] === 'default') {
    settings['habbicons.asset.hash'] = set;
    fs.writeFileSync(file, JSON.stringify(settings, null, 4) + '\n');
    console.log('updated');
}
'@ | & $node @arguments
    if ($LASTEXITCODE -ne 0) { throw "Could not process $Config." }
}

function Use-CurrentHabbicons($Client) {
    $set = 'habbo-225e1f8a'
    $config = Join-Path $Client 'configuration/renderer-config.json'
    if (-not (Test-Path -LiteralPath (Join-Path $Client "habbicons/$set") -PathType Container)) { return }
    if (-not (Test-Path -LiteralPath $config -PathType Leaf)) { return }
    try { $result = Invoke-RendererHabbicons $config $set } catch { return }
    switch ($result) {
        'invalid' { Say '      Kept configuration/renderer-config.json as it is: it is not plain JSON, so the habbicon set was not checked.' 'Yellow' }
        'updated' { Say "  Habbicons now use the $set set, which has the zombie icons." }
    }
}

function Invoke-DatabaseDump($File) {
    $dump = Join-Path (Split-Path (Get-MariaDb)) 'mariadb-dump.exe'
    $env:MYSQL_PWD = $state.DbRootPassword
    & cmd.exe /c "`"$dump`" -uroot --skip-ssl --single-transaction --comments --routines --triggers --events plus > `"$File`" 2>> `"$script:Log`""
    $code = $LASTEXITCODE
    Remove-Item Env:\MYSQL_PWD
    if ($code -ne 0) { throw "Backing up the database failed (exit code $code). See $script:Log" }
}

function Invoke-DatabaseRestore($File) {
    Sql 'DROP DATABASE IF EXISTS plus; CREATE DATABASE plus CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;' | Out-Null
    Import-Database $File
}

function Invoke-Migration($Dir) {
    Push-Location $Dir
    try { Run (Join-Path $Dir 'Plus Emulator.exe') --migrate } finally { Pop-Location }
}

# An update can fail or be killed at every moment. One record, written before anything stops and before every change, says how
# far it got, so this run or the next one can undo or finish it. The hotel's own services stay stopped while the database can
# still go back to the backup by itself. Only the run that changes the database may take it back without a question, because
# the hotel can have been started by hand before the next run.

# The services that write to the hotel database. PlusManagerSystem does not, and an update started in Plus Manager runs inside it.
function Get-Writers { return 'PlusManager', 'PlusEMU', 'AtomNuxt', 'AtomRust' }

function Get-RecordFile { return Join-Path $StateDir 'update-record.json' }

function Save-Record { Write-WholeFile (Get-RecordFile) ($script:Record | ConvertTo-Json) }

# Step is stopping (nothing changed yet), changing (a recovery puts the backup back), checking (the emulator was started, so
# players can be in and only the owner may choose the backup) or starting (only the parts in the record have to start).
# Target is the backup that a rollback restores. What an earlier update could not start or open again stays in the record.
# Work is the only folder that a recovery uses and removes.
function New-Record {
    $earlier = if ($script:Record) { $script:Record } else { $script:EarlierRecord }
    $left = $earlier.Work
    if ($left -and (Test-Path $left)) {
        Remove-Item $left -Recurse -Force -ErrorAction SilentlyContinue
        if (Test-Path $left) { throw "Could not remove $left. Nothing was changed. Close every program that uses a file in it, then run plusemu-update again." }
    }
    $script:NotStarted = @()
    $script:Record = [ordered]@{
        Step = 'stopping'; Started = "$((Get-Date).ToUniversalTime().ToString('yyyy-MM-dd HH:mm')) UTC"; Backup = ''; Target = ''; Work = "$script:Work"
        Paused = [bool]$earlier.Paused; Ran = @($earlier.Ran | Where-Object { $_ }); Automatic = @($earlier.Automatic | Where-Object { $_ }); Parts = @(); Database = $false
    }
    $script:EarlierRecord = $null
    Save-Record
}

function Read-Record {
    $saved = Get-Content (Get-RecordFile) -Raw -Encoding UTF8 | ConvertFrom-Json
    $script:Record = [ordered]@{}
    foreach ($name in 'Step', 'Started', 'Backup', 'Target', 'Work', 'Paused', 'Database') { $script:Record[$name] = $saved.$name }
    foreach ($name in 'Ran', 'Automatic', 'Parts') { $script:Record[$name] = @($saved.$name | Where-Object { $_ }) }
}

function Set-RecordStep($Step) {
    $before = $script:Record.Step
    $script:Record.Step = $Step
    try { Save-Record } catch { $script:Record.Step = $before; throw }
}

# What the next commands change, so a recovery puts back just that.
function Add-RecordChange([string[]]$Parts, [switch]$Database) {
    if ($Database) { $script:Record.Database = $true }
    $script:Record.Parts = @($script:Record.Parts + $Parts | Where-Object { $_ } | Select-Object -Unique)
    Set-RecordStep 'changing'
}

# A part that is whole again, so a recovery leaves it alone.
function Remove-RecordPart($Part) {
    $script:Record.Parts = @($script:Record.Parts | Where-Object { $_ -ne $Part })
    Set-RecordStep $(if ($script:Record.Parts.Count -or $script:Record.Database) { 'changing' } else { 'stopping' })
}

# Moves an installed folder out of its place. Windows moves it as a whole or not at all.
function Move-PartAside($Part, $To) {
    if (-not $script:Record) { Move-Folder (Join-Path $HotelRoot $Part) $To; return }
    Add-RecordChange $Part
    try { Move-Folder (Join-Path $HotelRoot $Part) $To }
    catch {
        $reason = $_
        Remove-RecordPart $Part
        throw $reason
    }
}

# The state of a service, or nothing when it does not exist.
function Get-ServiceState($Name) { return "$((Get-Service $Name -ErrorAction SilentlyContinue).Status)" }

# Records which of these services run and which start with Windows.
function Save-ServiceStates([string[]]$Names) {
    foreach ($name in $Names) {
        $service = Get-Service $name -ErrorAction SilentlyContinue
        if (-not $service -and $name -ne 'PlusEMU') { continue }
        $status = Get-ServiceState $name
        if (-not $status) { throw "The state of the $name service could not be read. Nothing was changed. Try again later." }
        if ($status -ne 'Stopped' -and $name -notin $script:Record.Ran) { $script:Record.Ran += $name }
        if ("$($service.StartType)" -eq 'Automatic' -and $name -notin $script:Record.Automatic) { $script:Record.Automatic += $name }
    }
    Save-Record
}

# They also stay stopped when Windows restarts.
function Stop-HotelServices([string[]]$Names) {
    foreach ($name in $Names) {
        if (-not (Get-Service $name -ErrorAction SilentlyContinue)) { continue }
        if ($name -in $script:Record.Automatic) { Set-Service $name -StartupType Manual }
        if ($name -eq 'PlusEMU') { Stop-EmulatorService } else { Stop-Service $name }
        if ((Get-ServiceState $name) -ne 'Stopped') { throw "The $name service did not stop." }
    }
}

# Stops everything that writes to the hotel database.
function Suspend-Hotel {
    Wait-WebsiteTasks
    $script:Record.Paused = $true
    Save-ServiceStates (Get-Writers)
    $script:Record.Ran = @($script:Record.Ran + @(Get-RunningWebsiteParts) | Select-Object -Unique)
    Save-Record
    # The website's jobs can take too long, so players stay in the hotel until they are done.
    Suspend-Website
    Wait-WebsiteWork
    Stop-HotelServices (Get-Writers)
}

# Starts one service or part of the website and checks that it runs.
function Start-HotelPart($Name) {
    if ($Name -like 'website*') { Import-Module WebAdministration }
    switch ($Name) {
        'PlusEMU' {
            Start-EmulatorService
            if (-not (Wait-Emulator)) { throw "The emulator didn't start. See $(Join-Path (Join-Path (Join-Path $HotelRoot 'emulator') 'service') 'shawl_for_PlusEMU_rCURRENT.log')" }
        }
        'website pool' { if ((Get-IisState 'pool') -ne 'Started') { Start-WebAppPool -Name 'Hotel' }; Wait-IisState 'pool' 'Started' }
        'website' { if ((Get-IisState 'site') -ne 'Started') { Start-Website -Name 'Hotel' }; Wait-IisState 'site' 'Started' }
        'website scheduler' { Enable-ScheduledTask -TaskName 'Atom CMS scheduler' | Out-Null }
        'PlusManager' {
            Start-Service PlusManager
            for ($i = 0; $i -lt 30 -and -not (Test-PortAnswers 8000); $i++) { Start-Sleep 1 }
            if (-not (Test-PortAnswers 8000)) { throw 'Plus Manager does not answer on port 8000.' }
        }
        default { Start-Service $Name; Wait-AtomService $Name }
    }
}

# When the new emulator never answers, nobody could play, so the caller may still undo everything.
function Start-UpdatedEmulator {
    Set-RecordStep 'checking'
    try { Start-HotelPart 'PlusEMU' }
    catch {
        $reason = $_
        try { Stop-HotelServices 'PlusEMU'; Set-RecordStep 'changing' } catch { Write-Log "The emulator that failed could not be stopped: $_" }
        throw $reason
    }
}

# Starts what the update stopped, the emulator first. What does not start stays in the record, and the next run tries it again.
function Resume-Hotel {
    $script:NotStarted = @()
    if (-not $script:Record) { return }
    # The backup is back. When the record cannot say so, the next run restores it again, so nothing may write until then.
    if ($script:Record.Step -eq 'changing') {
        try { Set-RecordStep 'starting' } catch { $script:NotStarted = @("the hotel, because $(Get-RecordFile) could not be written"); return }
    }
    foreach ($name in $script:Record.Automatic) {
        if (-not (Get-Service $name -ErrorAction SilentlyContinue)) { continue }
        try {
            Set-Service $name -StartupType Automatic
            $script:Record.Automatic = @($script:Record.Automatic | Where-Object { $_ -ne $name })
        } catch { Add-NotStarted "$name (when Windows starts)" $_ }
    }
    if ($script:Record.Paused) { try { Remove-WebsitePause; $script:Record.Paused = $false } catch { Add-NotStarted 'website maintenance mode' $_ } }
    foreach ($name in 'PlusEMU', 'AtomRust', 'AtomNuxt', 'website pool', 'website', 'website scheduler', 'PlusManager') {
        if ($name -notin $script:Record.Ran) { continue }
        try {
            Start-HotelPart $name
            $script:Record.Ran = @($script:Record.Ran | Where-Object { $_ -ne $name })
        } catch { Add-NotStarted $name $_ }
    }
    if ($script:NotStarted.Count) {
        # When this cannot be saved, the older record still names these parts.
        try { Set-RecordStep 'starting' } catch { Write-Log "The record could not be written: $_" }
        return
    }
    Remove-Item (Get-RecordFile)
    $script:Record = $null
}

function Add-NotStarted($Name, $Reason) {
    Say "      Could not start: $Name. $Reason" 'Yellow'
    $script:NotStarted += $Name
}

# After this run only the owner may choose to take the database back.
function Get-RetryCommand { return "plusemu-update$(if ($script:Record.Database) { ' -Rollback' })" }

# Says what does not run. Only a stopped emulator makes the update fail, except after a rollback, which stays whatever happens.
function Show-NotStarted {
    if (-not $script:NotStarted.Count) { return }
    $unsaved = $script:Record.Step -eq 'changing'
    $text = "Not everything runs: $($script:NotStarted -join ', '). Solve the problem that $script:Log shows, then run: $(if ($unsaved) { Get-RetryCommand } else { 'plusemu-update' })"
    if ($unsaved -or ('PlusEMU' -in $script:NotStarted -and -not $script:RolledBack)) { throw $text }
    Say "  $text" 'Yellow'
}

# The state of the IIS site or application pool of the website, or nothing when the hotel has none.
function Get-IisState($Kind) {
    if ((Get-ServiceState 'W3SVC') -eq 'Stopped') { return 'Stopped' }
    $site = Get-Website -Name 'Hotel'
    if (-not $site) { return '' }
    $state = if ($Kind -eq 'site') { "$($site.State)" } else { "$((Get-WebAppPoolState -Name 'Hotel').Value)" }
    if (-not $state) { throw "The state of the website's $Kind in IIS could not be read." }
    return $state
}

function Wait-IisState($Kind, $State) {
    for ($i = 0; $i -lt 100; $i++) {
        if ((Get-IisState $Kind) -in '', $State) { return }
        Start-Sleep 1
    }
    throw "The website's $Kind in IIS is not $($State.ToLower()). Check Hotel in IIS Manager, then run plusemu-update again."
}

function Get-RunningWebsiteParts {
    Import-Module WebAdministration
    if ((Get-IisState 'pool') -notin '', 'Stopped') { 'website pool' }
    if ((Get-IisState 'site') -notin '', 'Stopped') { 'website' }
    $task = Get-ScheduledTask -TaskName 'Atom CMS scheduler' -ErrorAction SilentlyContinue
    if ($task -and "$($task.State)" -ne 'Disabled') { 'website scheduler' }
}

# Closes the website. IIS gives the open pages up to 90 seconds to end.
function Suspend-Website {
    Import-Module WebAdministration
    if (Get-ScheduledTask -TaskName 'Atom CMS scheduler' -ErrorAction SilentlyContinue) { Disable-ScheduledTask -TaskName 'Atom CMS scheduler' | Out-Null }
    Set-WebsitePause (Join-Path $HotelRoot 'cms')
    if ((Get-IisState 'site') -notin '', 'Stopped') { Stop-Website -Name 'Hotel' }
    if ((Get-IisState 'pool') -notin '', 'Stopped', 'Stopping') { Stop-WebAppPool -Name 'Hotel' }
    Wait-IisState 'pool' 'Stopped'
}

function Get-PauseFiles($Cms) { foreach ($name in 'maintenance.php', 'down') { Join-Path (Join-Path (Join-Path $Cms 'storage') 'framework') $name } }

function Test-UpdaterFile($File) { return (Test-Path $File) -and [bool](Select-String -Path $File -Pattern 'plusemu-update' -SimpleMatch -Quiet) }

# The website stays closed and its queue waits, also when Windows restarts. The owner's own maintenance mode moves aside.
function Set-WebsitePause($Cms) {
    $page, $down = Get-PauseFiles $Cms
    if (-not (Test-Path (Split-Path $page))) { return }
    foreach ($file in $page, $down) { if ((Test-Path $file) -and -not (Test-UpdaterFile $file)) { Move-Item $file "$file.owner" -Force } }
    Write-Utf8 $page @"
<?php // plusemu-update
http_response_code(503);
header('Content-Type: text/html; charset=utf-8');
header('Cache-Control: no-store');
header('Retry-After: 60');
exit('<!doctype html><title>Update</title><p>The hotel is being updated. Please try again in a few minutes.</p>');
"@
    Write-Utf8 $down '{"status": 503, "updater": "plusemu-update"}'
}

function Remove-WebsitePause {
    foreach ($file in Get-PauseFiles (Join-Path $HotelRoot 'cms')) {
        if (Test-UpdaterFile $file) { Remove-Item $file -Force }
        if (Test-Path "$file.owner") { Move-Item "$file.owner" $file -Force }
    }
}

# The artisan commands of this hotel's website that run now. Windows does not tell in which folder a command runs, so only
# those with the full path count.
function Get-WebsiteCommands {
    $artisan = [regex]::Escape((Join-Path (Join-Path $HotelRoot 'cms') 'artisan'))
    return @(Get-CimInstance Win32_Process -Filter "Name='php.exe'" -ErrorAction Stop | Where-Object { "$($_.CommandLine)".Replace('/', '\') -match "(^|[\s`"'])$artisan([\s`"']|$)" })
}

# Whether the website's scheduled task runs, also when it is disabled.
function Test-SchedulerRuns {
    $scheduler = New-Object -ComObject Schedule.Service
    $scheduler.Connect()
    return @($scheduler.GetRunningTasks(1) | Where-Object { $_.Name -eq 'Atom CMS scheduler' }).Count -gt 0
}

# The tasks of the website that run. Queue workers and the programs that only start others are not tasks.
function Get-WebsiteTasks {
    if (Test-SchedulerRuns) { 'the task "Atom CMS scheduler"' }
    Get-WebsiteCommands | Where-Object { $_.CommandLine -notmatch 'queue:(work|listen)|schedule:work' } | ForEach-Object { $_.CommandLine }
}

# A task can take long, so the hotel and the website stay open until it is done.
function Wait-WebsiteTasks {
    if (-not (Test-Path (Join-Path $HotelRoot 'cms'))) { return }
    for ($i = 0; $i -le 180; $i++) {
        $tasks = @(Get-WebsiteTasks)
        if (-not $tasks.Count) { return }
        if (-not $i) { Say "      A task of the website still runs: $($tasks[0]). The hotel stays open until it is done, for at most 15 minutes." }
        Start-Sleep 5
    }
    throw "A task of the website still runs after 15 minutes: $($tasks[0]). Nothing was changed. Wait until it is done, or stop it, then run plusemu-update again."
}

# Waits until the paused website is done with its jobs and with a task that started just before the pause.
function Wait-WebsiteWork {
    $cms = Join-Path $HotelRoot 'cms'
    if (-not (Test-Path $cms)) { return }
    $workers = @(Get-WebsiteCommands | Where-Object { $_.CommandLine -match 'queue:work' } | ForEach-Object { "$($_.ProcessId) $($_.CreationDate)" })
    if ($workers.Count) {
        # A worker takes no new job while the website is paused, and after a restart request it ends as soon as its job is done.
        Say '      The queue workers of the website end after their job. Start a worker again yourself when nothing on the server does that.'
        Push-Location $cms
        try { Run "$PhpDir\php.exe" artisan queue:restart } catch { Write-Log "The queue workers could not be asked to restart: $_" } finally { Pop-Location }
    }
    for ($i = 0; $i -lt 60; $i++) {
        # A worker that started later waits, except with --force.
        $busy = @(Get-WebsiteTasks) + @(Get-WebsiteCommands | Where-Object { $_.CommandLine -match 'queue:work.*--force' -or "$($_.ProcessId) $($_.CreationDate)" -in $workers } | ForEach-Object { $_.CommandLine })
        if (-not $busy.Count) { return }
        Start-Sleep 1
    }
    throw "The website did not finish its work within a minute: $($busy[0]). Nothing was changed. Wait until it is done, or stop it, then run plusemu-update again."
}

# The files and folders in an archive. Fails when the archive cannot be read to its end.
function Get-ArchiveEntries($Archive) {
    $ErrorActionPreference = 'Continue'   # native stderr is not an error by itself
    $entries = @(& tar.exe -tf $Archive 2>> $script:Log)
    if ($LASTEXITCODE -ne 0) { throw "$Archive is damaged (tar exit code $LASTEXITCODE)." }
    return $entries
}

# What an archive lacks of these files and folders.
function Get-MissingEntries($Archive, [string[]]$Required) {
    $entries = New-Object 'Collections.Generic.HashSet[string]'
    foreach ($entry in Get-ArchiveEntries $Archive) { [void]$entries.Add("$entry".TrimEnd('/')) }
    return $Required | Where-Object { $_ -and -not $entries.Contains($_) }
}

# An archive of these parts of the hotel, checked. $Required are files and folders that it must hold.
function New-Archive($Archive, [string[]]$Parts, [string[]]$Required, [string[]]$Exclude = @()) {
    $mode = if ($Archive.EndsWith('.gz')) { '-czf' } else { '-cf' }
    $code = Invoke-Tar (@('-C', $HotelRoot) + @($Exclude | ForEach-Object { "--exclude=$_" }) + @($mode, $Archive) + $Parts)
    if ($code -ne 0 -or -not (Test-Path $Archive)) {
        throw "Could not write the backup $Archive (tar exit code $code). Nothing was changed. Close every program that uses a file in $HotelRoot, then run plusemu-update again. See $script:Log"
    }
    $missing = @(Get-MissingEntries $Archive ($Parts + $Required))
    if ($missing.Count) { throw "The backup misses $($missing[0]). Nothing was changed. Run plusemu-update again." }
}

# The folders of a backup that has only some of them, without the database.
function Get-SnapshotParts($Snapshot) {
    $file = Join-Path $Snapshot 'parts.txt'
    if (Test-Path $file) { return @((Get-Content $file) -split ' ' | Where-Object { $_ }) }
}

# With $Only, a backup of only these folders.
function New-Snapshot($WithHotelFiles, $WithCms, [string[]]$Only) {
    $snapshot = Join-Path $BackupRoot (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmss-fff')
    $partial = "$snapshot.partial"
    New-Item -ItemType Directory -Force -Path $partial | Out-Null
    if ($Only) {
        Set-Content (Join-Path $partial 'parts.txt') ($Only -join ' ')
        New-Archive (Join-Path $partial 'files.tar.gz') @($Only | Where-Object { Test-Path (Join-Path $HotelRoot $_) })
    } else {
        Invoke-DatabaseDump (Join-Path $partial 'database.sql')
        $parts = @('emulator', 'client')
        foreach ($part in 'client-themes', 'atom-rust', 'atom-nuxt', 'cms/.env') {
            if (Test-Path (Join-Path $HotelRoot $part)) { $parts += $part }
        }
        # The emulator's own database backups stay in place and are not copied again.
        New-Archive (Join-Path $partial 'files.tar.gz') $parts @('emulator/Plus Emulator.exe') @('emulator/backups')
    }
    if ($WithHotelFiles) { New-Archive (Join-Path $partial 'hotel-files.tar') @('hotel-files') }
    # node_modules is only needed to build the website again.
    if ($WithCms) {
        # The files of the pause must not come back with a restore.
        New-Archive (Join-Path $partial 'cms.tar.gz') @('cms') @('cms/.env', 'cms/artisan') @('cms/node_modules', 'cms/public/storage', 'cms/storage/framework/down', 'cms/storage/framework/maintenance.php')
    }
    if (Test-Path $VersionsFile) { Copy-Item $VersionsFile (Join-Path $partial 'versions.json') }
    if (Test-Path (Join-Path $HotelRoot 'atom-nuxt')) { Set-Content (Join-Path $partial 'theme.txt') (Get-SavedWebsiteTheme) }
    Set-Content (Join-Path $partial 'SHA256SUMS') @(Get-ChildItem $partial -File | ForEach-Object { "$((Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLower())  $($_.Name)" })
    $problem = Get-SnapshotProblem $partial
    if ($problem) { throw "The backup is not complete: $problem Nothing was changed. Run plusemu-update again." }
    Move-Item $partial $snapshot
    return $snapshot
}

# What is wrong with a backup: a file that is missing, damaged or not complete. Nothing when the backup is good.
function Get-SnapshotProblem($Snapshot) {
    $sums = Join-Path $Snapshot 'SHA256SUMS'
    $files = @('files.tar.gz', 'database.sql')
    $programs = @('emulator/Plus Emulator.exe', 'client')
    $website = @('cms/artisan', 'cms/.env')
    if (Get-SnapshotParts $Snapshot) { $files = @('files.tar.gz'); $programs = @() }
    foreach ($name in 'hotel-files.tar', 'cms.tar.gz') { if (Test-Path (Join-Path $Snapshot $name)) { $files += $name } }
    if (-not (Test-Path $sums)) {
        # Older backups have no list of their files, so the most important files must be in them.
        $versions = Read-VersionsFile (Join-Path $Snapshot 'versions.json')
        $programs += 'client/index.html'
        if ($versions.AtomRust) { $programs += 'atom-rust/atom-rust.exe', 'atom-nuxt/.output/server/index.mjs' }
        $website += 'cms/public/index.php', 'cms/vendor/autoload.php', 'cms/storage'
        # When Atom CMS changed after the backup, the backup must hold the previous one.
        if ($versions.AtomCms -and $versions.AtomCms -ne $script:Versions.AtomCms) { $files += 'cms.tar.gz' }
    }
    foreach ($name in $files | Select-Object -Unique) {
        $file = Join-Path $Snapshot $name
        if (-not (Test-Path $file) -or -not (Get-Item $file).Length) { return "The backup misses $file." }
        $required = switch ($name) {
            'files.tar.gz' { $programs }
            'hotel-files.tar' { 'hotel-files' }
            'cms.tar.gz' { $website }
        }
        if ($name -ne 'database.sql') {
            try { $missing = @(Get-MissingEntries $file $required) } catch { return "$_" }
            if ($missing.Count) { return "$file is not complete: it misses $($missing[0])." }
        } else {
            # The tables that every hotel has, and the last line of the dump.
            $found = @(Select-String -LiteralPath $file -Pattern '^CREATE TABLE `(users|rooms|items|furniture)`|^-- Dump completed' | ForEach-Object { $_.Matches[0].Value } | Select-Object -Unique)
            if ($found.Count -ne 5) { return "$file is not complete." }
        }
    }
    if (Test-Path $sums) {
        foreach ($line in Get-Content $sums) {
            $hash, $name = $line -split '  ', 2
            $file = Join-Path $Snapshot $name
            if (-not (Test-Path $file)) { return "The backup misses $file." }
            if ((Get-FileHash $file -Algorithm SHA256).Hash -ne $hash) { return "$file changed after the backup was made." }
        }
    }
}

# Moves a folder into another one. Nothing in the target is replaced.
function Merge-Folder($From, $To) {
    if (-not (Test-Path -LiteralPath $From)) { return }
    if (-not (Test-Path -LiteralPath $To)) { Move-Folder $From $To; return }
    foreach ($item in Get-ChildItem -LiteralPath $From -Force) {
        $target = Join-Path $To $item.Name
        if (-not (Test-Path -LiteralPath $target)) { Move-Item -LiteralPath $item.FullName $target }
        elseif ($item.PSIsContainer) { Merge-Folder $item.FullName $target }
    }
    Remove-Item -LiteralPath $From -Recurse -Force
}

# Only these parts go back, and what is paused stays paused. $RestoreUndone says that a failed restore put every folder back.
function Restore-Snapshot($Snapshot, $RestoreDatabase, [string[]]$Parts) {
    $script:RestoreUndone = $false
    $emulator = Join-Path $HotelRoot 'emulator'
    $staging = Join-Path $script:Record.Work 'restore'
    $previous = Join-Path $script:Record.Work 'previous'
    $kept = Join-Path $script:Record.Work 'emulator-backups'
    $folders = @($Parts | Where-Object { $_ -and $_ -ne 'cms/.env' })
    # Everything is unpacked before the first change, so a damaged backup leaves the hotel as it is.
    if (Test-Path $staging) { Remove-Item $staging -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $staging | Out-Null
    # The backup holds passwords, and other accounts of this PC may be able to read the hotel folder.
    Protect-Folder $staging
    if ((Invoke-Tar @('-xzf', (Join-Path $Snapshot 'files.tar.gz'), '-C', $staging)) -ne 0) { throw "Could not unpack the program files of $Snapshot." }
    if ('hotel-files' -in $folders -and (Invoke-Tar @('-xf', (Join-Path $Snapshot 'hotel-files.tar'), '-C', $staging)) -ne 0) { throw "Could not unpack the hotel files of $Snapshot." }
    if ('cms' -in $folders) {
        if ((Invoke-Tar @('-xzf', (Join-Path $Snapshot 'cms.tar.gz'), '-C', $staging)) -ne 0) { throw "Could not unpack the website of $Snapshot." }
        Set-WebsitePause (Join-Path $staging 'cms')
    }
    Set-RestoredPermissions $staging $folders
    if ($script:Record.Paused) { Stop-HotelServices (Get-Writers); Suspend-Website } else { Stop-HotelServices $script:Record.Ran }
    # The current folders are moved aside first, so a folder Windows does not allow to move leaves the hotel unchanged.
    New-Item -ItemType Directory -Force -Path $previous | Out-Null
    $placed = @()
    try {
        if ('emulator' -in $folders) {
            # The emulator's own database backups are not in the backup. A stopped update can have left them in its work folder.
            foreach ($place in $emulator, (Join-Path $script:Record.Work 'emulator.old'), (Join-Path $script:Record.Work 'emulator')) { Merge-Folder (Join-Path $place 'backups') $kept }
        }
        foreach ($name in $folders) {
            $dir = Join-Path $HotelRoot $name
            if (-not (Test-Path $dir)) { continue }
            # After an earlier restore that failed halfway, the original already waits, and this is a restored folder.
            Move-Folder $dir $(if (Test-Path (Join-Path $previous $name)) { Join-Path $staging "replaced-$name" } else { Join-Path $previous $name })
        }
        foreach ($name in $folders) {
            if (Test-Path (Join-Path $staging $name)) { Move-Folder (Join-Path $staging $name) (Join-Path $HotelRoot $name); $placed += $name }
        }
    } catch {
        $reason = $_
        try {
            foreach ($name in $placed) { Move-Folder (Join-Path $HotelRoot $name) (Join-Path $staging $name) }
            foreach ($item in Get-ChildItem -LiteralPath $previous -Force) { Undo-Move $item.FullName (Join-Path $HotelRoot $item.Name) }
            if (Test-Path (Join-Path $emulator 'Plus Emulator.exe')) { Merge-Folder $kept (Join-Path $emulator 'backups') }
            foreach ($dir in $staging, $previous) { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
            $script:RestoreUndone = $true
        } catch { Write-Log "The restore could not be undone, so the folders from before it stay in ${previous}: $_" }
        throw $reason
    }
    if ('emulator' -in $folders) { Merge-Folder $kept (Join-Path $emulator 'backups') }
    # The website's settings are cached, so changed ones are cached again. The file keeps its permissions.
    $savedEnv = Join-Path (Join-Path $staging 'cms') '.env'
    $cmsEnv = Join-Path (Join-Path $HotelRoot 'cms') '.env'
    $envChanged = 'cms/.env' -in $Parts -and (Test-Path $savedEnv) -and (Get-FileHash $savedEnv).Hash -ne (Get-FileHash $cmsEnv).Hash
    if ($envChanged) { [IO.File]::WriteAllBytes($cmsEnv, [IO.File]::ReadAllBytes($savedEnv)) }
    $uploads = Join-Path (Join-Path (Join-Path $previous 'cms') 'storage') 'app'
    if (-not (Test-Path (Join-Path $Snapshot 'SHA256SUMS')) -and (Test-Path $uploads)) {
        $keptUploads = Join-Path $HotelRoot "cms-uploads-$((Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmss'))"
        Move-Folder $uploads $keptUploads
        Say "  This backup is from an older installer, so it can miss uploads of the website. The uploads from before the restore are in $keptUploads" 'Yellow'
    }
    # The unpacked folders still have the permissions of the closed folder that they were in.
    foreach ($name in $placed) { Run icacls.exe (Join-Path $HotelRoot $name) /reset /Q }
    Set-HotelPermissions
    if ('cms' -in $folders) { Set-CmsPermissions; Set-CmsStorageLink }
    if ($RestoreDatabase) {
        Add-RecordChange -Database
        Invoke-DatabaseRestore (Join-Path $Snapshot 'database.sql')
        # The restored settings can name other folders.
        try { Grant-WebsiteFolders } catch { Write-Log "The folders in the settings of the website: $_" }
    }
    if (Get-SnapshotParts $Snapshot) {
        # The other parts of the hotel can have changed after this backup.
        $saved = Read-VersionsFile (Join-Path $Snapshot 'versions.json')
        if ('client' -in $Parts) { $script:Versions.ClientVersion = if ($saved.ClientVersion) { $saved.ClientVersion } else { 'unknown' } }
        if ('atom-nuxt' -in $Parts) { $script:Versions.AtomNuxt = "$($saved.AtomNuxt)" }
        Save-Versions
    } elseif (Test-Path (Join-Path $Snapshot 'versions.json')) { Write-WholeFile $VersionsFile ([IO.File]::ReadAllText((Join-Path $Snapshot 'versions.json'))) }
    else { Remove-Item $VersionsFile -ErrorAction SilentlyContinue }
    # The pages of Atom Nuxt are built for one theme, so the saved theme goes back with them.
    $savedTheme = Join-Path $Snapshot 'theme.txt'
    if ('atom-nuxt' -in $Parts -and (Test-Path $savedTheme)) { Save-WebsiteTheme "$(Get-Content $savedTheme)" }
    if ($envChanged -or 'cms' -in $folders) { Optimize-Cms }
    if (-not (Test-Path (Join-Path $HotelRoot 'atom-rust'))) {
        # A switch that did not finish goes back to the PHP website.
        $services = @(Get-Service AtomNuxt, AtomRust -ErrorAction SilentlyContinue)
        foreach ($service in $services) { Run sc.exe delete $service.Name }
        if ($services) { Remove-RustIisRules }
        $script:Record.Ran = @($script:Record.Ran | Where-Object { $_ -notin 'AtomNuxt', 'AtomRust' })
        $script:Record.Automatic = @($script:Record.Automatic | Where-Object { $_ -notin 'AtomNuxt', 'AtomRust' })
        if (Test-RustBackend) { $state.Backend = 'php'; Save-State }
    }
    foreach ($dir in $staging, $previous) { Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue }
}

# The settings get the permissions of the installation before the unpacked folders go to their place.
function Set-RestoredPermissions($Dir, [string[]]$Folders) {
    foreach ($name in $Folders) {
        $path = Join-Path $Dir $name
        if (-not (Test-Path $path)) { continue }
        if ($name -eq 'emulator' -and (Test-Path (Join-Path $path 'Config'))) { Protect-Folder (Join-Path $path 'Config') }
        if ($name -in 'cms', 'atom-rust' -and (Test-Path (Join-Path $path '.env'))) { Protect-File (Join-Path $path '.env') }
    }
}

function Remove-OldSnapshots {
    if (-not (Test-Path $BackupRoot)) { return }
    Get-ChildItem $BackupRoot -Directory -Filter '*.partial' | Remove-Item -Recurse -Force
    $snapshots = @(Get-ChildItem $BackupRoot -Directory | Where-Object { $_.Name -match '^\d{8}-\d{6}-\d{3}$' } | Sort-Object Name)
    # The ones without the database count apart, so small updates never push out a backup of the whole hotel.
    foreach ($group in @($snapshots | Group-Object { Test-Path (Join-Path $_.FullName 'parts.txt') })) {
        if ($group.Count -gt $KeepBackups) { $group.Group[0..($group.Count - $KeepBackups - 1)] | Remove-Item -Recurse -Force }
    }
}

# After a failed or killed update: undoes it, or keeps it when players can have been in, then starts the hotel again.
function Restore-FailedUpdate {
    $record = $script:Record
    $late = $record.Step -eq 'checking'
    if ($record.Step -eq 'changing') {
        $snapshot = $record.Backup
        Say ''
        Say "  Restoring the previous version from $snapshot ..."
        try {
            $problem = Get-SnapshotProblem $snapshot
            if ($problem) { throw $problem }
            Restore-Snapshot $snapshot $record.Database $record.Parts
        } catch {
            Write-Log "RESTORE ERROR: $_"
            $script:RecoveryFailed = $true
            Remove-Item (Join-Path $record.Work 'restore') -Recurse -Force -ErrorAction SilentlyContinue
            Say "  The automatic restore failed. Your backup is in $snapshot" 'Red'
            Say "  (files.tar.gz$(if (-not (Get-SnapshotParts $snapshot)) { ' and database.sql' })). The previous files are also in $($record.Work)."
            Say "  The problem: $_"
            if ($record.Paused) { Say '  The hotel stays stopped, because its files or its database are not complete. Do not start it by hand.' 'Red' }
            else { Say '  The emulator was not touched. Some other files of the hotel are not complete.' 'Red' }
            Say "  Solve the problem, then try the restore again with: $(Get-RetryCommand)"
            Say "  Ask for help on DevBest with the log: $script:Log"
            return
        }
        Say '  Your hotel was restored to the version it had before this update.' 'Green'
    } elseif ($late) {
        Say '  The installed version stays, because players can have been in the hotel already.'
        Say '  Go back to the backup from before it with: plusemu-update -Rollback'
        if ($record.Paused) { Say "  What players did since $($record.Started) is lost then." 'Yellow' }
    }
    Resume-Hotel
    try { Show-NotStarted } catch { Say "  $_" 'Red' }
    if ($record.Step -eq 'changing') { $script:RecoveryFailed = $true; return }
    # The last steps of the update or the rollback did not run.
    if (-not $late -and -not $script:RolledBack) { return }
    if ('emulator' -in $record.Parts) { Update-CameraService }
    if ($record.Target) { Sync-RestoredClientThemes }
    elseif ((Get-HotelLanguage) -ne 'en' -or (Get-FurniLanguage) -ne 'en') {
        try { Set-HotelLanguage -Restart } catch { Say "  The hotel language could not be set: $_" 'Yellow' }
    }
}

# Runs at the end of every update: undoes an unfinished update, starts the hotel again and removes temporary files.
function Complete-Update {
    # The work folder can hold the only copy of a file until the hotel is whole again.
    if ($script:RecoveryFailed) { return }
    if ($script:Record -and -not $script:NotStarted.Count) {
        Restore-FailedUpdate
        if ($script:RecoveryFailed) { return }
    }
    if ($script:Work -and (Test-Path $script:Work)) { Remove-Item $script:Work -Recurse -Force }
    $script:Work = $null
}

# An update was killed or could not be undone. A part that did not start blocks nothing.
function Test-UnfinishedUpdate { return (Test-Path (Get-RecordFile)) -and (Get-Content (Get-RecordFile) -Raw -Encoding UTF8 | ConvertFrom-Json).Step -ne 'starting' }

function Assert-FinishedUpdate { if (Test-UnfinishedUpdate) { throw 'An update did not finish. Run this first: plusemu-update' } }

# Undoes or finishes an update that was killed, could not be undone or did not start everything.
function Complete-EarlierUpdate([switch]$Rollback) {
    $script:Record = $null
    $script:EarlierRecord = $null
    $script:RecoveryFailed = $false
    $script:RolledBack = $false
    $script:NotStarted = @()
    if (-not (Test-Path (Get-RecordFile))) { return }
    # The end of the run acts on $script:Record, so it stays empty until the owner agrees.
    Read-Record
    $record = $script:Record
    $script:Record = $null
    Say ''
    if ($record.Step -eq 'starting') { Say "  Not everything started after the update from $($record.Started)." 'Yellow' }
    else { Say "  The update from $($record.Started) did not finish." 'Yellow' }
    if ($Rollback -and $record.Step -ne 'changing') {
        # The rollback takes over the parts of the record.
        Say '  To keep the installed version and start what is stopped, run instead: plusemu-update'
        $script:EarlierRecord = $record
        return
    }
    if ($Rollback) {
        # A killed rollback goes on.
        if ($record.Target) {
            $record.Backup = $record.Target
            if (-not (Get-SnapshotParts $record.Target)) { $record.Database = $true }
        }
        $script:RolledBack = $true
    }
    if ($record.Step -eq 'changing' -and $record.Database) {
        $name = Split-Path $(if ($record.Target) { $record.Target } else { $record.Backup }) -Leaf
        Say "  The database can be incomplete. Going back to the backup makes it complete again, but what players did since $($name.Substring(0, 4))-$($name.Substring(4, 2))-$($name.Substring(6, 2)) $($name.Substring(9, 2)):$($name.Substring(11, 2)) UTC is lost." 'Yellow'
        if (-not $Rollback) { throw 'Nothing was changed, and what is stopped stays stopped. Go back to that backup with: plusemu-update -Rollback' }
        Confirm-Update 'Go back to the backup?'
    }
    $script:Record = $record
    # What the owner started by hand runs again after the files are back.
    if ($record.Step -eq 'changing' -and $record.Paused) { try { Save-ServiceStates (Get-Writers) } catch { Write-Log "$_" } }
    Restore-FailedUpdate
    if ($script:RecoveryFailed) { throw 'The update that did not finish could not be undone.' }
    if ($record.Work -and (Test-Path $record.Work)) { Remove-Item $record.Work -Recurse -Force }
}

function Get-FolderMegabytes($Dir, $Exclude = '') {
    if (-not (Test-Path $Dir)) { return 0 }
    $files = Get-ChildItem -LiteralPath $Dir -Recurse -File -Force
    if ($Exclude) { $files = $files | Where-Object { -not $_.FullName.StartsWith($Exclude) } }
    return [int](($files | Measure-Object Length -Sum).Sum / 1MB)
}

function Assert-UpdateSpace($WithHotelFiles, $WithCms) {
    # Staged copies and the backup of the files, plus two dumps of the database: the backup's and the emulator's own.
    $emulator = Join-Path $HotelRoot 'emulator'
    $filesMb = (Get-FolderMegabytes $emulator (Join-Path $emulator 'backups')) + (Get-FolderMegabytes (Join-Path $HotelRoot 'client'))
    $databaseMb = [int]"$(Sql "SELECT COALESCE(ROUND(SUM(data_length + index_length) / 1048576), 0) FROM information_schema.tables WHERE table_schema = 'plus'")".Trim()
    # Their backup, the downloaded pack and the files it adds.
    $hotelFilesMb = 0
    if ($WithHotelFiles) { $hotelFilesMb = Get-FolderMegabytes (Join-Path $HotelRoot 'hotel-files') }
    # The website's staged copy and its backup, plus about 1 GB for its new build tools.
    $cmsMb = 0
    if ($WithCms) {
        $cms = Join-Path $HotelRoot 'cms'
        $cmsMb = (Get-FolderMegabytes $cms (Join-Path $cms 'node_modules')) * 2 + 1024
    }
    $needed = [int](($filesMb * 3 + $databaseMb * 2 + $hotelFilesMb * 3 + $cmsMb) / 1024 + 1)
    $free = (New-Object IO.DriveInfo $HotelRoot).AvailableFreeSpace / 1GB
    if ($free -lt $needed) { throw "Not enough disk space: $([int]$free) GB free, at least $needed GB needed." }
}

# The staged releases, the previous files and a restore are in here.
function New-WorkFolder {
    $script:Work = Join-Path $HotelRoot ".update-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    New-Item -ItemType Directory -Path $script:Work | Out-Null
}

function Confirm-Update($Question) {
    if ($script:AssumeYes -or (Get-Setting 'PLUSEMU_YES' '0') -eq '1') { return }
    $go = Ask "$Question (y/n)" 'y'
    if ($go -notmatch '^[Yy]') { throw 'Cancelled. Nothing was changed.' }
}

function Restore-LastBackup {
    $target = Get-ChildItem $BackupRoot -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^\d{8}-\d{6}-\d{3}$' } | Sort-Object Name | Select-Object -Last 1
    if (-not $target) { throw "No backup found in $BackupRoot. Nothing was changed." }
    $problem = Get-SnapshotProblem $target.FullName
    if ($problem) { throw "The newest backup cannot be restored: $problem Nothing was changed." }
    $name = $target.Name
    $versions = 'unknown versions'
    $saved = $null
    if (Test-Path (Join-Path $target.FullName 'versions.json')) {
        $saved = Read-VersionsFile (Join-Path $target.FullName 'versions.json')
        $versions = "emulator $($saved.EmulatorVersion), client $($saved.ClientVersion)"
    }
    if ((Test-RustBackend) -and -not ($saved -and $saved.AtomRust)) {
        throw 'The newest backup is from before the switch to the Rust website, and a rollback cannot take the website back to PHP. Nothing was changed.'
    }
    $withHotelFiles = Test-Path (Join-Path $target.FullName 'hotel-files.tar')
    $withCms = Test-Path (Join-Path $target.FullName 'cms.tar.gz')
    Say ''
    Say "Restore the backup from $($name.Substring(0, 4))-$($name.Substring(4, 2))-$($name.Substring(6, 2)) $($name.Substring(9, 2)):$($name.Substring(11, 2)) UTC ($versions)." 'White'
    $scope = @(Get-SnapshotParts $target.FullName)
    if ($scope) {
        Say "  This backup is from an update that changed only files, so only these folders go back: $($scope -join ' ')."
        Say '  The database and everything else stay as they are, and players stay in the hotel.'
    } else {
        Say '  The database goes back to that moment too: game changes made since then are lost.' 'Yellow'
        Say '  Players are disconnected, and the website is offline until the restore is done.'
    }
    if ($withHotelFiles) { Say '  The hotel files go back to that moment as well.' 'Yellow' }
    if ($withCms) { Say '  The website (Atom CMS) and its uploads go back to that moment as well.' 'Yellow' }
    Confirm-Update 'Restore this backup?'

    Assert-UpdateSpace $withHotelFiles $withCms
    $script:TotalSteps = 2
    $script:Step = 0
    Step 'Backing up the current state'
    New-WorkFolder
    New-Record
    if (-not $scope) { Suspend-Hotel } elseif ('atom-nuxt' -in $scope) { Save-ServiceStates 'AtomNuxt' }
    $snapshot = New-Snapshot $withHotelFiles $withCms $scope
    Ok "Saved in $snapshot"
    Step 'Restoring the backup'
    if ($scope) { $parts = $scope }
    else {
        $parts = @('emulator', 'client', 'client-themes', 'atom-rust', 'atom-nuxt')
        if ($withHotelFiles) { $parts += 'hotel-files' }
        $parts += if ($withCms) { 'cms' } else { 'cms/.env' }
    }
    $script:Record.Backup = $snapshot
    $script:Record.Target = $target.FullName
    Add-RecordChange $parts
    try { Restore-Snapshot $target.FullName (-not $scope) $parts }
    catch {
        $reason = $_
        if ($script:RestoreUndone) { Set-RecordStep 'stopping' }
        throw $reason
    }
    # From here the rollback stays, whatever happens.
    Set-RecordStep 'checking'
    $script:RolledBack = $true
    Resume-Hotel
    Remove-OldSnapshots
    Ok "Restored $($target.FullName)"
    Sync-RestoredClientThemes
    if (-not $scope) { Update-CameraService }
    elseif ('client' -in $scope -and (Get-ServiceState 'PlusEMUCamera') -eq 'Running') { Restart-Service PlusEMUCamera }
    Say ''
    Show-NotStarted
    Say '  Done. To undo this, run the same command again: plusemu-update -Rollback' 'Green'
}

# Refreshes only the hotel files, in place and without stopping the emulator.
function Update-HotelFiles([switch]$Check) {
    $latest = Get-PackVersion
    if (-not $latest) { throw "Could not find the latest hotel files. Check the server's internet connection." }
    $installed = $script:Versions.AssetsVersion
    Say ''
    Say 'PlusEMU hotel files update' 'White'
    if ($installed -eq $latest) { Say "  Hotel files: $installed (up to date)" 'Green'; return }
    Say "  Hotel files: $installed -> $latest (about 720 MB)"
    if ($Check) { Say ''; Say '  Install with: plusemu-update -Assets'; return }
    $free = (New-Object IO.DriveInfo $HotelRoot).AvailableFreeSpace / 1GB
    if ($free -lt 3) { throw "Not enough disk space: $([int]$free) GB free, at least 3 GB needed." }
    $script:Step = 0
    $script:TotalSteps = 2
    Step 'Downloading the hotel files'
    $hotelFiles = Join-Path $HotelRoot 'hotel-files'
    $archive = Join-Path $Downloads 'hotel-files.tar.gz'
    $pack = Get-PackLocation
    if (-not (Get-CheckedDownload $pack.Base $pack.Name $archive)) { throw 'Could not download the hotel files. Nothing was changed. Try again later.' }
    Step 'Installing the hotel files'
    New-Item -ItemType Directory -Force -Path $hotelFiles | Out-Null
    # gamedata is the index of the stock content, so the pack's copy replaces it. The old copy stays for edited texts.
    $gamedata = Join-Path $hotelFiles 'gamedata'
    $copy = $null
    if (Test-Path $gamedata) {
        $copy = Join-Path $BackupRoot "gamedata-$installed"
        if (Test-Path $copy) { Remove-Item $copy -Recurse -Force }
        New-Item -ItemType Directory -Force -Path $BackupRoot | Out-Null
        Move-Item $gamedata $copy
        Say "  The previous gamedata folder is kept in $copy"
    }
    # -k keeps the files the hotel already has, so stock files the owner edited stay.
    if ((Invoke-Tar @('-xzf', $archive, '-k', '-C', $hotelFiles)) -ne 0) {
        # The installed index goes back, so the hotel keeps working.
        if ($copy) {
            if (Test-Path $gamedata) { Remove-Item $gamedata -Recurse -Force }
            Move-Item $copy $gamedata
        }
        throw "Unpacking the hotel files failed. The hotel files were not changed. See $script:Log"
    }
    Restore-ManagerAccess
    Remove-Item $archive
    Remove-Item (Join-Path $hotelFiles '.complete') -Force -ErrorAction SilentlyContinue
    $script:Versions.AssetsVersion = $latest
    Save-Versions
    Ok "Hotel files $latest installed"
    Say "  The emulator's clothing data (Config\figuredata.xml) is refreshed by the full plusemu-update."
    Say '  Run that when new clothing does not show.'
}

# Whether a new Atom CMS is out: new, current, kept (the emulator is too old for a new one) or unknown (could not check).
function Get-CmsState($Latest) {
    if (-not $Latest) { return 'unknown' }
    if ($AtomRef -ne 'auto') {
        # A branch keeps its name when it moves, so the commits decide.
        $commit = Get-AtomRefCommit $AtomRef
        if (-not $commit) { return 'unknown' }
        if ($commit -eq (Get-CmsBaseCommit)) { return 'current' }
    } elseif ($Latest -eq $AtomCmsPin) { return 'kept' }
    elseif ($script:Versions.AtomCms -eq $Latest) { return 'current' }
    return 'new'
}

function Update-Hotel([switch]$Check) {
    $latestEmulator = Get-ReleaseVersion $EmulatorRepo $EmulatorUrl
    if (-not $latestEmulator) { throw "Could not find the latest PlusEMU release. Check the server's internet connection." }
    $latestClient = Get-ReleaseVersion $ClientRepo $ClientUrl
    if (-not $latestClient) { throw "Could not find the latest Volt release. Check the server's internet connection." }
    $latestAssets = Get-PackVersion
    if (-not $latestAssets) { throw "Could not find the latest hotel files. Check the server's internet connection." }
    $installed = $script:Versions
    $updateEmulator = $installed.EmulatorVersion -ne $latestEmulator
    $updateClient = $installed.ClientVersion -ne $latestClient
    $updateAssets = $installed.AssetsVersion -ne $latestAssets
    $latestRust = $installed.AtomRust
    $latestNuxt = $installed.AtomNuxt
    if (Test-RustBackend) {
        $latestRust = Get-ReleaseVersion $AtomRustRepo ''
        if (-not $latestRust) { throw "Could not find the latest atom-rust release. Check the server's internet connection." }
        $latestNuxt = Get-ReleaseVersion $AtomNuxtRepo ''
        if (-not $latestNuxt) { throw "Could not find the latest Atom Nuxt release. Check the server's internet connection." }
    }
    $updateRust = $installed.AtomRust -ne $latestRust
    $updateNuxt = $installed.AtomNuxt -ne $latestNuxt
    $cms = Join-Path $HotelRoot 'cms'
    $latestCms = $null
    $cmsState = ''
    $cmsCommand = 'plusemu-update -UpdateCms'
    $updateCms = $false
    $cmsChanges = 0
    $cmsCommits = 0
    if (Test-Path (Join-Path $cms '.git')) {
        if ($AtomRef -ne 'auto') { $cmsCommand = "`$env:ATOM_REF = '$AtomRef'; plusemu-update -UpdateCms" }
        # The emulator that this run installs decides which Atom CMS fits, not the one it replaces.
        $latestCms = Get-AtomCmsRef $(if (-not $updateEmulator -and -not $updateAssets) { Join-Path $HotelRoot 'emulator' })
        $cmsState = Get-CmsState $latestCms
        if ($cmsState -eq 'unknown' -and $CmsRequested) {
            throw "Could not find the latest Atom CMS release. Check the server's internet connection and ATOM_REF. Nothing was changed."
        }
        # Atom CMS updates only on request, because owners often change its files.
        $updateCms = $CmsRequested -and $cmsState -eq 'new'
        if ($updateCms) {
            $cmsChanges = @(Get-CmsChangedFiles).Count
            $cmsCommits = @(Get-CmsOwnCommits).Count
        }
    }
    $installedCms = if ($installed.AtomCms) { $installed.AtomCms } else { 'unknown' }
    $shipped = Join-Path $HotelRoot 'client-themes'
    $themesSelected = $false
    Say ''
    Say 'PlusEMU hotel update' 'White'
    if ($updateEmulator) {
        Say "  Emulator (PlusEMU): $($installed.EmulatorVersion) -> $latestEmulator"
    } elseif ($updateAssets) {
        # The emulator release carries the clothing data (Config/figuredata.xml) that matches the stock hotel files.
        $updateEmulator = $true
        Say "  Emulator (PlusEMU): $($installed.EmulatorVersion) (reinstalled to load the new clothing data)"
    } else {
        Say "  Emulator (PlusEMU): $($installed.EmulatorVersion) (up to date)"
    }
    if ($updateClient) { Say "  Client (Volt):      $($installed.ClientVersion) -> $latestClient" }
    else { Say "  Client (Volt):      $($installed.ClientVersion) (up to date)" }
    if ($updateAssets) { Say "  Hotel files:        $($installed.AssetsVersion) -> $latestAssets (about 720 MB)" }
    else { Say "  Hotel files:        $($installed.AssetsVersion) (up to date)" }
    if (Test-RustBackend) {
        if ($updateRust) { Say "  atom-rust:          $($installed.AtomRust) -> $latestRust" }
        else { Say "  atom-rust:          $($installed.AtomRust) (up to date)" }
        if ($updateNuxt) { Say "  Atom Nuxt:          $($installed.AtomNuxt) -> $latestNuxt" }
        else { Say "  Atom Nuxt:          $($installed.AtomNuxt) (up to date)" }
    }
    if ($updateCms) {
        Say "  Atom CMS:           $installedCms -> $latestCms"
        if ($cmsChanges) {
            Say "  You changed $cmsChanges Atom CMS file(s). The update replaces them with the new release's files." 'Yellow'
            Say "  The backup keeps your versions. See them with: git -C $cms status" 'Yellow'
        }
        if ($cmsCommits) {
            Say "  You made $cmsCommits commit(s) of your own in Atom CMS. The new version does not have them." 'Yellow'
            Say "  The backup keeps them. See them with: git -C $cms log" 'Yellow'
        } elseif (-not (Test-CmsBase)) {
            Say '  The installer cannot tell whether you made commits of your own in Atom CMS, because it does not know which commit was installed.' 'Yellow'
            Say "  The new version does not have them, but the backup keeps them. Look with: git -C $cms log" 'Yellow'
        }
    } elseif ($cmsState -eq 'kept') {
        Say "  Atom CMS:           $installedCms (kept: a newer Atom CMS needs a newer emulator)"
    } elseif ($cmsState -eq 'new') {
        Say "  Atom CMS:           $installedCms -> $latestCms available (update with: $cmsCommand)"
    } elseif ($cmsState -eq 'current') {
        Say "  Atom CMS:           $(if ($installed.AtomCms) { $installed.AtomCms } else { $latestCms }) (up to date)"
    } elseif ($cmsState -eq 'unknown') {
        Say "  Atom CMS:           $installedCms (could not check for a new version; it stays as it is)"
    }
    Show-ManagerUpdate
    if (-not $updateEmulator -and -not $updateClient -and -not $updateAssets -and -not $updateRust -and -not $updateNuxt -and -not $updateCms) {
        Say ''
        if (-not $Check) {
            Use-CurrentHabbicons (Join-Path $HotelRoot 'client')
            if (Test-Path $BackupScript) { Write-BackupCommand }
            if ($HealthScript -and (Test-Path $HealthScript)) { Write-HealthScript }
            if (Select-ClientThemes $shipped) {
                Install-ClientThemes $shipped (Join-Path $HotelRoot 'client')
                Save-State
            }
        }
        Say '  Everything is up to date.' 'Green'
        if (-not $Check) { Show-NotStarted }
        return
    }
    if ($Check) {
        Say ''
        Say "  Install the update with: $(if ($updateCms) { $cmsCommand } else { 'plusemu-update' })"
        return
    }
    Say ''
    Say '  Your settings and added files are kept, and a backup is made first.'
    if ($updateAssets) { Say '  Stock hotel files are replaced by the new ones. Files you added to hotel-files are kept.' }
    $updateDatabase = $updateEmulator -or $updateCms -or $updateRust
    if ($updateDatabase) { Say '  Players are disconnected, and the website is offline for a few minutes while the new versions are installed.' }
    Confirm-Update 'Update now?'
    # The installed client keeps its release's themes; a new client brings its own, so the question waits for its download.
    if (-not $updateClient) { $themesSelected = Select-ClientThemes $shipped }

    Assert-UpdateSpace $updateAssets $updateCms
    New-WorkFolder
    $script:TotalSteps = 4
    $script:Step = 0
    $emulator = Join-Path $HotelRoot 'emulator'
    $client = Join-Path $HotelRoot 'client'
    $hotelFiles = Join-Path $HotelRoot 'hotel-files'
    $newEmulator = Join-Path $script:Work 'emulator'
    $newClient = Join-Path $script:Work 'client'
    $newThemes = Join-Path $script:Work 'client-themes'
    $archive = Join-Path $script:Work 'hotel-files.tar.gz'

    Step 'Downloading the new versions'
    if ($updateEmulator) {
        Expand-EmulatorRelease $latestEmulator $newEmulator
        $figuredata = Join-Path (Join-Path $newEmulator 'Config') 'figuredata.xml'
        $releaseFiguredata = Join-Path $script:Work 'figuredata.xml'
        if ($updateAssets) { Copy-Item $figuredata $releaseFiguredata }
        Copy-EmulatorSettings $emulator $newEmulator
        if ($state.Air) { Update-AirSettings $newEmulator }
        if ($updateAssets) { Move-Item $releaseFiguredata $figuredata -Force }
        Ok "PlusEMU $latestEmulator (your settings and added files are kept)"
    }
    if ($updateClient) {
        Get-InstallerFiles
        Expand-ClientRelease $latestClient $newClient $newThemes
        Copy-ClientSettings $client $newClient
        Ok "Volt $latestClient (your configuration and added files are kept)"
    }
    if ($updateAssets) {
        $pack = Get-PackLocation
        if (-not (Get-CheckedDownload $pack.Base $pack.Name $archive)) { throw 'Could not download the hotel files. Nothing was changed. Try again later.' }
        Ok "Hotel files $latestAssets"
    }
    if ($updateRust) {
        Expand-AtomRust $latestRust (Join-Path $script:Work 'atom-rust')
        Ok "atom-rust $latestRust"
    }
    if ($updateNuxt) {
        Expand-AtomNuxt $latestNuxt (Join-Path $script:Work 'atom-nuxt')
        Ok "Atom Nuxt $latestNuxt"
    }
    if ($updateCms -and $AtomRef -eq 'auto' -and $updateEmulator -and -not (Test-UserCurrencies $newEmulator)) {
        $updateCms = $false
        Say "      Atom CMS stays at $(if ($installed.AtomCms) { $installed.AtomCms } else { 'its version' }): a newer Atom CMS needs a newer emulator than $latestEmulator." 'Yellow'
    }
    if ($updateCms) {
        New-StagedCms $latestCms (Join-Path $script:Work 'cms')
        Ok "Atom CMS $latestCms (your settings and uploads are kept)"
    }
    if ($updateClient) { $themesSelected = Select-ClientThemes $newThemes }

    Step 'Backing up your hotel'
    New-Record
    if ($updateDatabase) { Suspend-Hotel } elseif ($updateNuxt) { Save-ServiceStates 'AtomNuxt' }
    if ($updateAssets) { New-Item -ItemType Directory -Force -Path $hotelFiles | Out-Null }
    # An update of only files leaves the database and the running emulator alone, so its backup has only what it changes.
    $scope = @(if (-not $updateDatabase) {
        if ($updateClient) { 'client', 'client-themes' } elseif ($themesSelected) { 'client' }
        if ($updateNuxt) { 'atom-nuxt' }
    })
    $snapshot = New-Snapshot $updateAssets $updateCms $scope
    Ok "$(if ($scope) { 'The files that change are' } else { 'Your hotel is' }) saved in $snapshot"
    $script:Record.Backup = $snapshot

    Step 'Installing the new versions'
    if ($updateEmulator) {
        $oldEmulator = Join-Path $script:Work 'emulator.old'
        Move-PartAside 'emulator' $oldEmulator
        Move-Item $newEmulator $emulator
        foreach ($folder in 'backups', 'plugins') {
            $path = Join-Path $oldEmulator $folder
            if (Test-Path $path) { Move-Item $path (Join-Path $emulator $folder) }
        }
        Add-OwnerFolders $emulator 'plugins'
        Add-RecordChange -Database
        Invoke-Migration $emulator
        Ok "PlusEMU $latestEmulator installed and the database updated"
    }
    if ($updateClient) {
        $oldClient = Join-Path $script:Work 'client.old'
        Move-PartAside 'client' $oldClient
        Move-Item $newClient $client
        foreach ($folder in 'plugins', 'themes') {
            $path = Join-Path $oldClient $folder
            if (Test-Path $path) { Move-Item $path (Join-Path $client $folder) }
        }
        Add-OwnerFolders $client 'plugins', 'themes'
        if ($themesSelected) {
            Add-RecordChange 'client-themes'
            Install-ClientThemes $newThemes $client $shipped
            if (Test-Path $shipped) { Move-Item $shipped (Join-Path $script:Work 'client-themes.old') }
            Move-Item $newThemes $shipped
        }
        Ok "Volt $latestClient installed"
    } elseif ($themesSelected) {
        Add-RecordChange 'client'
        Install-ClientThemes $shipped $client
    }
    if ($updateAssets) {
        Add-RecordChange 'hotel-files'
        New-Item -ItemType Directory -Force -Path $hotelFiles | Out-Null
        if ((Invoke-Tar @('-xzf', $archive, '-C', $hotelFiles)) -ne 0) { throw "Unpacking the hotel files failed. See $script:Log" }
        Ok "Hotel files $latestAssets installed"
    }
    if ($updateCms) {
        Add-RecordChange -Database
        Install-StagedCms (Join-Path $script:Work 'cms') (Join-Path $script:Work 'cms.old')
        Ok "Atom CMS $latestCms installed and the database updated"
    }
    if ($updateRust) {
        Add-RecordChange -Database
        Install-AtomRust (Join-Path $script:Work 'atom-rust')
    }
    if ($updateNuxt) { Install-Folder (Join-Path $script:Work 'atom-nuxt') 'atom-nuxt' }
    if ($updateRust -or $updateNuxt) {
        if (-not $updateDatabase) {
            # Atom Nuxt alone changes nothing in the database, so it starts again at once.
            if ('AtomNuxt' -in $script:Record.Ran) { Start-HotelPart 'AtomNuxt' }
        } else {
            # The emulator can still fail, so the website stays closed until it runs.
            Start-AtomServices
            Stop-AtomServices
        }
        Ok "atom-rust $latestRust and Atom Nuxt $latestNuxt are installed (your .env and sessions are kept)"
    }
    Set-HotelPermissions
    $script:Versions.EmulatorVersion = $latestEmulator
    $script:Versions.ClientVersion = $latestClient
    if ($updateAssets) { $script:Versions.AssetsVersion = $latestAssets }
    $script:Versions.AtomRust = $latestRust
    $script:Versions.AtomNuxt = $latestNuxt
    if ($updateCms) {
        $script:Versions.AtomCms = $latestCms
        $script:Versions.AtomCmsCommit = "$(Invoke-CmsGit rev-parse HEAD)"
    }
    Save-Versions

    Step 'Starting the hotel'
    if (-not $updateClient) { Use-CurrentHabbicons $client }
    if (-not $updateDatabase) {
        Ok 'The emulator kept running'
    } elseif ('PlusEMU' -in $script:Record.Ran) {
        Start-UpdatedEmulator
        Ok 'The emulator is running'
    } else {
        Ok 'The emulator was stopped before the update, so it stays stopped. Start it with: Start-Service PlusEMU'
    }
    # From here the update stays, whatever happens.
    Set-RecordStep 'checking'
    Resume-Hotel
    if ($updateEmulator) {
        Update-CameraService
    # The camera draws photos with the client, so it loads the new one.
    } elseif ($updateClient -and (Get-ServiceState 'PlusEMUCamera') -eq 'Running') {
        Restart-Service PlusEMUCamera
    }
    if ($themesSelected) { Save-State }
    # The update is done here, so a problem with the language pack never restores the previous version.
    if ((Get-HotelLanguage) -ne 'en' -or (Get-FurniLanguage) -ne 'en') { Set-HotelLanguage -Restart }
    # The update is done here, so a problem with the AIR client warns and never restores the previous version.
    if ($script:AirReady) {
        try {
            Set-AirServer
            $problem = Test-AirClient
            if ($problem) { Say "      The AIR client does not work yet: $problem" 'Yellow' } else { Ok 'The AIR client works' }
        } catch {
            Write-Log "AIR client setup failed: $_"
            Say "      The AIR client could not be set up: $_ See $script:Log" 'Yellow'
        }
    }
    if (Test-RustBackend) { Get-WebsiteSource }
    Remove-OldSnapshots
    Write-UpdateCommand
    if (Test-Path $BackupScript) { Write-BackupCommand }
    if ($HealthScript -and (Test-Path $HealthScript)) { Write-HealthScript }

    Say ''
    Show-NotStarted
    Say 'Your hotel is up to date.' 'Green'
    Say "  Emulator: $($script:Versions.EmulatorVersion)    Client: $($script:Versions.ClientVersion)    Hotel files: $($script:Versions.AssetsVersion)"
    if (Test-RustBackend) { Say "  atom-rust: $latestRust    Atom Nuxt: $latestNuxt" }
    if ($latestCms) { Say "  Atom CMS: $(if ($script:Versions.AtomCms) { $script:Versions.AtomCms } else { 'unknown' })" }
    Say '  Players get the new client when they reload the hotel page.'
    Say "  Backup of the previous version: $snapshot"
    Say '  Undo this update: plusemu-update -Rollback'
    Say '  Next time, update with: plusemu-update'
    Say ''
}

# Plus Manager controls the services the hotel has now, such as the Rust website after a switch.
function Update-ManagerServices {
    $dir = Join-Path $StateDir 'manager'
    if (-not (Test-Path "$dir/.plusemu-installer") -or -not (Get-CimInstance Win32_Service -Filter "Name='PlusManager'")) { return }
    try {
        Grant-ManagerAccess $dir
        if ((Set-ManagerAccess $dir) -and (Get-CimInstance Win32_Service -Filter "Name='PlusManager'").State -eq 'Running') {
            Stop-Manager $dir
            Start-Manager $dir
        }
    } catch {
        Write-Log "Plus Manager services: $_"
        Say '  Plus Manager could not get the new website services. Run: plusemu-update -UpdateManager' 'Yellow'
    }
}

# -Rust on an installed PHP hotel: the website moves to Atom Nuxt and atom-rust. Housekeeping stays on Atom CMS.
function Switch-ToRust {
    Say ''
    if (Test-RustBackend) {
        Say '  This hotel already has the Rust website. Update it with: plusemu-update' 'Green'
        return
    }
    $state | Add-Member -MemberType NoteProperty -Name Backend -Value 'rust' -Force
    $latestRust = Get-ReleaseVersion $AtomRustRepo ''
    if (-not $latestRust) { throw "Could not find the latest atom-rust release. Check the server's internet connection." }
    $latestNuxt = Get-ReleaseVersion $AtomNuxtRepo ''
    if (-not $latestNuxt) { throw "Could not find the latest Atom Nuxt release. Check the server's internet connection." }
    $site = Get-SiteUrl
    Say 'Switch the website to Rust' 'White'
    Say "  The website changes to Atom Nuxt $latestNuxt (the pages) and atom-rust $latestRust (the API)."
    Say "  Housekeeping stays at $site/housekeeping. Accounts, rooms and all other data stay."
    Say '  A backup is made first. If a step fails, the hotel goes back to the PHP website.'
    Say '  Players are disconnected, and the website is offline for a few minutes.'
    Confirm-Update 'Switch the website now?'
    if ($state.Local) { Assert-FreePorts }
    Assert-UpdateSpace $false
    New-WorkFolder
    $script:TotalSteps = 5
    $script:Step = 0

    Step 'Downloading the Rust website'
    Expand-AtomRust $latestRust (Join-Path $script:Work 'atom-rust')
    Expand-AtomNuxt $latestNuxt (Join-Path $script:Work 'atom-nuxt')
    Build-Housekeeping
    Ok "atom-rust $latestRust and Atom Nuxt $latestNuxt"

    Step 'Backing up your hotel'
    New-Record
    Suspend-Hotel
    $snapshot = New-Snapshot $false
    Ok "Your hotel is saved in $snapshot"
    $script:Record.Backup = $snapshot
    Add-RecordChange 'atom-rust', 'atom-nuxt', 'cms/.env' -Database

    Step 'Installing the Rust website'
    Install-AtomRust (Join-Path $script:Work 'atom-rust')
    Set-PhpHeadless
    Optimize-Cms
    Install-Folder (Join-Path $script:Work 'atom-nuxt') 'atom-nuxt'
    Start-AtomServices
    Stop-AtomServices
    Ok 'atom-rust and Atom Nuxt work (services AtomRust and AtomNuxt). Atom CMS serves housekeeping only'

    Step 'Pointing IIS to the Rust website'
    Set-RustIisRules
    Set-HotelPermissions
    $script:Record.Ran += 'AtomRust', 'AtomNuxt'
    $script:Versions.AtomRust = $latestRust
    $script:Versions.AtomNuxt = $latestNuxt
    Save-State
    Save-Versions
    Set-RecordStep 'checking'
    Resume-Hotel
    Ok "IIS serves the Rust website at $site"

    Step 'Checking the hotel'
    Get-WebsiteSource
    Remove-WebsiteBuilds
    Remove-OldSnapshots
    Set-LogCleanup
    Write-HealthCommand
    Write-UpdateCommand
    if (Test-Path $BackupScript) { Write-BackupCommand }
    Get-InstallerFiles
    Get-Derived
    Write-GuideFile
    Update-ManagerServices
    Say ''
    Show-NotStarted
    Say 'Your website now runs on Atom Nuxt and atom-rust.' 'Green'
    Say "  Website: $site    Housekeeping (Atom CMS): $site/housekeeping"
    Say "  The services AtomRust (port 8100) and AtomNuxt (port 3100) start by themselves when the $(if ($state.Local) { 'PC' } else { 'server' }) starts."
    Say "  Start everything again (Administrator PowerShell): $(Get-StartAllCommand)"
    Say "  The PHP website themes are removed. Backup from before the switch: $snapshot"
    Say '  Updates bring new atom-rust and Atom Nuxt releases too: plusemu-update'
    Say ''
}

# Atom CMS shows this theme. It is built first when the website does not have it yet.
function Set-PhpWebsiteTheme($Theme) {
    $script:TotalSteps = 1
    $script:Step = 0
    Step "Changing the website theme to $Theme"
    $cms = Join-Path $HotelRoot 'cms'
    if (-not (Test-Path (Join-Path $cms "public/build/$Theme/manifest.json"))) {
        # Without its own build folder, the build would replace the theme that visitors see now.
        $config = Join-Path $cms "resources/themes/$Theme/vite.config.js"
        if (-not (Test-Path $config) -or -not (Select-String -Path $config -Pattern 'buildDirectory' -SimpleMatch -Quiet)) {
            throw "Your Atom CMS is too old to change to the $Theme theme. Nothing was changed. Update Atom CMS first: plusemu-update -UpdateCms"
        }
        $npm = Join-Path (Split-Path (Get-NodeExe)) 'npm.cmd'
        Push-Location $cms
        try {
            if (-not (Test-Path 'node_modules/.package-lock.json')) { Run $npm ci --no-audit --no-fund }
            Run $npm run "build:$Theme"
        } catch {
            throw "The $Theme website theme did not build. The website keeps its theme. Details: $script:Log"
        } finally {
            Pop-Location
        }
    }
    Sql "UPDATE website_settings SET value = '$Theme' WHERE ``key`` = 'theme'" 'plus' | Out-Null
    Save-WebsiteTheme $Theme
    Optimize-Cms
    Show-WebsiteThemeChanged $Theme
}

# The pages of the installed Atom Nuxt release that are built for this theme.
function Set-RustWebsiteTheme($Theme) {
    $version = $script:Versions.AtomNuxt
    Say ''
    Say "Change the website theme to $Theme" 'White'
    Say "  The pages of the website (Atom Nuxt $version) are replaced by the ones with this theme."
    Say '  Pages that you built yourself are replaced too. A backup of the pages is made first.' 'Yellow'
    Say '  The website is offline for a few seconds. Players stay in the hotel.'
    Confirm-Update 'Change the theme now?'
    New-WorkFolder
    $script:TotalSteps = 3
    $script:Step = 0

    Step "Downloading the $Theme theme"
    $new = Join-Path $script:Work 'atom-nuxt'
    Expand-AtomNuxt $version $new $Theme

    Step 'Backing up the website'
    New-Record
    Save-ServiceStates 'AtomNuxt'
    $snapshot = New-Snapshot $false $false 'atom-nuxt'
    Ok "Saved in $snapshot"
    $script:Record.Backup = $snapshot

    Step "Installing the $Theme theme"
    Install-Folder $new 'atom-nuxt'
    Save-WebsiteTheme $Theme
    Set-HotelPermissions
    if ('AtomNuxt' -in $script:Record.Ran) { Start-HotelPart 'AtomNuxt' }
    # From here the new theme stays, whatever happens.
    Set-RecordStep 'checking'
    Resume-Hotel
    Remove-OldSnapshots
    Show-NotStarted
    Show-WebsiteThemeChanged $Theme
}

function Show-WebsiteThemeChanged($Theme) {
    Say ''
    Say "Your website now has the $Theme theme. Visitors see it when they reload the page. Updates keep it." 'Green'
    Say '  Change it again at any time with: plusemu-update -WebsiteTheme <theme>, with theme one of: atom dusk official'
    Say ''
}

function Invoke-Update([switch]$Check, [switch]$Yes, [switch]$Rollback, [switch]$Assets, [switch]$Rust, [switch]$SetupBackups, [string]$WebsiteTheme) {
    Assert-Administrator
    if (-not (Test-Path $StateFile)) { throw 'No hotel from the PlusEMU installer was found on this server. Install one first.' }
    New-Item -ItemType Directory -Force -Path $StateDir, $Downloads | Out-Null
    try { $lock = [IO.File]::Open($LockFile, 'OpenOrCreate', 'ReadWrite', 'None') }
    catch { throw "Another update is already running (could not lock $LockFile)." }
    try {
        $script:Log = $UpdateLog
        Set-Content -Path $script:Log -Value "PlusEMU update log $(Get-Date -Format s)" -Encoding UTF8
        $script:AssumeYes = [bool]$Yes
        $script:state = Get-Content $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($SetupBackups) {
            $script:TotalSteps = 1
            Step 'Setting up backups'
            Select-BackupDestination
            Sync-ManagerR2
            Write-BackupCommand
            Write-HealthCommand
            return
        }
        if ($Check -and (Test-UnfinishedUpdate)) {
            Say ''
            Say '  An update did not finish. The next update finishes it, undoes it or says what to do.' 'Yellow'
            Say '  Install the update with: plusemu-update'
            return
        }
        $script:Work = $null
        try {
            Read-Versions
            if (-not $Check) {
                Complete-EarlierUpdate -Rollback:$Rollback
                Read-Versions
            } elseif (Test-Path (Get-RecordFile)) {
                Read-Record
                Say ''
                Say "  This did not start after the last update: $(@($script:Record.Ran + $script:Record.Automatic | Select-Object -Unique) -join ', '). Try again with: plusemu-update" 'Yellow'
                $script:Record = $null
            }
            if (-not (Test-Path (Join-Path (Join-Path $HotelRoot 'emulator') 'Plus Emulator.exe'))) { throw 'No hotel from the PlusEMU installer was found on this server. Install one first.' }
            if ($Rust) { Switch-ToRust }
            elseif ($WebsiteTheme) {
                $theme = $WebsiteTheme.ToLowerInvariant()
                if (Test-RustBackend) { Set-RustWebsiteTheme $theme } else { Set-PhpWebsiteTheme $theme }
            }
            elseif ($Rollback) { if ($script:RolledBack) { Show-NotStarted } else { Restore-LastBackup } }
            elseif ($Assets) {
                Update-HotelFiles -Check:$Check
                if (-not $Check) {
                    Use-CurrentHabbicons (Join-Path $HotelRoot 'client')
                    if ((Get-HotelLanguage) -ne 'en' -or (Get-FurniLanguage) -ne 'en') { Set-HotelLanguage -Restart }
                }
            }
            else { Update-Hotel -Check:$Check }
        } finally {
            Complete-Update
        }
        $manager = Join-Path $StateDir 'manager'
        if (-not $Check) {
            if (Test-Path "$manager/.plusemu-installer") { Grant-ManagerAccess $manager }
            Protect-HotelFolders
        }
    } finally {
        $lock.Dispose()
    }
    # The health check skips its run while the update holds the lock.
    if ($Rust) { Invoke-InstallHealthCheck }
}

# -InstallCamera: set up the camera on a hotel that is already installed.
function Resolve-Manager([switch]$Fresh) {
    if ($env:PLUSEMU_MANAGER -eq '1') { return $true }
    if ($env:PLUSEMU_MANAGER -eq '0') { return $false }
    if ($env:PLUSEMU_MANAGER) { throw 'Set PLUSEMU_MANAGER to 1 or 0.' }
    if (-not $Fresh -and $null -ne $state.PSObject.Properties['Manager']) { return [bool]$state.Manager }
    if ($env:PLUSEMU_YES -eq '1') { return $false }
    do { $answer = Ask 'Install Plus Manager? Server installs publish its sign-in page through Cloudflare (yes/no)' 'yes' }
    until ($answer -in 'y', 'yes', 'n', 'no')
    return $answer -in 'y', 'yes'
}

function Set-ManagerDns {
    $name = "manager.$($state.Domain)"
    $zones = @((Invoke-Cloudflare GET "/zones?name=$($state.Domain)").result | Where-Object { $_ })
    if ($zones.Count -ne 1) { throw "Cannot find the Cloudflare zone for $name. Check Zone Read permission." }
    $path = "/zones/$($zones[0].id)/dns_records"
    $records = @((Invoke-Cloudflare GET "${path}?name=$name&per_page=100").result | Where-Object { $_.type -in 'A', 'AAAA', 'CNAME' })
    if ($records.Count -gt 1 -or ($records.Count -and ($records[0].type -ne 'A' -or $records[0].content -ne $ServerIp))) {
        throw "$name already points elsewhere or has conflicting records. Check it in Cloudflare before retrying."
    }
    if (-not $records.Count) {
        $null = Invoke-Cloudflare POST $path @{ type = 'A'; name = $name; content = $ServerIp; proxied = $true; ttl = 1 }
    } elseif (-not $records[0].proxied) {
        $null = Invoke-Cloudflare PATCH "$path/$($records[0].id)" @{ content = $ServerIp; proxied = $true }
    }
}

function Set-ManagerSite {
    Import-Module WebAdministration
    $name = "manager.$($state.Domain)"
    $site = 'PlusManager'
    $folder = Join-Path $HotelRoot 'manager-proxy'
    $cert = Get-HotelCertificate
    $names = if ($cert) { Get-CertificateNames $cert }
    if (-not $cert.HasPrivateKey -or $cert.NotAfter -le (Get-Date) -or ($name -notin $names -and "*.$($state.Domain)" -notin $names)) {
        throw "The hotel's HTTPS certificate must cover $name. Finish Cloudflare setup first."
    }
    $existing = Get-Website -Name $site
    if ($existing) {
        $binding = Get-WebBinding -Name $site -Protocol https -Port 443 -HostHeader $name
        if ($existing.physicalPath -ne $folder -or -not $binding -or $binding.sslFlags -ne 1) {
            throw "Check the existing $site site in IIS. Its path or HTTPS binding differs."
        }
    } elseif ((Get-WebBinding -Protocol https -Port 443 -HostHeader $name) -or (Test-Path $folder) -or (Test-Path "IIS:\AppPools\$site")) {
        throw "An existing IIS binding, pool or directory conflicts with $name."
    }

    $vars = 'system.webServer/rewrite/allowedServerVariables'
    $apphost = 'MACHINE/WEBROOT/APPHOST'
    foreach ($header in 'HTTP_X_FORWARDED_PROTO','HTTP_X_FORWARDED_HOST','HTTP_X_FORWARDED_PORT','HTTP_X_FORWARDED_FOR','HTTP_X_REAL_IP','HTTP_FORWARDED') {
        if (-not (Get-WebConfiguration -PSPath $apphost -Filter "$vars/add[@name='$header']")) {
            Add-WebConfigurationProperty -PSPath $apphost -Filter $vars -Name '.' -Value @{ name = $header }
        }
    }
    $config = @"
<configuration>
  <system.webServer>
    <security><requestFiltering><requestLimits maxAllowedContentLength="71303168" /></requestFiltering></security>
    <httpProtocol><customHeaders>
      <add name="X-Frame-Options" value="DENY" />
      <add name="X-Robots-Tag" value="noindex" />
      <add name="Cache-Control" value="private, no-store" />
    </customHeaders></httpProtocol>
    <httpErrors existingResponse="PassThrough" />
    <rewrite><rules><rule name="Plus Manager" stopProcessing="true">
      <match url="(.*)" />
      <conditions><add input="{HTTPS}" pattern="^on$" /></conditions>
      <serverVariables>
        <set name="HTTP_X_FORWARDED_PROTO" value="https" />
        <set name="HTTP_X_FORWARDED_HOST" value="$name" />
        <set name="HTTP_X_FORWARDED_PORT" value="443" />
        <set name="HTTP_X_FORWARDED_FOR" value="{REMOTE_ADDR}" />
        <set name="HTTP_X_REAL_IP" value="{REMOTE_ADDR}" />
        <set name="HTTP_FORWARDED" value="" />
      </serverVariables>
      <action type="Rewrite" url="http://127.0.0.1:8000/{R:1}" />
    </rule></rules></rewrite>
  </system.webServer>
</configuration>
"@
    $file = Join-Path $folder 'web.config'
    if ($existing) {
        if (-not (Test-Path $file) -or [IO.File]::ReadAllText($file) -ne $config) { throw "Check the custom rules in $file before retrying." }
    } else {
        try {
            New-Item -ItemType Directory -Path $folder | Out-Null
            Write-Utf8 $file $config
            New-WebAppPool -Name $site | Out-Null
            Set-ItemProperty "IIS:\AppPools\$site" -Name managedRuntimeVersion -Value ''
            New-Website -Name $site -ApplicationPool $site -PhysicalPath $folder -Port 443 -HostHeader $name -Ssl -SslFlags 1 | Out-Null
            $binding = Get-WebBinding -Name $site -Protocol https -Port 443 -HostHeader $name
        } catch {
            if (Get-Website -Name $site) { Remove-Website -Name $site }
            if (Test-Path "IIS:\AppPools\$site") { Remove-WebAppPool -Name $site }
            Remove-Item $file -ErrorAction SilentlyContinue
            if ((Test-Path $folder) -and -not (Get-ChildItem $folder -Force)) { Remove-Item $folder }
            throw
        }
    }
    if ($binding.certificateHash -ne $cert.Thumbprint) { $binding.AddSslCertificate($cert.Thumbprint, 'My') }
    if ((Get-Website -Name $site).state -ne 'Started') { Start-Website -Name $site }
}

# The login answers. With an address, curl asks that Cloudflare address and skips the name lookup.
function Test-ManagerLogin($Url, $Address) {
    $options = @('-fsS', '--max-time', '8')
    if ($Address) { $options += @('--resolve', "$(([uri]$Url).Host):443:$Address") }
    $page = Get-ProbeResult ($options + "$Url/login")
    if ($page.Code -ne 0 -or $page.Output -notlike '*Plus Manager*') { return $false }
    $redirect = Get-ProbeResult ($options + @('-o','NUL','-w','%{http_code} %{redirect_url}',"$Url/"))
    return $redirect.Code -eq 0 -and $redirect.Output -eq "302 $Url/login"
}

function Resolve-HotelAddress {
    try {
        $address = [Net.Dns]::GetHostAddresses($state.Domain) | Where-Object { $_.AddressFamily -eq 'InterNetwork' } | Select-Object -First 1
        if ($address) { return $address.IPAddressToString }
    } catch { }
}

# Waits up to a minute until Cloudflare serves the Manager. Says what Cloudflare answered if it does not.
function Confirm-ManagerLogin($Url) {
    if ($state.Local) {
        if (Test-ManagerLogin $Url) { return }
        throw "Cannot verify $Url/login. See $StateDir\manager\storage\logs."
    }
    # A server can remember for 30 minutes that a new name did not exist, so the hotel's own Cloudflare address is asked first.
    $edge = Resolve-HotelAddress
    $options = @('-s', '-o', 'NUL', '-w', '%{http_code}', '--max-time', '8')
    if ($edge) {
        $options += @('--resolve', "$(([uri]$Url).Host):443:$edge")
        for ($i = 0; $i -lt 12; $i++) {
            if (Test-ManagerLogin $Url $edge) {
                if (-not (Test-ManagerLogin $Url)) { Say '  The new address can take up to 30 minutes to work on every network.' 'Yellow' }
                return
            }
            if ($i -eq 0) { Say "  Waiting for Cloudflare to serve $(([uri]$Url).Host). This can take a minute." }
            Start-Sleep 5
        }
    }
    if (Test-ManagerLogin $Url) { return }
    $status = (Get-ProbeResult ($options + "$Url/login")).Output
    if (-not $status) { $status = '000' }
    throw "Cannot verify $Url/login. Cloudflare answered with HTTP $status (000 means no answer). Check the proxied manager A record, HTTPS and Cloudflare Full (strict), then retry."
}

# The tag of the newest Plus Manager release, or $null when it cannot be read.
function Get-LatestManager {
    $tag = Get-ReleaseVersion $ManagerRepo
    if ($tag -match '^v\d+\.\d+\.\d+$') { return $tag }
    return $null
}

# The Plus Manager tag the installer put in $Dir. Empty for installs that did not save it.
function Get-ManagerVersion($Dir) {
    $file = Join-Path $Dir '.plusemu-installer'
    if (-not (Test-Path $file)) { return '' }
    $version = "$(Get-Content $file -Raw)".Trim()
    if ($version -match '^v\d+\.\d+\.\d+$') { return $version }
    return ''
}

# Downloads the Windows package of that release, with a progress bar, and unpacks it into $Dir.
function Expand-ManagerPackage($Version, $Dir) {
    $asset = 'plus-manager-windows-x86_64.zip'
    $zip = Join-Path $Dir $asset
    Say "      Downloading Plus Manager $Version."
    if (-not (Get-CheckedDownload "https://github.com/$ManagerRepo/releases/download/$Version" $asset $zip -RequireHash)) {
        throw "Could not download Plus Manager $Version. Nothing was changed. Try again later."
    }
    Expand-Archive -Path $zip -DestinationPath $Dir -Force
    Remove-Item $zip
}

# The Windows services Plus Manager may control.
function Get-ManagerServices {
    $services = [ordered]@{ PlusEMU = 'Emulator'; W3SVC = 'Web server'; MariaDB = 'Database' }
    $optional = [ordered]@{ PlusEMUCamera = 'Camera'; AtomRust = 'Website API'; AtomNuxt = 'Website' }
    foreach ($name in $optional.Keys) {
        if (Get-CimInstance Win32_Service -Filter "Name='$name'") { $services[$name] = $optional[$name] }
    }
    return $services
}

# The settings Manager reads. Every Manager setup adds the ones .env lacks and keeps the present ones.
function Get-ManagerSettings {
    $hotel = $HotelRoot.Replace('\','/')
    $services = Get-ManagerServices
    return @(
        "HOTEL_FILES_PATH=$hotel/hotel-files"
        "FIGURE_XML_PATH=$hotel/emulator/manager/figuredata.xml"
        "CLIENT_PATH=$hotel/client"
        "CLIENT_UI_CONFIG=$hotel/client/configuration/ui-config.json"
        "EMULATOR_PLUGINS_PATH=$hotel/emulator/plugins"
        "ASSET_ROOTS=`"Catalogue images=$hotel/hotel-files/c_images/catalogue,Furniture=$hotel/hotel-files/c_images/hof_furni,Badges=$hotel/hotel-files/c_images/album1584,Clothing=$hotel/hotel-files/assets/figure,Furniture bundles=$hotel/hotel-files/assets/furniture`""
        'EMULATOR_SERVICE=PlusEMU'
        "SERVICES=`"$(@($services.Keys | ForEach-Object { "$_=$($services[$_])" }) -join ',')`""
        'SERVICES_KEEP_RUNNING=W3SVC,MariaDB'
        if (Get-Service $ManagerHelper -ErrorAction SilentlyContinue) {
            "SYSTEM_HELPER_PIPE='$ManagerHelperPipe'"
            'MAINTENANCE_ENABLED=true'
            "FIREWALL_PROTECTED_PORTS=$((Get-ProtectedPorts) -join ',')"
        }
    )
}

# The ports a firewall rule from the panel may never block: remote desktop, and SSH when it is installed.
function Get-ProtectedPorts {
    $rdp = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp' -ErrorAction SilentlyContinue).PortNumber
    $ports = @(if ($rdp) { [int]$rdp } else { 3389 })
    if (Get-Service sshd -ErrorAction SilentlyContinue) { $ports += 22 }
    return $ports | Sort-Object -Unique
}

function Test-ManagerHelperVersion($Dir) {
    $version = Get-ManagerVersion $Dir
    return [bool]$version -and [version]$version.TrimStart('v') -ge [version]'0.13.0'
}

# Plus Manager 0.13.0 and newer ask this LocalSystem service, over a locked pipe, for firewall, IIS site and
# maintenance changes. Its logs and IIS sites stay in the installer folder, where the Manager cannot write.
function Install-ManagerHelper($Dir) {
    if (-not (Test-ManagerHelperVersion $Dir)) { return }
    $service = Get-CimInstance Win32_Service -Filter "Name='$ManagerHelper'"
    $shawl = Join-Path $Dir 'shawl.exe'
    if ($service -and ($service.PathName -replace '"','') -notlike "$shawl *") { throw "A different $ManagerHelper service already exists." }
    if (-not $service) {
        $logs = Join-Path $StateDir 'manager-system'
        New-Item -ItemType Directory -Force -Path $logs | Out-Null
        Run $shawl add --name $ManagerHelper --cwd $Dir --log-dir $logs '--' "$Dir\plus-manager.exe" system-helper `
            --allow (Get-ManagerSid) --pipe $ManagerHelperPipe --state-dir $StateDir --sites-dir (Join-Path $StateDir 'manager-sites')
        Run sc.exe config $ManagerHelper start= auto
    }
    if ((Get-Service $ManagerHelper).Status -ne 'Running') { Start-Service $ManagerHelper }
}

# The hotel tables Manager may use. Granting again is safe.
function Get-ManagerGrants($Account) {
    return @"
GRANT SELECT, INSERT, UPDATE ON plus.furniture TO $Account;
GRANT SELECT, INSERT, UPDATE, DELETE ON plus.catalog_pages TO $Account;
GRANT SELECT, INSERT, UPDATE ON plus.catalog_offers TO $Account;
GRANT SELECT, INSERT, UPDATE (page_id, position), DELETE ON plus.catalog_page_offers TO $Account;
GRANT SELECT, INSERT ON plus.catalog_offer_products TO $Account;
GRANT SELECT, INSERT, UPDATE (image), DELETE ON plus.catalog_page_images TO $Account;
GRANT SELECT ON plus.catalog_page_texts TO $Account;
GRANT SELECT, INSERT, UPDATE (name, description, weight, security_level, badge_code, is_staff, is_hidden), DELETE ON plus.roles TO $Account;
GRANT SELECT, INSERT, DELETE ON plus.role_permissions TO $Account;
GRANT SELECT, INSERT, UPDATE (value), DELETE ON plus.role_limits TO $Account;
GRANT SELECT ON plus.acl_permissions TO $Account;
GRANT SELECT (role_id) ON plus.user_roles TO $Account;
GRANT SELECT (required_permission) ON plus.navigator_categories TO $Account;
GRANT SELECT (required_permission) ON plus.room_models TO $Account;
GRANT SELECT, INSERT, UPDATE ON plus.server_settings TO $Account;
"@
}

function Initialize-Manager($Dir, $Url) {
    $version = Get-LatestManager
    if (-not $version) { throw 'Could not find the latest Plus Manager release. Check the internet connection and try again.' }
    Expand-ManagerPackage $version $Dir
    New-Item -ItemType Directory -Force -Path "$Dir/storage/app","$Dir/storage/logs" | Out-Null
    Copy-Item "$HotelRoot/emulator/service/shawl.exe" $Dir
    $user = 'manager_' + (New-Secret 12)
    $password = New-Secret 40
    $proxy = if (-not $state.Local) { '127.0.0.1' }
    $settings = (Get-ManagerSettings) -join "`n"
    Write-Utf8 "$Dir/.env" @"
APP_NAME="Plus Manager"
APP_ENV=production
APP_DEBUG=false
APP_KEY=
APP_URL=$Url
TRUSTED_PROXIES=$proxy
SESSION_ENCRYPT=true
SESSION_DRIVER=database
DB_CONNECTION=sqlite
DATABASE_URL=sqlite://storage/app/manager.sqlite?mode=rwc&journal_mode=wal
HOTEL_DATABASE_URL=mysql://${user}:$password@127.0.0.1:3306/plus
$settings
"@
    Push-Location $Dir
    try {
        $null = & .\plus-manager.exe key:generate
        if ($LASTEXITCODE) { throw 'Manager could not generate its key.' }
        Run "$Dir\plus-manager.exe" migrate --force
        $credentials = & .\plus-manager.exe manager:install
        if ($LASTEXITCODE -or -not ($credentials -match 'Password:')) { throw 'Manager could not create the first administrator.' }
        Write-Utf8 "$Dir/first-login.txt" ($credentials -join [Environment]::NewLine)
    } finally { Pop-Location }

    $account = "'$user'@'127.0.0.1'"
    $grants = "CREATE USER $account IDENTIFIED BY '$password';`n" + (Get-ManagerGrants $account)
    $maria = Get-MariaDb
    $env:MYSQL_PWD = $state.DbRootPassword
    try {
        $grants | & $maria -uroot --skip-ssl 2>$null
        if ($LASTEXITCODE) { throw 'Could not set up the Manager database account. Check the hotel schema.' }
    } catch {
        Sql "DROP USER IF EXISTS $account;"
        throw
    } finally { Remove-Item Env:MYSQL_PWD -ErrorAction SilentlyContinue }
    Write-Utf8 "$Dir/.plusemu-installer" $version
}

function Sync-ManagerR2 {
    $dir = Join-Path $StateDir 'manager'
    if (-not (Test-Path "$dir/.plusemu-installer")) { return }
    if (-not (Test-Path "$StateDir/r2.conf")) {
        if (Test-Path "$dir/r2.conf") { Remove-Item "$dir/r2.conf" }
        return
    }
    if (Test-Path "$dir/r2.conf") {
        if ((Get-FileHash "$dir/r2.conf").Hash -eq (Get-FileHash "$StateDir/r2.conf").Hash) { return }
        Remove-Item "$dir/r2.conf"
    }
    Say '  Linking lets the Plus Manager service read all backups, including passwords, and delete unlocked copies.'
    if ((Ask 'Connect Plus Manager to this R2 bucket? (yes/no)' 'no') -notin 'yes', 'y') { return }
    Copy-Item "$StateDir/rclone.exe" "$dir/rclone.exe" -Force
    Copy-Item "$StateDir/r2.conf" "$dir/r2.new" -Force
    Move-Item "$dir/r2.new" "$dir/r2.conf" -Force
}

function Get-ManagerSid {
    return ([Security.Principal.NTAccount]'NT SERVICE\PlusManager').Translate([Security.Principal.SecurityIdentifier]).Value
}

# Lets the Manager account query, start and stop one service. A service that does not exist is skipped.
function Grant-ManagerServiceControl($Name) {
    if (-not (Get-CimInstance Win32_Service -Filter "Name='$Name'")) { return }
    $ace = "(A;;CCLCSWRPWPLORC;;;$(Get-ManagerSid))"
    $sddl = (& sc.exe sdshow $Name) -join ''
    if ($sddl.Contains($ace)) { return }
    if ($sddl -notmatch '^D:[A-Z]*(\([^)]*\))*') { throw "Could not read the permissions of the $Name service." }
    $granted = $sddl.Insert($Matches[0].Length, $ace)
    Run sc.exe sdset $Name $granted
}

# Runs SQL that holds a password. stdin keeps it off the command line, and errors stay out of the log.
function Send-SecretSql($Text) {
    $maria = Get-MariaDb
    $env:MYSQL_PWD = $state.DbRootPassword
    try {
        $null = $Text | & $maria -uroot --skip-ssl 2>$null
        if ($LASTEXITCODE) { throw 'A database command failed. Check that MariaDB runs and the hotel schema exists.' }
    } finally { Remove-Item Env:MYSQL_PWD -ErrorAction SilentlyContinue }
}

# Creates the separate database browser account. Returns its BROWSER_DATABASE_URL line.
function New-ManagerBrowser {
    $password = New-Secret 64
    Send-SecretSql @"
CREATE USER IF NOT EXISTS 'plus_browser'@'127.0.0.1' IDENTIFIED BY '$password' WITH MAX_USER_CONNECTIONS 3 MAX_STATEMENT_TIME 3;
ALTER USER 'plus_browser'@'127.0.0.1' IDENTIFIED BY '$password';
GRANT SELECT, UPDATE ON ``plus``.* TO 'plus_browser'@'127.0.0.1';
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
"@
    return "BROWSER_DATABASE_URL=mysql://plus_browser:$password@127.0.0.1:3306/plus"
}

# Gives Plus Manager the database access, settings and service rights it needs. Returns $true when .env changed.
function Set-ManagerAccess($Dir) {
    Install-ManagerHelper $Dir
    $config = Get-Content "$Dir/.env" -Raw
    if ($config -match '(?m)^HOTEL_DATABASE_URL=mysql://(manager_[A-Za-z0-9]+):') {
        $null = Sql (Get-ManagerGrants "'$($Matches[1])'@'127.0.0.1'")
    }
    $original = $config
    $hotel = $HotelRoot.Replace('\','/')
    $config = $config.Replace("FIGURE_XML_PATH=$hotel/emulator/Config/figuredata.xml", "FIGURE_XML_PATH=$hotel/emulator/manager/figuredata.xml")
    $settings = Get-ManagerSettings
    [string]$roots = $settings -like 'ASSET_ROOTS=*'
    $config = $config.Replace($roots.Replace(",Furniture bundles=$hotel/hotel-files/assets/furniture", ''), $roots)
    [string]$services = $settings -like 'SERVICES=*'
    $base = 'PlusEMU=Emulator,W3SVC=Web server,MariaDB=Database'
    foreach ($old in $base, "$base,PlusEMUCamera=Camera", "$base,AtomRust=Website API,AtomNuxt=Website", "$base,PlusEMUCamera=Camera,AtomRust=Website API,AtomNuxt=Website") {
        $config = $config.Replace("SERVICES=`"$old`"", $services)
    }
    $added = @($settings | Where-Object { $config -notmatch "(?m)^$([regex]::Escape($_.Split('=')[0]))=" })
    $converter = Join-Path $Dir 'hab-converter.exe'
    if ($config -notmatch '(?m)^HAB_CONVERTER=' -or $config.Contains("HAB_CONVERTER=$($converter.Replace('\','/'))")) {
        if (-not (Test-Path $converter -PathType Leaf)) {
            try {
                if (Get-CheckedDownload 'https://github.com/plus-emulator/hab-converter/releases/download/v0.1.1' 'hab-converter-windows-amd64.exe' "$converter.new" -RequireHash) {
                    Move-Item "$converter.new" $converter
                }
            } catch { Write-Log "Converter download failed. $_" }
        }
        if (-not (Test-Path $converter -PathType Leaf)) { Say '  Asset conversion is unavailable. Retry with plusemu-update -InstallManager.' 'Yellow' }
        elseif ($config -notmatch '(?m)^HAB_CONVERTER=') { $added += "HAB_CONVERTER=$($converter.Replace('\','/'))" }
    }
    if ($config -notmatch '(?m)^BROWSER_DATABASE_URL=') { $added += New-ManagerBrowser }
    if ($added.Count) { $config = $config.TrimEnd() + "`n" + ($added -join "`n") + "`n" }
    if ($config -cne $original) { Write-Utf8 "$Dir/.env" $config }
    foreach ($name in (Get-ManagerServices).Keys) { Grant-ManagerServiceControl $name }
    return $config -cne $original
}

function Install-ManagerService($Url) {
    $dir = Join-Path $StateDir 'manager'
    $login = Join-Path $StateDir 'manager-login.txt'
    $service = Get-CimInstance Win32_Service -Filter "Name='PlusManager'"
    $shawl = Join-Path $dir 'shawl.exe'
    if ($service -and (-not (Test-Path "$dir/.plusemu-installer") -or ($service.PathName -replace '"','') -notlike "$shawl *")) {
        throw 'A different PlusManager service already exists.'
    }
    if (-not $service -and (Get-NetTCPConnection -State Listen -LocalPort 8000 -ErrorAction SilentlyContinue)) {
        throw 'Port 8000 is in use. Manager needs it on 127.0.0.1.'
    }
    if (-not (Test-Path $dir)) {
        if (Test-Path $login) { throw "Existing Manager credentials found in $login. Restore the Manager folder first." }
        $stage = Join-Path $StateDir "manager-$([guid]::NewGuid())"
        New-Item -ItemType Directory -Path $stage | Out-Null
        try {
            Initialize-Manager $stage $Url
            Move-Item $stage $dir
        } finally {
            if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
        }
    }
    foreach ($file in '.plusemu-installer','.env','plus-manager.exe','shawl.exe','storage/app/manager.sqlite') {
        if (-not (Test-Path "$dir/$file" -PathType Leaf)) { throw "Check $dir. Missing $file. Existing files were kept." }
    }
    if (Test-Path "$dir/first-login.txt") { Move-Item "$dir/first-login.txt" $login }
    if (-not $service) {
        Run $shawl add --name PlusManager --cwd $dir --log-dir "$dir\storage\logs" '--' "$dir\plus-manager.exe" serve --host 127.0.0.1 --port 8000
    }
    try { Run sc.exe config PlusManager obj= 'NT SERVICE\PlusManager' start= auto depend= MariaDB }
    catch {
        if (-not $service) { Run sc.exe delete PlusManager }
        throw
    }
    $changed = Set-ManagerAccess $dir
    Grant-ManagerAccess $dir
    Sync-ManagerR2
    if ($changed -and $service.State -eq 'Running') { Stop-Manager $dir }
    Start-Manager $dir
}

function Grant-ManagerAccess($Dir) {
    $identity = 'NT SERVICE\PlusManager'
    Run icacls.exe $Dir /grant:r "${identity}:(OI)(CI)RX" /Q
    Run icacls.exe "$Dir\storage" /grant:r "${identity}:(OI)(CI)M" /Q
    foreach ($folder in 'hotel-files','client') {
        Run icacls.exe (Join-Path $HotelRoot $folder) /grant:r "${identity}:(OI)(CI)RX" /Q
    }
    foreach ($folder in 'hotel-files/assets/furniture','hotel-files/assets/figure','hotel-files/c_images/catalogue',
        'hotel-files/c_images/hof_furni','hotel-files/c_images/album1584','hotel-files/gamedata',
        'client/configuration','client/themes','client/plugins','emulator/manager','emulator/plugins') {
        $path = Join-Path $HotelRoot $folder
        if (-not (Test-Path $path)) { New-Item -ItemType Directory -Path $path -Force | Out-Null }
        if (-not (Test-LinkedFolder $path)) { Run icacls.exe $path /grant:r "${identity}:(OI)(CI)M" /Q }
    }
    foreach ($folder in Get-ManagerRoots "$Dir/.env") { Grant-AddedFolder $identity $folder }
    if (Test-LinkedFolder (Join-Path $HotelRoot 'emulator/manager')) { return }
    $link = Join-Path $HotelRoot 'emulator/Config/figuredata.xml'
    $figure = Join-Path $HotelRoot 'emulator/manager/figuredata.xml'
    if ((Get-Item $figure -Force -ErrorAction SilentlyContinue).LinkType) { throw "Check the linked Manager file $figure." }
    if ((Test-Path $link -PathType Leaf) -and -not (Get-Item $link -Force).LinkType) {
        Copy-Item $link $figure -Force
        Remove-Item $link -Force
    }
    if ((Test-Path $figure -PathType Leaf) -and -not (Test-Path $link)) {
        try { New-Item -ItemType SymbolicLink -Path $link -Target $figure -ErrorAction Stop | Out-Null }
        catch { Copy-Item $figure $link -Force; throw }
    }
}

function Start-Manager($Dir) {
    if (Get-Service $ManagerHelper -ErrorAction SilentlyContinue) { Start-Service $ManagerHelper }
    Start-Service PlusManager
    for ($i = 0; $i -lt 30; $i++) {
        if (Test-PortAnswers 8000) { break }
        Start-Sleep 1
    }
    $listener = Get-NetTCPConnection -State Listen -LocalPort 8000 -ErrorAction SilentlyContinue
    if (@($listener).Count -ne 1 -or $listener.LocalAddress -ne '127.0.0.1' -or
        (Get-Process -Id $listener.OwningProcess).Path -ne "$Dir\plus-manager.exe") {
        throw "Manager did not start on 127.0.0.1:8000. See $Dir\storage\logs."
    }
}

function Stop-Manager($Dir) {
    Stop-Service PlusManager
    if (Get-Service $ManagerHelper -ErrorAction SilentlyContinue) { Stop-Service $ManagerHelper }
    for ($i = 0; $i -lt 30; $i++) {
        if (-not (Get-Process plus-manager -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq "$Dir\plus-manager.exe" })) { return }
        Start-Sleep 1
    }
    throw 'Plus Manager did not stop. Nothing was changed.'
}

# Puts in the new version and brings the old one back if anything fails.
function Update-ManagerFiles($Current, $Latest) {
    $dir = Join-Path $StateDir 'manager'
    $previous = "$dir.previous"
    $stage = Join-Path $StateDir "manager-$([guid]::NewGuid())"
    $stopped = $false
    $swapped = $false
    New-Item -ItemType Directory -Path $stage | Out-Null
    try {
        Step "Downloading Plus Manager $Latest"
        Expand-ManagerPackage $Latest $stage
        Ok "Downloaded Plus Manager $Latest."

        Step "Installing Plus Manager $Latest"
        Say '      Plus Manager is offline for a moment. The hotel keeps running.'
        if (Test-Path $previous) { Remove-Item $previous -Recurse -Force }
        $stopped = $true
        Stop-Manager $dir
        Copy-Item $dir $previous -Recurse -Force
        $swapped = $true
        foreach ($item in Get-ChildItem $stage -Force | Where-Object { $_.Name -ne 'storage' }) {
            $target = Join-Path $dir $item.Name
            if (Test-Path $target) { Remove-Item $target -Recurse -Force }
            Move-Item $item.FullName $target
        }
        New-Item -ItemType Directory -Force -Path "$dir/storage/app","$dir/storage/logs" | Out-Null
        Ok 'Kept your settings, accounts and uploads.'
        Say '      Updating the Manager database.'
        Push-Location $dir
        try { Run "$dir\plus-manager.exe" migrate --force }
        finally { Pop-Location }
        $null = Set-ManagerAccess $dir
        Write-Utf8 "$dir/.plusemu-installer" $Latest
        Grant-ManagerAccess $dir
        Ok 'Updated the Manager database and hotel access.'

        Step "Starting Plus Manager $Latest"
        Start-Manager $dir
        Ok "Plus Manager $Latest is running."
        Remove-Item $previous -Recurse -Force
    } catch {
        $failure = $_
        if ($stopped) {
            Say ''
            Say "  Putting back Plus Manager $(if ($Current) { $Current } else { 'as it was' })." 'Yellow'
            try {
                Stop-Service PlusManager -ErrorAction SilentlyContinue
                Stop-Service $ManagerHelper -ErrorAction SilentlyContinue
                if ($swapped) {
                    Remove-Item $dir -Recurse -Force
                    Move-Item $previous $dir
                    Grant-ManagerAccess $dir
                }
                if ((Get-Service $ManagerHelper -ErrorAction SilentlyContinue) -and -not (Test-ManagerHelperVersion $dir)) {
                    Run sc.exe delete $ManagerHelper
                }
                Start-Manager $dir
                Say '  Plus Manager runs as before. Your accounts and settings are unchanged.' 'Green'
            } catch {
                Say "  The old Plus Manager did not start: $_ A copy of the old files may be in $previous." 'Red'
            }
        }
        throw $failure
    } finally {
        if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
    }
}

function Invoke-UpdateManager {
    Assert-Administrator
    if (-not (Test-Path $StateFile) -or -not (Test-Path "$HotelRoot/emulator/Plus Emulator.exe")) {
        throw 'No hotel from the PlusEMU installer was found. Install one first.'
    }
    try { $lock = [IO.File]::Open($LockFile, 'OpenOrCreate', 'ReadWrite', 'None') }
    catch { throw 'An update or a backup is running. Try again in a few minutes.' }
    try {
        Assert-FinishedUpdate
        $script:Log = $UpdateLog
        $script:state = Get-Content $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json
        $dir = Join-Path $StateDir 'manager'
        $script:TotalSteps = 4
        $script:Step = 0
        Step 'Checking for a new Plus Manager'
        if (-not (Test-Path $dir)) { throw 'Plus Manager is not installed on this server. Add it with: plusemu-update -InstallManager' }
        foreach ($file in '.plusemu-installer','.env','plus-manager.exe','shawl.exe') {
            if (-not (Test-Path "$dir/$file" -PathType Leaf)) { throw "Check $dir. Missing $file. Nothing was changed." }
        }
        if (-not (Get-CimInstance Win32_Service -Filter "Name='PlusManager'")) {
            throw 'The Plus Manager setup did not finish. Finish it with: plusemu-update -InstallManager'
        }
        $current = Get-ManagerVersion $dir
        $latest = Get-LatestManager
        if (-not $latest) { throw 'Could not find the newest Plus Manager release. Check the internet connection and try again.' }
        $url = if ((Get-Content "$dir/.env" -Raw) -match '(?m)^APP_URL="?([^"\r\n]+)') { "$($Matches[1])/login" } else { 'http://127.0.0.1:8000/login' }
        if ($current -eq $latest) {
            Grant-ManagerAccess $dir
            if ((Set-ManagerAccess $dir) -and (Get-CimInstance Win32_Service -Filter "Name='PlusManager'").State -eq 'Running') {
                Stop-Manager $dir
                Start-Manager $dir
            }
            Say ''
            Say "Plus Manager $current is already the newest version." 'Green'
            Say "  Sign in at $url"
            return
        }
        Ok "New version found: $(if ($current) { $current } else { 'your version' }) -> $latest"
        Update-ManagerFiles $current $latest
        Say ''
        Say "Plus Manager is updated to $latest." 'Green'
        Say "  Sign in at $url"
    } finally { $lock.Dispose() }
}

# One line for the hotel update overview, when the installer manages Plus Manager.
function Show-ManagerUpdate {
    $dir = Join-Path $StateDir 'manager'
    if (-not (Test-Path "$dir/.plusemu-installer")) { return }
    $latest = Get-LatestManager
    if (-not $latest) { return }
    $current = Get-ManagerVersion $dir
    if ($current -eq $latest) { Say "  Plus Manager:       $current (up to date)" }
    else { Say "  Plus Manager:       $(if ($current) { $current } else { 'older version' }) -> $latest (install with: plusemu-update -UpdateManager)" }
}

function Install-Manager {
    Step 'Setting up Plus Manager'
    $url = if ($state.Local) { 'http://127.0.0.1:8000' } else { "https://manager.$($state.Domain)" }
    try {
        Install-ManagerService $url
        Say "  First Manager login: Get-Content '$StateDir\manager-login.txt' in Administrator PowerShell. Keep it private."
        if (-not $state.Local) {
            if ($WsHost -eq "manager.$($state.Domain)") { throw 'The game already uses the Manager address.' }
            Set-ManagerSite
            if ($env:PLUSEMU_CLOUDFLARE_TOKEN) {
                $script:CloudflareToken = ConvertTo-SecureString $env:PLUSEMU_CLOUDFLARE_TOKEN -AsPlainText -Force
            }
            if (-not $script:CloudflareToken -and (Get-Setting 'PLUSEMU_YES' '0') -ne '1') {
                $script:CloudflareToken = Read-Secret 'Paste the Cloudflare token for Manager DNS, or press Enter if the proxied record already exists'
            }
            if ($script:CloudflareToken -and $script:CloudflareToken.Length) { Set-ManagerDns }
        }
        Confirm-ManagerLogin $url
        $script:ManagerLoginUrl = "$url/login"
        Ok "Plus Manager: $script:ManagerLoginUrl"
    } finally {
        $script:CloudflareToken = $null
        Remove-Item Env:PLUSEMU_CLOUDFLARE_TOKEN -ErrorAction SilentlyContinue
    }
}

function Invoke-InstallManager {
    Assert-Administrator
    if (-not (Test-Path $StateFile) -or -not (Test-Path "$HotelRoot/emulator/Plus Emulator.exe")) {
        throw 'No hotel from the PlusEMU installer was found. Install one first.'
    }
    try { $lock = [IO.File]::Open($LockFile, 'OpenOrCreate', 'ReadWrite', 'None') }
    catch { throw 'An update or a backup is running. Try again in a few minutes.' }
    try {
        Assert-FinishedUpdate
        $script:state = Get-Content $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json
        Get-Derived
        $state | Add-Member NoteProperty Manager $true -Force
        Save-State
        $script:Step = 0
        $script:TotalSteps = 1
        Install-Manager
    } finally { $lock.Dispose() }
}

function Invoke-InstallCamera {
    Assert-Administrator
    $emulator = Join-Path $HotelRoot 'emulator'
    if (-not (Test-Path $StateFile) -or -not (Test-Path (Join-Path $emulator 'Plus Emulator.exe'))) {
        throw 'No hotel from the PlusEMU installer was found on this server. Install one first.'
    }
    if (-not (Test-Path (Join-Path (Join-Path $emulator 'CameraRenderer') 'server.mjs'))) {
        throw 'Your PlusEMU version has no camera yet. Update it with: plusemu-update. The update sets up the camera too.'
    }
    New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
    try { $lock = [IO.File]::Open($LockFile, 'OpenOrCreate', 'ReadWrite', 'None') }
    catch { throw 'An update or a backup is running. Try again in a few minutes.' }
    try {
        Assert-FinishedUpdate
        $script:state = Get-Content $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json
        $script:TotalSteps = 2
        $script:Step = 0
        Step 'Setting up the camera'
        $config = Join-Path (Join-Path $emulator 'Config') 'config.json'
        $json = Get-Content $config -Raw -Encoding UTF8 | ConvertFrom-Json
        $before = $json | ConvertTo-Json -Depth 20
        Set-CameraSettings $json
        if (($json | ConvertTo-Json -Depth 20) -ne $before) {
            Write-Utf8 $config ($json | ConvertTo-Json -Depth 20)
            # The emulator reads its camera password when it starts.
            Restart-Service PlusEMU
            if (-not (Wait-Emulator)) { throw "The emulator didn't start. See $(Join-Path (Join-Path $emulator 'service') 'shawl_for_PlusEMU_rCURRENT.log')" }
            Ok 'The emulator restarted with the camera settings (players were disconnected)'
        }
        Install-CameraService
        Ok 'The camera service is running (service: PlusEMUCamera)'
        Step 'Serving the photos'
        Set-CameraWebsite
        Ok 'IIS serves the photos at /camera/'
        Say ''
        Say 'Players can take photos now. They may need to reload the hotel page.' 'Green'
        Say ''
    } finally {
        $lock.Dispose()
    }
}

function Install-Hotel($SetupToken = (Read-SetupToken)) {
    Get-InstallerFiles
    $first = -not (Test-Path $StateFile)
    if (Test-Path (Get-RecordFile)) {
        $script:state = Get-Content $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json
        Read-Versions
        Complete-EarlierUpdate
    }
    Read-Answers
    if ($state.Local) {
        $script:TotalSteps = 12
        # A first run that stops here keeps no settings, so this PC can still get a server install.
        try { Assert-FreePorts }
        catch {
            if ($first) { Remove-Item $StateFile -ErrorAction SilentlyContinue }
            throw
        }
    }
    if (-not $first) {
        $state | Add-Member NoteProperty Manager (Resolve-Manager) -Force
        Save-State
    }
    if ($state.Air) { $script:TotalSteps += 2 }
    if (Test-RustBackend) { $script:TotalSteps += 1 }
    if ($state.Manager) { $script:TotalSteps += 1 }
    Say "  Admin and database passwords are saved in $StateFile. Retrieve them in Administrator PowerShell: Get-Content $StateFile"
    Resume-Activity
    Get-EmulatorRelease
    Get-Derived
    Install-WebServer
    Install-Toolchains
    Install-Database
    Get-Releases
    Initialize-HotelDatabase
    Get-HotelFiles
    if ($state.Air) { Initialize-AirClient }
    Start-Emulator
    Write-ClientConfig
    Install-ClientThemes (Join-Path $HotelRoot 'client-themes') (Join-Path $HotelRoot 'client')
    Install-Camera
    Install-Cms
    if (Test-RustBackend) { Install-RustWebsite }
    # A rerun without a chosen language keeps the website language that the owner set.
    if ($Language -or (Get-Setting 'PLUSEMU_LANGUAGE' '')) { Set-LanguageWebsite }
    Set-HotelLanguage -Restart
    Set-IisSite
    $offerR2 = (Get-Setting 'PLUSEMU_YES' '0') -ne '1' -and -not (Test-Path $BackupScript) -and -not (Test-Path (Join-Path $StateDir 'r2.conf'))
    Protect-Server
    Write-Guide
    Write-UpdateCommand
    if ($state.Local) {
        Open-SetupGuide
        if ($offerR2) {
            try { Select-BackupDestination -Token $SetupToken }
            catch { Say "  R2 setup failed. Backups stay local. Run plusemu-update -SetupBackups to try again. $_" 'Yellow' }
        }
    } else { Connect-Cloudflare -OfferR2:$offerR2 -Token $SetupToken }
    if ($state.Manager) {
        try { Install-Manager }
        catch { Say "  Manager setup did not finish. $_ Retry with plusemu-update -InstallManager." 'Yellow' }
    }
    if ($state.Air) { Complete-AirClient }
    Protect-HotelFolders
    Complete-Install
}

try {
    if ($SetupBackups) {
        Invoke-Update -SetupBackups
    } elseif ($InstallManager -or $UpdateManager) {
        if ($UpdateManager) { Invoke-UpdateManager } else { Invoke-InstallManager }
    } elseif ($InstallCamera) {
        Invoke-InstallCamera
    } elseif ($Update -and $WithAir) {
        Invoke-InstallAir
    } elseif ($Update -and $Themes) {
        Invoke-SetClientThemes
    } elseif ($Update -and $Language) {
        Invoke-SetLanguage
    } elseif ($Update) {
        Invoke-Update -Check:$Check -Yes:$Yes -Rollback:$Rollback -Assets:$Assets -Rust:$Rust -WebsiteTheme $WebsiteTheme
    } else {
        $setupToken = Read-SetupToken
        Test-Prerequisites
        # Updates, backups and the health check wait for the installer.
        try { $script:InstallLock = [IO.File]::Open($LockFile, 'OpenOrCreate', 'ReadWrite', 'None') }
        catch { throw 'An update or a backup is running. Try again in a few minutes.' }
        Install-Hotel -SetupToken $setupToken
    }
} catch {
    Write-Log "ERROR: $_`n$($_.ScriptStackTrace)"
    Write-Host ''
    Write-Host "Something went wrong: $_" -ForegroundColor Red
    if (Test-Path $script:Log) {
        Write-Host '  The last lines of the log:'
        Get-Content $script:Log -Tail 15 | ForEach-Object { Write-Host "    $_" }
    }
    Write-Host ''
    Write-Host "  Full log: $script:Log"
    if ($UpdateManager) {
        Write-Host '  Fix the problem and run plusemu-update -UpdateManager again.'
        throw
    } elseif ($InstallManager) {
        Write-Host '  Fix the problem and run plusemu-update -InstallManager again.'
        throw
    } elseif ($Update) {
        Write-Host '  Fix the problem (or ask for help on DevBest with the log), then run plusemu-update again.'
        throw
    } else {
        if (Test-Path $StateFile) { Write-Host "  Saved passwords: Get-Content $StateFile (Administrator PowerShell; keep this file private)." }
        Write-Host '  Fix the problem (or ask for help on DevBest with the log), then run the installer again.'
        Write-Host '  It continues where it stopped.'
    }
} finally {
    Stop-Activity
    $script:CloudflareToken = $null
    $setupToken = $null
    if ($script:InstallLock) { $script:InstallLock.Dispose() }
    # irm | iex runs in the owner's own window, which keeps the PC's own Node.js afterwards.
    if ($script:LocalNode) { $env:Path = $env:Path.Replace("$script:LocalNode;", ''); $script:LocalNode = $null }
    foreach ($name in 'MYSQL_PWD', 'ATOM_ADMIN_PASSWORD', 'ADMIN_PASSWORD') { Remove-Item "Env:\$name" -ErrorAction SilentlyContinue }
    $ErrorActionPreference = $SessionPreferences.ErrorAction
    $ProgressPreference = $SessionPreferences.Progress
    # irm | iex runs in the owner's own window: leave the normal Write-Host there.
    Remove-Item Function:\Write-Host -ErrorAction SilentlyContinue
}
