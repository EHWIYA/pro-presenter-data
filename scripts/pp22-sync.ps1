# ProPresenter 22 -> GitHub sync (one run).
# Runs only while ProPresenter is closed. Commits only when shared content changed.
param([switch]$NoPush)
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$env:PYTHONIOENCODING = 'utf-8'
$env:PYTHONUTF8 = '1'
$repo  = Split-Path -Parent $PSScriptRoot
$state = Join-Path $env:LOCALAPPDATA 'pp22-sync'
$logs  = Join-Path $state 'logs'
New-Item -ItemType Directory -Force $logs | Out-Null
$log = Join-Path $logs ("sync-{0:yyyyMMdd}.log" -f (Get-Date))
function Log($m) { $line = "{0:yyyy-MM-dd HH:mm:ss}  {1}" -f (Get-Date), $m; Add-Content -Path $log -Value $line -Encoding UTF8; Write-Output $line }

$mutex = New-Object Threading.Mutex($false, 'Local\pp22-sync')
if (-not $mutex.WaitOne(0)) { Log '다른 동기화가 실행 중이라 건너뜀'; exit 0 }
try {
    if (Get-Process ProPresenter -ErrorAction SilentlyContinue) { Log 'ProPresenter 실행 중이라 건너뜀'; exit 0 }

    $cfgFile = Join-Path $state 'config.json'
    $cfg = if (Test-Path $cfgFile) { Get-Content $cfgFile -Raw -Encoding UTF8 | ConvertFrom-Json } else { [pscustomobject]@{ push = $false } }
    $py = Join-Path $state 'venv\Scripts\python.exe'

    Log '내보내기 시작'
    $out = & $py (Join-Path $PSScriptRoot 'pp22_export.py') --out (Join-Path $repo 'workspace')
    if ($LASTEXITCODE -ne 0) { Log "내보내기 실패 (code $LASTEXITCODE)"; exit 1 }
    Log "내보내기 결과 $out"

    & git -C $repo add -A -- workspace
    & git -C $repo diff --cached --quiet -- workspace
    if ($LASTEXITCODE -eq 0) {
        Log '내용 변경 없음 - 커밋 안 함'
    } else {
        $names = @(& git -C $repo -c core.quotepath=false diff --cached --name-only -- workspace |
            Where-Object { $_ -like 'workspace/*.json' -and $_ -notlike 'workspace/index.json' } |
            ForEach-Object { [IO.Path]::GetFileNameWithoutExtension($_) })
        $sample = ($names | Select-Object -First 3) -join ', '
        $more = if ($names.Count -gt 3) { " 외 $($names.Count - 3)개" } else { '' }
        $msg = "22 자동 동기화 {0:yyyy-MM-dd HH:mm} ({1}) · 문서 {2}개: {3}{4}" -f (Get-Date), $env:COMPUTERNAME, $names.Count, $sample, $more
        & git -C $repo commit -q -m $msg
        if ($LASTEXITCODE -ne 0) { Log '커밋 실패'; exit 1 }
        Log "커밋: $msg"
    }

    if (-not $cfg.push -or $NoPush) { Log 'GitHub 올리기 꺼짐 (config push=false) - 이 PC에만 커밋됨'; exit 0 }
    # push whenever this PC has commits GitHub doesn't have (also retries earlier failures)
    $branch = (& git -C $repo rev-parse --abbrev-ref HEAD).Trim()
    & git -C $repo rev-parse -q --verify "refs/remotes/origin/$branch" | Out-Null
    $ahead = if ($LASTEXITCODE -eq 0) { [int](& git -C $repo rev-list --count "origin/$branch..HEAD") } else { 1 }
    if ($ahead -eq 0) { Log 'GitHub와 같음 - 올릴 것 없음'; exit 0 }
    & git -C $repo push -q -u origin $branch
    if ($LASTEXITCODE -ne 0) { Log "GitHub 올리기 실패 - 다음 실행 때 다시 시도 (밀린 커밋 $($ahead)개)"; exit 1 }
    Log "GitHub 올리기 완료 (커밋 $($ahead)개)"
    exit 0
} finally {
    $mutex.ReleaseMutex()
}
