@echo off
rem Chameleon mobile one-click updater (v2)
chcp 65001 >nul
setlocal EnableExtensions
title Chameleon Ultra GUI - Updater

set "ROOT=%~dp0"
set "PS1=%ROOT%update.ps1"
if not exist "%PS1%" (
  echo [ERROR] update.ps1 not found next to this .bat
  echo         Keep this .bat and update.ps1 in the same folder.
  if "%~1"=="" pause
  exit /b 4
)

rem Prefer PowerShell 7 (better UTF-8 / long path), fall back to Windows PowerShell 5.1
set "PSEXE=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
where pwsh.exe >nul 2>nul
if not errorlevel 1 set "PSEXE=pwsh.exe"
if not exist "%PSEXE%" set "PSEXE=powershell.exe"

"%PSEXE%" -NoProfile -ExecutionPolicy Bypass -File "%PS1%" %*
set "RC=%ERRORLEVEL%"
echo.
if "%RC%"=="0" echo [OK] Done. The APK is in the "out" folder - install it over the old one.
if "%RC%"=="2" echo [CONFLICT] Patches did not apply. Send the new conflict-*.txt to the AI.
if "%RC%"=="3" echo [TEST FAILED] Send logs\test-*.log to the AI.
if "%RC%"=="4" echo [BUILD FAILED] Send logs\build-*.log to the AI.
if "%RC%"=="5" echo [DOWNLOAD FAILED] Network/state issue. Retry later or run -Doctor.
if "%RC%"=="0" goto done
echo.
echo Diagnostics:  "%PS1%" -Doctor
:done
if "%~1"=="" pause
endlocal
