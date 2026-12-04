# Pick and build the website themes against fake npm and database commands, and check which builds run.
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
try {
    $script:Log = Join-Path $testDir 'install.log'
    $script:Calls = [Collections.Generic.List[string]]::new()
    $script:FailTheme = ''
    function Run { $script:Calls.Add("$args"); if ("$args" -like "*build:$script:FailTheme") { throw "build:$script:FailTheme failed" } }
    function Write-Host { }

    $cms = Join-Path $testDir 'cms'
    foreach ($theme in 'atom', 'dusk', 'official', 'custom') { New-Item -ItemType Directory -Force (Join-Path (Join-Path (Join-Path $cms 'resources') 'themes') $theme) | Out-Null }
    Set-Content (Join-Path $cms 'package.json') '{"scripts": {"build:atom": "x", "build:dusk": "x", "build:official": "x"}}'
    Push-Location $cms
    try {
        # Every theme with a build script gets built, so any of them can be switched on in housekeeping.
        # The active theme comes last: older websites share one build folder, and the last build wins it.
        $script:Calls.Clear(); Build-WebsiteThemes 'official'
        Assert ("$script:Calls" -eq 'npm.cmd run build:atom npm.cmd run build:dusk npm.cmd run build:official') "unexpected builds: $script:Calls"
        $script:Calls.Clear(); Build-WebsiteThemes 'atom'
        Assert ("$script:Calls" -eq 'npm.cmd run build:dusk npm.cmd run build:official npm.cmd run build:atom') "unexpected builds: $script:Calls"

        # A theme that fails to build only warns, so the active theme still gets built.
        $script:Calls.Clear(); $script:FailTheme = 'official'; Build-WebsiteThemes 'dusk'
        Assert ("$script:Calls" -eq 'npm.cmd run build:atom npm.cmd run build:official npm.cmd run build:dusk') "unexpected builds: $script:Calls"
        Assert ((Get-Content $script:Log -Raw) -match 'official') 'expected a warning about the official theme'

        # The active theme must build, or the website cannot show its pages.
        $script:FailTheme = 'dusk'; $stopped = $false
        try { Build-WebsiteThemes 'dusk' } catch { $stopped = $true }
        Assert $stopped 'expected a failed active theme to stop the installer'
    } finally { Pop-Location }

    # The installer asks for the theme by number or name. Enter keeps dusk.
    $script:Answers = [Collections.Generic.Queue[string]]::new()
    function Ask { if ($script:Answers.Count) { $answer = $script:Answers.Dequeue() } else { $answer = '' }; if ($answer) { return $answer } return $args[1] }
    function Pick { $script:Answers.Clear(); foreach ($answer in $args) { $script:Answers.Enqueue($answer) }; return Select-Theme }
    Assert ((Pick '1') -eq 'atom') '1 should pick atom'
    Assert ((Pick '2') -eq 'dusk') '2 should pick dusk'
    Assert ((Pick '3') -eq 'official') '3 should pick official'
    Assert ((Pick 'Official') -eq 'official') 'a theme name should pick that theme'
    Assert ((Pick '') -eq 'dusk') 'Enter should keep dusk'
    Assert ((Pick '7' '3') -eq 'official') 'an unknown answer should ask again'
    $env:PLUSEMU_THEME = '3'
    try {
        Assert ((Pick '1') -eq 'official') 'PLUSEMU_THEME should answer the question'
        $env:PLUSEMU_THEME = 'purple'; $stopped = $false
        try { Pick '1' | Out-Null } catch { $stopped = $true }
        Assert $stopped 'an unknown PLUSEMU_THEME should stop the installer'
    } finally { Remove-Item Env:\PLUSEMU_THEME }

    # A new website gets the chosen theme. A finished one keeps the theme its owner chose in housekeeping.
    # Before the first `atom:install`, the database has no Atom tables, and reading one fails like MariaDB does.
    $script:Tables = '0'; $script:Done = '0'
    function Sql([string]$Query) {
        if ($Query -like '*information_schema*') { return $script:Tables }
        if ($script:Tables -ne '1') { throw "Table 'plus.website_installation' doesn't exist" }
        return $script:Done
    }
    $script:state = [pscustomobject]@{ Theme = 'official' }
    Assert ((Get-AtomThemeOption) -eq '--theme=official') 'a new database without Atom tables should get the chosen theme'
    $script:Tables = '1'
    Assert ((Get-AtomThemeOption) -eq '--theme=official') 'a new website should get the chosen theme'
    $script:state = [pscustomobject]@{ }
    Assert ((Get-AtomThemeOption) -eq '--theme=dusk') 'a new website without a choice should start on dusk'
    $script:Done = '1'; $script:state = [pscustomobject]@{ Theme = 'official' }
    Assert (-not (Get-AtomThemeOption)) 'a finished website should keep its theme'

    Write-Output 'themes: ok'
} finally {
    Remove-Item -Recurse -Force $testDir
}
