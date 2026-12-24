# Keeps this PC in sync with GitHub while ProPresenter is closed:
#   - once at logon
#   - right after ProPresenter closes (send this PC's edits; the sync waits until the database is quiet)
#   - every 10 seconds a light check of GitHub's latest commit id (git ls-remote, ~1 s); a full sync starts at once
#     when another PC pushed, so edits arrive in ~10 s instead of up to a minute
#   - every minute while it stays closed (full sync: media-only changes, retries)
#   - restarts itself when this file changes (script updates arrive through Git)
$ErrorActionPreference = 'Continue'
$sync = Join-Path $PSScriptRoot 'pp22-sync.ps1'
$repo = Split-Path -Parent $PSScriptRoot
$self = $PSCommandPath
$selfTime = (Get-Item -LiteralPath $self).LastWriteTimeUtc
$mutex = New-Object Threading.Mutex($false, 'Local\pp22-watch')
if (-not $mutex.WaitOne(0)) { exit 0 }   # only one watcher per user session
function RunSync([switch]$JustClosed) { if ($JustClosed) { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $sync -JustClosed | Out-Null } else { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $sync | Out-Null } }
# git's stderr must go to a pipe, not the hidden console (gh credential helper fails there, see pp22-sync.ps1)
function GitOut([string[]]$GitArgs) { @(& git -C $repo @GitArgs 2>&1 | ForEach-Object { "$_" }) }
function RemoteHead {
    $b = "$(GitOut @('rev-parse', '--abbrev-ref', 'HEAD') | Select-Object -First 1)".Trim()
    $line = GitOut @('ls-remote', 'origin', "refs/heads/$b") | Where-Object { $_ -match '^[0-9a-f]{40}\s' } | Select-Object -First 1
    if (-not $line) { return $null }
    [pscustomobject]@{ Remote = $line.Substring(0, 40); Known = "$(GitOut @('rev-parse', '-q', '--verify', "refs/remotes/origin/$b") | Select-Object -First 1)".Trim() }
}
function Restart-IfUpdated {
    $t = (Get-Item -LiteralPath $self -ErrorAction SilentlyContinue).LastWriteTimeUtc
    if (-not $t -or $t -eq $script:selfTime) { return }
    $mutex.ReleaseMutex(); $mutex.Dispose()
    Start-Process conhost.exe -ArgumentList "--headless powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$self`""
    exit 0
}
RunSync
$last = Get-Date
$lastCheck = Get-Date
$triggered = $null   # remote id a quick sync already ran for (no retry storm if that sync fails; the minute run retries)
while ($true) {
    $p = Get-Process ProPresenter -ErrorAction SilentlyContinue | Where-Object { -not $_.HasExited } | Select-Object -First 1
    if ($p) {
        $p.WaitForExit()
        RunSync -JustClosed; $last = Get-Date
        Restart-IfUpdated
    } else {
        Start-Sleep -Seconds 5
        if (((Get-Date) - $last).TotalMinutes -ge 1) {
            RunSync; $last = Get-Date; $lastCheck = Get-Date
            Restart-IfUpdated
        } elseif (((Get-Date) - $lastCheck).TotalSeconds -ge 10) {
            $lastCheck = Get-Date
            $h = RemoteHead
            if ($h -and $h.Remote -ne $h.Known -and $h.Remote -ne $triggered) {
                $triggered = $h.Remote
                RunSync; $last = Get-Date
                Restart-IfUpdated
            }
        }
    }
}
