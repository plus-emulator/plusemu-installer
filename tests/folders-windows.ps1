# Closes real folders for other Windows accounts and makes real backups of locked files. It changes accounts and folders of the PC.
param([switch]$DisposableRunner)
if (-not $DisposableRunner) { return }
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_OS -ne 'Windows') { throw 'Requires a disposable Windows runner.' }

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$installer = Get-Content "$root/install.ps1" -Raw
$entry = [scriptblock]::Create($installer).Ast.EndBlock.Statements[-1]
if ($entry -isnot [Management.Automation.Language.TryStatementAst]) { throw 'Cannot isolate setup functions.' }
. ([scriptblock]::Create($installer.Substring(0, $entry.Extent.StartOffset)))
function Assert($Condition, $Message) { if (-not $Condition) { throw $Message } }

New-Item -ItemType Directory -Force -Path $StateDir, $HotelRoot, $Downloads | Out-Null
Run icacls.exe $StateDir /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F'
try {
    $secure = ConvertTo-SecureString "Aa1!$(New-Secret 20)" -AsPlainText -Force
    New-LocalUser -Name visitor -Password $secure | Out-Null
    $visitor = New-Object pscredential "$env:COMPUTERNAME\visitor", $secure
    function Test-Visitor($Command) { return (Start-Process cmd.exe -ArgumentList "/c $Command" -Credential $visitor -WorkingDirectory $env:windir -WindowStyle Hidden -Wait -PassThru).ExitCode -eq 0 }
    function Test-VisitorWrite($Path) { return Test-Visitor "echo x>>`"$Path`"" }

    # An existing hotel with files that the other account made, and a link to a folder outside the hotel.
    $deep = "$HotelRoot\emulator\plugins\own\deep"
    New-Item -ItemType Directory -Force -Path $deep, "$HotelRoot\client", "$HotelRoot\emulator\Config", "$HotelRoot\many", 'C:\Outside' | Out-Null
    foreach ($file in "$deep\visitor.dll", "$HotelRoot\client\index.html", 'C:\Outside\file.txt') { Set-Content $file 'old' }
    New-Item -ItemType Junction -Path "$HotelRoot\client\outside" -Target 'C:\Outside' | Out-Null
    foreach ($path in $deep, "$deep\visitor.dll", 'C:\Outside\file.txt') { Run icacls.exe $path /setowner visitor /Q }
    # The rights of this folder leave administrators out.
    $private = "$HotelRoot\emulator\plugins\private"
    New-Item -ItemType Directory -Path $private | Out-Null
    Set-Content "$private\inside.txt" 'x'
    Run icacls.exe "$private\inside.txt" /setowner visitor /Q
    Run icacls.exe $private /setowner visitor /Q
    Run icacls.exe $private /inheritance:r /grant:r 'visitor:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' /Q
    Run icacls.exe "$HotelRoot\many" /grant 'visitor:(OI)(CI)M' /Q
    foreach ($number in 1..10000) { [IO.File]::WriteAllText("$HotelRoot\many\$number.txt", 'x') }
    $targets = "$HotelRoot\new.txt", "$deep\visitor.dll", "$deep\new.dll", "$HotelRoot\client\index.html"
    foreach ($target in $targets) { Assert (Test-VisitorWrite $target) "This check cannot find an open folder: $target" }
    $timer = [Diagnostics.Stopwatch]::StartNew()
    Close-Folder $HotelRoot
    Write-Host "Closed a hotel with 10000 files in $([int]$timer.Elapsed.TotalSeconds) seconds."
    Write-Host ((& icacls.exe $HotelRoot) -join "`n")
    $written = Get-Content $script:Log -Raw
    $sid = (Get-LocalUser visitor).SID.Value
    foreach ($path in "$HotelRoot\many", $private) { Assert ($written.Contains("Another account can change: $path ($sid)")) "The owner does not hear about the rights on $path" }
    Assert ((Get-Acl "$private\inside.txt").GetOwner([Security.Principal.SecurityIdentifier]).Value -eq 'S-1-5-32-544') 'A file in the private folder still belongs to another account.'
    Assert ((Get-Item $private).GetAccessControl('Owner').GetOwner([Security.Principal.SecurityIdentifier]).Value -eq 'S-1-5-32-544') 'The private folder still belongs to another account.'
    foreach ($target in $targets) { Assert (-not (Test-VisitorWrite $target)) "Another account can still change $target" }
    Assert (-not (Test-Visitor "icacls `"$deep\visitor.dll`" /grant visitor:F")) 'Another account can still change the rights of its old file.'
    Assert (Test-Visitor "type `"$HotelRoot\client\index.html`"") 'Another account can no longer read the client.'
    Assert (Test-VisitorWrite 'C:\Outside\file.txt') 'The rights of a folder outside the hotel changed.'
    Set-Content "$HotelRoot\client\index.html" 'admin'

    # What the owner of the hotel changes later stays, also when the folder inherits its rights again.
    Run icacls.exe "$HotelRoot\client" /grant 'visitor:(OI)(CI)M' /Q
    Run icacls.exe $HotelRoot /inheritance:e /Q
    Close-Folder $HotelRoot
    Assert (Test-VisitorWrite "$HotelRoot\client\index.html") 'The rights that the owner gave are gone.'
    Assert (Test-VisitorWrite "$HotelRoot\new.txt") 'The owner turned inheritance on, but it is off again.'
    Run icacls.exe $HotelRoot /inheritance:r /Q
    Run icacls.exe "$HotelRoot\client" /remove:g visitor /Q

    # Another administrator who runs the update can also edit the files.
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $list = "$StateDir\closed-folders.txt"
    Set-Content $list (Get-FolderId (Get-Item $HotelRoot))
    Run icacls.exe $HotelRoot /remove:g "*$me" /Q
    Close-Folder $HotelRoot
    Assert ((Get-Acl $HotelRoot).GetAccessRules($true, $false, [Security.Principal.SecurityIdentifier]) | Where-Object { $_.IdentityReference.Value -eq $me }) 'The second administrator got no rights.'
    Assert (@(Get-Content $list).Count -eq 2) "Wrong list: $(Get-Content $list)"

    # A folder with a copy of the rights of C:\ is open too.
    New-Item -ItemType Directory -Force -Path $PhpDir | Out-Null
    Set-Content "$PhpDir\php.exe" 'old'
    Run icacls.exe $PhpDir /inheritance:d /Q
    Assert (Test-VisitorWrite "$PhpDir\php.exe") 'This check has no open PHP folder.'
    Close-Folder $PhpDir
    Assert (-not (Test-VisitorWrite "$PhpDir\php.exe")) 'Another account can still change PHP.'

    # Rights that somebody gave a group by hand stay and are reported.
    $manual = 'C:\Manual'
    New-Item -ItemType Directory -Path $manual | Out-Null
    Run icacls.exe $manual /grant '*S-1-5-32-547:(OI)(CI)M' '*S-1-1-0:(W)' /Q
    Close-Folder $manual
    $kept = (Get-Item $manual).GetAccessControl('Access').GetAccessRules($true, $false, [Security.Principal.SecurityIdentifier]) |
        Where-Object { $_.IdentityReference.Value -eq 'S-1-5-32-547' -and ($_.FileSystemRights -band 'Modify') -eq 'Modify' }
    Assert $kept 'The rights that somebody gave a group are gone.'
    Assert ((Get-Content $script:Log -Raw).Contains("Another account can change: $manual (S-1-5-32-547)")) 'The owner does not hear about the rights of the group.'
    Assert ((Get-Content $script:Log -Raw).Contains("Another account can change: $manual (S-1-1-0)")) 'The owner does not hear about a small right of a group.'

    # A folder that is made again is closed again.
    Remove-Item $PhpDir -Recurse -Force
    Start-Sleep 16
    New-Item -ItemType Directory -Path $PhpDir | Out-Null
    Set-Content "$PhpDir\php.exe" 'old'
    Close-Folder $PhpDir
    Assert (-not (Test-VisitorWrite "$PhpDir\php.exe")) 'Another account can change a PHP folder that was made again.'

    # Backups.
    $state = [pscustomobject]@{ DbRootPassword = 'x' }
    Save-State
    New-Item -ItemType Directory -Force -Path "$HotelRoot/emulator/plugins/.data" | Out-Null
    function Sql { return '1' }
    function Invoke-DatabaseDump($File) { Set-Content $File 'CREATE TABLE users (id INT);' }
    # The backup runs as SYSTEM and has the files that a program keeps to itself.
    $data = "$HotelRoot/emulator/plugins/.data"
    # The same path in another folder is another file.
    New-Item -ItemType Directory -Force -Path "$HotelRoot/camera", "$HotelRoot/cms/storage/app/camera" | Out-Null
    foreach ($file in 'camera/1.png', 'cms/storage/app/camera/1.png') { Set-Content "$HotelRoot/$file" 'x' }
    foreach ($file in 'a.db', 'a.db$', 'exclusive.db', 'written.db', 'z.db') { Set-Content "$data/$file" $file }
    $held = @([IO.File]::Open("$data/exclusive.db", 'Open', 'ReadWrite', 'None'), [IO.File]::Open("$data/written.db", 'Open', 'ReadWrite', 'ReadWrite'),
        [IO.File]::Open("$HotelRoot/camera/1.png", 'Open', 'ReadWrite', 'None'), [IO.File]::Open("$data/a.db$", 'Open', 'ReadWrite', 'None'))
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
        if ((Get-SavedData $backup) -ne 'a.db written.db z.db' -or $lost -ne '1.png a.db$ exclusive.db') { throw 'The backup without a shadow copy is wrong.' }
        if (@(& tar.exe -tf "$($backup.FullName)/hotel.tar.gz") -notcontains 'cms/storage/app/camera/1.png') { throw 'A locked file cost a file with the same end of its path.' }
        if ((Test-HealthBackup) -notlike 'The newest backup misses*') { throw 'The health check does not report the missing files.' }
    } finally { $held | ForEach-Object { $_.Dispose() } }
    Write-Host 'PowerShell Windows folder and backup checks passed'
} catch {
    foreach ($file in $script:Log, $BackupLog) { if (Test-Path $file) { Get-Content $file -Tail 40 | Write-Host } }
    throw
}
