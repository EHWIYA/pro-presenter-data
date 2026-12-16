# Keeps this PC in sync with GitHub while ProPresenter is closed:
#   - once at logon
#   - right after ProPresenter closes (send this PC's edits; the sync waits until the database is quiet)
#   - every 5 minutes while it stays closed (receive other PCs' edits)
$ErrorActionPreference = 'Continue'
$sync = Join-Path $PSScriptRoot 'pp22-sync.ps1'
$mutex = New-Object Threading.Mutex($false, 'Local\pp22-watch')
if (-not $mutex.WaitOne(0)) { exit 0 }   # only one watcher per user session
function RunSync([switch]$JustClosed) { if ($JustClosed) { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $sync -JustClosed | Out-Null } else { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $sync | Out-Null } }
RunSync
$last = Get-Date
while ($true) {
    $p = Get-Process ProPresenter -ErrorAction SilentlyContinue | Where-Object { -not $_.HasExited } | Select-Object -First 1
    if ($p) {
        $p.WaitForExit()
        RunSync -JustClosed; $last = Get-Date
    } else {
        Start-Sleep -Seconds 15
        if (((Get-Date) - $last).TotalMinutes -ge 5) { RunSync; $last = Get-Date }
    }
}
