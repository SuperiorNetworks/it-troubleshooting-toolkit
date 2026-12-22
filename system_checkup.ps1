<#
.SYNOPSIS
System Checkup Report - read-only health and security report for one Windows machine

.DESCRIPTION
Name: system_checkup.ps1
Version: 3.22.2
Purpose: Health and security report for a PC or server checkup: updates, apps, event
         log errors and common cyber risks. Changes no settings.
Author: Dwain Henderson Jr. | Superior Networks LLC
Contact: (937) 985-2480
Copyright: 2026, Superior Networks LLC
Path: C:\ITTools\Scripts\system_checkup.ps1

What This Script Does:
  - Lists every local drive, drive health, RAM in use, CPU and disk load, top programs, pending Windows updates and pending restart
  - Lists installed apps, app updates (winget) and old or remote access software
  - Summarizes System and Application event log errors for 30 days
  - Checks antivirus, firewall, Remote Desktop, SMB1, BitLocker, sign-in failures,
    update schedule, malware scans, temporary file sizes, administrators, password rules, shares and (on a domain controller) accounts

Input:
  - The local machine only

Output:
  - C:\ITTools\Reports\Checkup-<computer>-<date-time>.txt, "Things to look at" first.
    The report holds user names and share paths: treat it as client data.

Dependencies:
  - Windows PowerShell 4.0 or higher, run as administrator

Change Log:
2026-12-22 v3.21.0 - Initial release (Dwain Henderson Jr)
2026-12-22 v3.22.0 - Performance section: RAM in use, CPU, disk activity, page file, top programs;
                    drive lines show label and percent free; BitLocker on every drive with
                    recovery key check; update schedule; malware scan dates; temp file sizes (Dwain Henderson Jr)
2026-12-22 v3.22.1 - User temp folders are now counted (they showed 0 MB); a command missing on
                    a server (BitLocker) no longer stops the report or the menu (Dwain Henderson Jr)
2026-12-22 v3.22.2 - Temp file sizes use robocopy (fast) with a 90 second limit; the report is saved
                    before that step (Dwain Henderson Jr)
#>

$ErrorActionPreference = 'SilentlyContinue'
$body  = New-Object System.Collections.Generic.List[string]
$flags = New-Object System.Collections.Generic.List[string]
function Add-Line($t)    { $body.Add([string]$t) }
function Add-Flag($t)    { $flags.Add("  ! $t") }
function Add-Section($t) { $body.Add(''); $body.Add("--- $t ---"); Write-Host "Checking $t ..." }

# A check that fails outright is noted in the report and the rest still runs.
trap { $body.Add("  (check failed: $($_.Exception.Message))"); continue }

# Commands that are missing on some Windows versions (BitLocker is an optional feature on
# servers) are replaced with empty stand-ins, so the check reports "not installed".
$missing = New-Object System.Collections.Generic.List[string]
foreach ($c in 'Get-BitLockerVolume', 'Get-Tpm', 'Get-MpComputerStatus', 'Get-MpThreat', 'Get-MpThreatDetection',
               'Get-PhysicalDisk', 'Get-SmbShare', 'Get-SmbShareAccess', 'Get-SmbServerConfiguration',
               'Get-NetFirewallProfile', 'Get-Counter', 'Get-WinEvent', 'Get-HotFix', 'Get-CimInstance') {
    if (-not (Get-Command $c -ErrorAction SilentlyContinue)) {
        $missing.Add($c)
        Set-Item -Path "function:$c" -Value { }
    }
}

$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole('Administrators')
if (-not $admin) { Add-Flag 'NOT run as administrator: security results are incomplete' }
$os = Get-CimInstance Win32_OperatingSystem
$cs = Get-CimInstance Win32_ComputerSystem
$isDC = $cs.DomainRole -ge 4

