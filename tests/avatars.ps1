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

$HotelRoot = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$state = @{ Domain = 'hotel.example'; Backend = 'rust' }
$renderer = Join-Path $HotelRoot 'emulator/CameraRenderer'
$camera = Join-Path $HotelRoot 'camera-service/camera.env'
$cms = Join-Path $HotelRoot 'cms/.env'
$rust = Join-Path $HotelRoot 'atom-rust/.env'
$official = 'https://www.habbo.com/habbo-imaging/avatarimage?figure='
$script:imager = $official
$script:rules = @{}
$script:calls = @()
function Run { $script:calls += "$args" }
function Get-Service { return $null }
function Start-Service { }
function Invoke-WebRequest { }
function Get-NodeExe { return (Join-Path $HotelRoot 'node.exe') }
function Import-Module { }
function Get-WebVirtualDirectory { return 'camera' }
function Get-WebConfiguration($PSPath, $Filter) { return $script:rules[$Filter] }
function Clear-WebConfiguration($PSPath, $Filter) { $script:rules.Remove($Filter) }
function Add-WebConfigurationProperty($PSPath, $Filter, $Name, $Value, $AtIndex) {
    if ($Filter -like '*/globalRules') {
        Assert ("$AtIndex" -eq '0') 'The avatar rule must precede the Nuxt catch-all.'
        $script:rules["$Filter/rule[@name='$($Value.name)']"] = $Value
    } else { $script:rules[$Value.input] = $Value.pattern }
}
function Set-WebConfigurationProperty($PSPath, $Filter, $Name, $Value) { $script:rules["$(Split-Path $Filter -Leaf)/$Name"] = $Value }
function Sql($Query, $Database) {
    Assert ($Database -eq 'plus' -and $Query.Contains('avatar_imager')) "Unexpected query $Query"
    if ($Query -match '^SELECT') { return $script:imager }
    if ($Query -match "SET value = '([^']+)'") { $script:imager = $Matches[1] } else { throw $Query }
}
try {
    foreach ($dir in 'emulator/service', 'emulator/Config', 'emulator/CameraRenderer', 'cms/app/Http/Controllers/Api', 'cms/bootstrap/cache', 'atom-rust') {
        New-Item -ItemType Directory -Force -Path (Join-Path $HotelRoot $dir) | Out-Null
    }
    Set-Content (Join-Path $HotelRoot 'emulator/service/shawl.exe') 'shawl'
    Set-Content (Join-Path $HotelRoot 'emulator/Config/config.json') '{"Camera":{"Bearer":"0123456789abcdef0123456789abcdef"}}'
    Set-Content (Join-Path $renderer 'server.mjs') 'server'
    Set-Content (Join-Path $HotelRoot 'cms/bootstrap/cache/config.php') 'cache'
    Set-Content $cms, $rust 'AVATAR_IMAGER_SECRET='
    Install-CameraService
    Set-CameraWebsite
    Assert (-not (Get-EnvValue $camera AVATAR_IMAGER_SECRET)) 'Old cameras cannot draw avatars.'
    Set-Content (Join-Path $renderer 'avatar.mjs') 'avatar'
    Install-CameraService
    Set-CameraWebsite
    $secret = Get-EnvValue $camera AVATAR_IMAGER_SECRET
    Assert ($secret.Length -eq 48) 'The camera has no avatar signing secret.'
    Assert ((Get-EnvValue $camera AVATAR_IMAGER_ROOT) -eq (Join-Path $HotelRoot 'avatars')) 'Wrong cache path.'
    Assert ($script:imager -eq $official) 'A site that cannot sign URLs must use the official imager.'

    Set-Content (Join-Path $HotelRoot 'cms/app/Http/Controllers/Api/AvatarImageController.php') 'controller'
    Set-CameraWebsite
    foreach ($file in $cms, $rust) { Assert ((Get-EnvValue $file AVATAR_IMAGER_SECRET) -ceq $secret) 'Signing secrets differ.' }
    Assert ($script:imager -eq 'https://hotel.example/api/avatar-image?figure=') 'Website still uses the external imager.'
    Assert ($script:calls -match 'artisan config:cache') 'PHP still has its old settings.'
    Assert ($script:rules['action/url'] -eq 'http://127.0.0.1:3921/{R:0}') 'No camera proxy.'
    $pattern = $script:rules['match/url']
    Assert ('avatars/v1/hr-100-61/abcdef0123456789.m-m-full-2-2-std-none-nrm-0-0-0-still.png' -cmatch $pattern) 'No signed image route.'
    Assert ('render' -notmatch $pattern -and 'avatars/../render' -notmatch $pattern) 'The proxy exposes other camera routes.'
    Assert ('hotel.example' -match $script:rules['{HTTP_HOST}'] -and 'other.example' -notmatch $script:rules['{HTTP_HOST}']) 'Wrong IIS host.'

    $script:calls = @()
    Install-CameraService
    Set-CameraWebsite
    Assert ((Get-EnvValue $camera AVATAR_IMAGER_SECRET) -ceq $secret) 'The secret changed on a rerun.'
    Assert (-not ($script:calls -match 'artisan')) 'Unchanged settings invalidated the cache.'
    $script:imager = 'https://custom.example/?figure='
    Set-CameraWebsite
    Assert ($script:imager -eq 'https://custom.example/?figure=') 'The owner lost a custom imager.'
    $script:imager = 'https://hotel.example/api/avatar-image?figure='
    Remove-Item (Join-Path $renderer 'avatar.mjs')
    Install-CameraService
    Set-CameraWebsite
    Assert ($script:imager -eq $official) 'A downgrade left broken image URLs.'
    foreach ($file in $cms, $rust) { Assert (-not (Get-EnvValue $file AVATAR_IMAGER_SECRET)) 'A downgrade left signing enabled.' }
    function New-ScheduledTaskAction { }
    function New-ScheduledTaskTrigger { }
    function Register-ScheduledTask { }
    function Ok { }
    $CleanupScript = Join-Path $HotelRoot 'cleanup.ps1'
    Set-LogCleanup
    $cache = Join-Path $HotelRoot 'avatars/v1/hr-100-61'
    New-Item -ItemType Directory -Force $cache | Out-Null
    $old = New-Item -ItemType File (Join-Path $cache 'old.png')
    $old.LastAccessTime = (Get-Date).AddDays(-62)
    $new = New-Item -ItemType File (Join-Path $cache 'new.png')
    & $CleanupScript
    Assert (-not (Test-Path $old.FullName) -and (Test-Path $new.FullName)) 'Daily cleanup must remove only unused avatar images.'
    Write-Host 'PowerShell avatar checks passed'
} finally {
    Remove-Item $HotelRoot -Recurse -Force -ErrorAction SilentlyContinue
}
