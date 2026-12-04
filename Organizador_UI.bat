@echo off
chcp 65001 >nul
setlocal

set "SCRIPT_DIR=%~dp0"
set "TARGET=%~1"

if exist "%SCRIPT_DIR%actualizar.ps1" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%SCRIPT_DIR%actualizar.ps1" -Auto >nul 2>&1
)

if "%TARGET%"=="" (
    start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File "%SCRIPT_DIR%ui_server.ps1"
) else (
    set "TARGET=%TARGET:"=%"
    start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File "%SCRIPT_DIR%ui_server.ps1" -InitialFolder "%TARGET%"
)
