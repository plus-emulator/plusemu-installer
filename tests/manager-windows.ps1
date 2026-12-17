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
New-Item -ItemType Directory -Path "$HotelRoot/client/configuration","$HotelRoot/hotel-files/gamedata","$HotelRoot/emulator/service","$HotelRoot/emulator/Config","$HotelRoot/cms" -Force | Out-Null
New-Item -ItemType File -Path "$HotelRoot/emulator/Plus Emulator.exe","$HotelRoot/client/index.html" | Out-Null
Write-Utf8 "$HotelRoot/client/configuration/ui-config.json" '{"stock":true}'
Write-Utf8 "$HotelRoot/hotel-files/gamedata/FigureData.json" '{"stock":true}'
Write-Utf8 "$HotelRoot/emulator/Config/config.json" '{"Secret":"emulator"}'
Write-Utf8 "$HotelRoot/emulator/Config/figuredata.xml" '<figuredata stock="true"/>'
Write-Utf8 "$HotelRoot/cms/.env" 'APP_KEY=cms-secret'
Set-HotelPermissions
Run icacls.exe "$HotelRoot\cms\.env" /inheritance:r /grant:r '*S-1-5-32-544:F' '*S-1-5-18:F'
Download 'https://github.com/mtkennerly/shawl/releases/download/v1.9.0/shawl-v1.9.0-win64.zip' "$Downloads/shawl.zip"
Expand-Archive "$Downloads/shawl.zip" "$HotelRoot/emulator/service"
New-Service -Name PlusEMU -BinaryPathName "`"$env:windir\System32\cmd.exe`" /c exit 0" -StartupType Manual | Out-Null

$cert = New-SelfSignedCertificate -DnsName 'hotel.test','*.hotel.test' -CertStoreLocation Cert:\LocalMachine\My
Export-Certificate -Cert $cert -FilePath "$Downloads/hotel.cer" | Out-Null
Import-Certificate -FilePath "$Downloads/hotel.cer" -CertStoreLocation Cert:\LocalMachine\Root | Out-Null
New-Website -Name Hotel -PhysicalPath "$HotelRoot/client" -HostHeader hotel.test -Port 443 -Ssl -SslFlags 1 | Out-Null
(Get-WebBinding -Name Hotel -Protocol https).AddSslCertificate($cert.Thumbprint, 'My')

function Add-Name($Name) {
    Add-Content "$env:windir\System32\drivers\etc\hosts" "127.0.0.1 $Name"
    Clear-DnsClientCache
}
# Runs a script as NT SERVICE\PlusManager: the PlusManager service runs it once through shawl, then gets its own command back.
function Invoke-AsManager($Script) {
    $dir = Join-Path $StateDir 'manager'
    $probe = Join-Path $dir 'storage\probe.ps1'
    $result = Join-Path $dir 'storage\probe.txt'
    Write-Utf8 $probe $Script
    Remove-Item $result -ErrorAction SilentlyContinue
    $service = Get-CimInstance Win32_Service -Filter "Name='PlusManager'"
    $command = $service.PathName
    $at = $command.IndexOf(' -- ')
    if ($at -lt 0) { throw "Cannot read the PlusManager command: $command" }
    $once = $command.Substring(0, $at) + " -- powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$probe`""
    Stop-Manager $dir
    try {
        if ((Invoke-CimMethod -InputObject $service -MethodName Change -Arguments @{ PathName = $once }).ReturnValue) { throw 'Could not change the PlusManager command.' }
        Start-Service PlusManager
        for ($i = 0; $i -lt 90 -and (Get-Service PlusManager).Status -ne 'Stopped'; $i++) { Start-Sleep 1 }
    } finally {
        Stop-Service PlusManager -ErrorAction SilentlyContinue
        if ((Invoke-CimMethod -InputObject $service -MethodName Change -Arguments @{ PathName = $command }).ReturnValue) { throw 'Could not put the PlusManager command back.' }
        Start-Manager $dir
    }
    if (-not (Test-Path $result)) { throw 'The probe did not run as PlusManager.' }
    return @(Get-Content $result)
}

