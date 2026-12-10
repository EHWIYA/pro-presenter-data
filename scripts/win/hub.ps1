# 미디어 저장소 연결(pp-hub)과 이 PC의 접속 키를 자동으로 준비하고 등록한다.
$script:HubPc = "HCC-SUB-PC"; $script:HubHost = "hcc-sub-pc"; $script:HubUser = "ppmedia"
$script:HubPath = "D:\EHWIYA\pro-presenter-media"

function Test-RcloneRemote { param([string]$Name)
    @((Invoke-RcloneQuiet -Arguments @("listremotes")).Output -split "\r?\n" | ForEach-Object { $_.Trim() }) -contains "${Name}:" }

function Initialize-MediaHubClient {
    if ($env:COMPUTERNAME -eq $HubPc) {
        if (-not (Test-RcloneRemote "pp-hub")) {
            rclone config create pp-hub alias remote $HubPath --non-interactive | Out-Null
        }
        return $false
    }
    $ssh = Join-Path $env:USERPROFILE ".ssh"
    $key = Join-Path $ssh "pp_hub_ed25519"
    New-Item -ItemType Directory -Force -Path $ssh | Out-Null
    if (-not (Test-Path -LiteralPath $key)) {
        Write-Host "      [준비] 이 PC의 미디어 저장소 접속 키를 만듭니다." -ForegroundColor Cyan
        $arguments = "-q -t ed25519 -N `"`" -C `"pp-hub $env:COMPUTERNAME`" -f `"$key`""
        Start-Process -FilePath "ssh-keygen.exe" -ArgumentList $arguments -NoNewWindow -Wait
    }
    Copy-Item -LiteralPath (Join-Path $RepoRoot "hub\known_hosts") -Force `
        -Destination (Join-Path $ssh "pp_hub_known_hosts")
    if (-not (Test-RcloneRemote "pp-hub")) {
        rclone config create pp-hub sftp host $HubHost user $HubUser `
            key_file "~/.ssh/pp_hub_ed25519" known_hosts_file "~/.ssh/pp_hub_known_hosts" `
            shell_type none md5sum_command none sha1sum_command none --non-interactive | Out-Null
    }
    return Publish-HubKey ((Get-Content -LiteralPath "$key.pub" -Raw).Trim())
}

function Publish-HubKey {
    # 경로 지정 커밋은 pre-commit 검사와 임시 색인이 겹쳐 빈 커밋이 될 수 있어 일반 커밋 사용
    param([string]$PublicKey)
    $relative = "hub/keys/$env:COMPUTERNAME.pub"
    if ((git ls-tree --name-only HEAD -- $relative) -and
        (((git show "HEAD:$relative") -join "").Trim() -eq $PublicKey)) { return $false }
    [IO.File]::WriteAllText((Join-Path $RepoRoot $relative), "$PublicKey`n", [Text.UTF8Encoding]::new($false))
    git add -- $relative
    git commit -m "미디어 저장소 접속 키 등록 $env:COMPUTERNAME" | Out-Null
    if (-not (git ls-tree --name-only HEAD -- $relative)) { throw "접속 키 커밋에 실패했습니다." }
    git push | Out-Null
    if ($LASTEXITCODE -ne 0) { git pull --no-rebase | Out-Null; git push | Out-Null }
    if ($LASTEXITCODE -ne 0) { throw "접속 키를 GitHub에 올리지 못했습니다." }
    Write-Host "      [등록 요청] 접속 키를 올렸습니다. 서브 PC가 1분 안에 등록합니다." -ForegroundColor Cyan
    return $true
}
