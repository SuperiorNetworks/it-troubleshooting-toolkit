<#
.SYNOPSIS
Year-End Backup Copy - copies a backup folder to a USB drive for an offline yearly copy, then checks it

.DESCRIPTION
Name: year_end_backup_copy.ps1
Version: 3.26.2
Purpose: Copies the backup image files (StorageCraft or any backup folder) to a USB drive for the
         yearly offline copy, then checks every file. Never deletes anything.
Author: Dwain Henderson Jr. | Superior Networks LLC
Contact: (937) 985-2480
Copyright: 2026, Superior Networks LLC
Path: C:\ITTools\Scripts\year_end_backup_copy.ps1

What This Script Does:
  - Remembers the backup folder for this machine once it has been read (asks the first time, offers ImageManager folders it finds)
  - Finds the USB drive (or uses -DriveLetter)
  - If the backup folder is a network share that does not open, signs in to it (Windows asks for the
    password; it is never saved)
  - Checks the backup folder can be read and the USB drive has enough free space
  - Copies with robocopy (unbuffered, one file at a time) into <USB>:\YearEnd-Backup-<year>\ (safe to run again, it resumes)
  - Shows progress every 60 seconds: file in work, amount done, speed, files left, time left
  - Checks every file arrived with the same size, then checks each MD5 the backup software saved
  - Puts the restore programs on the USB drive (folder Recovery-Tools) while the backups copy, when this machine has
    a saved ToolsUrl and the drive does not have them yet; checks each download
  - Signs out of the network share (ShareUser) as soon as the source is no longer needed
  - Writes a file list, a README and a log on the USB drive
  - Shows a short certificate when the copy is good and every file passed the MD5 check
  - Can add a Windows task that opens this tool every Dec 31 at 9:00 AM

Input:
  - C:\ITTools\Config\year_end_backup_copy.json   saved source (backup folder) for this machine, and an
                                                   optional "Label" shown in the menu and the banner, and an optional
                                                   "ShareUser" (user name for a network share; no password), and an optional
                                                   "ToolsUrl" (private web folder with the three Arcserve files;
                                                   never shown or logged)
  - -Source        Backup folder (overrides and replaces the saved one)
  - -DriveLetter   USB drive letter, if the tool should not pick it
  - -Year          Year for the folder name (default: this year; in January, last year)
  - -CheckOnly     Show sizes and free space, copy nothing
  - -SkipHash      Skip the MD5 check (size check still runs)
  - -ProgressSeconds  Seconds between progress lines (default 60)
  - -Yes           Do not ask questions (unattended and tests)
  - -AllowNonUsb   Allow a drive that is not USB (tests)
  - -RegisterYearlyReminder / -RemoveYearlyReminder

Output:
  - <USB>:\YearEnd-Backup-<year>\<backup folder name>\   the copied backup files
  - <USB>:\Recovery-Tools\   Arcserve installers and the Microsoft ADK offline files (about 6 GB)
  - <USB>:\YearEnd-Backup-<year>\file-list.csv, README.txt, copy-log.txt, robocopy-log.txt
  - C:\ITTools\Scripts\Logs\year_end_backup_copy.log
  - Exit code 0 = copy good, 1 = stopped before copying, 2 = copy or check failed

Dependencies:
  - Windows PowerShell 4.0 or higher, robocopy.exe, schtasks.exe (all built into Windows)
  - Run as a user who can open the backup folder

Change Log:
2026-12-24 v3.23.0 - Initial release (Dwain Henderson Jr)
2026-12-27 v3.24.0 - Source and Destination labels; live progress every 60 seconds (speed, files left, time left) for the copy and the MD5 check; optional machine label from the config file (Dwain Henderson Jr)
2026-12-30 v3.26.0 - Signs in to a network share that does not open, with the user name saved on this machine (Dwain Henderson Jr)
2026-12-31 v3.26.1 - MD5 check finds the file for each X.md5 (X.spi / X.spf); never says GOOD when it checked 0 files (Dwain Henderson Jr)
2027-01-01 v3.26.2 - Signs out of the network share when the tool is done with it, also when it stops early (Dwain Henderson Jr)
2027-01-01 Unreleased - Shows a short certificate (drive record, what was checked) when a copy passes its MD5 check; puts the Recovery-Tools folder on the USB drive while the backups copy (Dwain Henderson Jr)
#>
[CmdletBinding()]
param(
    [string]$Source,
    [string]$DriveLetter,
    [int]$Year,
    [switch]$CheckOnly,
    [switch]$SkipHash,
    [int]$ProgressSeconds = 60,
    [switch]$Yes,
    [switch]$AllowNonUsb,
    [switch]$RegisterYearlyReminder,
    [switch]$RemoveYearlyReminder
)

