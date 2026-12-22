# Exercise the nightly backup against a fake database, without services, programs or network.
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
    $StateDir = Join-Path $testDir 'state'
    $StateFile = Join-Path $StateDir 'hotel.json'
    $BackupRoot = Join-Path $StateDir 'backups'
    $NightlyRoot = Join-Path $BackupRoot 'nightly'
    $LockFile = Join-Path $StateDir 'update.lock'
    $BackupScript = Join-Path $StateDir 'plusemu-backup.ps1'
    $BackupLog = Join-Path $StateDir 'backup.log'
    $KeepNightly = 7
    $KeepBackups = 3
    $BackupLockWait = 3600
    $script:Log = $BackupLog
    $script:Step = 0; $TotalSteps = 11
    $nightly = $NightlyRoot
    $PhpDir = Join-Path $testDir 'php'
    New-Item -ItemType Directory -Force "$StateDir/manager/storage/app" | Out-Null
    New-Item -ItemType File "$StateDir/manager/.plusemu-installer" | Out-Null
    Set-Content "$StateDir/manager/.env" 'APP_KEY=test'
    Set-Content "$StateDir/manager/storage/app/manager.sqlite" 'admin'
    function Copy-ManagerDatabase($Source, $Destination) { Copy-Item $Source $Destination }

    # External programs are replaced; everything else is the real installer code.
    function Sql([string]$Query, [string]$Database = '') { return '1' }
    function Invoke-DatabaseDump($File) { Set-Content $File 'CREATE TABLE users (id INT);' }
    # GNU tar has no ^ for the start of a path.
    function Invoke-Tar([string[]]$Arguments) { & tar @($Arguments -replace '^--exclude=\^(.*)\$$', '--exclude=$1') 2>&1 | Out-Null; return $LASTEXITCODE }
    function tar.exe { & tar @args }
    # The backup reads a shadow copy of the drive. This one is the hotel itself.
    $script:Copies = 0; $script:NoCopy = $false
    function Open-DriveCopy { if ($script:NoCopy) { throw 'no shadow copy' }; $script:Copies++; return $HotelRoot }
    function Close-DriveCopy { $script:Copies = 0 }
    function New-ScheduledTaskAction { return 'action' }
    function New-ScheduledTaskTrigger([switch]$Daily, $At) { if ($Daily) { return $At } }
    function New-ScheduledTaskSettingsSet([switch]$StartWhenAvailable) { $script:CatchUp = $StartWhenAvailable; return 'settings' }
    function Register-ScheduledTask([string]$TaskName, $Trigger) { $script:Registered = $TaskName; $script:Times = $Trigger }

    foreach ($file in @('emulator/Config/config.json', 'emulator/Plus Emulator.exe', 'emulator/backups/old.sql', 'client/configuration/ui-config.json',
                        'client/assets/index.js', 'cms/.env', 'cms/storage/app/public/avatar.png', 'cms/storage/logs/laravel.log',
                        'hotel-files/gamedata/ExternalTexts.json', 'hotel-files/assets/chair.hab', 'emulator/plugins/levels.dll',
                        'emulator/plugins/.data/levels/state.json', 'emulator/plugins/.staging/levels/levels.dll', 'client/plugins/battlepass/plugin.json',
                        'client/themes/neon/theme.json')) {
        $path = Join-Path $HotelRoot $file
        New-Item -ItemType Directory -Force -Path (Split-Path $path) | Out-Null
        Set-Content $path $file
    }
    New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
    Set-Content $StateFile '{"DbRootPassword": "x"}'
    Set-Content (Join-Path $StateDir 'versions.json') '{"EmulatorVersion": "v1"}'
    # The update's own snapshots share the backup folder.
    New-Item -ItemType Directory -Force -Path (Join-Path $BackupRoot '20260101-000000-000') | Out-Null

    function Get-Nightly { return @(Get-ChildItem $nightly -Directory | Sort-Object Name) }

    $old = New-Item -ItemType Directory -Force -Path (Join-Path $nightly '20200102-000000-000')
    $old.LastWriteTimeUtc = [datetime]::UtcNow.AddDays(-8)
    for ($i = 0; $i -lt 9; $i++) { Invoke-NightlyBackup; Start-Sleep -Milliseconds 5 }
    $backups = Get-Nightly
    Assert (-not (Test-Path $old.FullName)) 'Expired backup was kept'
    Assert ($backups.Count -eq 9) "Expected 9 recent backups, found $($backups.Count)"
    Assert ($backups[-1].Name -match '^\d{8}-\d{6}-\d{3}$') "Unexpected backup name $($backups[-1].Name)"
    $latest = $backups[-1].FullName
    $sql = Join-Path $testDir 'restored.sql'
    $in = [IO.File]::OpenRead((Join-Path $latest 'database.sql.gz'))
    $zip = New-Object IO.Compression.GZipStream($in, [IO.Compression.CompressionMode]::Decompress)
    $reader = New-Object IO.StreamReader($zip)
    $restored = $reader.ReadToEnd().Trim()
    $reader.Dispose()
    Assert ($restored -eq 'CREATE TABLE users (id INT);') 'The database dump was not saved'
    $files = @(& tar -tzf (Join-Path $latest 'hotel.tar.gz'))
    foreach ($kept in 'emulator/Config/config.json', 'client/configuration/ui-config.json', 'cms/.env', 'cms/storage/app/public/avatar.png', 'hotel-files/gamedata/ExternalTexts.json',
                      'emulator/plugins/levels.dll', 'emulator/plugins/.data/levels/state.json', 'client/plugins/battlepass/plugin.json', 'client/themes/neon/theme.json') {
        Assert ($files -contains $kept) "Missing from the backup: $kept"
    }
    # Files that come back with a download or an update are left out, and so are the emulator's staged plugin copies.
    foreach ($left in 'emulator/Plus Emulator.exe', 'emulator/backups/old.sql', 'client/assets/index.js', 'hotel-files/assets/chair.hab', 'cms/storage/logs/laravel.log',
                      'emulator/plugins/.staging/levels/levels.dll') {
        Assert ($files -notcontains $left) "Backed up a downloadable file: $left"
    }
    $settings = @(& tar -tzf (Join-Path $latest 'settings.tar.gz'))
    Assert (($settings -contains 'manager/.env') -and ($settings -contains 'manager/manager.sqlite')) 'Missing Manager recovery files'
    Assert (($settings -contains 'hotel.json') -and ($settings -contains 'versions.json')) 'The settings backup misses the state files'
    Assert (Test-Path (Join-Path $BackupRoot '20260101-000000-000')) 'Pruning removed an update snapshot'
    Remove-OldSnapshots
    Assert ((Get-Nightly).Count -eq 9) "The update's pruning removed nightly backups"

    # Updates of only the client never push out the backups that hold the database.
    foreach ($number in 1..4) {
        New-Item -ItemType Directory -Path (Join-Path $BackupRoot "2026010$number-000000-001"), (Join-Path $BackupRoot "2026020$number-000000-001") | Out-Null
        Set-Content (Join-Path $BackupRoot "2026020$number-000000-001/parts.txt") 'client'
    }
    Remove-OldSnapshots
    $left = (Get-ChildItem $BackupRoot -Directory -Filter '2026*-001' | Sort-Object Name).Name -join ' '
    Assert ($left -eq '20260102-000000-001 20260103-000000-001 20260104-000000-001 20260202-000000-001 20260203-000000-001 20260204-000000-001') "Wrong update backups left: $left"

    # An unfinished backup is removed by the next one.
    New-Item -ItemType Directory -Path (Join-Path $nightly '20260102-000000-000.partial') | Out-Null
    Invoke-NightlyBackup
    Assert (-not (Test-Path (Join-Path $nightly '20260102-000000-000.partial'))) 'An unfinished backup was kept'
    Assert ((Get-Nightly).Count -eq 10) 'Pruning after an unfinished backup failed'

    Assert ($script:Copies -eq 0) 'A shadow copy of the drive was kept'
    Assert (-not (Test-Path (Join-Path (Get-Nightly)[-1].FullName 'missing.txt'))) 'A complete backup names missing files'

    # Without a shadow copy, a file that cannot be read never costs the files next to it, and the backup names it.
    $script:NoCopy = $true
    $data = Join-Path $HotelRoot 'emulator/plugins/.data/levels'
    foreach ($file in 'a.db', 'locked [1].db', 'z.db') { Set-Content -LiteralPath (Join-Path $data $file) $file }
    $onWindows = $env:OS -eq 'Windows_NT'
    if (-not $onWindows) { & chmod 000 (Join-Path $data 'locked [1].db') }
    $open = if ($onWindows) { [IO.File]::Open((Join-Path $data 'locked [1].db'), 'Open', 'ReadWrite', 'None') }
    Invoke-NightlyBackup
    $latest = (Get-Nightly)[-1].FullName
    $files = @(& tar -tzf (Join-Path $latest 'hotel.tar.gz'))
    Assert (($files -contains 'emulator/plugins/.data/levels/a.db') -and ($files -contains 'emulator/plugins/.data/levels/z.db')) 'A locked file cost other files'
    Assert ((@(Get-Content (Join-Path $latest 'missing.txt')) -join ',') -eq 'emulator/plugins/.data/levels/locked [1].db') "Wrong list: $(Get-Content (Join-Path $latest 'missing.txt'))"
    Assert ((Get-Content $BackupLog -Raw).Contains('misses 1 file(s)')) 'The log does not name the missing file'
    if ($open) { $open.Dispose() }
    # tar can still fail on a file after the check. The backup compares its list with the archive.
    $tar = ${function:Invoke-Tar}
    function Invoke-Tar([string[]]$Arguments) {
        if (($Arguments -join ' ') -notlike '*hotel.tar.gz*') { & tar @Arguments; return $LASTEXITCODE }
        # A plugin makes a file after the first look at the folder.
        Set-Content -LiteralPath (Join-Path $data 'late.db') 'x'
        & tar --exclude=emulator/plugins/.data/levels/late.db --exclude=emulator/plugins/.data/levels/z.db "--exclude=emulator/plugins/.data/levels/$script:Lost" @Arguments
        return 1
    }
    Invoke-NightlyBackup
    Set-Content -LiteralPath (Join-Path $data "caf$([char]0xE9).db") 'x'
    $script:Lost = "caf$([char]0xE9).db"
    Invoke-NightlyBackup
    $named = @(Get-Content (Join-Path (Get-Nightly)[-1].FullName 'missing.txt') -Encoding UTF8)
    Assert ($named -contains 'emulator/plugins/.data/levels/z.db') 'A file that tar left out was not named'
    Assert ($named -contains "emulator/plugins/.data/levels/$script:Lost") 'A file with a special character in its name was not named'
    Assert ($named -contains 'emulator/plugins/.data/levels/late.db') 'A file that came during the backup was not named'
    Remove-Item -LiteralPath (Join-Path $data $script:Lost), (Join-Path $data 'late.db')
    Set-Item function:Invoke-Tar $tar
    # A second try that fails never costs the first archive.
    $script:Tries = 0
    function Invoke-Tar([string[]]$Arguments) {
        if (($Arguments -join ' ') -notlike '*hotel.tar.gz*') { & tar @Arguments; return $LASTEXITCODE }
        $script:Tries++
        if ($script:Tries -eq 1) { & tar --exclude=emulator/plugins/.data/levels/z.db @Arguments } else { Set-Content $Arguments[[array]::IndexOf($Arguments, '-czf') + 1] 'cut off' }
        return 1
    }
    function Get-SecondTry {
        $script:Tries = 0
        Invoke-NightlyBackup
        $latest = (Get-Nightly)[-1].FullName
        Assert (@(& tar -tzf (Join-Path $latest 'hotel.tar.gz')) -contains 'emulator/plugins/.data/levels/a.db') 'The first archive is gone'
        Assert (@(Get-Content (Join-Path $latest 'missing.txt')) -contains 'emulator/plugins/.data/levels/z.db') 'The first archive misses its list'
        Assert (-not (Get-ChildItem $latest -Filter '*.try')) 'The second try stayed'
        return $script:Tries
    }
    Assert ((Get-SecondTry) -eq 2) 'Expected a second try'
    $space = ${function:Get-FreeSpace}
    function Get-FreeSpace { if (Get-ChildItem $nightly -Recurse -Filter 'hotel.tar.gz' | Where-Object { $_.Directory.Name -like '*.partial' }) { return 2GB }; return 100GB }
    Assert ((Get-SecondTry) -eq 1) 'A second archive was written without space for it'
    Set-Item function:Get-FreeSpace $space
    Get-Nightly | Select-Object -Last 2 | Remove-Item -Recurse -Force
    Set-Item function:Invoke-Tar $tar
    # The space of an unfinished backup is free again before the check.
    New-Item -ItemType Directory -Path (Join-Path $nightly '20260102-000000-000.partial') | Out-Null
    function Get-FreeSpace { if (Get-ChildItem $nightly -Filter '*.partial') { return 1GB }; return 100GB }
    Invoke-NightlyBackup
    Get-Nightly | Select-Object -Last 1 | Remove-Item -Recurse -Force
    Set-Item function:Get-FreeSpace $space
    # The copy in R2 has the list too.
    Set-Content (Join-Path $StateDir 'r2.conf') '# bucket = plusemu-backups-0123456789ab'

    function Invoke-Rclone($Config, [string[]]$Arguments) { $script:Sent = @(& tar -tf $Arguments[1]) }
    Send-BackupToR2 (Get-Nightly)[-1].FullName
    Assert ($script:Sent -contains 'missing.txt') 'The copy in R2 does not name the missing files'
    Remove-Item (Join-Path $StateDir 'r2.conf'), (Join-Path $StateDir 'r2.last')
    Remove-Item -LiteralPath (Join-Path $data 'a.db'), (Join-Path $data 'locked [1].db'), (Join-Path $data 'z.db') -Force
    $script:NoCopy = $false
    Get-Nightly | Select-Object -Last 3 | Remove-Item -Recurse -Force

    # A running update holds the lock: the backup gives up without a new backup.
    $before = (Get-Nightly).Name -join ','
    $BackupLockWait = 1
    $update = [IO.File]::Open($LockFile, 'OpenOrCreate', 'ReadWrite', 'None')
    $failed = $false
    try { Invoke-NightlyBackup } catch { $failed = $true } finally { $update.Dispose() }
    Assert $failed 'A backup ran while an update held the lock'
    Assert (((Get-Nightly).Name -join ',') -eq $before) 'A backup was made while an update held the lock'
    $BackupLockWait = 3600

    # The installed command carries its own copy of the functions it needs.
    Write-BackupCommand *> $null
    $command = Get-Content $BackupScript -Raw
    $null = [scriptblock]::Create($command)
    foreach ($name in 'Invoke-NightlyBackup', 'Invoke-DatabaseDump', 'Invoke-Tar', 'Sql', 'Get-MariaDb', 'Find-MariaDb', 'Write-Log',
                      'Save-HotelFiles', 'Open-DriveCopy', 'Close-DriveCopy', 'Get-BackupFiles', 'Select-LockedFiles', 'Get-ArchiveEntries', 'Get-FreeSpace') {
        Assert ($command -match "(?m)^function $name \{") "The backup command misses $name"
    }
    Assert ($command.Contains("`$HotelRoot = '$HotelRoot'")) 'The backup command misses the hotel folder'
    Assert ($script:Registered -like '*PlusEMU nightly backup*') 'The backup task was not registered'
    Assert (($script:Times -join ',') -eq '04:00,10:00,16:00,22:00') 'Expected a backup every six hours'

    $config = Join-Path $StateDir 'r2.conf'
    $script:Answers = [Collections.Queue]::new()
    function Read-Host($Prompt, [switch]$AsSecureString) {
        $answer = $script:Answers.Dequeue()
        if ($AsSecureString) { return ConvertTo-SecureString $answer -AsPlainText -Force }
        return $answer
    }
    function Install-Rclone { $script:RcloneReady = $true }
    function Invoke-Rclone($Config, [string[]]$Arguments) {
        if ($script:FailR2) { throw 'R2 unavailable' }
        if ($Arguments[0] -eq 'copyto') {
            $script:Destination = $Arguments[2]
            $script:Uploads += @($Arguments[2])
            Copy-Item $Arguments[1] (Join-Path $testDir 'upload.tar')
        }
    }
    $CloudflareApi = 'https://api.cloudflare.test/client/v4'
    $accountId = 'a' * 32
    $groupId = 'b' * 32
    $keyId = 'c' * 32
    $secret = '84c2acdf2e712a73fa27215ba2ae8153340fb926c7dedca5a636148d4b71fb50'
    function Invoke-RestMethod($Method, $Uri, $Headers, $ContentType, $TimeoutSec, $Body) {
        Assert ($Headers.Authorization -ceq 'Bearer setup-token') 'Cloudflare setup token missing'
        $path = $Uri.Substring($CloudflareApi.Length)
        $payload = if ($Body) { $Body | ConvertFrom-Json }
        switch ("$Method $path") {
            'GET /accounts?per_page=2' {
                if ($script:Ambiguous) { return @{ success = $true; result = @(@{ id = $accountId }, @{ id = 'd' * 32 }) } }
                return @{ success = $true; result = @(@{ id = $accountId }) }
            }
            "GET /accounts/$accountId/tokens/permission_groups?name=Workers%20R2%20Storage%20Bucket%20Item%20Write" {
                return @{ success = $true; result = @(@{ name = 'Workers R2 Storage Bucket Item Write'; id = $groupId }) }
            }
            "POST /accounts/$accountId/r2/buckets" {
                $script:BucketName = $payload.name
                return @{ success = $true; result = $payload }
            }
            "PUT /accounts/$accountId/r2/buckets/$script:BucketName/lock" {
                if ($script:LockError) { throw 'Bucket lock failed' }
                $script:Rule = $payload.rules[0]
                return @{ success = $true }
            }
            "POST /accounts/$accountId/tokens" {
                $script:Policies = $payload.policies
                return @{ success = $true; result = @{ id = $keyId; value = 'bucket-only-token' } }
            }
            "DELETE /accounts/$accountId/r2/buckets/$script:BucketName" {
                $script:RemovedBucket = $script:BucketName
                return @{ success = $true }
            }
            "DELETE /accounts/$accountId/tokens/$keyId" {
                $script:Revoked = $true
                return @{ success = $true }
            }
            default { throw "Unexpected Cloudflare request: $Method $path" }
        }
    }
    foreach ($answer in 'yes', 'setup-token') { $script:Answers.Enqueue($answer) }
    Select-BackupDestination
    Assert $script:RcloneReady 'The installer did not prepare rclone'
    Assert ($BucketName -cmatch '^plusemu-backups-[0-9a-f]{12}$') 'Expected a new private bucket'
    Assert ($Rule.enabled -and $Rule.condition.type -eq 'Age' -and $Rule.condition.maxAgeSeconds -eq 604800 -and $Rule.prefix -ceq 'plusemu/') 'Missing seven-day lock'
    Assert ($Policies.Count -eq 1 -and $Policies[0].effect -eq 'allow' -and $Policies[0].permission_groups.Count -eq 1 -and $Policies[0].permission_groups[0].id -eq $groupId) 'Unexpected token permissions'
    $resources = $Policies[0].resources
    Assert ((@($resources.PSObject.Properties.Name) -join ',') -ceq "com.cloudflare.edge.r2.bucket.${accountId}_default_$BucketName") 'The token can access other buckets'
    $saved = Get-Content $config -Raw
    Assert ($saved.Contains("secret_access_key = $secret") -and $saved.Contains("access_key_id = $keyId")) 'Missing derived R2 credentials'
    Assert (-not $script:CloudflareToken -and "$saved $(Get-Content $BackupLog -Raw)" -notmatch 'setup-token|bucket-only-token') 'Cloudflare token was retained'
    Write-BackupCommand *> $null
    Assert (-not ((Get-Content $BackupScript -Raw).Contains($secret))) 'Task leaked R2 credentials'
    Invoke-NightlyBackup
    $latest = (Get-Nightly)[-1]
    Assert ($script:Destination -eq "r2:$BucketName/plusemu/$($latest.Name).tar") 'Wrong R2 destination'
    $upload = @(& tar -tf (Join-Path $testDir 'upload.tar'))
    Assert (($upload -join ',') -eq 'database.sql.gz,hotel.tar.gz,settings.tar.gz') 'R2 archive contents are incomplete'
    Assert (-not ((Get-Content $BackupLog -Raw).Contains($secret))) 'Log leaked R2 credentials'
    $workingBucket = $BucketName
    $script:FailR2 = $true
    $script:Answers.Enqueue('keep')
    Select-BackupDestination
    Assert ((Get-Content $config -Raw) -eq $saved) 'The existing R2 settings changed'
    $script:Ambiguous = $true
    $script:Answers.Enqueue('new')
    $env:PLUSEMU_CLOUDFLARE_TOKEN = 'setup-token'
    $failed = $false
    try { Select-BackupDestination } catch { $failed = $true }
    Assert ($failed -and -not $script:Revoked -and -not $env:PLUSEMU_CLOUDFLARE_TOKEN) 'Selected an account without a unique match'
    $script:Ambiguous = $false
    $script:LockError = $true
    foreach ($answer in 'new', 'setup-token') { $script:Answers.Enqueue($answer) }
    $failed = $false
    try { Select-BackupDestination } catch { $failed = $true }
    Assert ($failed -and $script:RemovedBucket -eq $BucketName -and $BucketName -ne $workingBucket -and -not $script:Revoked) 'Lock failure must roll back only the new bucket'
    $script:LockError = $false
    foreach ($answer in 'new', 'setup-token') { $script:Answers.Enqueue($answer) }
    $failed = $false
    try { Select-BackupDestination } catch { $failed = $true }
    Assert ($failed -and $script:Revoked -and $script:RemovedBucket -eq $BucketName -and $BucketName -ne $workingBucket -and (Get-Content $config -Raw) -eq $saved) 'Failed setup changed the R2 destination'
    $failed = $false
    try { Invoke-NightlyBackup } catch { $failed = $true }
    Assert ($failed -and (Get-Nightly).Count -eq 12) 'Failed upload must report failure and keep the local backup'
    Assert (-not (Get-ChildItem $nightly -File)) 'Upload left temporary files'
    $missed = (Get-Nightly | Sort-Object Name | Select-Object -Last 1).Name
    $script:FailR2 = $false
    $script:Uploads = @()
    Invoke-NightlyBackup
    Assert ($script:Uploads -contains "r2:$workingBucket/plusemu/$missed.tar") 'A failed R2 upload was never retried'
    Assert $script:CatchUp 'Missed backups must run after startup'
    $script:Answers.Enqueue('local')
    Select-BackupDestination
    Assert (-not (Test-Path $config)) 'Local storage still uses R2'
    Assert ((Get-Content $BackupLog -Raw).Contains("Revoke the previous $workingBucket")) 'Missing previous token reminder'
    Invoke-NightlyBackup
    Write-Host 'PowerShell hardening checks passed'
} finally {
    Remove-Item $testDir -Recurse -Force
}
