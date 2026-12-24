# Media files <-> church media hub (HCC-SUB-PC D:\EHWIYA\pro-presenter-media) via the rclone remote `pp-hub`.
# Dot-sourced by pp22-sync.ps1. Big files stay off GitHub; slides reference them by workspace-relative path
# (e.g. Media/Assets/x.mp4), so the same relative path on every PC is enough.
#   Media\Assets           <-> pp-hub:            (same layout as the 21 hub)
#   Media\{Import,Imported,ProContent,APlay} <-> pp-hub:.pp22/<name>
#
# Rule (user, 2026-12-24): whichever PC changed a file last wins - add, change AND delete all spread to every PC.
#   Each PC keeps the last state it agreed on with the hub (media-base.tsv: per file this PC's size/time and the hub's
#   size/time). Against that:
#     new here            -> upload                  new on hub          -> download
#     changed here        -> upload (old hub copy goes to the hub trash)
#     changed on hub      -> download
#     deleted here        -> hub copy moved to the hub trash
#     deleted on hub      -> deleted here (the hub trash still has it)
#     changed on both     -> the newer file time wins (the loser goes to the hub trash)
#     deleted on one side, changed on the other -> the change wins
#   Hub trash: pp-hub:.pp22/trash/<yyyyMMdd-HHmmss>-<PC>/<path>, purged after 30 days.
#   Every PC also writes its deletions and uploads to pp-hub:.pp22/state/events-<PC>.tsv. A PC without media-base.tsv
#   (new, or offline while this was introduced) uses them to remove deleted files instead of uploading them again, and a
#   deleted file that an older script copied back to the hub is removed again. The same files tell the other PCs that
#   something changed, so they react within a minute instead of at the next 30-minute check.
#   Safety: more than $MediaMaxDeletes deletions in one run are held (nothing deleted) and reported once a day.
# Env overrides for tests: PP22_MEDIA_HUB (remote name), PP22_MEDIA_PC (PC name), PP22_MEDIA_DRYRUN=1 (plan only).

$script:MediaHub = if ($env:PP22_MEDIA_HUB) { $env:PP22_MEDIA_HUB } else { 'pp-hub' }
$script:MediaPc = if ($env:PP22_MEDIA_PC) { $env:PP22_MEDIA_PC } else { $env:COMPUTERNAME }
$script:MediaMaxDeletes = 20
$script:MediaTickTol = 20000000   # 2 s: SFTP keeps whole seconds only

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
    try { $std = @(& $script:rclone @RcloneArgs --log-file $lf 2>$null | ForEach-Object { "$_" }); $code = $LASTEXITCODE }
    finally { $ErrorActionPreference = $prev }
    $lg = @(Get-Content -LiteralPath $lf -Encoding UTF8 -ErrorAction SilentlyContinue)
    Remove-Item -LiteralPath $lf -Force -ErrorAction SilentlyContinue
    [pscustomobject]@{ Code = $code; Std = $std; Log = $lg; Out = @($std + $lg) }
}