# Each line of the probe's result says what PlusManager could do: ok, or FAIL with the reason.
$probe = @'
$ErrorActionPreference = 'Stop'
$hotel = '{HOTEL}'
$result = Join-Path $PSScriptRoot 'probe.txt'
Add-Type -Namespace Probe -Name Native -MemberDefinition '[DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] public static extern bool MoveFileEx(string from, string to, int flags);'
function Note($Line) { Add-Content -Path $result -Value $Line }
function Try-Step($Name, [scriptblock]$Block) {
    try { & $Block; Note "ok $Name" } catch { Note "FAIL $Name $_" }
}
function Deny-Step($Name, [scriptblock]$Block) {
    try { & $Block; Note "FAIL $Name was allowed" } catch { Note "ok $Name denied" }
}
Note "account $([Security.Principal.WindowsIdentity]::GetCurrent().Name)"
foreach ($folder in 'hotel-files\assets\furniture', 'hotel-files\assets\figure', 'hotel-files\c_images\catalogue', 'hotel-files\c_images\hof_furni',
    'hotel-files\c_images\album1584', 'hotel-files\gamedata', 'client\configuration', 'client\themes', 'client\plugins', 'emulator\plugins', 'emulator\manager') {
    Try-Step "add and remove a file and a folder in $folder" {
        $file = Join-Path $hotel "$folder\probe-$PID.txt"
        [IO.File]::WriteAllText($file, 'probe')
        Remove-Item $file
        $sub = Join-Path $hotel "$folder\probe-$PID"
        New-Item -ItemType Directory $sub | Out-Null
        [IO.File]::WriteAllText("$sub\inside.txt", 'probe')
        Remove-Item $sub -Recurse
    }
}
foreach ($file in 'client\configuration\ui-config.json', 'hotel-files\gamedata\FigureData.json', 'emulator\manager\figuredata.xml') {
    Try-Step "replace $file through a new file in its folder" {
        $target = Join-Path $hotel $file
        $staged = "$target.probe-$PID"
        [IO.File]::WriteAllText($staged, "probe $file")
        if (-not [Probe.Native]::MoveFileEx($staged, $target, 1)) { throw "MoveFileEx failed with $([Runtime.InteropServices.Marshal]::GetLastWin32Error())" }
        if ([IO.File]::ReadAllText($target) -ne "probe $file") { throw 'The new content is missing' }
    }
}
Deny-Step 'write emulator\Config\config.json' { [IO.File]::WriteAllText((Join-Path $hotel 'emulator\Config\config.json'), '{}') }
Deny-Step 'read emulator\Config\config.json' { [IO.File]::ReadAllText((Join-Path $hotel 'emulator\Config\config.json')) | Out-Null }
Deny-Step 'add a file to emulator\Config' { [IO.File]::WriteAllText((Join-Path $hotel 'emulator\Config\probe.json'), '{}') }
Deny-Step 'write cms\.env' { [IO.File]::WriteAllText((Join-Path $hotel 'cms\.env'), 'x') }
try {
    [IO.File]::WriteAllText((Join-Path $hotel 'client\probe-top.txt'), 'x')
    Remove-Item (Join-Path $hotel 'client\probe-top.txt')
    Note 'info PlusManager can also add files to the client folder itself'
} catch { Note 'info PlusManager cannot add files to the client folder itself' }
Note 'done'
'@.Replace('{HOTEL}', $HotelRoot)
function Assert-ManagerProbe($Label) {
    $lines = Invoke-AsManager $probe
    $lines | ForEach-Object { Write-Host "  $_" }
    if ($lines[0] -ne 'account NT SERVICE\PlusManager') { throw "$Label The probe ran as $($lines[0])." }
    if ($lines[-1] -ne 'done' -or @($lines | Where-Object { $_ -like 'ok *' }).Count -ne 18 -or @($lines | Where-Object { $_ -like 'FAIL *' }).Count) {
        throw "$Label Plus Manager cannot do each of its file changes, or can do more."
    }
    $link = Get-Item "$HotelRoot/emulator/Config/figuredata.xml" -Force
    if ($link.LinkType -ne 'SymbolicLink' -or [IO.File]::ReadAllText($link.FullName) -ne 'probe emulator\manager\figuredata.xml') {
        throw "$Label The emulator does not read the figuredata.xml that Plus Manager edits."
    }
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
    $sid = ([Security.Principal.NTAccount]'NT SERVICE\PlusManager').Translate([Security.Principal.SecurityIdentifier]).Value
    foreach ($name in 'PlusEMU', 'W3SVC', 'MariaDB') {
        $sddl = (& sc.exe sdshow $name) -join ''
        if (([regex]::Matches($sddl, [regex]::Escape("(A;;CCLCSWRPWPLORC;;;$sid)"))).Count -ne 1) {
            throw "PlusManager cannot query, start and stop ${name}: $sddl"
        }
    }
    $config = Get-Content "$StateDir/manager/.env" -Raw
    if ($config -notmatch '(?m)^BROWSER_DATABASE_URL=mysql://(plus_browser):([^@\s]+)@127\.0\.0\.1:3306/plus\r?$') {
        throw 'The Manager settings have no database browser account.'
    }
    $env:MYSQL_PWD = $Matches[2]
    $ErrorActionPreference = 'Continue'
    $browser = @('--protocol=TCP', '-h', '127.0.0.1', '-P', '3306', '-u', $Matches[1], '--skip-ssl', '-N', '-e')
    $rows = & (Get-MariaDb) @browser 'SELECT 1 FROM plus.users LIMIT 1;' 2>&1
    $code = $LASTEXITCODE
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $guard = & (Get-MariaDb) @browser 'SET SESSION max_statement_time=60; SELECT COUNT(*) FROM plus_manager_guard.row_tables;' 2>&1
    $guardCode = $LASTEXITCODE
    $timer.Stop()
    $ErrorActionPreference = 'Stop'
    Remove-Item Env:MYSQL_PWD
    if ($code) { throw "The database browser account cannot read the hotel: $rows" }
    if ($guardCode) { throw "The database browser account cannot read its guard view: $guard" }
    Write-Host "The guard view listed $guard tables in $($timer.ElapsedMilliseconds) ms."
    if ((Get-CimInstance Win32_Service -Filter "Name='PlusManager'").StartName -ne 'NT SERVICE\PlusManager') { throw 'Wrong service identity.' }
    if (-not (Test-ManagerLogin 'https://manager.hotel.test')) { throw 'Login or redirect failed.' }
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

    if ((Get-Content "$StateDir/manager/.env" -Raw) -notmatch "(?m)^FIGURE_XML_PATH=$([regex]::Escape($HotelRoot.Replace('\','/')))/emulator/manager/figuredata.xml\r?$") {
        throw 'FIGURE_XML_PATH does not name the copy of figuredata.xml in emulator\manager.'
    }
    Assert-ManagerProbe 'After the Manager setup:'

    # A hotel update puts new folders and files in place without the Manager rights, and the release's figuredata.xml back.
    foreach ($folder in 'client\configuration', 'hotel-files\gamedata', 'emulator\manager') {
        Run icacls.exe "$HotelRoot\$folder" /remove:g 'NT SERVICE\PlusManager' /T /Q
    }
    Remove-Item "$HotelRoot/emulator/Config/figuredata.xml" -Force
    Write-Utf8 "$HotelRoot/emulator/Config/figuredata.xml" '<figuredata release="true"/>'
    $updated = & ([scriptblock]::Create($installer)) -Update -Themes 6>&1 | ForEach-Object { "$_" }
    $updated | Write-Host
    if ([IO.File]::ReadAllText("$HotelRoot/emulator/manager/figuredata.xml") -ne '<figuredata release="true"/>') {
        throw 'After an update, emulator\manager does not have the release figuredata.xml.'
    }
    Assert-ManagerProbe 'After plusemu-update -Themes:'
} catch {
    Get-Service PlusManager -ErrorAction SilentlyContinue
    Get-ChildItem "$StateDir/manager/storage/logs/*.log" -ErrorAction SilentlyContinue | ForEach-Object { Get-Content $_ -Tail 6 }
    curl.exe -sS -o NUL -w '%{http_code} %{redirect_url}' https://manager.hotel.test/
    throw
}