Add-Section 'System'
Add-Line "Model:   $($cs.Manufacturer) $($cs.Model)  S/N $((Get-CimInstance Win32_BIOS).SerialNumber)"
Add-Line "Windows: $($os.Caption) $($os.Version)"
Add-Line "RAM:     $([math]::Round($cs.TotalPhysicalMemory/1GB)) GB"
Add-Line "Restart: $($os.LastBootUpTime)"
if ($os.Caption -match 'Windows (7|8|10)\b|Server (2008|2012)') { Add-Flag "Windows version is out of support: $($os.Caption)" }
Get-CimInstance Win32_LogicalDisk -Filter "DriveType=3" | Where-Object Size | ForEach-Object {
    Add-Line "Disk $($_.DeviceID) [$($_.VolumeName)] $([math]::Round($_.FreeSpace/1GB)) GB free of $([math]::Round($_.Size/1GB)) GB ($([math]::Round(100*$_.FreeSpace/$_.Size))% free)"
    if ($_.FreeSpace / $_.Size -lt 0.15) { Add-Flag "Disk $($_.DeviceID) has less than 15% free" }
}
Get-PhysicalDisk | ForEach-Object {
    Add-Line "Drive:   $($_.FriendlyName) - $($_.HealthStatus)"
    if ($_.HealthStatus -ne 'Healthy') { Add-Flag "Drive not healthy: $($_.FriendlyName)" }
}

Add-Section 'Performance right now'
$totalGB = [math]::Round($os.TotalVisibleMemorySize/1MB, 1)
$usedGB  = [math]::Round(($os.TotalVisibleMemorySize - $os.FreePhysicalMemory)/1MB, 1)
$ramPct  = [math]::Round(100 * $usedGB / $totalGB)
Add-Line "RAM in use: $usedGB of $totalGB GB ($ramPct%)"
if ($ramPct -ge 85) { Add-Flag "RAM is $ramPct% in use" }
$upDays = [math]::Round(((Get-Date) - $os.LastBootUpTime).TotalDays, 1)
Add-Line "Up since last restart: $upDays days"
if ($upDays -gt 30) { Add-Flag "No restart in $upDays days" }
$cpuInfo = Get-CimInstance Win32_Processor | Select-Object -First 1
Add-Line "Processor: $($cpuInfo.Name.Trim()) ($($cs.NumberOfLogicalProcessors) threads)"
$names = '\Processor(_Total)\% Processor Time', '\PhysicalDisk(_Total)\Avg. Disk Queue Length', '\PhysicalDisk(_Total)\% Idle Time'
$samples = (Get-Counter -Counter $names -SampleInterval 1 -MaxSamples 5).CounterSamples
if ($samples) {
    $cpu   = [math]::Round(($samples | Where-Object Path -like '*processor time' | Measure-Object CookedValue -Average).Average)
    $queue = [math]::Round(($samples | Where-Object Path -like '*queue length' | Measure-Object CookedValue -Average).Average, 2)
    $busy  = [math]::Round(100 - ($samples | Where-Object Path -like '*idle time' | Measure-Object CookedValue -Average).Average)
    if ($busy -lt 0) { $busy = 0 }
    Add-Line "CPU load (5 second average): $cpu%"
    Add-Line "Disk busy: $busy%   Disk queue: $queue"
    if ($cpu -ge 80)  { Add-Flag "CPU load is $cpu%" }
    if ($queue -ge 2) { Add-Flag "Disk is backed up (queue $queue)" }
} else { Add-Line 'CPU and disk load: could not read performance counters' }
Get-CimInstance Win32_PageFileUsage | ForEach-Object {
    Add-Line "Page file $($_.Name): $($_.CurrentUsage) MB in use of $($_.AllocatedBaseSize) MB (peak $($_.PeakUsage) MB)"
    if ($_.AllocatedBaseSize -and ($_.PeakUsage / $_.AllocatedBaseSize) -ge 0.8) { Add-Flag 'Page file peaked above 80%: the machine has run short of RAM' }
}
Add-Line 'Top programs by memory:'
Get-Process | Group-Object ProcessName | ForEach-Object {
    New-Object PSObject -Property @{ Name = $_.Name; MB = [math]::Round(($_.Group | Measure-Object WorkingSet64 -Sum).Sum/1MB); Count = $_.Count }
} | Sort-Object MB -Descending | Select-Object -First 8 | ForEach-Object { Add-Line "  $($_.MB) MB  $($_.Name) (x$($_.Count))" }
Add-Line 'Top programs by CPU time since restart:'
Get-Process | Where-Object CPU | Group-Object ProcessName | ForEach-Object {
    New-Object PSObject -Property @{ Name = $_.Name; Sec = [math]::Round(($_.Group | Measure-Object CPU -Sum).Sum) }
} | Sort-Object Sec -Descending | Select-Object -First 5 | ForEach-Object { Add-Line "  $($_.Sec) s  $($_.Name)" }

