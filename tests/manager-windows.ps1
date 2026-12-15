param([switch]$DisposableRunner)
if (-not $DisposableRunner) { return }
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_OS -ne 'Windows') { throw 'Requires a disposable Windows runner.' }

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$installer = Get-Content "$root/install.ps1" -Raw
$ast = [scriptblock]::Create($installer).Ast
$entry = $ast.EndBlock.Statements[-1]
if ($entry -isnot [Management.Automation.Language.TryStatementAst]) { throw 'Cannot isolate setup functions.' }
. ([scriptblock]::Create($installer.Substring(0, $entry.Extent.StartOffset)))

$env:PLUSEMU_YES = '1'
$state = [pscustomobject]@{
    Domain = 'hotel.test'
    WsUrl = 'wss://hotel.test/ws'
    Local = $false
    DbRootPassword = New-Secret 32
}
New-Item -ItemType Directory -Force -Path $StateDir,$HotelRoot,$Downloads | Out-Null
Run icacls.exe $StateDir /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F'
Save-State
Install-WebServer
Install-Database
Sql 'CREATE DATABASE plus;'
$sqlFile = "$Downloads/hotel.sql"
Download 'https://raw.githubusercontent.com/plus-emulator/PlusEMU/cfae8f8e2dc8a689ffaaf3163767a9ec389f1564/Database/FreshInstall.sql' $sqlFile
if ((Get-FileHash $sqlFile).Hash -ne 'a0596e4771a2f52056a6366a605919c0c6090f98172b6deccaa36e089bd8a2fd') { throw 'Wrong hotel schema' }
Import-Database $sqlFile
New-Item -ItemType Directory -Path "$HotelRoot/client","$HotelRoot/hotel-files","$HotelRoot/emulator/service" -Force | Out-Null
New-Item -ItemType File -Path "$HotelRoot/emulator/Plus Emulator.exe" | Out-Null
Download 'https://github.com/mtkennerly/shawl/releases/download/v1.9.0/shawl-v1.9.0-win64.zip' "$Downloads/shawl.zip"
Expand-Archive "$Downloads/shawl.zip" "$HotelRoot/emulator/service"
Run "$HotelRoot/emulator/service/shawl.exe" add --name PlusEMU '--' "$HotelRoot/emulator/Plus Emulator.exe"

$cert = New-SelfSignedCertificate -DnsName 'hotel.test','*.hotel.test' -CertStoreLocation Cert:\LocalMachine\My
Export-Certificate -Cert $cert -FilePath "$Downloads/hotel.cer" | Out-Null
Import-Certificate -FilePath "$Downloads/hotel.cer" -CertStoreLocation Cert:\LocalMachine\Root | Out-Null
New-Website -Name Hotel -PhysicalPath "$HotelRoot/client" -HostHeader hotel.test -Port 443 -Ssl -SslFlags 1 | Out-Null
(Get-WebBinding -Name Hotel -Protocol https).AddSslCertificate($cert.Thumbprint, 'My')

function Add-Name($Name) {
    Add-Content "$env:windir\System32\drivers\etc\hosts" "127.0.0.1 $Name"
    Clear-DnsClientCache
}
function Install-Again {
    $lines = & ([scriptblock]::Create($installer)) -InstallManager 6>&1 | ForEach-Object { "$_" }
    $lines | Write-Host
    return $lines -join "`n"
}

try {
    # No name resolves yet, so the public check stops the first run. The Manager stays installed for the retry.
    $stopped = ''
    try { & ([scriptblock]::Create($installer)) -Update -InstallManager } catch { $stopped = "$_" }
    if ($stopped -notlike '*Cannot verify https://manager.hotel.test/login. Cloudflare answered with HTTP 000*') {
        throw "The first run did not stop at the public check: $stopped"
    }
    $first = (Get-FileHash "$StateDir/manager-login.txt").Hash

    # The hotel's address serves the new name before this server can look the name up.
    Add-Name 'hotel.test'
    if ((Install-Again) -notlike '*30 minutes*') { throw 'The retry did not ask the hotel address.' }
    Add-Name 'manager.hotel.test'
    if ((Install-Again) -like '*30 minutes*') { throw 'A name that resolves needs no notice.' }

    if ((Get-FileHash "$StateDir/manager-login.txt").Hash -ne $first) { throw 'Credentials changed.' }
    if ((Get-CimInstance Win32_Service -Filter "Name='PlusManager'").StartName -ne 'NT SERVICE\PlusManager') { throw 'Wrong service identity.' }
    if (-not (Test-ManagerLogin 'https://manager.hotel.test')) { throw 'Login or redirect failed.' }

    # Three installs leave one grant that lets the Manager account start and stop the emulator service.
    $sid = ([Security.Principal.NTAccount]'NT SERVICE\PlusManager').Translate([Security.Principal.SecurityIdentifier]).Value
    $dacl = ((sc.exe sdshow PlusEMU) -join '') -replace 'S:.*$'
    if ([regex]::Matches($dacl, [regex]::Escape(";;;$sid)")).Count -ne 1) { throw "Expected one emulator service grant for Manager: $dacl" }
    if ($dacl -notmatch "\(A;;[A-Z]*RP[A-Z]*WP[A-Z]*;;;$sid\)") { throw "Manager cannot start and stop the emulator service: $dacl" }
    $settings = Get-Content "$StateDir/manager/.env"
    if ($settings -notcontains 'EMULATOR_SERVICE=PlusEMU' -or $settings -notcontains 'SERVICES=PlusEMU=Emulator') { throw 'Manager does not know the emulator service.' }
    $asset = Get-ProbeResult @('-fsS','https://manager.hotel.test/manager.svg')
    if ($asset.Code -ne 0 -or $asset.Output -notmatch '<svg') { throw 'Static files did not load.' }

    # The first login that the installer saved signs in through IIS.
    $login = @(Get-Content "$StateDir/manager-login.txt")
    $jar = "$Downloads/manager-cookies.txt"
    $body = "$Downloads/manager-login.json"
    Write-Utf8 $body (@{
        username = ($login -match 'Username: ')[0] -replace '^.*Username: ', ''
        password = ($login -match 'Password: ')[0] -replace '^.*Password: ', ''
    } | ConvertTo-Json -Compress)
    $null = Get-ProbeResult @('-fsS','-c',$jar,'-o','NUL','https://manager.hotel.test/login')
    $token = [uri]::UnescapeDataString((((Get-Content $jar) -match "`tXSRF-TOKEN`t")[0] -split "`t")[-1])
    $signIn = Get-ProbeResult @('-sS','-b',$jar,'-c',$jar,'-H',"X-XSRF-TOKEN: $token",'-H','Content-Type: application/json','-H','Accept: application/json',
        '-o','NUL','-w','%{http_code} %{redirect_url}','--data-binary',"@$body",'https://manager.hotel.test/login')
    if ($signIn.Output -ne '302 https://manager.hotel.test/') { throw "The first login did not sign in: $($signIn.Output)" }
    $page = Get-ProbeResult @('-sS','-b',$jar,'-o','NUL','-w','%{http_code}','https://manager.hotel.test/')
    if ($page.Output -ne '200') { throw "The dashboard did not load after sign-in: $($page.Output)" }
} catch {
    Get-Service PlusManager -ErrorAction SilentlyContinue
    Get-ChildItem "$StateDir/manager/storage/logs/*.log" -ErrorAction SilentlyContinue | ForEach-Object { Get-Content $_ -Tail 6 }
    curl.exe -sS -o NUL -w '%{http_code} %{redirect_url}' https://manager.hotel.test/
    throw
}
