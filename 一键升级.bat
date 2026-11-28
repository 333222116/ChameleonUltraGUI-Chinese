@echo off
rem Chameleon mobile one-click updater
setlocal
set "PSEXE=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%PSEXE%" set "PSEXE=powershell"
"%PSEXE%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0update.ps1" %*
set "RC=%ERRORLEVEL%"
echo.
if "%RC%"=="0" echo [OK] APK is in the out folder. Install it over the old one.
if "%RC%"=="2" echo [CONFLICT] Send the new conflict-*.txt file to the AI.
if "%RC%"=="3" echo [TEST FAILED] Send the files in the logs folder to the AI.
if "%RC%"=="4" echo [BUILD FAILED] Send the build log in the logs folder to the AI.
if "%RC%"=="5" echo [DOWNLOAD FAILED] Network issue. Please retry later.
echo.
if "%~1"=="" pause