Add-Section 'Windows updates'
$last = Get-HotFix | Where-Object InstalledOn | Sort-Object InstalledOn | Select-Object -Last 1
Add-Line "Last installed: $($last.HotFixID) $($last.InstalledOn)"
if ($last.InstalledOn -lt (Get-Date).AddDays(-60)) { Add-Flag 'No Windows update installed in 60 days' }
try {
    $found = (New-Object -ComObject Microsoft.Update.Session -ErrorAction Stop).CreateUpdateSearcher().Search('IsInstalled=0 and IsHidden=0').Updates
    Add-Line "Waiting to install: $($found.Count)"
    foreach ($u in $found) { Add-Line "  $($u.Title)" }
    if ($found.Count -gt 0) { Add-Flag "$($found.Count) Windows/Microsoft updates waiting" }
} catch { Add-Line "Could not check for updates: $($_.Exception.Message)" }
$au = Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU'
$wu = Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
$mode = 'Automatic (Windows default, no policy set)'
if ($au.NoAutoUpdate -eq 1) { $mode = 'MANUAL: automatic updates turned off by policy' }
elseif ($au.AUOptions -eq 2) { $mode = 'Manual: notify before download (policy)' }
elseif ($au.AUOptions -eq 3) { $mode = 'Semi-automatic: download, then ask to install (policy)' }
elseif ($au.AUOptions -eq 4) { $mode = "Automatic on a schedule (policy): day $($au.ScheduledInstallDay) (0 = every day), hour $($au.ScheduledInstallTime)" }
elseif ($au.AUOptions -eq 5) { $mode = 'Local admin chooses (policy)' }
elseif ($au.AUOptions -eq 7) { $mode = 'Automatic download, install and restart by hand (policy, server)' }
Add-Line "Update schedule: $mode"
if ($mode -match '^(MANUAL|Manual|Semi)') { Add-Flag "Windows updates are not automatic: $mode" }
if ($wu.WUServer) { Add-Line "Update source: WSUS server $($wu.WUServer)" } else { Add-Line 'Update source: Microsoft (no WSUS server)' }
$svc = Get-CimInstance Win32_Service -Filter "Name='wuauserv'"
Add-Line "Windows Update service: $($svc.StartMode), $($svc.State)"
if ($svc.StartMode -eq 'Disabled') { Add-Flag 'Windows Update service is disabled' }
$ux = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'
if ($ux.ActiveHoursStart -ne $null) { Add-Line "Active hours (no restarts): $($ux.ActiveHoursStart):00 to $($ux.ActiveHoursEnd):00" }
if ($ux.PauseUpdatesExpiryTime) { Add-Line "Updates paused until: $($ux.PauseUpdatesExpiryTime)"; Add-Flag 'Windows updates are paused' }
if ((Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') -or
    (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending')) { Add-Flag 'Restart pending' }

Add-Section 'Installed apps'
$paths = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
         'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
         'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
$apps = Get-ItemProperty $paths | Where-Object { $_.DisplayName -and -not $_.SystemComponent } | Sort-Object DisplayName, DisplayVersion -Unique
foreach ($a in $apps) { Add-Line "  $($a.DisplayName)  [$($a.DisplayVersion)]" }
$apps | Where-Object { $_.DisplayName -match 'Kaspersky|Flash Player|Silverlight|Java \d|Acrobat (9|X|XI)\b|Acrobat.*201[57]|Office.*(2007|2010|2013|2016|2019)|QuickBooks.*20(1\d|2[0-3])\b' } |
    ForEach-Object { Add-Flag "Old or risky software: $($_.DisplayName)" }
$apps | Where-Object { $_.DisplayName -match 'TeamViewer|AnyDesk|ScreenConnect|LogMeIn|Splashtop|GoToMyPC|VNC|RustDesk|Atera|Ninja' } |
    ForEach-Object { Add-Flag "Remote access tool, confirm it is wanted: $($_.DisplayName)" }

Add-Section 'App updates (winget)'
if (Get-Command winget) {
    winget upgrade --accept-source-agreements --disable-interactivity 2>&1 |
        Where-Object { "$_" -match '[A-Za-z0-9]{3}' } | ForEach-Object { Add-Line "  $_" }
} else { Add-Line '  winget is not on this machine: check app versions by hand (normal on Server 2019)' }

Add-Section 'Event log errors, last 30 days'
foreach ($log in 'System', 'Application') {
    $ev = @(Get-WinEvent -FilterHashtable @{LogName=$log; Level=1,2; StartTime=(Get-Date).AddDays(-30)})
    Add-Line "$log errors: $($ev.Count)"
    $ev | Group-Object ProviderName, Id | Sort-Object Count -Descending | Select-Object -First 8 | ForEach-Object {
        $msg = ("$($_.Group[0].Message)" -split "`r?`n")[0]
        if ($msg.Length -gt 140) { $msg = $msg.Substring(0, 140) }
        Add-Line "  $($_.Count) x $($_.Name): $msg"
    }
    if ($ev | Where-Object { $_.ProviderName -match '^(disk|Ntfs|storahci|stornvme)$' -and $_.Id -in 7,11,51,55,153 }) { Add-Flag 'Disk or file system errors in the event log' }
}

Add-Section 'Security'
$av = Get-CimInstance -Namespace root/SecurityCenter2 -ClassName AntiVirusProduct
if ($av) { Add-Line "Antivirus: $(($av.displayName | Sort-Object -Unique) -join ', ')" }
$d = Get-MpComputerStatus
if ($d) {
    Add-Line "Defender: realtime=$($d.RealTimeProtectionEnabled) signatures=$($d.AntivirusSignatureLastUpdated) tamper=$($d.IsTamperProtected)"
    if (-not $d.RealTimeProtectionEnabled -and @($av).Count -le 1) { Add-Flag 'Antivirus real-time protection appears to be off' }
} elseif (-not $av) { Add-Flag 'No antivirus found' }
if ($d) {
    Add-Line "Malware scans: last quick $($d.QuickScanEndTime)   last full $($d.FullScanEndTime)"
    if ($d.RealTimeProtectionEnabled -and (-not $d.QuickScanEndTime -or $d.QuickScanEndTime -lt (Get-Date).AddDays(-30))) { Add-Flag 'No Defender quick scan in 30 days' }
    if ($d.AntivirusSignatureLastUpdated -lt (Get-Date).AddDays(-7)) { Add-Flag 'Defender signatures are more than 7 days old' }
}
Get-MpThreat | Select-Object -First 10 | ForEach-Object { Add-Line "  Threat on record: $($_.ThreatName) (active=$($_.IsActive))" }
$threats = @(Get-MpThreatDetection | Where-Object InitialDetectionTime -gt (Get-Date).AddDays(-365))
Add-Line "Defender detections, 1 year: $($threats.Count)"
if ($threats.Count) { Add-Flag "$($threats.Count) Defender threat detections in the last year" }
Get-NetFirewallProfile | ForEach-Object {
    Add-Line "Firewall $($_.Name): $($_.Enabled)"
    if ("$($_.Enabled)" -eq 'False') { Add-Flag "Windows firewall off: $($_.Name)" }
}
$ts = 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server'
if ((Get-ItemProperty $ts).fDenyTSConnections -eq 0) {
    $nla = (Get-ItemProperty "$ts\WinStations\RDP-Tcp").UserAuthentication
    Add-Line "Remote Desktop: ON (NLA=$nla)"
    Add-Flag 'Remote Desktop is on: confirm it is not reachable from the internet'
} else { Add-Line 'Remote Desktop: off' }
if ((Get-SmbServerConfiguration).EnableSMB1Protocol) { Add-Flag 'SMB1 file sharing is enabled (old, unsafe)' }
if ((Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System').EnableLUA -eq 0) { Add-Flag 'User Account Control is off' }
$bl = @(Get-BitLockerVolume)
if ($bl.Count) {
    foreach ($v in $bl) {
        Add-Line "Encryption (BitLocker) $($v.MountPoint) $($v.VolumeType): protection $($v.ProtectionStatus), $($v.VolumeStatus), $($v.EncryptionPercentage)%, method $($v.EncryptionMethod), keys: $(($v.KeyProtector | ForEach-Object { $_.KeyProtectorType }) -join ', ')"
        if ("$($v.ProtectionStatus)" -ne 'On') { Add-Flag "Drive $($v.MountPoint) is not encrypted (BitLocker off)" }
        elseif (-not ($v.KeyProtector | Where-Object { "$($_.KeyProtectorType)" -eq 'RecoveryPassword' })) { Add-Flag "Drive $($v.MountPoint) is encrypted with no recovery key: save one before anything else" }
    }
} elseif ($missing -contains 'Get-BitLockerVolume') {
    Add-Line 'Encryption (BitLocker): the BitLocker feature is not installed, so no drive is encrypted'
    Add-Flag 'Drives are not encrypted (BitLocker feature not installed)'
} else { Add-Line 'Encryption (BitLocker): could not be read on this machine' }
$tpm = Get-Tpm
if ($tpm) { Add-Line "TPM chip: present=$($tpm.TpmPresent) ready=$($tpm.TpmReady)" }
$fail = @(Get-WinEvent -FilterHashtable @{LogName='Security'; Id=4625; StartTime=(Get-Date).AddDays(-30)} -MaxEvents 5000).Count
$lock = @(Get-WinEvent -FilterHashtable @{LogName='Security'; Id=4740; StartTime=(Get-Date).AddDays(-30)}).Count
$wipe = @(Get-WinEvent -FilterHashtable @{LogName='Security'; Id=1102; StartTime=(Get-Date).AddDays(-365)}).Count
Add-Line "Failed sign-ins (30 days): $fail   Lockouts: $lock   Security log cleared (1 year): $wipe"
if ($fail -gt 100) { Add-Flag "$fail failed sign-ins in 30 days" }
if ($wipe) { Add-Flag 'Security log was cleared in the last year' }
Add-Line 'Administrators:'
net localgroup Administrators | Select-Object -Skip 6 | Where-Object { $_ -and $_ -notmatch 'command completed' } | ForEach-Object { Add-Line "  $_" }
Add-Line 'Password rules:'
net accounts | Where-Object { $_ -match 'password|Lockout' } | ForEach-Object { Add-Line "  $_" }
Add-Line 'Shares:'
Get-SmbShare -Special $false | ForEach-Object {
    $who = (Get-SmbShareAccess -Name $_.Name | ForEach-Object { "$($_.AccountName)=$($_.AccessRight)" }) -join '; '
    Add-Line "  $($_.Name)  $($_.Path)  ($who)"
    if ($who -match 'Everyone=(Full|Change)') { Add-Flag "Share open to Everyone: $($_.Name)" }
}

if ($isDC -and (Get-Command Get-ADUser)) {
    Add-Section 'Domain accounts'
    Add-Line "Domain Admins: $((Get-ADGroupMember 'Domain Admins').SamAccountName -join ', ')"
    Get-ADUser -Filter 'Enabled -eq $true' -Properties LastLogonDate, PasswordLastSet, PasswordNeverExpires | ForEach-Object {
        Add-Line "  $($_.SamAccountName)  last sign-in $($_.LastLogonDate)  password set $($_.PasswordLastSet)  never expires=$($_.PasswordNeverExpires)"
        if (-not $_.LastLogonDate -or $_.LastLogonDate -lt (Get-Date).AddDays(-90)) { Add-Flag "Enabled account unused 90+ days: $($_.SamAccountName)" }
    }
}

if ($missing.Count) { Add-Section 'Not checked'; Add-Line "Not available on this Windows version: $($missing -join ', ')" }

Add-Section 'Backup and business services'
Get-Service | Where-Object { $_.DisplayName -match 'ShadowProtect|StorageCraft|ImageManager|Raven|Payroll|QuickBooks' } |
    ForEach-Object { Add-Line "Service: $($_.DisplayName) - $($_.Status)" }

# Save what we have before the slowest step, so stopping it early never loses the report.
$reportDir = 'C:\ITTools\Reports'
if (-not (Test-Path $reportDir)) { New-Item -ItemType Directory -Path $reportDir -Force | Out-Null }
$file = Join-Path $reportDir "Checkup-$env:COMPUTERNAME-$(Get-Date -Format yyyyMMdd-HHmm).txt"
$stamp = "=== $env:COMPUTERNAME  $(Get-Date -Format g) ==="
function Save-Report {
    (@($stamp, '', "THINGS TO LOOK AT ($($flags.Count))") + $flags + $body) | Set-Content -Path $file -Encoding UTF8
}
Save-Report

Add-Section 'Temporary files (up to 90 seconds)'
# robocopy in list-only mode totals a folder far faster than Get-ChildItem. Each folder gets
# 30 seconds and the whole section 90; anything slower is reported as not counted.
$tempClock = [Diagnostics.Stopwatch]::StartNew()
function Get-FolderMB($path) {
    if (-not (Test-Path -LiteralPath $path)) { return 0 }
    if ($tempClock.Elapsed.TotalSeconds -gt 90) { return -1 }
    $out = Join-Path $env:TEMP 'checkup_size.txt'
    $p = Start-Process robocopy.exe -ArgumentList "`"$path`" NULL /L /S /XJ /BYTES /NFL /NDL /NJH /NP /R:0 /W:0" -NoNewWindow -PassThru -RedirectStandardOutput $out
    if (-not $p.WaitForExit(30000)) { $p.Kill(); return -1 }
    $m = [regex]::Match([string](Get-Content $out -Raw), 'Bytes\s*:\s*(\d+)')
    Remove-Item $out -Force
    if ($m.Success) { return [math]::Round([double]$m.Groups[1].Value/1MB) }
    return 0
}
$tempTotal = 0
$tempSkipped = 0
$userTemp = 0
Get-ChildItem "$env:SystemDrive\Users" -Directory -Force | Where-Object { -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } | ForEach-Object {
    $mb = Get-FolderMB (Join-Path $_.FullName 'AppData\Local\Temp')
    if ($mb -lt 0) { $tempSkipped++ } else { $userTemp += $mb }
}
$tempTotal += $userTemp
Add-Line "  $userTemp MB  User temp folders (all users)"
$tempSpots = @(
    @('Windows temp', "$env:windir\Temp"),
    @('Windows Update download cache', "$env:windir\SoftwareDistribution\Download"),
    @('Recycle bin', ($env:SystemDrive + '\$Recycle.Bin')),
    @('Crash dumps', "$env:windir\Minidump"),
    @('Delivery Optimization cache', "$env:windir\ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache")
)
foreach ($t in $tempSpots) {
    $mb = Get-FolderMB $t[1]
    if ($mb -lt 0) { $tempSkipped++; Add-Line "  not counted (too slow)  $($t[0])" }
    else { $tempTotal += $mb; Add-Line "  $mb MB  $($t[0])" }
}
if (Test-Path "$env:windir\MEMORY.DMP") { $mb = [math]::Round((Get-Item "$env:windir\MEMORY.DMP" -Force).Length/1MB); $tempTotal += $mb; Add-Line "  $mb MB  Memory dump file" }
$more = ''
if ($tempSkipped) { $more = " or more ($tempSkipped folders were too slow to count)" }
Add-Line "Total: $([math]::Round($tempTotal/1024, 1)) GB$more could be cleaned up"
if ($tempTotal -ge 10240) { Add-Flag "$([math]::Round($tempTotal/1024)) GB of temporary files" }

Save-Report
@($stamp, '', "THINGS TO LOOK AT ($($flags.Count))") + $flags
if (Test-Path $file) { Write-Host "`nFull report saved: $file" -ForegroundColor Green }
else { Write-Host "`nCould not save the report to $file (run PowerShell as admin)" -ForegroundColor Red }
