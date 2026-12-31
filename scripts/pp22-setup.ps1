# One-time setup on a Windows PC running ProPresenter 22.
# Creates the sync-only Python environment and registers the watcher task (runs at logon).
$ErrorActionPreference = 'Stop'
$state = Join-Path $env:LOCALAPPDATA 'pp22-sync'
New-Item -ItemType Directory -Force $state | Out-Null
# Sync-only Python (never the PC's shared Python; see pp22-python.ps1).
. (Join-Path $PSScriptRoot 'pp22-python.ps1')
if (-not (Ensure-SyncPython $state -Force)) { throw "동기화용 파이썬을 준비하지 못했습니다 ($script:SyncPyProblem)" }
$cfg = Join-Path $state 'config.json'
if (-not (Test-Path $cfg)) { '{ "push": false, "pull": false }' | Set-Content $cfg -Encoding UTF8 }

$watch = Join-Path $PSScriptRoot 'pp22-watch.ps1'
$action = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument "--headless powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$watch`""
$trigger = New-ScheduledTaskTrigger -AtLogOn -User "$env:COMPUTERNAME\$env:USERNAME"
$principal = New-ScheduledTaskPrincipal -UserId "$env:COMPUTERNAME\$env:USERNAME" -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName 'PP22-Sync' -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description 'ProPresenter 22 -> GitHub 동기화 감시' -Force | Out-Null
"설정 완료: 작업 PP22-Sync, 설정 파일 $cfg"