$ScriptVersion = '3.26.2'
$TaskName      = 'SN Year-End Backup Copy'
$ConfigFolder  = 'C:\ITTools\Config'
$ConfigFile    = Join-Path $ConfigFolder 'year_end_backup_copy.json'
$LogFolder     = 'C:\ITTools\Scripts\Logs'
$ImLogFolders  = @('C:\Program Files (x86)\StorageCraft\ImageManager\Logs', 'C:\Program Files\StorageCraft\ImageManager\Logs')
$SkipFiles     = @('*.tmp')
$SpareBytes    = 2GB
$ToolsBytes    = 6GB
# Restore programs for the USB drive. The Arcserve files come from this machine's saved ToolsUrl, the rest from Microsoft.
$ToolFiles = @(
    [pscustomobject]@{ Name = 'ShadowProtect_SPX-7.5.18-2_win64.msi'; Bytes = 69996544;   Sha256 = '85eccd385adafc462f1cfc78c3f32ba89956d68fde023596fb3923db08426cca' }
    [pscustomobject]@{ Name = 'ReBuilder_Setup-1.1.14.exe';           Bytes = 176324400;  Sha256 = '70517017bda0f907a6268d62b63af3abb0899f4ea8bd4003d90c7d2b0200f3e4' }
    [pscustomobject]@{ Name = 'SCRE-linux_x64-2.3.2.iso';             Bytes = 1853882368; Sha256 = 'a1d79d1f462b1500a052e1470c0a59d4ca7d046b3936df7cee1d0e1683f6fa13' }
)
$ToolLayouts = @(
    [pscustomobject]@{ Folder = 'Windows-ADK-22H2\ADK';         Setup = 'adksetup.exe';      Url = 'https://download.microsoft.com/download/8cf6cfec-5fa8-44cb-b7cc-a024482729d6/adk/adksetup.exe' }
    [pscustomobject]@{ Folder = 'Windows-ADK-22H2\WinPE-addon'; Setup = 'adkwinpesetup.exe'; Url = 'https://download.microsoft.com/download/17ac4263-5816-4f1b-8131-87c4d5a3331f/adkwinpeaddons/adkwinpesetup.exe' }
)
$script:ToolsJob = $null
$script:ToolsState = ''
$script:LogFiles = @()
$script:SourceToSave = ''
$script:SignedInToShare = $false
$script:ShareClosed = $false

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

function Format-Span {
    param([double]$Seconds)
    if ($Seconds -lt 60) { return 'less than 1 min' }
    if ($Seconds -lt 90) { return 'about 1 min' }
    $minutes = [int][math]::Round($Seconds / 60)
    if ($minutes -lt 60) { return "about $minutes min" }
    return ('about {0} h {1} min' -f [int][math]::Floor($minutes / 60), ($minutes % 60))
}

# Speed over the last few progress lines, so the time left follows what the drive is doing now.
function Get-RecentSpeed {
    param([object[]]$Samples)
    if ($Samples.Count -lt 2) { return 0 }
    $first = $Samples[0]; $last = $Samples[$Samples.Count - 1]
    $seconds = ($last.Time - $first.Time).TotalSeconds
    if ($seconds -le 0) { return 0 }
    return [math]::Max(0, ($last.Bytes - $first.Bytes) / $seconds)
}

function Write-ProgressLine {
    param([string]$Verb, [string]$Name, [double]$DoneBytes, [double]$TotalBytes, [double]$Speed, [int]$FilesLeft)
    $percent = 0
    if ($TotalBytes -gt 0) { $percent = [math]::Min(100, [math]::Floor(100 * $DoneBytes / $TotalBytes)) }
    $left = 'time left: working it out'
    if ($Speed -gt 0) {
        $seconds = [math]::Max(0, ($TotalBytes - $DoneBytes) / $Speed)
        $left = '{0} left, done near {1:h:mm tt}' -f (Format-Span $seconds), (Get-Date).AddSeconds($seconds)
    }
    $filesText = "$FilesLeft files left"
    if ($FilesLeft -eq 1) { $filesText = '1 file left' }
    Write-Step ('{0:h:mm tt}  {1}: {2} | {3} of {4} ({5}%) | {6:N0} MB/s | {7} | {8}' -f (Get-Date), $Verb, $Name,
        (Format-Size $DoneBytes), (Format-Size $TotalBytes), $percent, ($Speed / 1MB), $filesText, $left)
}

# A file is done when the destination has the same size and the same time stamp (robocopy sets the time last).
function Test-FileCopied {
    param($SourceFile, [string]$Target)
    if (-not (Test-Path -LiteralPath $Target)) { return $false }
    $item = Get-Item -LiteralPath $Target -Force
    if ($item.Length -ne $SourceFile.Length) { return $false }
    return ([math]::Abs(($item.LastWriteTimeUtc - $SourceFile.LastWriteTimeUtc).TotalSeconds) -le 2)
}

function Get-Md5WithProgress {
    param([string]$Path, [string]$Name, [double]$DoneBefore, [double]$TotalBytes, [int]$FilesLeft)
    $md5 = [System.Security.Cryptography.MD5]::Create()
    $stream = New-Object System.IO.FileStream($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read, 4MB, [System.IO.FileOptions]::SequentialScan)
    try {
        $buffer = New-Object byte[] (4MB)
        $done = [double]0
        while (($read = $stream.Read($buffer, 0, $buffer.Length)) -gt 0) {
            [void]$md5.TransformBlock($buffer, 0, $read, $null, 0)
            $done += $read
            if (((Get-Date) - $script:HashTick).TotalSeconds -ge $ProgressSeconds) {
                $script:HashTick = Get-Date
                $script:HashSamples = @($script:HashSamples + [pscustomobject]@{ Time = (Get-Date); Bytes = ($DoneBefore + $done) } | Select-Object -Last 6)
                Write-ProgressLine 'Checking' $Name ($DoneBefore + $done) $TotalBytes (Get-RecentSpeed $script:HashSamples) $FilesLeft
            }
        }
        [void]$md5.TransformFinalBlock($buffer, 0, 0)
        return ([System.BitConverter]::ToString($md5.Hash) -replace '-', '')
    } finally { $stream.Dispose(); $md5.Dispose() }
}

