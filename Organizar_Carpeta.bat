@echo off
chcp 65001 >nul
setlocal

set "SCRIPT_DIR=%~dp0"
set "TARGET=%~1"

if "%TARGET%"=="" (
    echo ==============================================================
    echo   ORGANIZADOR DE PAQUETES DE FACTURACION - CLINICA MAICAO
    echo ==============================================================
    echo.
    echo Puedes arrastrar una carpeta sobre este archivo .bat,
    echo o escribir/pegar la ruta de la carpeta aqui abajo:
    echo.
    set /p "TARGET=Ruta de la carpeta a organizar: "
)

if "%TARGET%"=="" (
    echo No se ingreso ninguna carpeta. Saliendo...
    pause
    exit /b 1
)

rem Quitar comillas si el usuario las pego
set "TARGET=%TARGET:"=%"

if exist "%SCRIPT_DIR%actualizar.ps1" (
    powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%SCRIPT_DIR%actualizar.ps1" -Auto >nul 2>&1
)

powershell -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%organizar_factura.ps1" -Carpeta "%TARGET%"
echo.
pause
