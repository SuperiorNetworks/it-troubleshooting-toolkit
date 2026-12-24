<#
.SYNOPSIS
Year-End Backup Copy - copies a backup folder to a USB drive for an offline yearly copy, then checks it

.DESCRIPTION
Name: year_end_backup_copy.ps1
Version: 3.23.0
Purpose: Copies the backup image files (StorageCraft or any backup folder) to a USB drive for the
         yearly offline copy, then checks every file. Never deletes anything.
Author: Dwain Henderson Jr. | Superior Networks LLC
Contact: (937) 985-2480
Copyright: 2026, Superior Networks LLC
Path: C:\ITTools\Scripts\year_end_backup_copy.ps1

What This Script Does:
  - Remembers the backup folder for this machine once it has been read (asks the first time, offers ImageManager folders it finds)
  - Finds the USB drive (or uses -DriveLetter)
  - Checks the backup folder can be read and the USB drive has enough free space
  - Copies with robocopy into <USB>:\YearEnd-Backup-<year>\ (safe to run again, it resumes)
  - Checks every file arrived with the same size, then checks each MD5 the backup software saved
  - Writes a file list, a README and a log on the USB drive
  - Can add a Windows task that opens this tool every Dec 31 at 9:00 AM

Input:
  - C:\ITTools\Config\year_end_backup_copy.json   saved backup folder for this machine
  - -Source        Backup folder (overrides and replaces the saved one)
  - -DriveLetter   USB drive letter, if the tool should not pick it
  - -Year          Year for the folder name (default: this year; in January, last year)
  - -CheckOnly     Show sizes and free space, copy nothing
  - -SkipHash      Skip the MD5 check (size check still runs)
  - -Yes           Do not ask questions (unattended and tests)
  - -AllowNonUsb   Allow a drive that is not USB (tests)
  - -RegisterYearlyReminder / -RemoveYearlyReminder

Output:
  - <USB>:\YearEnd-Backup-<year>\<backup folder name>\   the copied backup files
  - <USB>:\YearEnd-Backup-<year>\file-list.csv, README.txt, copy-log.txt, robocopy-log.txt
  - C:\ITTools\Scripts\Logs\year_end_backup_copy.log
  - Exit code 0 = copy good, 1 = stopped before copying, 2 = copy or check failed

Dependencies:
  - Windows PowerShell 4.0 or higher, robocopy.exe, schtasks.exe (all built into Windows)
  - Run as a user who can open the backup folder

Change Log:
2026-12-24 v3.23.0 - Initial release (Dwain Henderson Jr)
#>
[CmdletBinding()]
param(
    [string]$Source,
    [string]$DriveLetter,
    [int]$Year,
    [switch]$CheckOnly,
    [switch]$SkipHash,
    [switch]$Yes,
    [switch]$AllowNonUsb,
    [switch]$RegisterYearlyReminder,
    [switch]$RemoveYearlyReminder
)

$ScriptVersion = '3.23.0'
$TaskName      = 'SN Year-End Backup Copy'
$ConfigFolder  = 'C:\ITTools\Config'
$ConfigFile    = Join-Path $ConfigFolder 'year_end_backup_copy.json'
$LogFolder     = 'C:\ITTools\Scripts\Logs'
$ImLogFolders  = @('C:\Program Files (x86)\StorageCraft\ImageManager\Logs', 'C:\Program Files\StorageCraft\ImageManager\Logs')
$SkipFiles     = @('*.tmp')
$SpareBytes    = 2GB
$script:LogFiles = @()
$script:SourceToSave = ''

function Write-Step {
    param([string]$Text, [string]$Color = 'Gray')
    Write-Host $Text -ForegroundColor $Color
    $line = '{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Text
    foreach ($file in $script:LogFiles) { try { Add-Content -LiteralPath $file -Value $line -ErrorAction Stop } catch { } }
}

