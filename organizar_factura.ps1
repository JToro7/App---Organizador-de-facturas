<#
.SYNOPSIS
    Organiza, valida, une y renombra los documentos PDF de un paquete de facturación
    siguiendo la estructura estándar de Clínica Maicao (modelo "muestra").

.PARAMETER Carpeta
    Ruta de la carpeta de la factura o lote a organizar.

.PARAMETER Nit
    NIT de la empresa (sin dígito de verificación). Por defecto: 839000356.

.PARAMETER Simular
    Solo analiza, clasifica y valida sin modificar, unir ni borrar archivos.

.PARAMETER Forzar
    Ejecuta la organización incluso si existen errores críticos de validación.

.PARAMETER ConservarOriginales
    Si se especifica, guarda el resultado en una subcarpeta "_organizado" sin borrar los originales.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Carpeta,

    [string]$Nit = "839000356",

    [string]$PerfilEps = "auto",

    [string]$TipoIngreso = "auto",

    [switch]$Simular,

    [switch]$Forzar,

    [switch]$ConservarOriginales
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$ScriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $ScriptRoot "core\organizador_core.ps1")

Initialize-OrganizadorTools -LibRoot (Join-Path $ScriptRoot "lib")

$discovery = Find-InvoiceFolders -RootPath $Carpeta

Write-Host ""
Write-Host "==============================================================" -ForegroundColor Cyan
Write-Host "  ORGANIZADOR DE PAQUETES DE FACTURACION" -ForegroundColor Cyan
Write-Host "  Ruta objetivo: $($discovery.RootPath)" -ForegroundColor Cyan
Write-Host "==============================================================" -ForegroundColor Cyan

if ($discovery.Folders.Count -eq 1) {
    Write-Host "  Modo detectado: Carpeta individual de factura." -ForegroundColor Cyan
} else {
    Write-Host "  Modo detectado: LOTE de $($discovery.Folders.Count) carpetas independientes de factura." -ForegroundColor Cyan
}

$RulesRoot = Join-Path $ScriptRoot "reglas"

$results = New-Object System.Collections.Generic.List[object]
$idx = 0
foreach ($wf in $discovery.Folders) {
    $idx++
    $label = "[$idx/$($discovery.Folders.Count)] $($wf.RelativePath)"
    $res = Invoke-ProcessInvoiceFolder `
        -FolderPath $wf.FolderPath `
        -DisplayLabel $label `
        -DefaultNit $Nit `
        -RulesRoot $RulesRoot `
        -EpsProfile $PerfilEps `
        -IngresoProfile $TipoIngreso `
        -SimularMode:$Simular `
        -ForzarMode:$Forzar `
        -KeepOriginals:$ConservarOriginales `
        -EmitConsole
    $results.Add($res)
}

$okCount   = @($results | Where-Object { $_.Status -in @("OK", "OK_ADVERTENCIAS", "SIMULACION_OK") }).Count
$warnCount = @($results | Where-Object { $_.Status -eq "OK_ADVERTENCIAS" }).Count
$skipCount = @($results | Where-Object { $_.Status -eq "OMITIDA" }).Count
$errList   = @($results | Where-Object { $_.Status -eq "ERROR" })

Write-Host ""
Write-Host "==============================================================" -ForegroundColor Cyan
Write-Host "  RESUMEN FINAL" -ForegroundColor Cyan
Write-Host "==============================================================" -ForegroundColor Cyan
Write-Host ("  Carpetas analizadas : {0}" -f $results.Count)
Write-Host ("  Exitosas            : {0}" -f $okCount) -ForegroundColor Green
if ($warnCount -gt 0) {
    Write-Host ("    (con advertencias): {0}" -f $warnCount) -ForegroundColor DarkYellow
}
if ($skipCount -gt 0) {
    Write-Host ("  Omitidas (ya listas): {0}" -f $skipCount) -ForegroundColor DarkGray
}
if ($errList.Count -gt 0) {
    Write-Host ("  Con errores críticos: {0} (NO fueron modificadas)" -f $errList.Count) -ForegroundColor Red
    foreach ($er in $errList) {
        Write-Host ("    - {0}" -f $er.Label) -ForegroundColor Red
        foreach ($msg in $er.Errores) {
            Write-Host ("        X $msg") -ForegroundColor Red
        }
    }
}
Write-Host "==============================================================" -ForegroundColor Cyan

exit $(if ($errList.Count -gt 0) { 2 } else { 0 })