# Log (pp22-sync.ps1) also writes to the output stream; inside functions that would become part of the return value
function MLog($m) { [void](Log $m) }
function MediaKey([string]$p) { $p.Replace('\', '/').Normalize([Text.NormalizationForm]::FormC).ToLowerInvariant() }
function MediaTicks($v) {
    if ($v -is [datetime]) { return $v.ToUniversalTime().Ticks }
    return [DateTimeOffset]::Parse([string]$v, [Globalization.CultureInfo]::InvariantCulture).UtcTicks
}
function MediaChanged($now, $size, $ticks) { ($now.Size -ne $size) -or ([math]::Abs($now.Ticks - $ticks) -gt $script:MediaTickTol) }
function MediaSample($names) {
    $names = @($names)
    $more = if ($names.Count -gt 3) { " 외 $($names.Count - 3)개" } else { '' }
    (($names | Select-Object -First 3) -join ', ') + $more
}
function MediaHash([string]$text) {
    [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($text))).Replace('-', '')
}
function MediaWriteLines([string]$path, $lines) {
    $tmp = "$path.tmp"
    [IO.File]::WriteAllLines($tmp, [string[]]@($lines), (New-Object Text.UTF8Encoding $false))
    Move-Item -LiteralPath $tmp -Destination $path -Force
}

function Get-MediaPairs([string]$mediaRoot) {
    $hub = "$($script:MediaHub):"
    $pairs = @([pscustomobject]@{ Local = (Join-Path $mediaRoot 'Assets'); Remote = $hub; Prefix = '' })
    foreach ($n in 'Import', 'Imported', 'ProContent', 'APlay') {
        $pairs += [pscustomobject]@{ Local = (Join-Path $mediaRoot $n); Remote = "$hub.pp22/$n"; Prefix = ".pp22/$n/" }
    }
    $pairs
}

function Get-LocalMedia($pairs) {
    $map = @{}
    foreach ($q in $pairs) {
        if (-not (Test-Path -LiteralPath $q.Local)) { continue }
        $base = (Get-Item -LiteralPath $q.Local).FullName.TrimEnd('\').Length + 1
        foreach ($f in Get-ChildItem -LiteralPath $q.Local -Recurse -File -Force -ErrorAction SilentlyContinue) {
            $n = $f.Name.ToLowerInvariant()
            if ($n -eq 'desktop.ini' -or $n -eq 'thumbs.db' -or $n -like '*.partial') { continue }
            $rel = $f.FullName.Substring($base).Replace('\', '/')
            if (-not $q.Prefix -and $rel.StartsWith('.pp22/')) { continue }
            $map[(MediaKey ($q.Prefix + $rel))] = [pscustomobject]@{ Pair = $q; Rel = $rel; Size = [int64]$f.Length; Ticks = $f.LastWriteTimeUtc.Ticks }
        }
    }
    return $map
}
function Get-MediaSignature($map) {
    MediaHash (($map.Keys | ForEach-Object { $m = $map[$_]; "$_|$($m.Size)|$($m.Ticks)" } | Sort-Object) -join "`n")
}

# whole hub in one listing (one connection); $null when the hub can't be reached
function Get-HubMedia($pairs) {
    $r = $null
    foreach ($i in 1..3) {
        $r = Invoke-Rclone @('lsjson', "$($script:MediaHub):", '-R', '--files-only', '--no-mimetype',
                             '--exclude', 'desktop.ini', '--exclude', 'Thumbs.db', '--exclude', '*.partial',
                             '--exclude', '/.pp22/trash/**', '--exclude', '/.pp22/state/**', '--contimeout', '10s', '--timeout', '60s')
        if ($r.Code -eq 0) { break }
        Start-Sleep -Seconds 5
    }
    if ($r.Code -ne 0) { $script:MediaErr = ($r.Log | Select-Object -Last 1); return $null }
    $map = @{}
    # PS 5.1 ConvertFrom-Json emits the whole array as ONE object, so wrapping it in @() would iterate once
    $items = ($r.Std -join "`n") | ConvertFrom-Json
    foreach ($it in $items) {
        if ($null -eq $it -or $null -eq $it.Path) { continue }
        $path = [string]$it.Path
        $pair = $null
        foreach ($q in $pairs) { if ($q.Prefix -and $path.StartsWith($q.Prefix, [StringComparison]::OrdinalIgnoreCase)) { $pair = $q; break } }
        if (-not $pair) { if ($path.StartsWith('.pp22/')) { continue }; $pair = $pairs[0] }
        $map[(MediaKey $path)] = [pscustomobject]@{ Pair = $pair; Rel = $path.Substring($pair.Prefix.Length); Size = [int64]$it.Size; Ticks = (MediaTicks $it.ModTime) }
    }
    return $map
}

# all PCs' event lines (type, key, size, utc ticks, pc); $null when the hub can't be reached
function Read-MediaEvents {
    $r = Invoke-Rclone @('cat', "$($script:MediaHub):.pp22/state", '--include', 'events-*.tsv', '--contimeout', '10s', '--timeout', '60s')
    if ($r.Code -ne 0) {
        if (($r.Log -join ' ') -match 'directory not found') { return [pscustomobject]@{ Lines = @() } }
        $script:MediaErr = ($r.Log | Select-Object -Last 1); return $null
    }
    [pscustomobject]@{ Lines = @($r.Std | Where-Object { $_ }) }
}
function Get-LatestEvents($lines) {
    $latest = @{}
    foreach ($l in $lines) {
        $f = "$l".Split("`t")
        if ($f.Count -lt 5 -or ($f[0] -ne 'A' -and $f[0] -ne 'D')) { continue }
        $e = [pscustomobject]@{ Type = $f[0]; Size = [int64]$f[2]; Ticks = [int64]$f[3]; Pc = $f[4] }
        $old = $latest[$f[1]]
        if (-not $old -or $e.Ticks -gt $old.Ticks) { $latest[$f[1]] = $e }
    }
    return $latest
}
# append this PC's new events to its own file (kept 30 days) and upload it; $true on success
function Write-MediaEvents([string]$stateDir, $newLines) {
    $own = Join-Path $stateDir 'media-events-own.tsv'
    $cut = [DateTime]::UtcNow.AddDays(-30).Ticks
    $keep = @()
    if (Test-Path -LiteralPath $own) {
        $keep = @([IO.File]::ReadAllLines($own, [Text.Encoding]::UTF8) | Where-Object { $f = $_.Split("`t"); $f.Count -ge 5 -and [int64]$f[3] -ge $cut })
    }
    $tmp = Join-Path $stateDir 'media-events-upload.tsv'
    [IO.File]::WriteAllLines($tmp, [string[]]@($keep + @($newLines)), (New-Object Text.UTF8Encoding $false))
    $r = Invoke-Rclone @('copyto', $tmp, "$($script:MediaHub):.pp22/state/events-$($script:MediaPc).tsv", '--contimeout', '10s', '--timeout', '60s', '--retries', '2')
    if ($r.Code -ne 0) { MLog "미디어: 변경 기록 올리기 실패 - 보관소 쪽 변경은 다음에 ($(($r.Log | Select-Object -Last 1)))"; return $false }
    Move-Item -LiteralPath $tmp -Destination $own -Force
    return $true
}

function Read-MediaBase([string]$file) {
    $map = @{}
    if (-not (Test-Path -LiteralPath $file)) { return $map }
    foreach ($l in [IO.File]::ReadAllLines($file, [Text.Encoding]::UTF8)) {
        $f = $l.Split("`t")
        if ($f.Count -lt 5) { continue }
        $map[$f[0]] = [pscustomobject]@{ LSize = [int64]$f[1]; LTicks = [int64]$f[2]; HSize = [int64]$f[3]; HTicks = [int64]$f[4] }
    }
    return $map
}

# One pass. $force: compare with the hub even if nothing seems to have changed (logon, every 30 minutes, after pulling
# other PCs' commits). Otherwise the hub is only listed when this PC's media changed or another PC wrote an event.
# $up=$false: never change the hub; $down=$false: never change this PC. Returns $true when nothing failed.
function Sync-Media([string]$workspaceRoot, [bool]$up, [bool]$down, [bool]$force = $false, [string]$stateDir = '', [string]$dailyMark = '') {
    $dry = $env:PP22_MEDIA_DRYRUN -eq '1'
    $pairs = @(Get-MediaPairs (Join-Path $workspaceRoot 'Media'))
    $baseFile = Join-Path $stateDir 'media-base.tsv'
    $sigFile = Join-Path $stateDir 'media-local2.sig'
    $evSigFile = Join-Path $stateDir 'media-events.sig'
    $hasBase = Test-Path -LiteralPath $baseFile
    $local = Get-LocalMedia $pairs
    $sig = Get-MediaSignature $local
    if (-not $script:rclone) { $script:rclone = Find-Rclone }
    if (-not $script:rclone) { MLog '미디어: rclone 없음 - 건너뜀'; return $false }

    $ev = Read-MediaEvents
    if ($null -eq $ev) { $script:hubOk = $false; MLog "미디어: 보관소(pp-hub) 연결 안 됨 - 이번에는 건너뜀 ($($script:MediaErr))"; return $false }
    $evSig = MediaHash ($ev.Lines -join "`n")
    $quiet = $hasBase -and (Test-Path $sigFile) -and ((Get-Content $sigFile -Raw).Trim() -eq $sig) -and
             (Test-Path $evSigFile) -and ((Get-Content $evSigFile -Raw).Trim() -eq $evSig)
    if ($quiet -and -not $force -and -not $dry) { $script:hubOk = $true; return $true }

    $hub = Get-HubMedia $pairs
    if ($null -eq $hub) { $script:hubOk = $false; MLog "미디어: 보관소(pp-hub) 연결 안 됨 - 이번에는 건너뜀 ($($script:MediaErr))"; return $false }
    $script:hubOk = $true
    $events = Get-LatestEvents $ev.Lines
    $base = Read-MediaBase $baseFile

    # ---- plan ----
    $upNew = @(); $upOver = @(); $down_ = @(); $delLocal = @(); $delHub = @(); $saveLoser = @(); $newEvents = @(); $conflicts = @()
    $nowTicks = [DateTime]::UtcNow.Ticks
    $keys = New-Object 'Collections.Generic.HashSet[string]'
    foreach ($k in @($local.Keys) + @($hub.Keys) + @($base.Keys)) { [void]$keys.Add($k) }
    foreach ($k in $keys) {
        $L = $local[$k]; $H = $hub[$k]; $B = $base[$k]; $E = $events[$k]
        $deadL = $L -and $E -and $E.Type -eq 'D' -and $E.Size -eq $L.Size
        $deadH = $H -and $E -and $E.Type -eq 'D' -and $E.Size -eq $H.Size
        if ($L -and $H) {
            if (-not $B) {
                if (-not $hasBase -and $deadL -and $deadH) { $delLocal += $L; $delHub += $H; continue }   # deleted elsewhere while this PC had no base
                if ($L.Size -eq $H.Size) { continue }
                $conflicts += $L.Rel
                if ($L.Ticks -gt $H.Ticks) { $upOver += $L } else { $saveLoser += $L; $down_ += $H }
                continue
            }
            $lc = MediaChanged $L $B.LSize $B.LTicks; $hc = MediaChanged $H $B.HSize $B.HTicks
            if (-not $lc -and -not $hc) { continue }
            if ($lc -and -not $hc) { $upOver += $L; continue }
            if ($hc -and -not $lc) { $down_ += $H; continue }
            if ($L.Size -eq $H.Size -and [math]::Abs($L.Ticks - $H.Ticks) -le $script:MediaTickTol) { continue }
            $conflicts += $L.Rel
            if ($L.Ticks -gt $H.Ticks) { $upOver += $L } else { $saveLoser += $L; $down_ += $H }
        } elseif ($L) {
            if ($B) {
                if (-not (MediaChanged $L $B.LSize $B.LTicks)) { $delLocal += $L; continue }            # another PC deleted it
                if ($E -and $E.Type -eq 'D' -and $E.Ticks -gt $L.Ticks) { $saveLoser += $L; $delLocal += $L; continue }
                $upNew += $L; continue                                                                    # changed here after the delete
            }
            if (-not $hasBase -and $deadL) { $delLocal += $L; continue }                                 # leftover of a deleted file
            $upNew += $L
        } elseif ($H) {
            if ($B) {
                if (-not (MediaChanged $H $B.HSize $B.HTicks)) { $delHub += $H; continue }               # deleted here
                $down_ += $H; continue                                                                    # changed on the hub after: change wins
            }
            if ($deadH) { $delHub += $H; continue }                                                       # deleted file copied back by an older script
            $down_ += $H
        }
    }
    if (-not $up) { $upNew = @(); $upOver = @(); $delHub = @(); $saveLoser = @() }
    if (-not $down) { $down_ = @(); $delLocal = @() }
    $held = $false
    if (($delLocal.Count + $delHub.Count) -gt $script:MediaMaxDeletes) {
        $held = $true
        $holdMark = Join-Path $stateDir ('media-hold-{0:yyyyMMdd}' -f (Get-Date))
        if (-not (Test-Path $holdMark) -or $dry) {
            MLog "미디어 주의: 한 번에 지울 파일이 $($delLocal.Count + $delHub.Count)개라 지우지 않고 멈춤 (이 PC $($delLocal.Count)개, 보관소 $($delHub.Count)개): $(MediaSample (@($delLocal + $delHub) | ForEach-Object { $_.Rel }))"
            if (-not $dry) { New-Item -ItemType File -Force $holdMark | Out-Null }
        }
        $delLocal = @(); $delHub = @()
    }
    $planned = $upNew.Count + $upOver.Count + $down_.Count + $delLocal.Count + $delHub.Count
    if ($dry) {
        MLog "미디어 계획(시험): 기준 $(if ($hasBase) { '있음' } else { '없음(첫 실행)' }), 이 PC $($local.Count)개, 보관소 $($hub.Count)개"
        foreach ($p in @(@('올림(새 파일)', $upNew), @('올림(고친 파일)', $upOver), @('받음', $down_), @('이 PC에서 지움', $delLocal), @('보관소에서 휴지통으로', $delHub), @('충돌(최신 것으로)', @($conflicts)))) {
            if (@($p[1]).Count) { MLog "  $($p[0]) $(@($p[1]).Count)개: $((@($p[1]) | ForEach-Object { if ($_ -is [string]) { $_ } else { $_.Pair.Prefix + $_.Rel } }) -join ' | ')" }
        }
        return $true
    }

    # ---- act ----
    $failed = New-Object 'Collections.Generic.HashSet[string]'
    $stamp = '{0:yyyyMMdd-HHmmss}-{1}' -f (Get-Date), $script:MediaPc
    $trash = "$($script:MediaHub):.pp22/trash/$stamp"
    $common = @('--transfers', '4', '--contimeout', '10s', '--timeout', '120s', '--retries', '2', '--stats', '0', '-v')
    function KeyOf($m) { MediaKey ($m.Pair.Prefix + $m.Rel) }
    function RunBatch([string]$op, $items, [scriptblock]$argsFor) {
        $ok = $true
        foreach ($g in @($items | Group-Object { $_.Pair.Prefix })) {
            $q = $g.Group[0].Pair
            $lf = [IO.Path]::GetTempFileName()
            [IO.File]::WriteAllLines($lf, [string[]]@($g.Group | ForEach-Object { $_.Rel }), (New-Object Text.UTF8Encoding $false))
            $r = Invoke-Rclone (@(& $argsFor $q) + @('--files-from-raw', $lf) + $common)
            Remove-Item -LiteralPath $lf -Force -ErrorAction SilentlyContinue
            if ($r.Code -ne 0) {
                $ok = $false
                foreach ($m in $g.Group) { [void]$failed.Add((KeyOf $m)) }
                MLog "미디어 $op 실패 ($($q.Remote), code $($r.Code)): $(($r.Log | Where-Object { $_ -match 'ERROR' } | Select-Object -First 2) -join ' / ')"
            }
        }
        return $ok
    }
    $hubWrites = @($upNew + $upOver + $delHub)
    if ($hubWrites.Count) {
        $lines = @(@($upNew + $upOver) | ForEach-Object { "A`t$(KeyOf $_)`t$($_.Size)`t$nowTicks`t$($script:MediaPc)" }) +
                 @($delHub | ForEach-Object { "D`t$(KeyOf $_)`t$($_.Size)`t$nowTicks`t$($script:MediaPc)" })
        if (-not (Write-MediaEvents $stateDir $lines)) {
            foreach ($m in $hubWrites + $saveLoser) { [void]$failed.Add((KeyOf $m)) }
            $upNew = @(); $upOver = @(); $delHub = @(); $saveLoser = @()
        }
    }
    if ($saveLoser.Count) { [void](RunBatch '이전 판 보관' $saveLoser { param($q) @('copy', $q.Local, "$trash/$($q.Prefix)") }) }
    if ($delHub.Count) {
        if (RunBatch '보관소 지우기' $delHub { param($q) @('move', $q.Remote, "$trash/$($q.Prefix)") }) {
            MLog "미디어 보관소에서 지움(휴지통으로) $($delHub.Count)개: $(MediaSample ($delHub | ForEach-Object { $_.Rel }))" }
    }
    $ups = @($upNew + $upOver)
    if ($ups.Count) {
        if (RunBatch '올리기' $ups { param($q) @('copy', $q.Local, $q.Remote, '--backup-dir', "$trash/$($q.Prefix)") }) {
            if ($upNew.Count) { MLog "미디어 보관소로 올림 $($upNew.Count)개: $(MediaSample ($upNew | ForEach-Object { $_.Rel }))" }
            if ($upOver.Count) { MLog "미디어 고친 파일 올림 $($upOver.Count)개 (이전 판은 휴지통): $(MediaSample ($upOver | ForEach-Object { $_.Rel }))" }
        }
    }
    if ($down_.Count) {
        if (RunBatch '받기' $down_ { param($q) @('copy', $q.Remote, $q.Local) }) {
            MLog "미디어 보관소에서 받음 $($down_.Count)개: $(MediaSample ($down_ | ForEach-Object { $_.Rel }))" }
    }
    if ($delLocal.Count) {
        $gone = @()
        foreach ($m in $delLocal) {
            if ($failed.Contains((KeyOf $m))) { continue }
            $p = Join-Path $m.Pair.Local ($m.Rel.Replace('/', '\'))
            try { Remove-Item -LiteralPath $p -Force -ErrorAction Stop; $gone += $m.Rel }
            catch { [void]$failed.Add((KeyOf $m)); MLog "미디어 이 PC에서 지우기 실패: $($m.Rel) ($($_.Exception.Message))" }
        }
        if ($gone.Count) { MLog "미디어 다른 PC에서 지운 파일 이 PC에서도 지움 $($gone.Count)개: $(MediaSample $gone)" }
    }
    if ($conflicts.Count) { MLog "미디어 양쪽에서 고친 파일 $($conflicts.Count)개 - 더 최근 것으로 맞춤: $(MediaSample $conflicts)" }

    # ---- remember the agreed state ----
    if ($planned) {
        $local = Get-LocalMedia $pairs
        $hub2 = Get-HubMedia $pairs
        if ($null -eq $hub2) { MLog '미디어: 정리 후 보관소 목록을 못 읽음 - 다음 실행 때 다시 맞춤'; return $false }
        $hub = $hub2
    }
    $keepOld = ($held -or -not $up -or -not $down)
    $out = New-Object Collections.Generic.List[string]
    foreach ($k in $local.Keys) {
        $L = $local[$k]; $H = $hub[$k]; $B = $base[$k]
        if ($failed.Contains($k) -or -not $H) {
            if ($B) { $out.Add("$k`t$($B.LSize)`t$($B.LTicks)`t$($B.HSize)`t$($B.HTicks)") }
            continue
        }
        $out.Add("$k`t$($L.Size)`t$($L.Ticks)`t$($H.Size)`t$($H.Ticks)")
    }
    if ($keepOld) {
        # held deletions / one-way PCs: keep what the base knew about files that are now on one side only
        foreach ($k in $base.Keys) {
            if ($local.ContainsKey($k)) { continue }
            if ($hub.ContainsKey($k) -or $failed.Contains($k)) { $B = $base[$k]; $out.Add("$k`t$($B.LSize)`t$($B.LTicks)`t$($B.HSize)`t$($B.HTicks)") }
        }
    } else {
        foreach ($k in $failed) { if (-not $local.ContainsKey($k) -and $base.ContainsKey($k)) { $B = $base[$k]; $out.Add("$k`t$($B.LSize)`t$($B.LTicks)`t$($B.HSize)`t$($B.HTicks)") } }
    }
    MediaWriteLines $baseFile $out
    Set-Content -LiteralPath $sigFile -Value (Get-MediaSignature $local) -Encoding ASCII
    Set-Content -LiteralPath $evSigFile -Value $evSig -Encoding ASCII

    # once a day: empty hub trash folders older than 30 days
    if ($dailyMark -and -not (Test-Path $dailyMark)) {
        $r = Invoke-Rclone @('lsf', "$($script:MediaHub):.pp22/trash", '--dirs-only', '--contimeout', '10s', '--timeout', '60s')
        $limit = (Get-Date).AddDays(-30).ToString('yyyyMMdd')
        foreach ($d in @($r.Std)) {
            if ("$d" -match '^(\d{8})-' -and $Matches[1] -lt $limit) {
                [void](Invoke-Rclone @('purge', "$($script:MediaHub):.pp22/trash/$($d.TrimEnd('/'))", '--contimeout', '10s', '--timeout', '60s'))
                MLog "미디어 휴지통 30일 지난 폴더 비움: $($d.TrimEnd('/'))"
            }
        }
        New-Item -ItemType File -Force $dailyMark | Out-Null
    }
    return ($failed.Count -eq 0)
}