# Finds the file a .md5 belongs to. StorageCraft saves "X.md5" beside "X.spi" or "X.spf" (not "X"),
# so look at the name written inside the .md5 first, then X, then any single X.* file.
function Find-Md5DataFile {
    param($Md5File, [string]$Text)
    $dir = $Md5File.DirectoryName
    $base = $Md5File.Name.Substring(0, $Md5File.Name.Length - 4)
    if ($Text -match '(?m)^\s*[0-9a-fA-F]{32}\s+\*?([^\r\n]+?)\s*$') {
        $leaf = ($Matches[1].Trim() -split '[\\/]')[-1]
        if ($leaf) {
            $candidate = Join-Path $dir $leaf
            if ((Test-Path -LiteralPath $candidate -PathType Leaf) -and ($candidate -notlike '*.md5')) { return $candidate }
        }
    }
    $candidate = Join-Path $dir $base
    if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    $others = @(Get-ChildItem -LiteralPath $dir -File -Force | Where-Object { $_.Name.StartsWith($base + '.', [StringComparison]::OrdinalIgnoreCase) -and $_.Extension -ne '.md5' })
    if ($others.Count -eq 1) { return $others[0].FullName }
    return $null
}

# ---------- restore programs on the USB drive ----------
# Ready = every file is there and no earlier download was cut short (the marker file is removed only at the end).
function Test-ToolsReady {
    param([string]$Root)
    if (-not (Test-Path -LiteralPath $Root)) { return $false }
    if (Test-Path -LiteralPath (Join-Path $Root 'NOT-FINISHED.txt')) { return $false }
    foreach ($tool in $ToolFiles) {
        $path = Join-Path $Root $tool.Name
        if (-not (Test-Path -LiteralPath $path) -or (Get-Item -LiteralPath $path -Force).Length -ne $tool.Bytes) { return $false }
    }
    foreach ($layout in $ToolLayouts) { if (-not (Test-Path -LiteralPath (Join-Path (Join-Path $Root $layout.Folder) $layout.Setup))) { return $false } }
    return $true
}

