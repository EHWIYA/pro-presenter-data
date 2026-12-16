# Waits for ProPresenter to close, then runs one sync. Also syncs once at start.
$ErrorActionPreference = 'Continue'
$sync = Join-Path $PSScriptRoot 'pp22-sync.ps1'
$mutex = New-Object Threading.Mutex($false, 'Local\pp22-watch')
if (-not $mutex.WaitOne(0)) { exit 0 }   # only one watcher per user session
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $sync | Out-Null
while ($true) {
    $p = Get-Process ProPresenter -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($p) {
        $p.WaitForExit()
        Start-Sleep -Seconds 10          # let ProPresenter finish writing its database
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $sync | Out-Null
    } else {
        Start-Sleep -Seconds 15
    }
}
