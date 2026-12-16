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

# One pass: list the whole hub once (one connection) and this PC's media folders, then copy only the files missing on
# either side. The old way ran a separate rclone copy per folder and direction (10 connections, ~5 s on HCC-PC over SFTP);
# even one full hub listing costs ~3 s over SFTP, so the hub is not contacted at all when it can't be needed:
#   up   - skipped when this PC's media folders are unchanged since the last successful upload check
#          ($stateDir/media-local.sig; $upCache=$false forces the check)
#   down - only when asked (the caller asks after pulling other PCs' commits, at logon and every 30 minutes)
# $conflictMark: when given and missing, also report same-name/different-size files once (from the same listing).
# Returns $true when it ran (or was skipped harmlessly).
function MediaKey([string]$p) { $p.Replace('\', '/').Normalize([Text.NormalizationForm]::FormC).ToLowerInvariant() }
function Sync-Media([string]$workspaceRoot, [bool]$up, [bool]$down, [string]$conflictMark = '', [string]$stateDir = '', [bool]$upCache = $true) {
    $mediaRoot = Join-Path $workspaceRoot 'Media'
    $skip = @('desktop.ini', 'thumbs.db')
    $pairs = @(Get-MediaPairs $mediaRoot | ForEach-Object {
        $prefix = if ($_.Remote -eq 'pp-hub:') { '' } else { $_.Remote.Substring('pp-hub:'.Length) + '/' }
        [pscustomobject]@{ Local = $_.Local; Remote = $_.Remote; Prefix = $prefix; Up = New-Object Collections.Generic.List[string]; Down = New-Object Collections.Generic.List[string] } })
    function Get-LocalMedia {
        $list = New-Object Collections.Generic.List[object]
        foreach ($q in $pairs) {
            if (-not (Test-Path -LiteralPath $q.Local)) { continue }
            $base = (Get-Item -LiteralPath $q.Local).FullName.TrimEnd('\').Length + 1
            foreach ($f in Get-ChildItem -LiteralPath $q.Local -Recurse -File -Force -ErrorAction SilentlyContinue) {
                if ($skip -contains $f.Name.ToLowerInvariant() -or $f.Name -like '*.partial') { continue }
                $rel = $f.FullName.Substring($base).Replace('\', '/')
                if (-not $q.Prefix -and $rel.StartsWith('.pp22/')) { continue }
                $list.Add([pscustomobject]@{ Pair = $q; Rel = $rel; Key = (MediaKey ($q.Prefix + $rel)); Size = $f.Length; Time = $f.LastWriteTimeUtc.Ticks })
            }
        }
        return ,$list   # keep it one List object (no unrolling)
    }
    function Get-Signature($list) {
        $text = ($list | ForEach-Object { "$($_.Key)|$($_.Size)|$($_.Time)" } | Sort-Object) -join "`n"
        [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($text))).Replace('-', '')
    }
    $local = Get-LocalMedia
    $sigFile = if ($stateDir) { Join-Path $stateDir 'media-local.sig' } else { $null }
    $sig = Get-Signature $local
    if ($up -and $upCache -and $sigFile -and (Test-Path $sigFile) -and ((Get-Content $sigFile -Raw).Trim() -eq $sig)) { $up = $false }
    $needConflict = $conflictMark -and -not (Test-Path $conflictMark)
    if (-not $up -and -not $down -and -not $needConflict) { return $true }

    if (-not $script:rclone) { $script:rclone = Find-Rclone }
    if (-not $script:rclone) { Log '미디어: rclone 없음 - 건너뜀'; return $false }
    $listed = $false
    foreach ($i in 1..3) {
        $r = Invoke-Rclone @('lsf', 'pp-hub:', '-R', '--files-only', '--format', 'ps', '--separator', '|',
                             '--exclude', 'desktop.ini', '--exclude', 'Thumbs.db', '--exclude', '*.partial', '--contimeout', '10s', '--timeout', '60s')
        if ($r.Code -eq 0) { $listed = $true; break }
        Start-Sleep -Seconds 5
    }
    if (-not $listed) { $script:hubOk = $false; Log "미디어: 보관소(pp-hub) 연결 안 됨 - 이번에는 건너뜀 ($(($r.Out | Select-Object -Last 1)))"; return $false }
    $script:hubOk = $true
    # hub files: key -> (pair, path inside the pair, size)
    $hub = @{}
    foreach ($line in $r.Out) {
        # '|' can't occur in Windows file names, so the last '|' separates path and size
        $cut = "$line".LastIndexOf('|')
        if ($cut -lt 1) { continue }
        $path = "$line".Substring(0, $cut); $size = "$line".Substring($cut + 1)
        if ($size -notmatch '^\d+$') { continue }
        $pair = $null
        foreach ($q in $pairs) { if ($q.Prefix -and $path.StartsWith($q.Prefix, [StringComparison]::OrdinalIgnoreCase)) { $pair = $q; break } }
        if (-not $pair) { if ($path.StartsWith('.pp22/')) { continue }; $pair = $pairs[0] }
        $hub[(MediaKey $path)] = [pscustomobject]@{ Pair = $pair; Rel = $path.Substring($pair.Prefix.Length); Size = [int64]$size }
    }
    $here = @{}
    $conflicts = @()
    foreach ($m in $local) {
        $here[$m.Key] = $true
        $h = $hub[$m.Key]
        if (-not $h) { if ($up) { $m.Pair.Up.Add($m.Rel) } }
        elseif (-not $m.Pair.Prefix -and $h.Size -ne $m.Size) { $conflicts += $m.Rel }
    }
    if ($down) { foreach ($k in $hub.Keys) { if (-not $here.ContainsKey($k)) { $h = $hub[$k]; $h.Pair.Down.Add($h.Rel) } } }
    $common = @('--ignore-existing', '--transfers', '4', '--contimeout', '10s', '--timeout', '120s', '--retries', '2',
                '--stats-one-line', '--stats', '0', '-v')
    $failed = @{ up = $false; down = $false }
    $gotNew = $false
    foreach ($dir in 'up', 'down') {
        $moved = @()
        foreach ($q in $pairs) {
            $items = if ($dir -eq 'up') { $q.Up } else { $q.Down }
            if (-not $items.Count) { continue }
            $lf = [IO.Path]::GetTempFileName()
            [IO.File]::WriteAllLines($lf, [string[]]$items, (New-Object Text.UTF8Encoding $false))
            if ($dir -eq 'up') { $src = $q.Local; $dst = $q.Remote } else { $src = $q.Remote; $dst = $q.Local }
            $r2 = Invoke-Rclone (@('copy', $src, $dst, '--files-from-raw', $lf) + $common)
            Remove-Item -LiteralPath $lf -Force -ErrorAction SilentlyContinue
            $moved += @($r2.Out | Where-Object { $_ -match 'INFO\s*:\s*(.+?):\s*Copied \(new\)' } | ForEach-Object { $Matches[1].Trim() })
            if ($r2.Code -ne 0 -and $r2.Code -ne 9) { $failed[$dir] = $true; Log "미디어 $dir 실패 ($($q.Remote), code $($r2.Code)): $(($r2.Out | Where-Object { $_ -match 'ERROR' } | Select-Object -First 2) -join ' / ')" }
        }
        if ($moved.Count) {
            if ($dir -eq 'down') { $gotNew = $true }
            $word = if ($dir -eq 'up') { '보관소로 올림' } else { '보관소에서 받음' }
            $sample = ($moved | Select-Object -First 3) -join ', '
            $more = if ($moved.Count -gt 3) { " 외 $($moved.Count - 3)개" } else { '' }
            Log "미디어 $word $($moved.Count)개: $sample$more"
        }
    }
    # remember this PC's media state once the hub is known to have all of it
    $prevSig = if ($sigFile -and (Test-Path $sigFile)) { (Get-Content $sigFile -Raw).Trim() } else { '' }
    if ($sigFile -and (($up -and -not $failed.up) -or ($gotNew -and $prevSig -eq $sig))) {
        # after an upload check the hub has everything here; files just downloaded came from the hub, so a signature that
        # was current before the download stays valid with them added
        if ($gotNew) { $sig = Get-Signature (Get-LocalMedia) }
        Set-Content -LiteralPath $sigFile -Value $sig -Encoding ASCII
    }
    # same name, different size between this PC and the hub (never overwritten; reported once a day)
    if ($needConflict) {
        if ($conflicts.Count) { Log "미디어 주의: 이름은 같은데 크기가 다른 파일 $($conflicts.Count)개 (덮어쓰지 않음): $(($conflicts | Select-Object -First 5) -join ', ')" }
        New-Item -ItemType File -Force $conflictMark | Out-Null
    }
    return (-not ($failed.up -or $failed.down))
}
