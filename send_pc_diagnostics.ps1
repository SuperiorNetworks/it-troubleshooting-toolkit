<#
.SYNOPSIS
Send PC Diagnostics - runs Superior Networks' read-only PC check and uploads the report for one open support ticket

.DESCRIPTION
Name: send_pc_diagnostics.ps1
Version: 3.25.0
Purpose: Menu wrapper for the snap-drop PC collector. Asks for the ticket number and upload code, downloads the current
         read-only collector from the Superior Networks help site, runs it in its own window process and shows the result.
Author: Dwain Henderson Jr. | Superior Networks LLC
Contact: (937) 985-2480
Copyright: 2026, Superior Networks LLC
Path: C:\ITTools\Scripts\send_pc_diagnostics.ps1

What This Script Does:
  - Asks for the ConnectWise ticket number and the upload code (typed hidden; get it with `snap-drop ticket-token <ticket>`)
  - Downloads https://help.superiornetworks.biz/check-pc/sn_pc_check.ps1 to a temp file (one source for the collector, so it
    never drifts from the help page), runs it in a child PowerShell with the code passed in the environment (not on a command
    line), then deletes the temp file
  - The collector only reads: Windows, network, printers, browsers, updates, antivirus names, recent errors. It asks the drop
    whether the ticket is open BEFORE collecting, and changes nothing on the PC
  - -DryRun builds the zip in Downloads and sends nothing

Input:
  - -Ticket, -Token (prompted when not given), -DryRun, -CollectorUrl (tests only)

Output:
  - Plain-words result on screen (Sent to Dwain. Thank you. / the reason it was not sent). Audit lines in master_audit_log.txt
    when run from the launcher. Exit code 0 sent, 1 not sent, 2 bad input

Dependencies:
  - Windows PowerShell 4.0 or newer, internet access to help.superiornetworks.biz and drop.superiornetworks.biz

Change Log:
2026-12-28 v3.25.0 - Initial release: menu option 11, Send PC Diagnostics (Dwain Henderson Jr)
#>
[CmdletBinding()]
param(
    [string]$Ticket = '',
    [string]$Token = '',
    [switch]$DryRun,
    [string]$CollectorUrl = 'https://help.superiornetworks.biz/check-pc/sn_pc_check.ps1'
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }

Write-Host ""
Write-Host "=== Send PC Diagnostics to Superior Networks ===" -ForegroundColor Cyan
Write-Host "Read-only. It looks at this PC and sends one report for one open support ticket." -ForegroundColor Gray
Write-Host ""

if (-not $Ticket) { $Ticket = Read-Host "ConnectWise ticket number" }
$Ticket = ($Ticket -replace '^[Tt#\s]+', '').Trim()
if ($Ticket -notmatch '^[0-9]{1,9}$') {
    Write-Host "That ticket number doesn't look right." -ForegroundColor Red
    exit 2
}
if (-not $Token -and -not $DryRun) {
    $secure = Read-Host "Upload code (typed hidden)" -AsSecureString
    $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try { $Token = [Runtime.InteropServices.Marshal]::PtrToStringAuto($ptr) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr) }
}
if (-not $Token -and -not $DryRun) {
    Write-Host "No upload code was entered." -ForegroundColor Red
    exit 2
}

$temp = Join-Path ([IO.Path]::GetTempPath()) ("sn_pc_check_" + [Guid]::NewGuid().ToString('N') + ".ps1")
try {
    try {
        Invoke-WebRequest -UseBasicParsing -Uri $CollectorUrl -OutFile $temp -TimeoutSec 60
    } catch {
        Write-Host "Could not download the PC check from the Superior Networks help site: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host "Check the internet connection and try again. Please call Dwain at (937) 985-2480." -ForegroundColor Yellow
        exit 1
    }
    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $temp, '-Ticket', $Ticket)
    if ($DryRun) { $arguments += '-DryRun' }
    $env:SNAP_DROP_TOKEN = $Token
    & powershell.exe @arguments
    $code = $LASTEXITCODE
    exit $code
} finally {
    Remove-Item Env:\SNAP_DROP_TOKEN -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue
}
