# 교회 서브 PC에서 GitHub의 hub/keys 접속 키를 미디어 전용 계정에 등록한다(SYSTEM 예약 작업).
$ErrorActionPreference = "Stop"
$Root = "C:\ProgramData\pp-hub"
$Repo = Join-Path $Root "repo"
$Keys = "C:\ProgramData\ssh\ppmedia_authorized_keys"
$Git = "C:\Program Files\Git\cmd\git.exe"
$Pattern = "^ssh-ed25519 [A-Za-z0-9+/]+={0,2} pp-hub [A-Za-z0-9._-]+$"
function Write-EnrollLog { param([string]$Text)
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $Text" | Set-Content -LiteralPath (Join-Path $Root "enroll.log") }
try {
    if (-not (Test-Path -LiteralPath (Join-Path $Repo ".git"))) {
        & $Git clone -q --filter=blob:none --no-checkout --depth 1 --branch main `
            https://github.com/EHWIYA/pro-presenter-data.git $Repo
        if ($LASTEXITCODE -ne 0) { throw "clone failed" }
    }
    & $Git -C $Repo fetch -q --depth 1 origin main
    if ($LASTEXITCODE -ne 0) { throw "fetch failed" }
    $names = @(& $Git -C $Repo ls-tree --name-only origin/main hub/keys/ | Where-Object { $_ -like "*.pub" })
    if ($LASTEXITCODE -ne 0) { throw "ls-tree failed" }
    $lines = foreach ($name in $names) {
        $line = ((& $Git -C $Repo show "origin/main:$name") -join "").Trim()
        if ($line -match $Pattern) { $line } else { Write-Warning "skip $name" }
    }
    $text = (@($lines | Sort-Object -Unique) -join "`n") + "`n"
    $current = if (Test-Path -LiteralPath $Keys) { [IO.File]::ReadAllText($Keys) } else { "" }
    if ($current -ne $text) {
        [IO.File]::WriteAllText($Keys, $text, [Text.UTF8Encoding]::new($false))
        Write-EnrollLog "updated $(@($lines).Count) keys"
    } else { Write-EnrollLog "unchanged $(@($lines).Count) keys" }
} catch { Write-EnrollLog "error $($_.Exception.Message)"; exit 1 }
