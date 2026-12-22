# Set up IIS against fake IIS, certificate and firewall commands, and check what the hotel site gets.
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
    $HotelRoot = Join-Path $testDir 'hotel'
    $PhpDir = Join-Path $testDir 'php'
    $Downloads = Join-Path $testDir 'downloads'
    $script:Log = Join-Path $testDir 'install.log'
    $script:Step = 0; $script:TotalSteps = 12

    # IIS keeps what the installer writes as "filter|name|value" lines; the other commands are recorded.
    function Reset-Iis {
        $script:Config = [Collections.Generic.List[string]]::new()
        $script:Calls = [Collections.Generic.List[string]]::new()
        $script:Bindings = [Collections.Generic.List[object]]::new()
    }
    function Format-Value($Value) { if ($Value -is [hashtable]) { return (($Value.Keys | Sort-Object | ForEach-Object { "$_=$($Value[$_])" }) -join ';') } return "$Value" }
    function Set-WebConfigurationProperty($PSPath, $Filter, $Name, $Value, $Location) { $script:Config.Add("$(if ($Location) { "$Location>" })$Filter|$Name|$(Format-Value $Value)") }
    function Add-WebConfigurationProperty($PSPath, $Filter, $Name, $Value, $Location, $AtIndex) { $script:Config.Add("$Filter|$Name|$(Format-Value $Value)") }
    function Add-WebConfiguration($PSPath, $Filter, $Value) { $script:Config.Add("$Filter||$(Format-Value $Value)") }
    function Get-WebConfiguration { return $null }
    function Clear-WebConfiguration { }
    function Remove-WebConfigurationProperty { }
    function Import-Module { }
    function Get-Website($Name) { return $null }
    function Remove-Website($Name) { $script:Calls.Add("Remove-Website $Name") }
    function New-WebAppPool { }
    function Set-ItemProperty { }
    function New-Website($Name, $PhysicalPath, $ApplicationPool, $HostHeader, $Port, $IPAddress) {
        $script:Calls.Add("New-Website $Name")
        $address = if ($IPAddress) { $IPAddress } else { '*' }
        $script:Bindings.Add([pscustomobject]@{ protocol = 'http'; bindingInformation = "$($address):$($Port):$HostHeader" })
    }
    function Get-WebBinding($Name, $Protocol, $HostHeader, $Port) {
        $found = @($script:Bindings | Where-Object { (-not $Protocol -or $_.protocol -eq $Protocol) -and (-not $HostHeader -or $_.bindingInformation -like "*:$($Port):$HostHeader") })
        foreach ($binding in $found) { $binding | Add-Member -MemberType ScriptMethod -Name AddSslCertificate -Value { } -Force }
        return $found
    }
    function New-WebBinding($Name, $Protocol, $Port, $HostHeader, $SslFlags) { $script:Bindings.Add([pscustomobject]@{ protocol = $Protocol; bindingInformation = "*:$($Port):$HostHeader" }) }
    function New-ItemProperty($Path, $Name, $Value) { $script:Bindings.Add([pscustomobject]@{ protocol = $Value.protocol; bindingInformation = $Value.bindingInformation }) }
    function Get-ChildItem { return $null }
    function New-SelfSignedCertificate { $script:Calls.Add('New-SelfSignedCertificate'); return [pscustomobject]@{ Thumbprint = 'ABC' } }
    function Get-WebVirtualDirectory { return $null }
    function New-WebVirtualDirectory { }
    $script:Written = @{}
    function Write-Utf8($Path, $Text) { $script:Written[$Path] = $Text }
    function Run { $script:Calls.Add("$args") }
    $hotelPermissions = ${function:Set-HotelPermissions}
    function Set-HotelPermissions { }
    function cmd.exe { $script:Calls.Add("cmd.exe $args") }
    function Start-Website { }
    function Get-WebAppPoolState { return [pscustomobject]@{ Value = 'Started' } }
    function Restart-WebAppPool { }
    function Get-NetFirewallRule { return $null }
    function New-NetFirewallRule($Name) { $script:Calls.Add("New-NetFirewallRule $Name") }
    function Write-CloudflareCommand { $script:Calls.Add('Write-CloudflareCommand') }
    function Update-CloudflareFirewall { $script:Calls.Add('Update-CloudflareFirewall') }
    function Get-CimInstance($ClassName) { return [pscustomobject]@{ ProductType = $script:ProductType } }
    function Install-WindowsFeature($Name) { $script:Calls.Add("Install-WindowsFeature $($Name -join ',')"); return [pscustomobject]@{ Success = $true } }
    function Download { }
    function Install-Msi { }

    function Expect-Config($Line) { Assert ($script:Config -contains $Line) "Expected IIS setting: $Line`n$($script:Config -join "`n")" }
    $websocket = "system.webServer/rewrite/globalRules/rule[@name='PlusEMU websocket']"

    # A server: ARR adds X-Forwarded-For without a port, and the game connection gets the visitor's address from Cloudflare.
    Reset-Iis
    $script:ProductType = 3
    $script:state = [pscustomobject]@{ Domain = 'example.com'; WsUrl = 'wss://example.com/ws' }
    $WsHost = 'example.com'; $WsPath = 'ws'
    Install-WebServer *> $null
    Expect-Config 'system.webServer/proxy|enabled|True'
    Expect-Config 'system.webServer/proxy|xForwardedForHeaderName|X-Forwarded-For'
    Expect-Config 'system.webServer/proxy|includePortInXForwardedFor|False'
    # Atom Nuxt and atom-rust answer only for the hotel's own host name.
    Expect-Config 'system.webServer/proxy|preserveHostHeader|True'
    Set-IisSite *> $null
    # Built website files never change under the same name, so browsers keep them for a year; images and fonts for a day.
    Expect-Config 'Hotel/build>system.webServer/staticContent/clientCache|cacheControlMaxAge|365.00:00:00'
    Expect-Config 'Hotel/build>system.webServer/staticContent/clientCache|cacheControlCustom|public, immutable'
    Expect-Config 'Hotel/assets>system.webServer/staticContent/clientCache|cacheControlMaxAge|1.00:00:00'
    Assert (-not ($script:Config -match '^Hotel/assets>.*cacheControlCustom')) 'An empty custom cache header was set'
    Expect-Config 'system.webServer/rewrite/allowedServerVariables|.|name=HTTP_X_REAL_IP'
    Expect-Config "$websocket/serverVariables|.|name=HTTP_X_REAL_IP;value={HTTP_CF_CONNECTING_IP}"
    Expect-Config "$websocket/conditions|.|input={HTTP_ORIGIN};pattern=^https://example\.com$"
    Expect-Config "$websocket/action|url|http://127.0.0.1:2096/"
    # PHP keeps its temporary files there from the first Composer run on.
    $state = [pscustomobject]@{ Local = $true; HotelName = 'Hotel'; DbPassword = 'secret' }
    $temp = Get-PhpTemp
    Remove-Item $temp -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force -Path "$HotelRoot/cms" | Out-Null
    Set-Content "$HotelRoot/cms/.env" ''
    function Set-EnvValue { }
    function Get-HotelLanguage { return 'en' }
    $recordRun = ${function:Run}
    function Run { param($Exe, [Parameter(ValueFromRemainingArguments = $true)][string[]]$Arguments) throw "RUN $(Test-Path $temp)" }
    try { Install-Cms *> $null } catch { $first = $_.Exception.Message } finally { Pop-Location; Set-Item function:Run $recordRun }
    Assert ($first -eq 'RUN True') "Composer ran before the PHP temporary folder existed: $first"
    # PHP keeps uploads in a folder the site may list. IIS sites cannot list C:\Windows\Temp, so uploads had no path.
    $uploads = "$HotelRoot\cms\storage\framework\php-temp"
    Assert (Test-Path $uploads) 'The PHP temporary folder is missing'
    New-Item -ItemType Directory -Force -Path $PhpDir | Out-Null
    Set-Content "$PhpDir\php.ini-production" ";extension=curl`r`n;extension_dir = `"ext`"`r`n"
    Write-PhpIni
    $ini = Get-Content "$PhpDir\php.ini" -Raw
    Assert ($ini -match [regex]::Escape("upload_tmp_dir = `"$uploads`"")) "php.ini has no upload folder:`n$ini"
    Assert ($ini -match [regex]::Escape("sys_temp_dir = `"$uploads`"")) "php.ini has no temporary folder:`n$ini"
    # Browsers check every client file outside the hashed bundles on each load, plugins and themes included.
    $clientWeb = [xml]$script:Written["$HotelRoot\client\web.config"]
    Assert ($clientWeb.configuration.'system.webServer'.staticContent.clientCache.cacheControlMode -eq 'DisableCache') 'The client files are cached'
    $cached = @($clientWeb.configuration.location | ForEach-Object { $_.path })
    Assert (($cached -join ',') -eq 'assets,src/assets') "Client folders with a long cache: $($cached -join ', ')"

    # A local install removes IIS's own welcome site, which answers on every address. A site the owner changed stays.
    $script:state = [pscustomobject]@{ Domain = 'localhost'; WsUrl = 'ws://localhost/ws'; Local = $true }
    $WsHost = 'localhost'; $WsPath = 'ws'
    $script:DefaultSite = [pscustomobject]@{ Name = 'Default Web Site'; physicalPath = '%SystemDrive%\inetpub\wwwroot'
        bindings = [pscustomobject]@{ Collection = @([pscustomobject]@{ protocol = 'http'; bindingInformation = '*:80:' }) } }
    function Get-Website($Name) { if ($Name -eq 'Default Web Site') { return $script:DefaultSite } }
    Reset-Iis
    Set-IisSite *> $null
    Assert ($script:Calls -contains 'Remove-Website Default Web Site') "IIS's welcome site stays open: $($script:Calls -join '; ')"
    $script:DefaultSite.physicalPath = 'C:\sites\mine'
    Reset-Iis
    Set-IisSite *> $null
    Assert ($script:Calls -notcontains 'Remove-Website Default Web Site') 'A site the owner changed was removed'
    $script:DefaultSite.physicalPath = '%SystemDrive%\inetpub\wwwroot'
    $script:DefaultSite.bindings.Collection += [pscustomobject]@{ protocol = 'http'; bindingInformation = '*:8081:' }
    Reset-Iis
    Set-IisSite *> $null
    Assert ($script:Calls -notcontains 'Remove-Website Default Web Site') 'A site with the owner''s own binding was removed'
    # The emulator backs up the database with MariaDB's own dump tool, not with a MySQL one it may find on PATH.
    function Get-MariaDb { return (Join-Path (Join-Path $testDir 'mariadb') 'mariadb.exe') }
    $json = '{"Database":{}}' | ConvertFrom-Json
    Set-DumpCommand $json
    Assert ($json.Database.Migrations.DumpCommand -eq (Join-Path (Join-Path $testDir 'mariadb') 'mariadb-dump.exe')) "Dump tool: $($json.Database.Migrations.DumpCommand)"
    $json = '{"Database":{"Migrations":{"Backup":false}}}' | ConvertFrom-Json
    Set-DumpCommand $json
    Assert (-not $json.Database.Migrations.Backup -and $json.Database.Migrations.DumpCommand) 'The other migration settings changed'
    # Installs and updates let the site save the logo generator's logos.
    Reset-Iis
    New-Item -ItemType Directory -Force -Path "$HotelRoot\cms\public\assets\images" | Out-Null
    New-Item -ItemType Directory -Force -Path "$HotelRoot\hotel-files" | Out-Null
    foreach ($name in 'cms', 'badges', 'texts', 'emulator') { New-Item -ItemType Directory -Force -Path (Join-Path $HotelRoot $name) | Out-Null }
    function Sql {
        $settings = [ordered]@{ badge_path_filesystem = "$HotelRoot/badges"; ads_path_filesystem = "$HotelRoot/emulator"; nitro_external_texts_file = "$HotelRoot/texts/ExternalTexts.json"; flash_external_texts_file = '/elsewhere/texts.txt' }
        if ($script:Badges) { $settings = @{ badge_path_filesystem = $script:Badges } }
        foreach ($key in $settings.Keys) { "$key $(([Text.Encoding]::UTF8.GetBytes($settings[$key]) | ForEach-Object { $_.ToString('X2') }) -join '')" }
    }
    & $hotelPermissions
    Assert ($script:Calls -contains "icacls.exe $([IO.Path]::GetFullPath("$HotelRoot/badges")) /grant:r IIS AppPool\Hotel:(OI)(CI)M /Q") 'The site cannot save in the folder that its settings add'
    Assert ($script:Calls -contains "icacls.exe $([IO.Path]::GetFullPath("$HotelRoot/texts")) /grant:r IIS AppPool\Hotel:(OI)(CI)M /Q") 'The site cannot save its texts'
    Assert (-not ($script:Calls -like "icacls.exe $([IO.Path]::GetFullPath("$HotelRoot/emulator")) *")) 'The site can change the emulator'
    # Folders with programs never become writable, and folders with only data do.
    foreach ($name in 'cms/public', 'cms/app/badges', 'camera-service/app', 'client', 'cms/public/badges', 'client/badges') {
        $script:Badges = "$HotelRoot/$name"
        New-Item -ItemType Directory -Force -Path $script:Badges | Out-Null
        $script:Calls.Clear()
        Grant-WebsiteFolders
        $given = [bool]($script:Calls -like "icacls.exe $([IO.Path]::GetFullPath($script:Badges)) *")
        Assert ($given -eq ($name -like '*/badges' -and $name -notlike '*/app/*')) "Wrong rights for $name"
    }
    $script:Badges = $null
    $script:Calls.Clear()
    & $hotelPermissions
    Assert (-not ($script:Calls -like '*elsewhere*')) 'A folder outside the hotel got rights'
    $logos = "$HotelRoot\cms\public\assets\images\generated-logos"
    Assert (Test-Path $logos) 'The logo folder is missing'
    Assert ($script:Calls -contains "icacls.exe $logos /grant IIS AppPool\Hotel:(OI)(CI)M /T /Q") "The site cannot write the logo folder: $($script:Calls -join '; ')"
    $path = Join-Path $HotelRoot 'hotel-files'
    Assert ($script:Calls -contains "icacls.exe $path /grant IIS AppPool\Hotel:(OI)(CI)M /Q") 'The site cannot save badges and texts'
    Write-Host 'PowerShell web server checks passed'
} finally {
    Remove-Item $testDir -Recurse -Force
}
