# Media files <-> church media hub (HCC-SUB-PC D:\EHWIYA\pro-presenter-media) via the rclone remote `pp-hub`.
# Dot-sourced by pp22-sync.ps1. Big files stay off GitHub; slides reference them by workspace-relative path
# (e.g. Media/Assets/x.mp4), so the same relative path on every PC is enough.
#   Media\Assets           <-> pp-hub:            (same layout as the 21 hub)
#   Media\{Import,Imported,ProContent,APlay} <-> pp-hub:.pp22/<name>
# Only NEW files move (--ignore-existing). Nothing is deleted or overwritten anywhere; a same-name file with a
# different size is only reported.

function Find-Rclone {
    $c = Get-Command rclone -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($c) { return $c.Source }
    $p = Get-ChildItem (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages') -Recurse -Filter rclone.exe -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($p) { return $p.FullName }
    return $null
}

# rclone logs to stderr, which PowerShell 5.1 drops under SilentlyContinue, so read its log from a file.
function Invoke-Rclone([string[]]$RcloneArgs) {
    $lf = [IO.Path]::GetTempFileName()
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'SilentlyContinue'
    try { $out = @(& $script:rclone @RcloneArgs --log-file $lf 2>$null | ForEach-Object { "$_" }); $code = $LASTEXITCODE }
    finally { $ErrorActionPreference = $prev }
    $out += @(Get-Content -LiteralPath $lf -Encoding UTF8 -ErrorAction SilentlyContinue)
    Remove-Item -LiteralPath $lf -Force -ErrorAction SilentlyContinue
    [pscustomobject]@{ Code = $code; Out = $out }
}

function Get-MediaPairs([string]$mediaRoot) {
    $pairs = @([pscustomobject]@{ Local = (Join-Path $mediaRoot 'Assets'); Remote = 'pp-hub:'; Filter = @('--exclude', '/.pp22/**') })
    foreach ($n in 'Import', 'Imported', 'ProContent', 'APlay') {
        $pairs += [pscustomobject]@{ Local = (Join-Path $mediaRoot $n); Remote = "pp-hub:.pp22/$n"; Filter = @() }
    }
    $pairs
}

# Direction: 'up' (this PC -> hub) or 'down' (hub -> this PC). Returns $true when the step ran (or was skipped harmlessly).
function Sync-Media([string]$direction, [string]$workspaceRoot) {
    if (-not $script:rclone) { $script:rclone = Find-Rclone }
    if (-not $script:rclone) { Log '미디어: rclone 없음 - 건너뜀'; return $false }
    if (-not $script:hubOk) {
        foreach ($i in 1..3) {
            $r = Invoke-Rclone @('lsf', 'pp-hub:', '--max-depth', '1', '--dirs-only', '--contimeout', '10s', '--timeout', '30s')
            if ($r.Code -eq 0) { $script:hubOk = $true; break }
            Start-Sleep -Seconds 5
        }
        if (-not $script:hubOk) { Log "미디어: 보관소(pp-hub) 연결 안 됨 - 이번에는 건너뜀 ($(($r.Out | Select-Object -Last 1)))"; return $false }
    }
    $mediaRoot = Join-Path $workspaceRoot 'Media'
    $common = @('--ignore-existing', '--transfers', '4', '--contimeout', '10s', '--timeout', '120s', '--retries', '2',
                '--exclude', 'desktop.ini', '--exclude', 'Thumbs.db', '--exclude', '*.partial', '--stats-one-line', '--stats', '0', '-v')
    $moved = @(); $failed = $false
    foreach ($p in (Get-MediaPairs $mediaRoot)) {
        if ($direction -eq 'up') {
            if (-not (Test-Path -LiteralPath $p.Local)) { continue }
            if (-not (Get-ChildItem -LiteralPath $p.Local -Recurse -File -Force -ErrorAction SilentlyContinue | Select-Object -First 1)) { continue }
            $src = $p.Local; $dst = $p.Remote
        } else {
            $src = $p.Remote; $dst = $p.Local
        }
        $r = Invoke-Rclone (@('copy', $src, $dst) + $p.Filter + $common)
        $names = @($r.Out | Where-Object { $_ -match 'INFO\s*:\s*(.+?):\s*Copied \(new\)' } | ForEach-Object { $Matches[1].Trim() })
        $moved += $names
        if ($r.Code -ne 0 -and $r.Code -ne 9) {
            # 3 = remote dir not found (fine for empty .pp22 folders on the first download)
            if ($r.Code -ne 3) { $failed = $true; Log "미디어 $direction 실패 ($($p.Remote), code $($r.Code)): $(($r.Out | Where-Object { $_ -match 'ERROR' } | Select-Object -First 2) -join ' / ')" }
        }
    }
    $word = if ($direction -eq 'up') { '보관소로 올림' } else { '보관소에서 받음' }
    if ($moved.Count) {
        $sample = ($moved | Select-Object -First 3) -join ', '
        $more = if ($moved.Count -gt 3) { " 외 $($moved.Count - 3)개" } else { '' }
        Log "미디어 $word $($moved.Count)개: $sample$more"
    }
    return (-not $failed)
}

# Same name, different size between this PC and the hub (never overwritten; just reported once per run).
function Report-MediaConflicts([string]$workspaceRoot) {
    if (-not $script:hubOk) { return }
    $assets = Join-Path $workspaceRoot 'Media\Assets'
    $r = Invoke-Rclone @('check', $assets, 'pp-hub:', '--size-only', '--exclude', '/.pp22/**', '--exclude', 'desktop.ini', '--exclude', 'Thumbs.db', '--combined', '-', '--contimeout', '10s', '--timeout', '120s')
    $diff = @($r.Out | Where-Object { $_ -like '* *' -and $_.StartsWith('* ') } | ForEach-Object { $_.Substring(2) })
    if ($diff.Count) { Log "미디어 주의: 이름은 같은데 크기가 다른 파일 $($diff.Count)개 (덮어쓰지 않음): $(($diff | Select-Object -First 5) -join ', ')" }
}