# Runs beside the copy. Each output line is shown in the window; the last one is DONE or FAILED.
$ToolsWork = {
    param([string]$Root, [string]$BaseUrl, [string]$FilesJson, [string]$LayoutsJson)
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    # Errors never include the address: it is private.
    function Get-WebFile {
        param([string]$Url, [string]$Path, [string]$Name)
        for ($try = 1; $try -le 3; $try++) {
            $client = New-Object System.Net.WebClient
            try { $client.DownloadFile($Url, $Path); return }
            catch {
                $why = 'no connection'
                $inner = $_.Exception.GetBaseException()
                if ($inner -is [System.Net.WebException] -and $inner.Response) { $why = 'web answer ' + [int]$inner.Response.StatusCode }
                elseif ($inner -is [System.IO.IOException]) { $why = 'the download or the USB drive stopped' }
                if ($try -eq 3) { throw "$Name could not be downloaded ($why)" }
                Start-Sleep -Seconds 10
            } finally { $client.Dispose() }
        }
    }
    try {
        New-Item -ItemType Directory -Path $Root -Force | Out-Null
        $marker = Join-Path $Root 'NOT-FINISHED.txt'
        Set-Content -LiteralPath $marker -Value 'The restore programs are still being downloaded, or the download was cut short. Run the year-end copy tool again.'
        foreach ($tool in @($FilesJson | ConvertFrom-Json | ForEach-Object { $_ })) {
            $path = Join-Path $Root $tool.Name
            if ((Test-Path -LiteralPath $path) -and (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -eq $tool.Sha256) { "$($tool.Name) is already there and checks out."; continue }
            Get-WebFile ($BaseUrl.TrimEnd('/') + '/' + $tool.Name) $path $tool.Name
            if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $tool.Sha256) { throw "$($tool.Name) arrived but is not the right file (SHA-256 does not match)" }
            "$($tool.Name) saved and checked."
        }
        foreach ($layout in @($LayoutsJson | ConvertFrom-Json | ForEach-Object { $_ })) {
            $setup = Join-Path $env:TEMP ('sn-' + $layout.Setup)
            Get-WebFile $layout.Url $setup $layout.Setup
            $sign = Get-AuthenticodeSignature -LiteralPath $setup
            if ($sign.Status -ne 'Valid' -or $sign.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') { throw "$($layout.Setup) is not signed by Microsoft" }
            # /layout only downloads the files. It installs nothing on this machine.
            $run = Start-Process -FilePath $setup -ArgumentList "/quiet /layout `"$(Join-Path $Root $layout.Folder)`"" -PassThru -Wait
            Remove-Item -LiteralPath $setup -Force -ErrorAction SilentlyContinue
            if ($run.ExitCode -ne 0) { throw "the Microsoft download for $($layout.Folder) ended with code $($run.ExitCode)" }
            "$($layout.Folder) saved (Microsoft)."
        }
        Remove-Item -LiteralPath $marker -Force
        'DONE'
    } catch { "FAILED: $($_.Exception.Message)" }
}

function Start-Tools {
    param([string]$Root, [string]$Url)
    Write-Step 'Recovery tools: downloading to the USB drive (about 6 GB) while the backups copy.' 'Cyan'
    $script:ToolsState = 'RUNNING'
    $script:ToolsJob = Start-Job -ScriptBlock $ToolsWork -ArgumentList $Root, $Url, (ConvertTo-Json $ToolFiles), (ConvertTo-Json $ToolLayouts)
}

# Shows what the download has said since the last look.
function Show-Tools {
    if (-not $script:ToolsJob -or $script:ToolsState -ne 'RUNNING') { return }
    $ended = $script:ToolsJob.State -ne 'Running'
    foreach ($text in @(Receive-Job $script:ToolsJob -ErrorAction SilentlyContinue)) {
        if ($text -eq 'DONE') { $script:ToolsState = 'READY'; Write-Step 'Recovery tools: all files are on the USB drive.' 'Green' }
        elseif ($text -like 'FAILED*') { $script:ToolsState = 'FAILED'; Write-Step "Recovery tools $text. The backup copy goes on." 'Yellow' }
        else { Write-Step "Recovery tools: $text" }
    }
    if ($ended -and $script:ToolsState -eq 'RUNNING') { $script:ToolsState = 'FAILED'; Write-Step 'Recovery tools FAILED: the download stopped. The backup copy goes on.' 'Yellow' }
}

function Wait-Tools {
    $until = (Get-Date).AddHours(2)
    while ($script:ToolsState -eq 'RUNNING' -and (Get-Date) -lt $until) {
        [void](Wait-Job $script:ToolsJob -Timeout $ProgressSeconds)
        Show-Tools
        if ($script:ToolsState -eq 'RUNNING') { Write-Step ('{0:h:mm tt}  Recovery tools: still downloading. Leave this window open.' -f (Get-Date)) }
    }
    if ($script:ToolsState -eq 'RUNNING') { Stop-Job $script:ToolsJob; $script:ToolsState = 'FAILED'; Write-Step 'Recovery tools FAILED: not done after 2 more hours.' 'Yellow' }
}

# Drive size the way it is printed on the box (1 TB = 1,000,000,000,000 bytes).
function Format-DriveSize {
    param([double]$Bytes)
    if ($Bytes -ge 0.95e12) { return '{0:0.#} TB' -f ($Bytes / 1e12) }
    return '{0:N0} GB' -f ($Bytes / 1e9)
}

# Same headings and wording as the paper certificate. Uses only what this run already worked out.
function Write-Certificate {
    param([string]$DriveText, [double]$Bytes)
    $line = '  ' + ('=' * 74)
    $long = 'MMMM d, yyyy'
    $title = "Year $Year"
    if ($machineLabel) { $title = "$machineLabel - Year $Year" }
    Write-Step ''
    Write-Step $line 'Cyan'
    foreach ($text in @('Certificate of Year-End Backup', $title)) { Write-Step ((' ' * [math]::Max(2, [int]((78 - $text.Length) / 2))) + $text) 'White' }
    Write-Step $line 'Cyan'
    Write-Step '  This certifies that the USB drive below holds the backup images listed here.'
    Write-Step "  $md5Good images passed the file check, 0 failed. No test restore has been done yet."
    Write-Step ''
    Write-Step '  DRIVE RECORD' 'Cyan'
    Write-Step "  Label          $driveLabel"
    Write-Step "  Drive          $DriveText"
    Write-Step "  Folder         $($dest.Substring(3))"
    Write-Step ('  Holds          {0:N0} files, {1}' -f $sizeGood, (Format-Size $Bytes))
    Write-Step ("  Newest file    {0:$long}, {0:h:mm tt} (when it was saved)" -f $newest)
    Write-Step ''
    Write-Step '  WHAT WAS CHECKED' 'Cyan'
    Write-Step "  File check     $md5Good of $md5Good images passed (MD5)"
    Write-Step "  Size check     $sizeGood of $($rows.Count) files match"
    Write-Step ("  Finished       {0:$long}, {0:h:mm tt}" -f (Get-Date))
    Write-Step '  Test restore   Not done yet. Only a test restore proves the files work.'
    Write-Step ''
    if ($script:ToolsState -eq 'READY') {
        Write-Step '  IF YOU NEED SOMETHING BACK' 'Cyan'
        Write-Step '  Recovery tools The folder Recovery-Tools on this USB drive holds the tools'
        Write-Step '                 for recovery.'
        Write-Step ''
    } elseif ($script:ToolsState -eq 'FAILED') {
        Write-Step '  IF YOU NEED SOMETHING BACK' 'Cyan'
        Write-Step '  Recovery tools NOT complete on this drive. Run the tool again to finish them.' 'Yellow'
        Write-Step ''
    }
    Write-Step '  Care: Keep it unplugged in a locked, dry place, preferably offsite.'
    Write-Step '  Do not erase it.'
    Write-Step ("  Issued by Superior Networks LLC, {0:$long}" -f (Get-Date))
    Write-Step $line 'Cyan'
}

function Wait-ForEnter {
    if (-not $Yes) { [void](Read-Host 'Press Enter to continue') }
}

function Stop-Tool {
    param([string]$Text, [int]$Code = 1)
    Disconnect-Share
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

function Get-SavedValue {
    param([string]$Name)
    if (Test-Path -LiteralPath $ConfigFile) {
        try { return [string]((Get-Content -LiteralPath $ConfigFile -Raw | ConvertFrom-Json).$Name) } catch { }
    }
    return ''
}

function Get-SavedSource { return (Get-SavedValue 'Source') }

function Save-Source {
    param([string]$Path)
    try {
        if (-not (Test-Path -LiteralPath $ConfigFolder)) { New-Item -ItemType Directory -Path $ConfigFolder -Force -ErrorAction Stop | Out-Null }
        $label = Get-SavedValue 'Label'
        $shareUser = Get-SavedValue 'ShareUser'
        $toolsUrl = Get-SavedValue 'ToolsUrl'
        [pscustomobject]@{ Source = $Path; Label = $label; ShareUser = $shareUser; ToolsUrl = $toolsUrl; Saved = (Get-Date -Format 's'); SavedBy = $env:USERNAME } | ConvertTo-Json |
            Set-Content -LiteralPath $ConfigFile -Encoding UTF8 -ErrorAction Stop
    } catch { Write-Step "The source could not be saved for next time ($($_.Exception.Message))." 'Yellow' }
}

function Select-Source {
    $saved = Get-SavedSource
    if ($Source) { if ($Source -ne $saved) { $script:SourceToSave = $Source }; return $Source }
    if ($saved) {
        if ($Yes) { return $saved }
        Write-Host "Saved source (backup folder): $saved"
        $answer = Read-Host 'Press Enter to use it, or type C to change it'
        if ($answer -notmatch '^(c|change)$') { return $saved }
    } elseif ($Yes) {
        Stop-Tool 'No source (backup folder) is saved for this machine. Run the tool once without -Yes, or pass -Source.'
    }
    $choices = @(Get-ImageManagerFolders)
    if ($choices.Count -gt 0) {
        Write-Host ''
        Write-Host 'Backup folders ImageManager uses on this machine:' -ForegroundColor White
        for ($i = 0; $i -lt $choices.Count; $i++) { Write-Host ("  {0}. {1}" -f ($i + 1), $choices[$i]) }
    }
    Write-Host ''
    $typed = (Read-Host 'Source: type a number from the list, or the full path of the backup folder').Trim().Trim('"')
    $picked = $typed
    $number = 0
    if ([int]::TryParse($typed, [ref]$number) -and $number -ge 1 -and $number -le $choices.Count) { $picked = $choices[$number - 1] }
    if (-not $picked -or $picked -match '^\d+$') { Stop-Tool 'No source (backup folder) was chosen.' }
    $script:SourceToSave = $picked
    return $picked
}

# A network share may need its own sign-in. net.exe asks for the password, so it is never stored or logged.
function Connect-Share {
    param([string]$Path)
    if ($Path -notmatch '^(\\\\[^\\]+\\[^\\]+)') { return }
    $share = $Matches[1]
    $user = Get-SavedValue 'ShareUser'
    if (-not $user) { $user = (Read-Host "User name for $share (press Enter to skip)").Trim() }
    if (-not $user) { return }
    Write-Step "Signing in to $share as $user. Type the password when asked; nothing shows while you type."
    & net.exe use $share "/user:$user" * /persistent:no
    if ($LASTEXITCODE -ne 0) { Write-Step "The sign-in to $share did not work." 'Yellow' } else { $script:SignedInToShare = $true }
}

# Ends the share sign-in when the source is no longer needed, so the backup folder does not stay open to this
# Windows user. Also ends one left open earlier, when this machine has a saved ShareUser. Mapped drives stay.
function Disconnect-Share {
    if ($script:ShareClosed) { return }
    $script:ShareClosed = $true
    if ($Source -notmatch '^(\\\\[^\\]+\\[^\\]+)') { return }
    $share = $Matches[1]
    if (-not $script:SignedInToShare -and -not (Get-SavedValue 'ShareUser')) { return }
    # The SYSTEM account can share its sign-in with Windows services such as the backup software. Leave that alone.
    if ([Security.Principal.WindowsIdentity]::GetCurrent().IsSystem) { return }
    & net.exe use $share /delete /y 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0) { Write-Step "Signed out of $share." }
    else { Write-Step "No share sign-in was ended for $share (net use code $LASTEXITCODE). To check, run: net use" 'Yellow' }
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
$machineLabel = Get-SavedValue 'Label'
$bannerName = 'Year-End Backup Copy'
if ($machineLabel) { $bannerName = "$machineLabel - Year-End Backup Copy" }
$bannerText = "$bannerName - Toolkit v$ScriptVersion"
Write-Host ((' ' * [math]::Max(2, [int]((69 - $bannerText.Length) / 2))) + $bannerText) -ForegroundColor Cyan
Write-Host '  =================================================================' -ForegroundColor Cyan
Write-Host ''
Write-Host '  Copies the server backups to a USB drive, then checks the copy.'
Write-Host '  It never deletes backups. If it stops, run it again and it resumes.'
Write-Host ''

$Source = Select-Source
Write-Step "Year-end backup copy $Year (v$ScriptVersion) on $env:COMPUTERNAME as $env:USERNAME" 'Cyan'
Write-Step "Source (backup folder): $Source"

# 1. Source
if (-not $Yes -and -not (Test-Path -LiteralPath $Source)) { Connect-Share $Source }
if (-not (Test-Path -LiteralPath $Source)) { Stop-Tool "The source $Source cannot be opened from this machine with this account." }
try { $sourceFiles = Get-SourceFiles -Root $Source } catch { Stop-Tool "The source could not be read: $($_.Exception.Message)" }
if ($sourceFiles.Count -eq 0) { Stop-Tool 'The source (backup folder) is empty.' }
$sourceBytes = ($sourceFiles | Measure-Object Length -Sum).Sum
$newest = ($sourceFiles | Sort-Object LastWriteTime -Descending | Select-Object -First 1).LastWriteTime
Write-Step ("Source holds {0} files, {1}. Newest file: {2:yyyy-MM-dd h:mm tt}." -f $sourceFiles.Count, (Format-Size $sourceBytes), $newest)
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
if ($Source -match "^${DriveLetter}:") { Stop-Tool 'The source is on that same drive. Pick a different USB drive.' }
$drive = New-Object System.IO.DriveInfo("${DriveLetter}:\")
if (@('NTFS', 'exFAT', 'ReFS') -notcontains $drive.DriveFormat) { Stop-Tool "Drive ${DriveLetter}: is formatted $($drive.DriveFormat). It must be NTFS or exFAT to hold large backup files." }

$destRoot = "${DriveLetter}:\YearEnd-Backup-$Year"
$dest     = Join-Path $destRoot (Split-Path $Source -Leaf)
Write-Step ("Destination (USB drive): {0}:  '{1}'  {2}  {3} free of {4}" -f $DriveLetter, $drive.VolumeLabel, $drive.DriveFormat, (Format-Size $drive.AvailableFreeSpace), (Format-Size $drive.TotalSize))
Write-Step "Destination folder: $dest"

# Restore programs: on the drive already, to be downloaded, or not set up on this machine
$toolsRoot = "${DriveLetter}:\Recovery-Tools"
$toolsUrl = (Get-SavedValue 'ToolsUrl').Trim()
if (Test-ToolsReady $toolsRoot) { $script:ToolsState = 'READY'; Write-Step "Recovery tools: already on the USB drive ($toolsRoot)." }
elseif ($toolsUrl) { $script:ToolsState = 'NEEDED'; Write-Step "Recovery tools: not on the USB drive yet. They will be downloaded to $toolsRoot during the copy." }

# 3. Space (files already on the USB drive with the same size do not need space)
$prefix = $Source.TrimEnd('\').Length + 1
$needBytes = 0
foreach ($file in $sourceFiles) {
    $target = Join-Path $dest $file.FullName.Substring($prefix)
    $have = -1
    if (Test-Path -LiteralPath $target) { $have = (Get-Item -LiteralPath $target -Force).Length }
    if ($have -ne $file.Length) { $needBytes += $file.Length; if ($have -gt 0) { $needBytes -= $have } }
}
if ($script:ToolsState -eq 'NEEDED') { $needBytes += $ToolsBytes }
Write-Step ("Still to copy: {0}. Free on the destination: {1}." -f (Format-Size $needBytes), (Format-Size $drive.AvailableFreeSpace))
if (($needBytes + $SpareBytes) -gt $drive.AvailableFreeSpace) {
    Stop-Tool ("The USB drive is too small. It needs {0} free and has {1}. Use a bigger or empty drive." -f (Format-Size ($needBytes + $SpareBytes)), (Format-Size $drive.AvailableFreeSpace))
}
if ($CheckOnly) { Disconnect-Share; Write-Step 'Check only: everything looks ready. Nothing was copied.' 'Green'; exit 0 }

if (-not $Yes) {
    $answer = Read-Host "Start the copy from the source to ${DriveLetter}: now? Type Y and press Enter"
    if ($answer -notmatch '^(y|yes)$') { Stop-Tool 'You did not type Y, so nothing was copied.' }
}

# 4. Copy (robocopy, unbuffered, one file at a time: the fastest safe way to put big files on one USB drive)
New-Item -ItemType Directory -Path $dest -Force | Out-Null
$script:LogFiles += (Join-Path $destRoot 'copy-log.txt')
if ($ProgressSeconds -lt 1) { $ProgressSeconds = 60 }
if ($script:ToolsState -eq 'NEEDED') { Start-Tools $toolsRoot $toolsUrl }
$copyList = @()
foreach ($file in $sourceFiles) {
    $target = Join-Path $dest $file.FullName.Substring($prefix)
    if (-not (Test-FileCopied $file $target)) { $copyList += [pscustomobject]@{ File = $file; Target = $target; Name = $file.Name; Done = $false } }
}
$copyBytes = [double](($copyList | ForEach-Object { $_.File.Length } | Measure-Object -Sum).Sum)
Write-Step ("Copy started: {0} files, {1}. Leave this window open. A progress line shows every {2} seconds." -f $copyList.Count, (Format-Size $copyBytes), $ProgressSeconds) 'Cyan'
$started = Get-Date
$roboLog = Join-Path $destRoot 'robocopy-log.txt'
$roboArgs = @("`"$($Source.TrimEnd('\'))`"", "`"$dest`"", '/E', '/J', '/FFT', '/COPY:DAT', '/DCOPY:DAT', '/R:3', '/W:15', '/NP', '/NDL', "/LOG+:`"$roboLog`"", '/XF') + $SkipFiles
$startInfo = New-Object System.Diagnostics.ProcessStartInfo
$startInfo.FileName = 'robocopy.exe'
$startInfo.Arguments = $roboArgs -join ' '
$startInfo.UseShellExecute = $false
$startInfo.RedirectStandardOutput = $true
$robo = [System.Diagnostics.Process]::Start($startInfo)
$robo.StandardOutput.ReadToEndAsync() | Out-Null
$samples = @([pscustomobject]@{ Time = $started; Bytes = [double]0 })
$quietTicks = 0
try {
    while (-not $robo.WaitForExit($ProgressSeconds * 1000)) {
        $finishedBytes = [double]0; $current = $null
        foreach ($entry in $copyList) {
            if (-not $entry.Done) { $entry.Done = Test-FileCopied $entry.File $entry.Target }
            if ($entry.Done) { $finishedBytes += $entry.File.Length }
            elseif (-not $current -and (Test-Path -LiteralPath $entry.Target)) { $current = $entry }
        }
        # Bytes robocopy has written so far (exact, even while one huge file is in work).
        $written = [double]-1
        try { $written = [double](Get-CimInstance Win32_Process -Filter "ProcessId=$($robo.Id)" -ErrorAction Stop).WriteTransferCount } catch { }
        $doneBytes = $finishedBytes
        if ($written -gt $doneBytes) { $doneBytes = [math]::Min($written, $copyBytes) }
        $last = $samples[$samples.Count - 1]
        if ($doneBytes -le $last.Bytes) { $quietTicks++ } else { $quietTicks = 0 }
        $samples = @($samples + [pscustomobject]@{ Time = (Get-Date); Bytes = $doneBytes } | Select-Object -Last 6)
        $name = 'getting the next file'
        if ($current) { $name = $current.Name }
        $filesLeft = @($copyList | Where-Object { -not $_.Done }).Count
        Write-ProgressLine 'Copying' $name $doneBytes $copyBytes (Get-RecentSpeed $samples) $filesLeft
        Show-Tools
        if ($quietTicks -ge 5 -and ($quietTicks % 5) -eq 0) {
            Write-Step ("  No data has moved for {0}. The tool keeps trying. If this goes on, check the USB cable and the network." -f (Format-Span ($quietTicks * $ProgressSeconds))) 'Yellow'
        }
    }
} finally {
    if (-not $robo.HasExited) { try { $robo.Kill() } catch { }; Disconnect-Share }
}
$robo.WaitForExit()
$roboCode = $robo.ExitCode
$elapsed = ((Get-Date) - $started).TotalSeconds
$averageSpeed = 0
if ($elapsed -gt 0) { $averageSpeed = $copyBytes / $elapsed / 1MB }
Write-Step ("Copy finished with robocopy code {0} after {1} (average {2:N0} MB/s). Full list: {3}" -f $roboCode, (Format-Span $elapsed), $averageSpeed, $roboLog)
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
Disconnect-Share   # everything after this reads only the USB drive

# 6. Check MD5 against the .md5 files the backup software saved
$md5Bad = 0; $md5Good = 0; $md5Found = 0; $md5NoMatch = 0; $md5NotRun = $false
if (-not $SkipHash -and -not $failed) {
    $md5Files = @(Get-ChildItem -LiteralPath $dest -Recurse -Filter '*.md5' -Force | Where-Object { -not $_.PSIsContainer })
    $md5Found = $md5Files.Count
    $destPrefix = $dest.TrimEnd('\').Length + 1
    $checkList = @()
    foreach ($md5File in $md5Files) {
        $text = [string](Get-Content -LiteralPath $md5File.FullName -Raw -ErrorAction SilentlyContinue)
        $dataFile = Find-Md5DataFile $md5File $text
        if (-not $dataFile -or $text -notmatch '(?i)\b([0-9a-f]{32})\b') {
            $md5NoMatch++
            Write-Step "  No file to check for $($md5File.Name) (skipped)" 'Yellow'
            continue
        }
        $checkList += [pscustomobject]@{ Path = $dataFile; Expected = $Matches[1].ToUpper(); Length = [double](Get-Item -LiteralPath $dataFile -Force).Length }
    }
    $checkBytes = [double](($checkList | Measure-Object Length -Sum).Sum)
    Write-Step ("MD5 check started: {0} files, {1}, read back from the destination. A progress line shows every {2} seconds." -f $checkList.Count, (Format-Size $checkBytes), $ProgressSeconds) 'Cyan'
    $script:HashTick = Get-Date
    $script:HashSamples = @([pscustomobject]@{ Time = (Get-Date); Bytes = [double]0 })
    $checkedBytes = [double]0
    for ($i = 0; $i -lt $checkList.Count; $i++) {
        $dataFile = $checkList[$i].Path
        $expected = $checkList[$i].Expected
        $actual = 'COULD NOT READ'
        Show-Tools
        try { $actual = (Get-Md5WithProgress $dataFile (Split-Path $dataFile -Leaf) $checkedBytes $checkBytes ($checkList.Count - $i)).ToUpper() }
        catch { Write-Step "  Could not read $dataFile ($($_.Exception.Message))" 'Red' }
        $checkedBytes += $checkList[$i].Length
        $rel = $dataFile.Substring($destPrefix)
        $row = $rows | Where-Object { $_.File -eq $rel } | Select-Object -First 1
        if ($actual -eq $expected) { $md5Good++; if ($row) { $row.Md5Check = 'OK' } }
        else { $md5Bad++; if ($row) { $row.Md5Check = "FAILED expected $expected got $actual" }; Write-Step "  MD5 FAILED: $rel (expected $expected, got $actual)" 'Red' }
    }
    Write-Step "MD5 check: $md5Good good, $md5Bad failed, $md5NoMatch .md5 files with no file to check (of $md5Found .md5 files found)."
    if ($md5Bad -gt 0) { $failed = $true }
    if (($md5Good + $md5Bad) -eq 0) {
        # Never call a copy good when the MD5 check read nothing.
        $md5NotRun = $true
        $failed = $true
        Write-Step "MD5 check read 0 files ($md5Found .md5 files found). The copy is NOT checked. If this folder has no .md5 files, run again with -SkipHash." 'Red'
    }
}

# 7. File list and README on the USB drive
$rows | Export-Csv -LiteralPath (Join-Path $destRoot 'file-list.csv') -NoTypeInformation -Encoding UTF8
$result = 'GOOD'
if ($failed) { $result = 'FAILED - do not rely on this copy' }
if ($md5NotRun) { $result = 'NOT VERIFIED - the MD5 check read 0 files; do not rely on this copy' }
$md5Line = "$md5Good good, $md5Bad failed, $md5NoMatch .md5 files with no file to check"
if ($SkipHash) { $md5Line = 'skipped' }
elseif ($md5NotRun) { $md5Line = "0 files checked ($md5Found .md5 files found)" }
elseif ($failed -and ($md5Good + $md5Bad) -eq 0) { $md5Line = 'not run (the size check failed)' }
$readme = @"
Year-end backup copy $Year
Made: $(Get-Date -Format 'yyyy-MM-dd h:mm tt') on $env:COMPUTERNAME by $env:USERNAME
Source: $Source
Destination: $dest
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
if ($md5NotRun) {
    Write-Step 'RESULT: NOT VERIFIED. The MD5 check read 0 files, so the copy is not checked.' 'Red'
    Write-Step 'Send this window to Superior Networks.' 'Yellow'
    Wait-ForEnter
    exit 2
}
if ($failed) {
    Write-Step 'RESULT: FAILED. The copy is not complete or a file did not check out.' 'Red'
    Write-Step 'You can start the tool again. It picks up where it stopped. If it fails twice, send this window to Superior Networks.' 'Yellow'
    Wait-ForEnter
    exit 2
}
Show-Tools
Wait-Tools
$driveLabel = "Backup $Year-12-31"
if ($machineLabel) { $driveLabel = "$machineLabel backup $Year-12-31" }
# A certificate is only for a copy whose images were all read back and matched.
if ($md5Good -gt 0 -and $md5NoMatch -eq 0) {
    $driveName = [string]($usbDrives | Where-Object { $_.Letter -eq $DriveLetter } | Select-Object -First 1).Name
    $driveText = (@($driveName, (Format-DriveSize $drive.TotalSize), $drive.DriveFormat) | Where-Object { $_ }) -join ', '
    Write-Certificate $driveText (($rows | Where-Object { $_.SizeCheck -eq 'OK' } | Measure-Object Bytes -Sum).Sum)
    Write-Step ''
}
Write-Step "RESULT: GOOD. The $Year year-end copy is on drive ${DriveLetter}:." 'Green'
if ($script:ToolsState -eq 'FAILED') { Write-Step 'The backups are good, but the recovery tools are not complete. Start the tool again to finish them.' 'Yellow' }
Write-Step "Next: eject the drive, unplug it, label it '$driveLabel' and store it." 'Green'
if (-not $Yes -and -not (Test-Reminder)) {
    $answer = Read-Host 'Have Windows open this tool every Dec 31 at 9:00 AM? Type Y for yes, or press Enter to skip'
    if ($answer -match '^(y|yes)$') { [void](Register-Reminder) }
}
Wait-ForEnter
exit 0
