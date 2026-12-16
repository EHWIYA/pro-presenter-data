# One-time setup on a Windows PC running ProPresenter 22.
# Creates the Python environment and registers the watcher task (runs at logon).
$ErrorActionPreference = 'Stop'
$state = Join-Path $env:LOCALAPPDATA 'pp22-sync'
New-Item -ItemType Directory -Force $state | Out-Null
$venv = Join-Path $state 'venv'
if (-not (Test-Path (Join-Path $venv 'Scripts\python.exe'))) {
    $base = (Get-Command python -ErrorAction Stop).Source
    & $base -m venv $venv
}
& (Join-Path $venv 'Scripts\python.exe') -m pip install -q --disable-pip-version-check loro
$cfg = Join-Path $state 'config.json'
if (-not (Test-Path $cfg)) { '{ "push": false }' | Set-Content $cfg -Encoding UTF8 }

$watch = Join-Path $PSScriptRoot 'pp22-watch.ps1'
$action = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument "--headless powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$watch`""
$trigger = New-ScheduledTaskTrigger -AtLogOn -User "$env:COMPUTERNAME\$env:USERNAME"
$principal = New-ScheduledTaskPrincipal -UserId "$env:COMPUTERNAME\$env:USERNAME" -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName 'PP22-Sync' -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description 'ProPresenter 22 -> GitHub 동기화 감시' -Force | Out-Null
"설정 완료: 작업 PP22-Sync, 설정 파일 $cfg"
