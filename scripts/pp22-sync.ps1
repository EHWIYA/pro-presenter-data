# ProPresenter 22 <-> GitHub sync (one run).
# Runs only while ProPresenter is closed.
#   1. export this PC's edits and commit them (only when shared content changed)
#   2. fetch GitHub; if another PC pushed edits, merge them into this PC's database
#   3. push
# Media files (videos/images/audio) go through the church media hub instead of GitHub (pp22-media.ps1):
#   the latest add/change/delete on any PC spreads to the hub and every PC, before the commit is pushed and right
#   after other PCs' edits are merged.
# config.json (in %LOCALAPPDATA%\pp22-sync): { "push": true|false, "pull": true|false, "media": true|false (default true) }
# status.json (same folder) records the last real result for the NAS failure alert: last_run, last_ok, fail_since, last_error.
#   Skipped runs (ProPresenter open) only touch last_run.
param([switch]$NoPush, [switch]$JustClosed)   # -JustClosed: started by pp22-watch the moment the ProPresenter window closed
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$env:PYTHONIOENCODING = 'utf-8'
$env:PYTHONUTF8 = '1'
$repo  = Split-Path -Parent $PSScriptRoot
$state = Join-Path $env:LOCALAPPDATA 'pp22-sync'
$logs  = Join-Path $state 'logs'
New-Item -ItemType Directory -Force $logs | Out-Null
$log = Join-Path $logs ("sync-{0:yyyyMMdd}.log" -f (Get-Date))
# git's stderr goes into a pipe, never the task's hidden console: the gh credential helper
# (`gh auth setup-git`) exits 2 with no credential when its stderr is that console (본가 PC, 2026-12-18).
# The captured lines also land in the log when fetch/push fails.
function LogGit($lines) { @($lines) | Select-Object -Last 5 | ForEach-Object { Log "  git: $_" } }
function Log($m) { $line = "{0:yyyy-MM-dd HH:mm:ss}  {1}" -f (Get-Date), $m; Add-Content -Path $log -Value $line -Encoding UTF8; Write-Output $line }
# keep 30 days of logs (the watcher runs a sync every minute while ProPresenter is closed)
Get-ChildItem $logs -Filter 'sync-*.log' -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-30) } | Remove-Item -Force -ErrorAction SilentlyContinue
$statusFile = Join-Path $state 'status.json'
$script:outcome = $null          # 'ok' | failure text | $null (skipped)
function Failed($m) { $script:outcome = "$m" }
function Write-SyncStatus {
    try {
        $now = (Get-Date).ToString('yyyy-MM-ddTHH:mm:sszzz')
        $old = if (Test-Path -LiteralPath $statusFile) { Get-Content -LiteralPath $statusFile -Raw -Encoding UTF8 | ConvertFrom-Json } else { $null }
        $s = [ordered]@{ pc = $env:COMPUTERNAME; last_run = $now; last_ok = $old.last_ok; fail_since = $old.fail_since; last_error = $old.last_error }
        if ($script:outcome -eq 'ok') { $s.last_ok = $now; $s.fail_since = $null; $s.last_error = $null }
        elseif ($script:outcome) { if (-not $s.fail_since) { $s.fail_since = $now }; $s.last_error = $script:outcome }
        $tmp = "$statusFile.tmp"
        [pscustomobject]$s | ConvertTo-Json | Set-Content -LiteralPath $tmp -Encoding UTF8
        Move-Item -LiteralPath $tmp -Destination $statusFile -Force
    } catch { }
}
# An exited ProPresenter can linger in the process list (HasExited=True) while another program holds its handle; ignore it.
function PPRunning { [bool](Get-Process ProPresenter -ErrorAction SilentlyContinue | Where-Object { -not $_.HasExited }) }
# ProPresenter's background helpers ('ProPresenter Helper - Workspaces' etc.) stay alive after the window closes and keep the
# workspace in memory. If they are still running while we write the database, they later write their old copy back over it.
function StopPPHelpers {
    $h = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Name -like 'ProPresenter Helper*' -and -not $_.HasExited })
    if (-not $h) { return $true }
    if ($JustClosed) {
        # Measured 2026-12-17: PP saves each edit to its database within ~2 s of the edit and writes nothing at quit,
        # and the helpers never exit on their own. So once the database has been quiet for 2 s, stop them right away.
        $db = Join-Path $env:APPDATA 'RenewedVision\ProPresenter\Workspaces\*\DocumentStore\workspace-v1.sqlite3*'
        for ($i = 0; $i -lt 20; $i++) {
            if (PPRunning) { return $false }
            $lastWrite = (Get-ChildItem $db -ErrorAction SilentlyContinue | Measure-Object LastWriteTime -Maximum).Maximum
            if (-not $lastWrite -or ((Get-Date) - $lastWrite).TotalSeconds -ge 2) { break }
            Start-Sleep -Milliseconds 500
        }
    } else {
        # Logon / 5-minute runs: PP may be starting up (helpers before the window), so give it time first.
        for ($i = 0; $i -lt 10; $i++) { Start-Sleep -Seconds 2; if (PPRunning) { return $false }; $h = @($h | Where-Object { -not $_.HasExited }); if (-not $h) { return $true } }
    }
    if (PPRunning) { return $false }
    $h = @($h | Where-Object { -not $_.HasExited })
    if (-not $h) { return $true }
    Log ("ProPresenter 창은 닫혔는데 보조 프로세스 {0}개가 남아 있어 종료함" -f $h.Count)
    $h | Stop-Process -Force -ErrorAction SilentlyContinue; Start-Sleep -Seconds 1
    return -not @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Name -like 'ProPresenter*' -and -not $_.HasExited })
}