function Format-Size {
    param([double]$Bytes)
    if ($Bytes -ge 1GB) { return '{0:N1} GB' -f ($Bytes / 1GB) }
    return '{0:N1} MB' -f ($Bytes / 1MB)
}

function Wait-ForEnter {
    if (-not $Yes) { [void](Read-Host 'Press Enter to continue') }
}

function Stop-Tool {
    param([string]$Text, [int]$Code = 1)
    Write-Step ''
    Write-Step "STOPPED: $Text" 'Red'
    Write-Step 'Nothing was deleted. Send a picture of this window to Superior Networks.' 'Yellow'
    Wait-ForEnter
    exit $Code
}

function Get-UsbDrives {
    $found = @()
    try {
        foreach ($disk in @(Get-Disk -ErrorAction Stop | Where-Object { $_.BusType -eq 'USB' })) {
            foreach ($part in @(Get-Partition -DiskNumber $disk.Number -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter })) {
                $vol = Get-Volume -DriveLetter $part.DriveLetter -ErrorAction SilentlyContinue
                if ($vol) {
                    $found += [pscustomobject]@{ Letter = [string]$part.DriveLetter; Name = $disk.FriendlyName; Label = $vol.FileSystemLabel
                        Size = [double]$vol.Size; Free = [double]$vol.SizeRemaining }
                }
            }
        }
    } catch { Write-Step "Could not list disks ($($_.Exception.Message))." 'Yellow' }
    return $found
}

function Get-SourceFiles {
    param([string]$Root)
    $all = @(Get-ChildItem -LiteralPath $Root -Recurse -Force -ErrorAction Stop | Where-Object { -not $_.PSIsContainer })
    foreach ($pattern in $SkipFiles) { $all = @($all | Where-Object { $_.Name -notlike $pattern }) }
    return $all
}

