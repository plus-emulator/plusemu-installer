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

$cert = New-SelfSignedCertificate -DnsName 'hotel.test','*.hotel.test' -CertStoreLocation Cert:\LocalMachine\My
Export-Certificate -Cert $cert -FilePath "$Downloads/hotel.cer" | Out-Null
Import-Certificate -FilePath "$Downloads/hotel.cer" -CertStoreLocation Cert:\LocalMachine\Root | Out-Null
Add-Content "$env:windir\System32\drivers\etc\hosts" '127.0.0.1 manager.hotel.test'
New-Website -Name Hotel -PhysicalPath "$HotelRoot/client" -HostHeader hotel.test -Port 443 -Ssl -SslFlags 1 | Out-Null
(Get-WebBinding -Name Hotel -Protocol https).AddSslCertificate($cert.Thumbprint, 'My')

try {
    & ([scriptblock]::Create($installer)) -Update -InstallManager
    $first = (Get-FileHash "$StateDir/manager-login.txt").Hash
    & ([scriptblock]::Create($installer)) -InstallManager
    if ((Get-FileHash "$StateDir/manager-login.txt").Hash -ne $first) { throw 'Credentials changed.' }
    if ((Get-CimInstance Win32_Service -Filter "Name='PlusManager'").StartName -ne 'NT SERVICE\PlusManager') { throw 'Wrong service identity.' }
    if (-not (Test-ManagerLogin 'https://manager.hotel.test')) { throw 'Login or redirect failed.' }
    $asset = Get-ProbeResult @('-fsS','https://manager.hotel.test/manager.svg')
    if ($asset.Code -ne 0 -or $asset.Output -notmatch '<svg') { throw 'Static files did not load.' }
} catch {
    Get-Service PlusManager -ErrorAction SilentlyContinue
    Get-ChildItem "$StateDir/manager/storage/logs/*.log" -ErrorAction SilentlyContinue | ForEach-Object { Get-Content $_ -Tail 6 }
    curl.exe -sS -o NUL -w '%{http_code} %{redirect_url}' https://manager.hotel.test/
    throw
}