$mutex = New-Object Threading.Mutex($false, 'Local\pp22-sync')
if (-not $mutex.WaitOne(0)) { Log '다른 동기화가 실행 중이라 건너뜀'; exit 0 }
try {
    if (PPRunning) { Log 'ProPresenter 실행 중이라 건너뜀'; exit 0 }
    if (-not (StopPPHelpers)) { Log 'ProPresenter 보조 프로세스가 끝나지 않아 건너뜀'; exit 0 }

    $cfgFile = Join-Path $state 'config.json'
    $cfg = if (Test-Path $cfgFile) { Get-Content $cfgFile -Raw -Encoding UTF8 | ConvertFrom-Json } else { [pscustomobject]@{ push = $false } }
    $doPush = [bool]$cfg.push -and -not $NoPush
    $doPull = if ($null -ne $cfg.pull) { [bool]$cfg.pull } else { $false }
    . (Join-Path $PSScriptRoot 'pp22-python.ps1')
    $py = Ensure-SyncPython $state
    if (-not $py) { Log "동기화용 파이썬이 실행되지 않음 - 동기화 못 함 ($script:SyncPyProblem)"; Failed "동기화용 파이썬 고장: $script:SyncPyProblem"; exit 1 }
    $branch = (& git -C $repo rev-parse --abbrev-ref HEAD).Trim()

    . (Join-Path $PSScriptRoot 'pp22-media.ps1')
    $doMedia = if ($null -ne $cfg.media) { [bool]$cfg.media } else { $true }
    $ws = $null
    if ($doMedia) {
        $wsOut = @(& $py -c "import sys; sys.path.insert(0, sys.argv[1]); from pp22_export import active_workspace; print(active_workspace())" $PSScriptRoot 2>&1)
        $ws = $wsOut | Where-Object { $_ -isnot [Management.Automation.ErrorRecord] } | Select-Object -Last 1
        if ($LASTEXITCODE -ne 0 -or -not $ws -or -not (Test-Path -LiteralPath $ws)) {
            Log '미디어: 작업공간을 못 찾아 건너뜀'; ErrLines $wsOut 2 | ForEach-Object { Log "  $_" }; $ws = $null }
    }
    if ($ws) {
        # files first, so other PCs never get a slide before its media. Each run reads the hub's small change log; the
        # hub is listed in full only when this PC's media or the change log changed, at logon and every 30 minutes
        # (and right after merging other PCs' commits, below).
        $fullFile = Join-Path $state 'media-full-check'
        $fullDue = -not (Test-Path $fullFile) -or ((Get-Date) - (Get-Item $fullFile).LastWriteTime).TotalMinutes -ge 30
        $mediaOk = Sync-Media $ws $doPush $doPull $fullDue $state (Join-Path $state ('media-daily-{0:yyyyMMdd}' -f (Get-Date)))
        if ($fullDue -and $mediaOk -and $script:hubOk) { New-Item -ItemType File -Force $fullFile | Out-Null; (Get-Item $fullFile).LastWriteTime = Get-Date }
    }

    function Export-Commit([string]$kind) {
        $expErr = Join-Path $state 'export-error.txt'
        $out = & $py (Join-Path $PSScriptRoot 'pp22_export.py') --out (Join-Path $repo 'workspace') 2>$expErr
        if ($LASTEXITCODE -ne 0) {
            Log "내보내기 실패 (code $LASTEXITCODE)"
            ErrLines (Get-Content -LiteralPath $expErr -Encoding UTF8 -ErrorAction SilentlyContinue) | ForEach-Object { Log "  $_" }
            return $false
        }
        Log "내보내기 결과 $out"
        & git -C $repo add -A -- workspace
        $merging = Test-Path (Join-Path $repo '.git\MERGE_HEAD')
        & git -C $repo diff --cached --quiet -- workspace
        if ($LASTEXITCODE -eq 0 -and -not $merging) { Log '내용 변경 없음 - 커밋 안 함'; return $true }
        $names = @(& git -C $repo -c core.quotepath=false diff --cached --name-only -- workspace |
            Where-Object { $_ -like 'workspace/*.json' -and $_ -notlike 'workspace/index.json' } |
            ForEach-Object { [IO.Path]::GetFileNameWithoutExtension($_) })
        $sample = ($names | Select-Object -First 3) -join ', '
        $more = if ($names.Count -gt 3) { " 외 $($names.Count - 3)개" } else { '' }
        $msg = if ($kind) { $kind } else {
            "22 자동 동기화 {0:yyyy-MM-dd HH:mm} ({1}) · 문서 {2}개: {3}{4}" -f (Get-Date), $env:COMPUTERNAME, $names.Count, $sample, $more }
        & git -C $repo commit -q -m $msg
        if ($LASTEXITCODE -ne 0) { Log '커밋 실패'; return $false }
        Log "커밋: $msg"
        return $true
    }

    # Skip the export when nothing could have changed since the last one: same commit, clean workspace folder and the
    # same database files (size + time). The export copies the ~50 MB database every run, which took up to 5 minutes
    # while Windows was optimizing the drive (자취방 PC, 2026-12-24) and delayed receiving other PCs' edits.
    # Right after ProPresenter closes it always runs.
    $dbSigFile = Join-Path $state 'export-db.sig'
    function DbSignature {
        $db = Join-Path $env:APPDATA 'RenewedVision\ProPresenter\Workspaces\*\DocumentStore\workspace-v1.sqlite3*'
        $files = (Get-ChildItem $db -ErrorAction SilentlyContinue | Sort-Object FullName | ForEach-Object { "$($_.FullName)|$($_.Length)|$($_.LastWriteTimeUtc.Ticks)" }) -join ';'
        "$(& git -C $repo rev-parse HEAD 2>$null);$files"
    }
    function SaveDbSig { Set-Content -LiteralPath $dbSigFile -Value (DbSignature) -Encoding UTF8 }
    $dirty = @(& git -C $repo status --porcelain -- workspace 2>$null).Count
    $same = (-not $JustClosed) -and $dirty -eq 0 -and -not (Test-Path (Join-Path $repo '.git\MERGE_HEAD')) -and
            (Test-Path $dbSigFile) -and ((Get-Content $dbSigFile -Raw -Encoding UTF8).Trim() -eq (DbSignature))
    if (-not $same) {
        Log '내보내기 시작'
        # Export-Commit's Log lines are part of its output; the result is the last item.
        if (@(Export-Commit '')[-1] -ne $true) { Failed '내보내기·커밋 실패'; exit 1 }
        SaveDbSig
    }

    if ($doPull) {
        $gitOut = @(& git -C $repo fetch -q origin $branch 2>&1)
        if ($LASTEXITCODE -ne 0) { Log 'GitHub 받기 실패 - 다음 실행 때 다시 시도'; LogGit $gitOut; Failed 'GitHub 받기 실패'; exit 1 }
        $behind = [int](& git -C $repo rev-list --count "HEAD..origin/$branch")
        if ($behind -gt 0) {
            if (PPRunning) { Log 'ProPresenter가 켜져서 받아 넣기 미룸'; exit 0 }
            if (-not (StopPPHelpers)) { Log 'ProPresenter 보조 프로세스가 끝나지 않아 받아 넣기 미룸'; exit 0 }
            Log "다른 PC 변경 받아 넣기 시작 (커밋 $($behind)개)"
            $errFile = Join-Path $state 'import-error.txt'
            $imp = & $py (Join-Path $PSScriptRoot 'pp22_import.py') --repo $repo --remote "origin/$branch" --backup-dir (Join-Path $state 'db-backup') 2>$errFile
            if ($LASTEXITCODE -ne 0) {
                Log "받아 넣기 실패 (code $LASTEXITCODE) - ProPresenter 자료는 바뀌지 않음"
                ErrLines (Get-Content -LiteralPath $errFile -Encoding UTF8 -ErrorAction SilentlyContinue) | ForEach-Object { Log "  $_" }
                Failed "받아 넣기 실패 (code $LASTEXITCODE)"
                exit 1
            }
            Log "받아 넣기 결과 $imp"
            if ($ws) { [void](Sync-Media $ws $doPush $true $true $state '') }   # media the other PC changed just before pushing
            $r = $imp | ConvertFrom-Json
            $got = @(@($r.merged.items) + @($r.inserted.items) + @($r.deleted.items) | Where-Object { $_ })
            $ahead = [int](& git -C $repo rev-list --count "origin/$branch..HEAD")
            if ($ahead -eq 0) {
                & git -C $repo merge -q --ff-only "origin/$branch"
            } else {
                & git -C $repo merge -q -s ours --no-commit "origin/$branch"
                # 'ours' keeps this PC's whole tree; only workspace/ is decided by this PC's export below.
                # Scripts and README come from GitHub, or a script update would be undone by this merge.
                if ($LASTEXITCODE -eq 0) { & git -C $repo checkout "origin/$branch" -- . ':(exclude)workspace' }
            }
            if ($LASTEXITCODE -ne 0) { Log 'Git 합치기 실패'; Failed 'Git 합치기 실패'; exit 1 }
            $sample = ($got | Select-Object -First 3) -join ', '
            $more = if ($got.Count -gt 3) { " 외 $($got.Count - 3)개" } else { '' }
            $msg = "22 동기화 합치기 {0:yyyy-MM-dd HH:mm} ({1}) · 다른 PC에서 받은 문서 {2}개: {3}{4}" -f (Get-Date), $env:COMPUTERNAME, $got.Count, $sample, $more
            if (@(Export-Commit $msg)[-1] -ne $true) { Failed '합친 뒤 내보내기·커밋 실패'; exit 1 }
            SaveDbSig
        } else {
            Log 'GitHub에 새 변경 없음'
        }
    }

    if (-not $doPush) { Log 'GitHub 올리기 꺼짐 (config push=false)'; $script:outcome = 'ok'; exit 0 }
    # push whenever this PC has commits GitHub doesn't have (also retries earlier failures)
    & git -C $repo rev-parse -q --verify "refs/remotes/origin/$branch" | Out-Null
    $ahead = if ($LASTEXITCODE -eq 0) { [int](& git -C $repo rev-list --count "origin/$branch..HEAD") } else { 1 }
    if ($ahead -eq 0) { Log 'GitHub와 같음 - 올릴 것 없음'; $script:outcome = 'ok'; exit 0 }
    $gitOut = @(& git -C $repo push -q -u origin $branch 2>&1)
    if ($LASTEXITCODE -ne 0) { Log "GitHub 올리기 실패 - 다음 실행 때 다시 시도 (밀린 커밋 $($ahead)개)"; LogGit $gitOut; Failed 'GitHub 올리기 실패'; exit 1 }
    Log "GitHub 올리기 완료 (커밋 $($ahead)개)"
    $script:outcome = 'ok'
    exit 0
} finally {
    Write-SyncStatus
    $mutex.ReleaseMutex()
}