# ImageManager names each managed folder's log "[server%share%folder]-N.log" or "[D_%folder]-N.log".
function Get-ImageManagerFolders {
    $found = @()
    foreach ($folder in $ImLogFolders) {
        if (-not (Test-Path -LiteralPath $folder)) { continue }
        foreach ($log in @(Get-ChildItem -LiteralPath $folder -Filter '*.log' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)) {
            if ($log.Name -notmatch '^\[(.+)\]-\d+\.log$') { continue }
            $parts = $Matches[1] -split '%'
            if ($parts[0] -match '^([A-Za-z])_$') { $path = $Matches[1] + ':\' + (($parts | Select-Object -Skip 1) -join '\') }
            else { $path = '\\' + ($parts -join '\') }
            if ($found -notcontains $path) { $found += $path }
        }
    }
    return $found
}

function Get-SavedSource {
    if (Test-Path -LiteralPath $ConfigFile) {
        try { return [string]((Get-Content -LiteralPath $ConfigFile -Raw | ConvertFrom-Json).Source) } catch { }
    }
    return ''
}

function Save-Source {
    param([string]$Path)
    try {
        if (-not (Test-Path -LiteralPath $ConfigFolder)) { New-Item -ItemType Directory -Path $ConfigFolder -Force -ErrorAction Stop | Out-Null }
        [pscustomobject]@{ Source = $Path; Saved = (Get-Date -Format 's'); SavedBy = $env:USERNAME } | ConvertTo-Json |
            Set-Content -LiteralPath $ConfigFile -Encoding UTF8 -ErrorAction Stop
    } catch { Write-Step "The backup folder could not be saved for next time ($($_.Exception.Message))." 'Yellow' }
}

function Select-Source {
    $saved = Get-SavedSource
    if ($Source) { if ($Source -ne $saved) { $script:SourceToSave = $Source }; return $Source }
    if ($saved) {
        if ($Yes) { return $saved }
        Write-Host "Saved backup folder: $saved"
        $answer = Read-Host 'Press Enter to use it, or type C to change it'
        if ($answer -notmatch '^(c|change)$') { return $saved }
    } elseif ($Yes) {
        Stop-Tool 'No backup folder is saved for this machine. Run the tool once without -Yes, or pass -Source.'
    }
    $choices = @(Get-ImageManagerFolders)
    if ($choices.Count -gt 0) {
        Write-Host ''
        Write-Host 'Backup folders ImageManager uses on this machine:' -ForegroundColor White
        for ($i = 0; $i -lt $choices.Count; $i++) { Write-Host ("  {0}. {1}" -f ($i + 1), $choices[$i]) }
    }
    Write-Host ''
    $typed = (Read-Host 'Type a number from the list, or the full path of the backup folder').Trim().Trim('"')
    $picked = $typed
    $number = 0
    if ([int]::TryParse($typed, [ref]$number) -and $number -ge 1 -and $number -le $choices.Count) { $picked = $choices[$number - 1] }
    if (-not $picked -or $picked -match '^\d+$') { Stop-Tool 'No backup folder was chosen.' }
    $script:SourceToSave = $picked
    return $picked
}

function Register-Reminder {
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    $xml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo><Description>Opens the Year-End Backup Copy tool every December 31. Superior Networks, (937) 985-2480.</Description></RegistrationInfo>
  <Triggers><CalendarTrigger><StartBoundary>2026-12-31T09:00:00</StartBoundary><Enabled>true</Enabled>
    <ScheduleByMonth><DaysOfMonth><Day>31</Day></DaysOfMonth><Months><December /></Months></ScheduleByMonth></CalendarTrigger></Triggers>
  <Principals><Principal id="Author"><UserId>$([Security.SecurityElement]::Escape($user))</UserId><LogonType>InteractiveToken</LogonType><RunLevel>LeastPrivilege</RunLevel></Principal></Principals>
  <Settings><MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy><DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries><StartWhenAvailable>true</StartWhenAvailable><Enabled>true</Enabled>
    <ExecutionTimeLimit>PT0S</ExecutionTimeLimit></Settings>
  <Actions Context="Author"><Exec><Command>powershell.exe</Command><Arguments>$([Security.SecurityElement]::Escape($arguments))</Arguments></Exec></Actions>
</Task>
"@
    $xmlFile = Join-Path $env:TEMP 'sn-yearend-task.xml'
    Set-Content -LiteralPath $xmlFile -Value $xml -Encoding Unicode
    & schtasks.exe /Create /TN $TaskName /XML $xmlFile /F | Out-Null
    $code = $LASTEXITCODE
    Remove-Item -LiteralPath $xmlFile -Force -ErrorAction SilentlyContinue
    if ($code -ne 0) { Write-Host 'The reminder could not be added.' -ForegroundColor Red; return $false }
    Write-Host "Reminder added: '$TaskName' opens this tool every Dec 31 at 9:00 AM for $env:USERNAME on $env:COMPUTERNAME." -ForegroundColor Green
    Write-Host 'It only opens when that person is signed in. If the day is missed, it opens at the next sign-in.'
    return $true
}

function Test-Reminder {
    & schtasks.exe /Query /TN $TaskName 2>$null | Out-Null
    return ($LASTEXITCODE -eq 0)
}

# ---------- yearly reminder switches ----------
if ($RemoveYearlyReminder) {
    & schtasks.exe /Delete /TN $TaskName /F
    exit $LASTEXITCODE
}
if ($RegisterYearlyReminder) {
    if (Register-Reminder) { exit 0 } else { exit 2 }
}

# ---------- start ----------
if (-not $Year) { $now = Get-Date; if ($now.Month -eq 1) { $Year = $now.Year - 1 } else { $Year = $now.Year } }
try {
    if (-not (Test-Path -LiteralPath $LogFolder)) { New-Item -ItemType Directory -Path $LogFolder -Force -ErrorAction Stop | Out-Null }
    $script:LogFiles += (Join-Path $LogFolder 'year_end_backup_copy.log')
} catch { }

Write-Host ''
Write-Host '  =================================================================' -ForegroundColor Cyan
Write-Host '                     SUPERIOR NETWORKS LLC                        ' -ForegroundColor White
Write-Host "             Year-End Backup Copy - Toolkit v$ScriptVersion              " -ForegroundColor Cyan
Write-Host '  =================================================================' -ForegroundColor Cyan
Write-Host ''
Write-Host '  Copies the server backups to a USB drive, then checks the copy.'
Write-Host '  It never deletes backups. If it stops, run it again and it resumes.'
Write-Host ''

$Source = Select-Source
Write-Step "Year-end backup copy $Year (v$ScriptVersion) on $env:COMPUTERNAME as $env:USERNAME" 'Cyan'
Write-Step "Backup folder: $Source"

# 1. Source
if (-not (Test-Path -LiteralPath $Source)) { Stop-Tool "The backup folder $Source cannot be opened from this machine with this account." }
try { $sourceFiles = Get-SourceFiles -Root $Source } catch { Stop-Tool "The backup folder could not be read: $($_.Exception.Message)" }
if ($sourceFiles.Count -eq 0) { Stop-Tool 'The backup folder is empty.' }
$sourceBytes = ($sourceFiles | Measure-Object Length -Sum).Sum
$newest = ($sourceFiles | Sort-Object LastWriteTime -Descending | Select-Object -First 1).LastWriteTime
Write-Step ("Found {0} files, {1}. Newest file: {2:yyyy-MM-dd h:mm tt}." -f $sourceFiles.Count, (Format-Size $sourceBytes), $newest)
if ($script:SourceToSave) { Save-Source $script:SourceToSave }
if ($newest -lt (Get-Date).AddDays(-3)) { Write-Step 'WARNING: the newest backup file is more than 3 days old. Tell Superior Networks. The copy can still be made.' 'Yellow' }

# 2. USB drive
$usbDrives = @(Get-UsbDrives)
if ($DriveLetter) {
    $DriveLetter = $DriveLetter.Substring(0, 1).ToUpper()
    if (-not (Test-Path -LiteralPath "${DriveLetter}:\")) { Stop-Tool "Drive ${DriveLetter}: was not found." }
    $isUsb = @($usbDrives | Where-Object { $_.Letter -eq $DriveLetter }).Count -gt 0
    if (-not $isUsb -and -not $AllowNonUsb) { Stop-Tool "Drive ${DriveLetter}: is not a USB drive." }
} elseif ($usbDrives.Count -eq 1) {
    $DriveLetter = $usbDrives[0].Letter
} elseif ($usbDrives.Count -eq 0) {
    Stop-Tool 'No USB drive was found. Plug in the USB drive, wait until Windows shows it, then start again.'
} else {
    Write-Step 'More than one USB drive is plugged in:' 'Yellow'
    $usbDrives | ForEach-Object { Write-Step ("  {0}:  {1}  '{2}'  {3} free of {4}" -f $_.Letter, $_.Name, $_.Label, (Format-Size $_.Free), (Format-Size $_.Size)) }
    if ($Yes) { Stop-Tool 'Use -DriveLetter to pick one.' }
    $DriveLetter = ((Read-Host 'Type the letter of the drive for this year').Trim() + ' ').Substring(0, 1).ToUpper()
    if (@($usbDrives | Where-Object { $_.Letter -eq $DriveLetter }).Count -eq 0) { Stop-Tool "Drive ${DriveLetter}: is not one of the USB drives." }
}
if ("${DriveLetter}:" -eq $env:SystemDrive) { Stop-Tool 'That is the Windows drive, not the USB drive.' }
if ($Source -match "^${DriveLetter}:") { Stop-Tool 'The backup folder is on that same drive. Pick a different USB drive.' }
$drive = New-Object System.IO.DriveInfo("${DriveLetter}:\")
if (@('NTFS', 'exFAT', 'ReFS') -notcontains $drive.DriveFormat) { Stop-Tool "Drive ${DriveLetter}: is formatted $($drive.DriveFormat). It must be NTFS or exFAT to hold large backup files." }

$destRoot = "${DriveLetter}:\YearEnd-Backup-$Year"
$dest     = Join-Path $destRoot (Split-Path $Source -Leaf)
Write-Step ("USB drive: {0}:  '{1}'  {2}  {3} free of {4}" -f $DriveLetter, $drive.VolumeLabel, $drive.DriveFormat, (Format-Size $drive.AvailableFreeSpace), (Format-Size $drive.TotalSize))
Write-Step "Copy goes to: $dest"

# 3. Space (files already on the USB drive with the same size do not need space)
$prefix = $Source.TrimEnd('\').Length + 1
$needBytes = 0
foreach ($file in $sourceFiles) {
    $target = Join-Path $dest $file.FullName.Substring($prefix)
    $have = -1
    if (Test-Path -LiteralPath $target) { $have = (Get-Item -LiteralPath $target -Force).Length }
    if ($have -ne $file.Length) { $needBytes += $file.Length; if ($have -gt 0) { $needBytes -= $have } }
}
Write-Step ("Still to copy: {0}. Free on the USB drive: {1}." -f (Format-Size $needBytes), (Format-Size $drive.AvailableFreeSpace))
if (($needBytes + $SpareBytes) -gt $drive.AvailableFreeSpace) {
    Stop-Tool ("The USB drive is too small. It needs {0} free and has {1}. Use a bigger or empty drive." -f (Format-Size ($needBytes + $SpareBytes)), (Format-Size $drive.AvailableFreeSpace))
}
if ($CheckOnly) { Write-Step 'Check only: everything looks ready. Nothing was copied.' 'Green'; exit 0 }

if (-not $Yes) {
    $answer = Read-Host "Start the copy to ${DriveLetter}: now? Type Y and press Enter"
    if ($answer -notmatch '^(y|yes)$') { Stop-Tool 'You did not type Y, so nothing was copied.' }
}

# 4. Copy
New-Item -ItemType Directory -Path $dest -Force | Out-Null
$script:LogFiles += (Join-Path $destRoot 'copy-log.txt')
Write-Step 'Copy started. This can take several hours. Leave this window open.' 'Cyan'
$started = Get-Date
$roboArgs = @($Source, $dest, '/E', '/J', '/COPY:DAT', '/DCOPY:DAT', '/R:3', '/W:15', '/NP', '/NDL', '/TEE', "/LOG+:$(Join-Path $destRoot 'robocopy-log.txt')", '/XF') + $SkipFiles
& robocopy.exe @roboArgs
$roboCode = $LASTEXITCODE
Write-Step ("Robocopy finished with code {0} after {1:N1} hours." -f $roboCode, ((Get-Date) - $started).TotalHours)
$failed = $roboCode -ge 8

# 5. Check sizes
$rows = @()
$missing = 0
foreach ($file in (Get-SourceFiles -Root $Source)) {
    $rel = $file.FullName.Substring($prefix)
    $target = Join-Path $dest $rel
    $have = -1
    if (Test-Path -LiteralPath $target) { $have = (Get-Item -LiteralPath $target -Force).Length }
    $state = 'MISSING or wrong size'
    if ($have -eq $file.Length) { $state = 'OK' } elseif ($file.LastWriteTime -gt $started) { $state = 'NEW (made during the copy)' }
    if ($state -like 'MISSING*') { $missing++; Write-Step "  Not right on the USB drive: $rel" 'Red' }
    $rows += [pscustomobject]@{ File = $rel; Bytes = $file.Length; Modified = $file.LastWriteTime.ToString('s'); SizeCheck = $state; Md5Check = '' }
}
if ($missing -gt 0) { $failed = $true }
$sizeGood = @($rows | Where-Object { $_.SizeCheck -eq 'OK' }).Count
Write-Step ("Size check: {0} of {1} files match." -f $sizeGood, $rows.Count)

# 6. Check MD5 against the .md5 files the backup software saved
$md5Bad = 0; $md5Good = 0
if (-not $SkipHash -and -not $failed) {
    $md5Files = @(Get-ChildItem -LiteralPath $dest -Recurse -Filter '*.md5' -Force | Where-Object { -not $_.PSIsContainer })
    Write-Step "MD5 check of $($md5Files.Count) files. A big file can take 1 to 2 hours." 'Cyan'
    $destPrefix = $dest.TrimEnd('\').Length + 1
    foreach ($md5File in $md5Files) {
        $dataFile = $md5File.FullName.Substring(0, $md5File.FullName.Length - 4)
        if (-not (Test-Path -LiteralPath $dataFile)) { continue }
        $text = [string](Get-Content -LiteralPath $md5File.FullName -Raw -ErrorAction SilentlyContinue)
        if ($text -notmatch '(?i)\b([0-9a-f]{32})\b') { continue }
        $expected = $Matches[1].ToUpper()
        $actual = (Get-FileHash -LiteralPath $dataFile -Algorithm MD5).Hash.ToUpper()
        $rel = $dataFile.Substring($destPrefix)
        $row = $rows | Where-Object { $_.File -eq $rel } | Select-Object -First 1
        if ($actual -eq $expected) { $md5Good++; if ($row) { $row.Md5Check = 'OK' } }
        else { $md5Bad++; if ($row) { $row.Md5Check = "FAILED expected $expected got $actual" }; Write-Step "  MD5 FAILED: $rel (expected $expected, got $actual)" 'Red' }
    }
    Write-Step "MD5 check: $md5Good good, $md5Bad failed."
    if ($md5Bad -gt 0) { $failed = $true }
}

# 7. File list and README on the USB drive
$rows | Export-Csv -LiteralPath (Join-Path $destRoot 'file-list.csv') -NoTypeInformation -Encoding UTF8
$result = 'GOOD'
if ($failed) { $result = 'FAILED - do not rely on this copy' }
$md5Line = "$md5Good good, $md5Bad failed"
if ($SkipHash) { $md5Line = 'skipped' }
$readme = @"
Year-end backup copy $Year
Made: $(Get-Date -Format 'yyyy-MM-dd h:mm tt') on $env:COMPUTERNAME by $env:USERNAME
Copied from: $Source
Files: $($rows.Count)   Size: $(Format-Size (($rows | Measure-Object Bytes -Sum).Sum))
Size check: $sizeGood of $($rows.Count) match
MD5 check: $md5Line
Result: $result

These are backup image files. Keep this drive unplugged and stored safely.
To restore from it, call Superior Networks, (937) 985-2480.
Tool: year_end_backup_copy.ps1 v$ScriptVersion (IT Troubleshooting Toolkit)
"@
Set-Content -LiteralPath (Join-Path $destRoot 'README.txt') -Value $readme -Encoding UTF8

Write-Step ''
if ($failed) {
    Write-Step 'RESULT: FAILED. The copy is not complete or a file did not check out.' 'Red'
    Write-Step 'You can start the tool again. It picks up where it stopped. If it fails twice, send this window to Superior Networks.' 'Yellow'
    Wait-ForEnter
    exit 2
}
Write-Step "RESULT: GOOD. The $Year year-end copy is on drive ${DriveLetter}:." 'Green'
Write-Step "Next: eject the drive, unplug it, label it 'Backup $Year-12-31' and store it." 'Green'
if (-not $Yes -and -not (Test-Reminder)) {
    $answer = Read-Host 'Have Windows open this tool every Dec 31 at 9:00 AM? Type Y for yes, or press Enter to skip'
    if ($answer -match '^(y|yes)$') { [void](Register-Reminder) }
}
Wait-ForEnter
exit 0
