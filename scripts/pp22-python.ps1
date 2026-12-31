# Sync-only Python for pp22-sync (dot-sourced by pp22-setup.ps1 and pp22-sync.ps1).
# The sync never borrows the PC's own Python. On 본가 PC (2026-12-26) a Python cleanup removed the version the venv
# was built on, and that PC stopped receiving and sending for 5 days. Instead a private CPython installed by uv lives
# in %LOCALAPPDATA%\pp22-sync\python: not on PATH, not in the registry, not listed by the user's `uv python list`.
# loro publishes Windows wheels only up to CPython 3.13, so the version is pinned to 3.13.
# A sync run calls Ensure-SyncPython first: a healthy private venv costs one quick python start; a venv on a shared
# Python is moved over (old venv kept as venv.old-*), a broken one is rebuilt. Attempts are spaced 30 minutes apart.
$script:SyncPyVersion   = '3.13'
$script:SyncLoroVersion = '1.18.0'
$script:SyncUvVersion   = '0.14.0'
$script:SyncPyProblem   = ''

# Log without adding to a function's return value (Log in pp22-sync.ps1 also writes to the output stream).
function SyncPyLog($m) { if (Get-Command Log -CommandType Function -ErrorAction SilentlyContinue) { Log $m | Out-Null } else { Write-Host $m } }

# Readable lines from native stderr captured by PowerShell 5.1 (drops its "+ CategoryInfo"/"At line" decoration).
function ErrLines($lines, [int]$n = 3) {
    # An empty stderr line arrives as an ErrorRecord whose text is just 'System.Management.Automation.RemoteException'.
    @($lines) | ForEach-Object { if ($_ -is [Management.Automation.ErrorRecord]) { $_.Exception.Message } else { "$_" } } |
        ForEach-Object { $_ -replace '^\S+\.exe : ', '' } |
        Where-Object { $_.Trim() -and $_ -notmatch '^\s*\+' -and $_ -notmatch '^(At |위치 )' -and
                       $_ -notmatch '^System\.Management\.Automation\.RemoteException$' } | Select-Object -Last $n
}

# 'ok' (private venv works) | 'shared' (works, but built on a shared Python) | 'broken: <reason>'
function Test-SyncPython([string]$state) {
    $ErrorActionPreference = 'Continue'
    $py = Join-Path $state 'venv\Scripts\python.exe'
    if (-not (Test-Path -LiteralPath $py)) { return 'broken: venv 없음' }
    # Compared inside Python and answered in ASCII: a Korean user folder (e.g. 'BCC 편집') would be garbled on the way
    # back through the console encoding, while the command line itself passes Unicode intact.
    $code = "import os, sys, loro; p = os.path.normcase(os.path.abspath(sys.argv[1])); " +
            "print('ok' if os.path.normcase(sys.base_prefix).startswith(p + os.sep) else 'shared')"
    $out = @(& $py -c $code (Join-Path $state 'python') 2>&1)
    if ($LASTEXITCODE -ne 0) { return 'broken: ' + ((ErrLines $out 1) -join '') }
    if ("$($out | Where-Object { $_ -isnot [Management.Automation.ErrorRecord] } | Select-Object -Last 1)".Trim() -eq 'ok') { 'ok' } else { 'shared' }
}

function Get-SyncUv([string]$state) {
    $dir = Join-Path $state 'uv'
    $uv = Join-Path $dir 'uv.exe'
    if ((Test-Path -LiteralPath $uv) -and ("$(& $uv --version 2>$null)" -match "^uv $([regex]::Escape($script:SyncUvVersion)) ")) { return $uv }
    $name = 'uv-x86_64-pc-windows-msvc.zip'
    $url = "https://github.com/astral-sh/uv/releases/download/$($script:SyncUvVersion)/$name"
    $tmp = Join-Path $state 'uv-download'
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force $tmp | Out-Null
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $ProgressPreference = 'SilentlyContinue'
        $zip = Join-Path $tmp $name
        Invoke-WebRequest -UseBasicParsing $url -OutFile $zip -ErrorAction Stop
        Invoke-WebRequest -UseBasicParsing "$url.sha256" -OutFile "$zip.sha256" -ErrorAction Stop
        $want = ((Get-Content -LiteralPath "$zip.sha256" -Raw).Trim() -split '\s+')[0]
        if ((Get-FileHash -Algorithm SHA256 -LiteralPath $zip).Hash -ne $want) { throw 'uv 내려받기 검증(sha256) 실패' }
        Expand-Archive -LiteralPath $zip -DestinationPath (Join-Path $tmp 'x') -Force -ErrorAction Stop
        $exe = Get-ChildItem -LiteralPath (Join-Path $tmp 'x') -Recurse -Filter 'uv.exe' | Select-Object -First 1
        if (-not $exe) { throw 'uv 압축 안에 uv.exe 없음' }
        New-Item -ItemType Directory -Force $dir | Out-Null
        Copy-Item -LiteralPath $exe.FullName -Destination $uv -Force -ErrorAction Stop
    } finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    return $uv
}

