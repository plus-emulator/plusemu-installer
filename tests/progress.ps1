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

$script:Log = [IO.Path]::GetTempFileName()
try {
    $script:Step = 0
    $script:TotalSteps = 4
    $output = foreach ($action in 'Download','Install','Start','Check') { Step $action 6>&1 }
    $shown = $output | Out-String
    foreach ($bar in '[#####---------------] [1/4]', '[##########----------] [2/4]', '[####################] [4/4]') {
        if (-not $shown.Contains($bar)) { throw "Missing $bar in $shown" }
    }
    if (-not (Get-Content $script:Log -Raw).Contains('[4/4] Check')) { throw 'Missing step in log' }
} finally {
    Stop-Activity
    Remove-Item $script:Log
}
Write-Host 'Step progress passed.'
