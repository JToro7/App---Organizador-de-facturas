@echo off
chcp 65001 >nul
setlocal

set "SCRIPT_DIR=%~dp0"
set "TARGET=%~1"

if exist "%SCRIPT_DIR%actualizar.ps1" (
    if "%TARGET%"=="" (
        start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File "%SCRIPT_DIR%actualizar.ps1" -Auto -Splash -LaunchUI
    ) else (
        set "TARGET=%TARGET:"=%"
        start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File "%SCRIPT_DIR%actualizar.ps1" -Auto -Splash -LaunchUI -InitialFolder "%TARGET%"
    )
    exit /b 0
)

if "%TARGET%"=="" (
    start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File "%SCRIPT_DIR%ui_server.ps1"
) else (
    set "TARGET=%TARGET:"=%"
    start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File "%SCRIPT_DIR%ui_server.ps1" -InitialFolder "%TARGET%"
)