# Returns the venv python path, or $null when the sync can't run (reason in $script:SyncPyProblem).
function Ensure-SyncPython([string]$state, [switch]$Force) {
    $ErrorActionPreference = 'Continue'
    $py = Join-Path $state 'venv\Scripts\python.exe'
    $st = Test-SyncPython $state
    $script:SyncPyProblem = $st
    if ($st -eq 'ok') { return $py }
    $stamp = Join-Path $state 'python-rebuild.stamp'
    if (-not $Force -and (Test-Path -LiteralPath $stamp) -and ((Get-Date) - (Get-Item -LiteralPath $stamp).LastWriteTime).TotalMinutes -lt 30) {
        if ($st -eq 'shared') { return $py } else { return $null }
    }
    New-Item -ItemType File -Force $stamp | Out-Null
    (Get-Item -LiteralPath $stamp).LastWriteTime = Get-Date
    if ($st -eq 'shared') { SyncPyLog '동기화 전용 파이썬으로 옮기는 중 (지금은 PC 공용 파이썬을 빌려 씀)' }
    else { SyncPyLog "동기화용 파이썬을 다시 만드는 중 ($st)" }
    try {
        $uv = Get-SyncUv $state
        $pyDir = Join-Path $state 'python'
        $o = @(& $uv python install $script:SyncPyVersion --install-dir $pyDir --no-bin --no-registry 2>&1)
        if ($LASTEXITCODE -ne 0) { throw "파이썬 설치 실패: $((ErrLines $o 1) -join '')" }
        $base = Get-ChildItem -LiteralPath $pyDir -Directory |
            Where-Object { $_.Name -match '^cpython-3\.13\.(\d+)-windows-x86_64-none$' } |
            Sort-Object { [int]($_.Name -replace '^cpython-3\.13\.(\d+)-.*$', '$1') } | Select-Object -Last 1
        if (-not $base) { throw '설치한 파이썬을 못 찾음' }
        $new = Join-Path $state 'venv.new'
        Remove-Item -LiteralPath $new -Recurse -Force -ErrorAction SilentlyContinue
        $o = @(& (Join-Path $base.FullName 'python.exe') -m venv $new 2>&1)
        if ($LASTEXITCODE -ne 0) { throw "가상환경 만들기 실패: $((ErrLines $o 1) -join '')" }
        $newPy = Join-Path $new 'Scripts\python.exe'
        $o = @(& $newPy -m pip install -q --disable-pip-version-check --only-binary=:all: "loro==$($script:SyncLoroVersion)" 2>&1)
        if ($LASTEXITCODE -ne 0) { throw "loro 설치 실패: $((ErrLines $o 1) -join '')" }
        $o = @(& $newPy -c "import loro" 2>&1)
        if ($LASTEXITCODE -ne 0) { throw "loro 불러오기 실패: $((ErrLines $o 1) -join '')" }
        $venv = Join-Path $state 'venv'
        if (Test-Path -LiteralPath $venv) { Rename-Item -LiteralPath $venv -NewName ('venv.old-{0:yyyyMMdd-HHmmss}' -f (Get-Date)) -ErrorAction Stop }
        Rename-Item -LiteralPath $new -NewName 'venv' -ErrorAction Stop
        Get-ChildItem -LiteralPath $state -Directory -Filter 'venv.old-*' | Sort-Object Name -Descending | Select-Object -Skip 1 |
            Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $stamp -Force -ErrorAction SilentlyContinue
        $script:SyncPyProblem = 'ok'
        SyncPyLog "동기화 전용 파이썬 준비 완료 ($($base.Name), loro $($script:SyncLoroVersion))"
        return $py
    } catch {
        SyncPyLog "동기화용 파이썬 준비 실패: $($_.Exception.Message)"
        if ($st -eq 'shared') { return $py } else { return $null }
    }
}
