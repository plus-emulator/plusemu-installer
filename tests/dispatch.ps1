$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$tokens = $null; $parseErrors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile("$root/install.ps1", [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw ($parseErrors | Out-String) }

# Use the installer's parameters and dispatch without touching Windows services or files.
$source = "$($ast.ParamBlock.Attributes.Extent.Text)`n$($ast.ParamBlock.Extent.Text)"
foreach ($statement in $ast.EndBlock.Statements) {
    if ($statement.Extent.Text -like '$InstallerRepo *') { break }
    $source += "`n" + $statement.Extent.Text
}
$entry = [scriptblock]::Create($source + "`n" + $ast.EndBlock.Statements[-1].Body.Extent.Text.Trim('{}'))
function Invoke-Update([switch]$Check, [switch]$Assets, [switch]$SetupBackups, [switch]$Rust, [switch]$Yes, [string]$WebsiteTheme) {
    if ($WebsiteTheme) { return "website theme $WebsiteTheme" }
    if ($SetupBackups) { return 'backups' }
    if ($Rust) { return 'rust' }
    if ($Check -and $Assets) { return 'check assets' }
    if ($Check) { return 'check' }
    return 'update'
}
function Invoke-InstallAir { 'air' }
function Invoke-InstallCamera { 'camera' }
function Invoke-SetLanguage { 'language' }
function Invoke-SetClientThemes { 'themes' }
function Invoke-InstallManager { 'install manager' }
function Invoke-UpdateManager { 'update manager' }
function Read-SetupToken { }
function Test-Prerequisites { throw 'installation started' }
function Assert-Rejected($Command) {
    try { & $Command | Out-Null }
    catch {
        if ("$_" -eq 'installation started') { throw "Started installation for $Command" }
        return
    }
    throw "Accepted conflicting options in $Command"
}

foreach ($option in 'Rollback','Rust','InstallCamera','WithAir','Themes','Language','WebsiteTheme','InstallManager','UpdateManager','SetupBackups') {
    $action = @{ $option = switch ($option) { 'Language' { 'nl' } 'WebsiteTheme' { 'official' } default { $true } } }
    Assert-Rejected { & $entry -Update -Check @action }
    Assert-Rejected { & $entry -Update -Assets @action }
}
Assert-Rejected { & $entry -Update -Language de -Themes }
Assert-Rejected { & $entry -Update -WebsiteTheme }
Assert-Rejected { & $entry -Update -WebsiteTheme '' }
Assert-Rejected { & $entry -Update -WebsiteTheme habbo }
Assert-Rejected { & $entry -Update -WebsiteTheme official -Themes }
Assert-Rejected { & $entry -WebsiteTheme official }
Assert-Rejected { & $entry -Update -Rust -Rollback -Yes }
Assert-Rejected { & $entry -Update -WithAir -Unknown }
Assert-Rejected { & $entry -Update -Local }
Assert-Rejected { & $entry -InstallCamera -Local }
Assert-Rejected { & $entry -Check }
Assert-Rejected { & $entry -Rollback }
Assert-Rejected { & $entry -Themes }
Assert-Rejected { & $entry -Assets }
if ((& $entry -Update -Check -Assets -Yes) -ne 'check assets') { throw 'Asset check failed' }
if ((& $entry -Update -WithAssets -Check) -ne 'check') { throw 'Legacy asset switch failed' }
if ((& $entry -Update -Rust -Yes) -ne 'rust') { throw 'Rust switch failed' }
if ((& $entry -Update -WebsiteTheme official -Yes) -ne 'website theme official') { throw 'Website theme change failed' }
# Options written as on Linux, passed on by the update command as plain text.
function Invoke-Entry { & $entry -Update @args }
if ((Invoke-Entry --website-theme official) -ne 'website theme official') { throw 'The Linux form of -WebsiteTheme failed' }
if ((Invoke-Entry --website-theme=dusk -Yes) -ne 'website theme dusk') { throw 'The Linux form of -WebsiteTheme with = failed' }
if ((Invoke-Entry --language nl) -ne 'language') { throw 'The Linux form of -Language failed' }
if ((Invoke-Entry --check --assets) -ne 'check assets') { throw 'The Linux form of the switches failed' }
if ((Invoke-Entry -WebsiteTheme atom) -ne 'website theme atom') { throw 'The update command did not pass -WebsiteTheme on' }
Assert-Rejected { Invoke-Entry --website-theme }
Assert-Rejected { Invoke-Entry --website-theme habbo }
Assert-Rejected { Invoke-Entry --website-theme official --themes }
Assert-Rejected { Invoke-Entry --check=yes }
foreach ($unknown in '--unknown', 'official', '-Unknown') {
    $message = try { Invoke-Entry $unknown | Out-Null; 'accepted' } catch { "$_" }
    if ($message -notlike "Unknown option: $unknown*") { throw "Wrong message for $unknown`: $message" }
}
if ((& $entry -InstallCamera) -ne 'camera') { throw 'Camera setup failed' }
if ((& $entry -Update -InstallManager) -ne 'install manager') { throw 'Manager setup failed' }
if ((& $entry -Update -Language nl) -ne 'language') { throw 'Language change failed' }
try { & $entry -Local -Rust -WithAir -Language nl }
catch { if ("$_" -ne 'installation started') { throw } }
Write-Host 'Installer command checks passed.'
