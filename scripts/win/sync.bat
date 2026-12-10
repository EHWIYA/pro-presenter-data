@echo off
rem Synchronize Media Assets with the church media hub and retry failures.
rem The hub is D:\EHWIYA\pro-presenter-media on HCC-SUB-PC (rclone remote pp-hub).
setlocal EnableExtensions EnableDelayedExpansion
if not defined PP_MEDIA_REMOTE set "PP_MEDIA_REMOTE=pp-hub"
set "REMOTE_NAME=%PP_MEDIA_REMOTE%"
set "LOCAL_PATH=%USERPROFILE%\Documents\pro-presenter\Media\Assets"
set "STATE_DIR=%USERPROFILE%\Documents\pro-presenter\.media-sync"
set "MARKER=%STATE_DIR%\hub-ready"
set "LOG=%STATE_DIR%\sync.log"
if not defined PP_SYNC_MAX_ATTEMPTS set "PP_SYNC_MAX_ATTEMPTS=3"
if not defined PP_SYNC_RETRY_DELAY set "PP_SYNC_RETRY_DELAY=5"
if not exist "%STATE_DIR%" mkdir "%STATE_DIR%"
if not exist "%LOCAL_PATH%" mkdir "%LOCAL_PATH%"
type nul > "%LOG%"
set "FIRST_RUN_ARGS="
if not exist "%MARKER%" set "FIRST_RUN_ARGS=--resync --resync-mode newer"
:sync_retry
set /a SYNC_ATTEMPT+=1
echo [Media] Sync attempt !SYNC_ATTEMPT! of %PP_SYNC_MAX_ATTEMPTS%
echo [Media] Local : Media\Assets
echo [Media] Remote: %REMOTE_NAME%:
if defined FIRST_RUN_ARGS echo [Media] First sync with this hub: merge both sides, keep newer files, delete nothing.
rclone bisync "%REMOTE_NAME%:" "%LOCAL_PATH%" !FIRST_RUN_ARGS! --resilient --recover --create-empty-src-dirs -v --log-file "%LOG%" --progress --stats 1s
set "SYNC_EXIT=!ERRORLEVEL!"
if !SYNC_EXIT! EQU 0 (
    echo done > "%MARKER%"
    echo [Media] Sync completed successfully.
    endlocal & exit /b 0
)
if !SYNC_ATTEMPT! GEQ %PP_SYNC_MAX_ATTEMPTS% (
    echo.
    echo [Media] Sync failed after !SYNC_ATTEMPT! attempts. Exit code: !SYNC_EXIT!
    echo [Media] Details: %LOG%
    endlocal & exit /b %SYNC_EXIT%
)
echo.
echo [Media] Attempt !SYNC_ATTEMPT! failed with exit code !SYNC_EXIT!.
echo [Media] Retrying in %PP_SYNC_RETRY_DELAY% seconds. You may leave this window open.
powershell.exe -NoProfile -Command "Start-Sleep -Seconds %PP_SYNC_RETRY_DELAY%"
goto sync_retry
