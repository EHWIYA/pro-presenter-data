# 교회 서브 PC 미디어 저장소 연결을 확인하고 미디어 양방향 동기화를 실행한다.
function Test-MediaHubReady {
    param([int]$MaxAttempts = 6, [int]$RetryDelaySeconds = 5)
    Write-Host "      [확인] 미디어 저장소(교회 서브 PC) 연결을 확인합니다." -ForegroundColor Cyan
    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        $check = Invoke-RcloneQuiet -Arguments @("lsf", "pp-hub:", "--max-depth", "1")
        if ($check.ExitCode -eq 0) {
            Write-Host "      [준비 완료] 미디어 저장소에 연결되었습니다." -ForegroundColor Green
            return $true
        }
        if ($attempt -lt $MaxAttempts) {
            Write-Host "      [대기] ${RetryDelaySeconds}초 후 재시도합니다. ($attempt/$MaxAttempts)" `
                -ForegroundColor Yellow
            Start-Sleep -Seconds $RetryDelaySeconds
        }
    }
    return $false
}

function Invoke-MediaSync {
    $published = $false
    try { $published = [bool](Initialize-MediaHubClient | Select-Object -Last 1) }
    catch { Add-SyncWarning "미디어 저장소 연결 준비 실패: $($_.Exception.Message)" }
    $attempts = if ($published) { 36 } else { 6 }
    if (-not (Test-MediaHubReady -MaxAttempts $attempts)) {
        $script:MediaResult = "건너뜀"
        Add-SyncWarning ("미디어 저장소(교회 서브 PC)에 연결하지 못해 미디어 동기화를 건너뛰었습니다. " +
            "서브 PC가 켜져 있는지 확인하세요.")
        return
    }
    Invoke-Checked "미디어 동기화(교회 서브 PC)" {
        & (Join-Path $RepoRoot "scripts\sync.bat")
    }
    $script:MediaResult = "정상 완료"
}
