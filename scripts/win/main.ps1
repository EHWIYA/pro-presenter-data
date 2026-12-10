# Windows 자동 동기화의 전체 실행 순서만 조정한다.
param([ValidateSet("Startup", "Session")][string]$Mode = "Session", [switch]$WaitForKey)
$ErrorActionPreference = "Stop"
$OutputEncoding = [Console]::OutputEncoding = [Text.UTF8Encoding]::new()
foreach ($part in @("state", "console", "ui", "run", "cloud", "hub", "git", "finish")) {
    . (Join-Path $PSScriptRoot "$part.ps1")
}
Initialize-SyncState -RunMode $Mode -PauseOnFinish:$WaitForKey
try {
    try { Disable-ConsoleQuickEdit } catch {}
    Write-SyncBanner
    $script:HasMutex = $Mutex.WaitOne([TimeSpan]::FromMinutes(30))
    if (-not $HasMutex) { throw "다른 동기화 작업이 30분 넘게 진행 중입니다." }
    if (Get-Process -Name "ProPresenter" -ErrorAction SilentlyContinue) {
        throw "ProPresenter가 실행 중입니다. 완전히 종료하세요."
    }
    Set-Location $RepoRoot
    if ($Mode -eq "Startup") {
        try {
            Invoke-Checked "자동 동기화 작업 복구" {
                & (Join-Path $RepoRoot "scripts\win\tasks.ps1") -StartWatcher
            }
        } catch { Add-SyncWarning "예약 작업 복구 실패. 자료 동기화는 계속합니다. $($_.Exception.Message)" }
    }
    try {
        Initialize-GitAssets
        Invoke-GitRemote
        $script:GitResult = "정상 완료"
    } catch { $script:GitResult = "실패"; Add-SyncError $_.Exception.Message }
    # 방금 받은 최신 미디어 스크립트를 다시 불러와 같은 실행에서 적용
    foreach ($part in @("cloud", "hub")) { . (Join-Path $PSScriptRoot "$part.ps1") }
    try {
        Invoke-MediaSync
    } catch { $script:MediaResult = "실패"; Add-SyncError $_.Exception.Message }
} catch {
    Add-SyncError $_.Exception.Message
} finally {
    Complete-Sync
}
# 경고만 있는 실행도 마지막 외부 명령의 실패 코드 대신 성공으로 종료
if (-not $Success) { exit 1 }
exit 0
