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
    $helper = Get-CimInstance Win32_Service -Filter "Name='PlusManagerSystem'"
    if (-not $helper -or $helper.StartName -ne 'LocalSystem' -or $helper.State -ne 'Running' -or $helper.StartMode -ne 'Auto') {
        throw "The system helper must run as LocalSystem and start with Windows: $($helper | Format-List Name, StartName, State, StartMode | Out-String)"
    }
    $config = Get-Content "$StateDir/manager/.env" -Raw
    foreach ($line in "SYSTEM_HELPER_PIPE='\\.\pipe\plus-manager-system'", 'MAINTENANCE_ENABLED=true') {
        if ($config -notmatch "(?m)^$([regex]::Escape($line))\r?$") { throw "The Manager settings miss $line" }
    }
    if ($config -notmatch '(?m)^FIREWALL_PROTECTED_PORTS=([0-9,]*,)?3389(,[0-9,]*)?\r?$') { throw 'The panel must never block the remote desktop port.' }
    $pipe = New-Object IO.Pipes.NamedPipeClientStream('.', 'plus-manager-system', [IO.Pipes.PipeDirection]::InOut)
    $pipe.Connect(15000)
    $writer = New-Object IO.StreamWriter($pipe)
    $writer.WriteLine('{"request":"maintenance_status"}')
    $writer.Flush()
    $answer = (New-Object IO.StreamReader($pipe)).ReadLine()
    $pipe.Dispose()
    if ($answer -notlike '{"ok":*"actions":*') { throw "The system helper did not answer: $answer" }
    foreach ($folder in "$StateDir/manager-system") {
        if ((Get-Acl $folder).Access | Where-Object { $_.IdentityReference -like '*PlusManager' }) { throw "Plus Manager must not have rights on $folder" }
    }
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
    foreach ($path in 'firewall', 'maintenance', 'web-server') {
        $page = Get-ProbeResult @('-fsS','-b',$jar,"https://manager.hotel.test/$path")
        if ($page.Code -ne 0 -or $page.Output -notmatch '&quot;component&quot;|"component"' -or $page.Output -match 'system helper (could not|did not|gave)') {
            throw "The $path page did not use the system helper: $($page.Code) $($page.Output)"
        }
    }

    # An update stops and starts the real services and IIS, and its backup uses the real mariadb-dump and tar.exe.
    Import-Module WebAdministration
    $script:Log = $UpdateLog
    if (-not (Test-Path 'IIS:\AppPools\Hotel')) { New-WebAppPool -Name Hotel | Out-Null }
    Set-ItemProperty IIS:\Sites\Hotel applicationPool Hotel
    if ((Get-WebAppPoolState -Name Hotel).Value -ne 'Started') { Start-WebAppPool -Name Hotel }
    $action = New-ScheduledTaskAction -Execute "$env:windir\System32\cmd.exe" -Argument '/c exit 0'
    Register-ScheduledTask -TaskName 'Atom CMS scheduler' -Action $action -Trigger (New-ScheduledTaskTrigger -Once -At (Get-Date).AddDays(1)) -User 'SYSTEM' | Out-Null
    New-Item -ItemType Directory -Force -Path "$HotelRoot/cms/storage/framework", "$HotelRoot/cms/bootstrap/cache", "$HotelRoot/client/assets", "$HotelRoot/emulator/Config" | Out-Null
    foreach ($file in '.env', 'artisan') { Set-Content "$HotelRoot/cms/$file" 'QUEUE_CONNECTION=database' }
    foreach ($file in 'client/index.html', 'client/assets/app.js', 'emulator/Config/config.json') { Set-Content "$HotelRoot/$file" 'client' }
    $script:Versions = [ordered]@{ EmulatorVersion = 'v1'; ClientVersion = 'v1'; AssetsVersion = 'v1' }
    Save-Versions
    function Assert-HotelState($Expected) {
        $manager = Get-Service PlusManager
        $found = "$($manager.Status) $($manager.StartType) $((Get-Website -Name Hotel).State) $((Get-WebAppPoolState -Name Hotel).Value) $((Get-ScheduledTask -TaskName 'Atom CMS scheduler').State)"
        if ($found -ne $Expected) { throw "The hotel should be '$Expected', but it is '$found'." }
        if ((Get-Service PlusManagerSystem).Status -ne 'Running') { throw 'The system helper must keep running.' }
    }
    function Invoke-Rollback {
        $script:RollbackError = ''
        try { & ([scriptblock]::Create($installer)) -Update -Rollback } catch { $script:RollbackError = "$_" }
    }
    $running = 'Running Automatic Started Started Ready'
    Assert-HotelState $running

    # The next run starts the hotel after an update that was killed.
    $script:Work = $null
    New-Record
    Suspend-Hotel
    Assert-HotelState 'Stopped Manual Stopped Stopped Disabled'
    if (-not (Test-Path "$HotelRoot/cms/storage/framework/down")) { throw 'The website queue does not wait.' }
    Invoke-Rollback
    if ($script:RollbackError -notlike '*No backup found*') { throw "Wrong error without a backup: $script:RollbackError" }
    # A rollback that cannot start changes nothing and keeps the record.
    Assert-HotelState 'Stopped Manual Stopped Stopped Disabled'
    Complete-EarlierUpdate
    Assert-HotelState $running
    if ((Test-Path (Get-RecordFile)) -or (Test-Path "$HotelRoot/cms/storage/framework/down")) { throw 'The pause stayed.' }

    # Another account of this PC could change the hotel. After the update it can only read it.
    $web = "$HotelRoot/hotel-files"
    New-Item -ItemType Directory -Force -Path $PhpDir, "$web/c_images/album1584", "$web/gamedata", "$HotelRoot/emulator/plugins/.data", "$HotelRoot/client/plugins/own" | Out-Null
    foreach ($file in "$PhpDir/php.exe", "$web/gamedata/ExternalTexts.json", "$HotelRoot/client/plugins/own/plugin.json", "$HotelRoot/emulator/plugins/own.dll") { Set-Content $file 'old' }
    $password = "Aa1!$(New-Secret 20)"
    $secure = ConvertTo-SecureString $password -AsPlainText -Force
    New-LocalUser -Name visitor -Password $secure | Out-Null
    Add-LocalGroupMember -SID 'S-1-5-32-545' -Member visitor -ErrorAction SilentlyContinue
    $visitor = New-Object pscredential "$env:COMPUTERNAME\visitor", $secure
    function Invoke-Visitor($Command) {
        $process = Start-Process cmd.exe -ArgumentList "/c $Command" -Credential $visitor -WorkingDirectory $env:windir -WindowStyle Hidden -Wait -PassThru
        return $process.ExitCode
    }
    $targets = "$PhpDir\php.exe", "$HotelRoot\new.txt", "$HotelRoot\emulator\Plus Emulator.exe", "$HotelRoot\emulator\plugins\own.dll", "$HotelRoot\emulator\new.dll",
        "$HotelRoot\cms\artisan", "$HotelRoot\client\index.html", "$HotelRoot\hotel-files\gamedata\ExternalTexts.json"
    function Get-VisitorWrites { foreach ($target in $targets) { if ((Invoke-Visitor "echo x>>`"$target`"") -eq 0) { $target } } }
    $open = @(Get-VisitorWrites)
    Write-Host "Before: another account could change $($open.Count) of $($targets.Count) files."
    if ($open.Count -ne $targets.Count) { throw "This check cannot find open folders: $($open -join ', ')" }
    Remove-Item "$HotelRoot\new.txt", "$HotelRoot\emulator\new.dll"
    Set-Content "$HotelRoot/client/index.html" 'client'
    # A folder that such an account made is its own, so it could open it again.
    Run icacls.exe "$HotelRoot\client" /setowner visitor /Q
    Protect-HotelFolders
    $open = @(Get-VisitorWrites)
    if ($open.Count) { throw "Another account can still change: $($open -join ', ')" }
    if ((Invoke-Visitor "icacls `"$HotelRoot\client`" /grant visitor:F") -eq 0) { throw 'Another account can still change the rights of the client.' }
    if ((Invoke-Visitor "type `"$HotelRoot\client\index.html`"") -ne 0) { throw 'Another account can no longer read the client.' }
    Write-Host ((& icacls.exe $HotelRoot) -join "`n")
    function Assert-Rights($Path, $Account) {
        $rules = @((Get-Acl "$HotelRoot/$Path").Access | Where-Object { "$($_.IdentityReference)" -eq $Account -and $_.AccessControlType -eq 'Allow' -and ($_.FileSystemRights -band 'Modify') -eq 'Modify' })
        if (-not $rules.Count) { throw "$Account cannot change $Path" }
    }
    foreach ($path in 'emulator/plugins', 'emulator/plugins/own.dll', 'client/plugins/own/plugin.json', 'hotel-files/gamedata/ExternalTexts.json', 'hotel-files/c_images/album1584') { Assert-Rights $path 'NT SERVICE\PlusManager' }
    foreach ($path in 'hotel-files/gamedata/ExternalTexts.json', 'hotel-files/c_images/album1584') { Assert-Rights $path 'IIS APPPOOL\Hotel' }
    foreach ($path in '', 'client/index.html', 'emulator/Plus Emulator.exe') { Assert-Rights $path 'NT AUTHORITY\SYSTEM'; Assert-Rights $path 'BUILTIN\Administrators' }
    # IIS still serves the client.
    $client = Get-ProbeResult @('-fsS', 'https://hotel.test/index.html')
    if ($client.Code -ne 0 -or $client.Output -notmatch 'client') { throw "IIS cannot read the client: $($client.Output)" }
    # Rights that the owner of the hotel gives later stay.
    Run icacls.exe $HotelRoot /grant 'visitor:(OI)(CI)M' /Q
    Protect-HotelFolders
    if ((Invoke-Visitor "echo x>`"$HotelRoot\new.txt`"") -ne 0) { throw 'The rights that the owner gave are gone.' }
    Run icacls.exe $HotelRoot /remove:g visitor /Q
    Remove-Item "$HotelRoot\new.txt"

    # The backup runs as SYSTEM and has the files that a program keeps to itself.
    $data = "$HotelRoot/emulator/plugins/.data"
    foreach ($file in 'a.db', 'exclusive.db', 'written.db', 'z.db') { Set-Content "$data/$file" $file }
    $held = @([IO.File]::Open("$data/exclusive.db", 'Open', 'ReadWrite', 'None'), [IO.File]::Open("$data/written.db", 'Open', 'ReadWrite', 'ReadWrite'))
    function Copy-ManagerDatabase($Source, $Destination) { Copy-Item $Source $Destination }
    function Get-SavedData($Backup) { return (@(& tar.exe -tf "$($Backup.FullName)/hotel.tar.gz") -like 'emulator/plugins/.data/*.db' | Sort-Object | Split-Path -Leaf) -join ' ' }
    function Get-NewestBackup { return Get-ChildItem $NightlyRoot -Directory | Sort-Object Name | Select-Object -Last 1 }
    function Assert-NoDriveCopy($Before) {
        if (@(Get-CimInstance Win32_ShadowCopy).Count -ne $Before) { throw 'A shadow copy stayed.' }
        if (Get-ChildItem $StateDir -Force -Filter 'backup-drive*') { throw 'The link to the shadow copy stayed.' }
    }
    try {
        $null = Invoke-Tar @('-C', $HotelRoot, '-czf', "$Downloads/plain.tar.gz", 'emulator/plugins')
        $plain = (@(& tar.exe -tf "$Downloads/plain.tar.gz") -like '*.db' | Split-Path -Leaf) -join ' '
        Write-Host "Before: a backup of the open files has: $plain"
        if ($plain -like '*exclusive.db*') { throw 'This check has no locked file.' }
        $copies = @(Get-CimInstance Win32_ShadowCopy).Count
        # A backup that was killed left its copy.
        $null = Open-DriveCopy
        Write-BackupCommand
        Start-ScheduledTask -TaskName 'PlusEMU nightly backup'
        for ($i = 0; $i -lt 120 -and -not (Get-ScheduledTask -TaskName 'PlusEMU nightly backup' | Where-Object { $_.State -eq 'Ready' -and (Get-NewestBackup) }); $i++) { Start-Sleep 1 }
        Get-Content $BackupLog -Tail 30 | Write-Host
        $result = (Get-ScheduledTaskInfo -TaskName 'PlusEMU nightly backup').LastTaskResult
        if ($result) { throw "The backup task failed with code $result." }
        $backup = Get-NewestBackup
        if ((Get-SavedData $backup) -ne 'a.db exclusive.db written.db z.db') { throw "The backup misses files. It has: $(Get-SavedData $backup)" }
        if (Test-Path "$($backup.FullName)/missing.txt") { throw 'A complete backup names missing files.' }
        New-Item -ItemType Directory -Force -Path "$Downloads/unpacked" | Out-Null
        if ((Invoke-Tar @('-C', "$Downloads/unpacked", '-xzf', "$($backup.FullName)/hotel.tar.gz")) -ne 0) { throw 'The backup cannot be unpacked.' }
        if ((Get-Content "$Downloads/unpacked/emulator/plugins/.data/exclusive.db") -ne 'exclusive.db') { throw 'The locked file is not right in the backup.' }
        Assert-NoDriveCopy $copies
        # Without a shadow copy, the backup has everything that can be read and names the rest.
        function Open-DriveCopy { throw 'no shadow copy' }
        Invoke-NightlyBackup
        $backup = Get-NewestBackup
        $lost = (@(Get-Content "$($backup.FullName)/missing.txt") | Sort-Object | Split-Path -Leaf) -join ' '
        Write-Host "Without a shadow copy: $(Get-SavedData $backup), missing: $lost"
        if ((Get-SavedData $backup) -notlike 'a.db*z.db' -or $lost -notlike 'exclusive.db*') { throw 'The backup without a shadow copy is wrong.' }
        if ((Test-HealthBackup) -notlike 'The newest backup misses*') { throw 'The health check does not report the missing files.' }
    } finally { $held | ForEach-Object { $_.Dispose() } }
    Unregister-ScheduledTask -TaskName 'PlusEMU nightly backup' -Confirm:$false
    Remove-Item $BackupScript

    # A rollback puts the files, their permissions and the database back, and leaves the stopped emulator stopped.
    Set-HotelPermissions
    Set-CmsPermissions
    function Get-Permissions {
        foreach ($file in 'client', 'client/index.html', 'client/assets/app.js', 'emulator/Plus Emulator.exe', 'emulator/Config', 'emulator/Config/config.json', 'cms/.env') {
            $rules = (Get-Acl "$HotelRoot/$file").Access | ForEach-Object { "$($_.IdentityReference) $($_.FileSystemRights) $($_.AccessControlType)" } | Sort-Object -Unique
            "${file}: $($rules -join ', ')"
        }
    }
    $permissions = @(Get-Permissions)
    Write-Host ($permissions -join "`n")
    if (@($permissions -like 'client/assets/app.js: *IIS_IUSRS*').Count -ne 1 -or $permissions -match '^(emulator/Config|cms/\.env).*\\(Users|Authenticated Users) ') { throw 'The hotel has wrong permissions before the rollback.' }
    Set-Content (Join-Path (New-Item -ItemType Directory "$HotelRoot/.previous").FullName 'file') 'mine'
    New-Record
    $snapshot = New-Snapshot $false
    Remove-Item (Get-RecordFile)
    Set-Content "$HotelRoot/client/index.html" 'changed'
    Sql 'CREATE TABLE plus.after_backup (id INT);'
    Invoke-Rollback
    if ($script:RollbackError) { throw "The rollback failed: $script:RollbackError" }
    if ((Get-Content "$HotelRoot/client/index.html") -ne 'client') { throw 'The rollback did not restore the client.' }
    if ("$(Sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'plus' AND table_name = 'after_backup'")".Trim() -ne '0') { throw 'The rollback did not restore the database.' }
    $restored = @(Get-Permissions)
    if (Compare-Object $permissions $restored) { throw "The rollback changed permissions: $($restored -join '; ')" }
    if ((Get-Content "$HotelRoot/.previous/file") -ne 'mine') { throw 'The rollback removed a folder of the owner.' }
    $open = @(Get-VisitorWrites)
    if ($open.Count) { throw "After the rollback another account can change: $($open -join ', ')" }
    if (Get-ChildItem $HotelRoot -Force -Filter '.update-*') { throw 'The rollback left its work folder.' }
    # A restore closes the settings of the website before they go to their place.
    $unpacked = Join-Path $HotelRoot '.restore'
    New-Item -ItemType Directory -Path "$unpacked\cms" | Out-Null
    Set-Content "$unpacked\cms\.env" 'APP_KEY=test'
    Set-RestoredPermissions $unpacked @('cms')
    $readers = @((Get-Acl "$unpacked\cms\.env").Access | ForEach-Object { "$($_.IdentityReference)" } | Sort-Object -Unique)
    if (($readers -join ', ') -ne 'BUILTIN\Administrators, NT AUTHORITY\SYSTEM') { throw "These accounts can use restored website settings: $($readers -join ', ')" }
    Remove-Item $unpacked -Recurse
    if ((Get-Service PlusEMU).Status -ne 'Stopped') { throw 'The rollback started an emulator that was stopped.' }
    Assert-HotelState $running

    # The backup of a client update has only the client, so a file that a plugin keeps to itself does not matter, and the database stays.
    New-Item -ItemType Directory -Force -Path "$HotelRoot/emulator/plugins" | Out-Null
    Set-Content "$HotelRoot/emulator/plugins/data.db" 'data'
    $lock = [IO.File]::Open("$HotelRoot/emulator/plugins/data.db", 'Open', 'ReadWrite', 'None')
    try {
        New-Record
        $snapshot = New-Snapshot $false $false @('client', 'client-themes')
        Remove-Item (Get-RecordFile)
        if (((Get-ChildItem $snapshot | Sort-Object Name).Name -join ' ') -ne 'files.tar.gz parts.txt SHA256SUMS versions.json') { throw "Wrong backup of a client update: $((Get-ChildItem $snapshot).Name)" }
        Set-Content "$HotelRoot/client/index.html" 'changed'
        Sql 'CREATE TABLE plus.after_backup (id INT);'
        Invoke-Rollback
    } finally { $lock.Dispose() }
    if ($script:RollbackError) { throw "The rollback of the client failed: $script:RollbackError" }
    if ((Get-Content "$HotelRoot/client/index.html") -ne 'client') { throw 'The rollback did not restore the client.' }
    if ("$(Sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'plus' AND table_name = 'after_backup'")".Trim() -ne '1') { throw 'The rollback of the client changed the database.' }
    if (Compare-Object $permissions @(Get-Permissions)) { throw "The rollback of the client changed permissions: $(@(Get-Permissions) -join '; ')" }
    Assert-HotelState $running

    # The scheduled task of the website counts while it runs, also when it was disabled in the meantime.
    $name = 'Atom CMS scheduler'
    if (Test-SchedulerRuns) { throw 'A scheduled task that waits counts as a task that runs.' }
    Set-ScheduledTask -TaskName $name -Action (New-ScheduledTaskAction -Execute "$env:windir\System32\ping.exe" -Argument '-n 120 127.0.0.1') | Out-Null
    Start-ScheduledTask -TaskName $name
    for ($i = 0; $i -lt 20 -and -not (Test-SchedulerRuns); $i++) { Start-Sleep 1 }
    if (-not (Test-SchedulerRuns)) { throw 'The running scheduled task was not seen.' }
    Disable-ScheduledTask -TaskName $name | Out-Null
    if (-not (Test-SchedulerRuns)) { throw 'The running scheduled task was not seen after it was disabled.' }
    Stop-ScheduledTask -TaskName $name
    for ($i = 0; $i -lt 20 -and (Test-SchedulerRuns); $i++) { Start-Sleep 1 }
    if (Test-SchedulerRuns) { throw 'A scheduled task that ended counts as a task that runs.' }
    Enable-ScheduledTask -TaskName $name | Out-Null
    # Only commands with the full path of this website count.
    $php = "$Downloads\php.exe"
    Copy-Item "$env:windir\System32\cmd.exe" $php
    $commands = @(foreach ($site in "$HotelRoot\cms", 'C:\Shop') { Start-Process $php "/c ping -n 60 127.0.0.1 >nul & rem $site\artisan queue:work" -PassThru -WindowStyle Hidden })
    try {
        $found = @(Get-WebsiteCommands | ForEach-Object { $_.ProcessId })
        if (($found -join ' ') -ne "$($commands[0].Id)") { throw "Wrong commands of this website: $($found -join ' '), not $($commands[0].Id)" }
    } finally { $commands | Stop-Process -Force }
    Assert-HotelState $running
} catch {
    Get-Service PlusManager, PlusManagerSystem -ErrorAction SilentlyContinue
    Get-ChildItem "$StateDir/manager-system/*.log" -ErrorAction SilentlyContinue | ForEach-Object { Get-Content $_ -Tail 20 }
    Get-ChildItem "$StateDir/manager/storage/logs/*.log" -ErrorAction SilentlyContinue | ForEach-Object { Get-Content $_ -Tail 6 }
    curl.exe -sS -o NUL -w '%{http_code} %{redirect_url}' https://manager.hotel.test/
    throw
}
