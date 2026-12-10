@echo off
rem Run the Windows media hub sync implementation.
call "%~dp0win\sync.bat" %*
exit /b %ERRORLEVEL%
