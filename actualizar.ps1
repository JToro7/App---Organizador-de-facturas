[CmdletBinding()]
param(
    [switch]$Auto,
    [switch]$CheckOnly,
    [switch]$RelaunchUI,
    [switch]$Force,
    [int]$WaitPid = 0
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$RepoOwner = "JToro7"
$RepoName = "App---Organizador-de-facturas"
$Branch = "main"
$ApiCommitUrl = "https://api.github.com/repos/$RepoOwner/$RepoName/commits/$Branch"
$ZipUrl = "https://github.com/$RepoOwner/$RepoName/archive/refs/heads/$Branch.zip"

$ScriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$StatePath = Join-Path $ScriptRoot ".update_state.json"
$IsGitRepo = Test-Path (Join-Path $ScriptRoot ".git")

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
}
catch {}

function Get-LocalState {
    if (Test-Path $StatePath) {
        try {
            return (Get-Content -Raw -Encoding UTF8 $StatePath | ConvertFrom-Json)
        }
        catch {}
    }
    return $null
}

function Get-LocalGitSha {
    if (-not $IsGitRepo) { return "" }
    try {
        $sha = & git -C $ScriptRoot rev-parse HEAD 2>$null
        if ($LASTEXITCODE -eq 0 -and $sha) {
            return ($sha.Trim())
        }
    }
    catch {}
    return ""
}

function Get-RemoteCommitInfo {
    $headers = @{
        "User-Agent" = "OrganizadorFacturas-Updater"
        "Accept"     = "application/vnd.github.v3+json"
    }
    $resp = Invoke-RestMethod -Uri $ApiCommitUrl -Headers $headers -TimeoutSec 4 -UseBasicParsing
    return [pscustomobject]@{
        sha     = [string]$resp.sha
        message = [string](($resp.commit.message -split "`r?`n")[0])
        date    = [string]$resp.commit.author.date
    }
}

function Save-LocalState {
    param(
        [string]$Sha,
        [string]$Message,
        [string]$Date
    )
    $obj = [ordered]@{
        sha       = $Sha
        message   = $Message
        date      = $Date
        updatedAt = [DateTime]::UtcNow.ToString("o")
    }
    $json = $obj | ConvertTo-Json -Depth 4
    [System.IO.File]::WriteAllText($StatePath, $json, [System.Text.Encoding]::UTF8)
}

function Wait-ForProcessExit {
    param([int]$TargetPid)
    if ($TargetPid -le 0) { return }
    $deadline = [DateTime]::UtcNow.AddSeconds(15)
    while ([DateTime]::UtcNow -lt $deadline) {
        $proc = Get-Process -Id $TargetPid -ErrorAction SilentlyContinue
        if (-not $proc) { break }
        Start-Sleep -Milliseconds 250
    }
}

function Copy-UpdateTree {
    param(
        [string]$SourceRoot,
        [string]$DestRoot
    )

    $skipNames = @(".git", ".agents", ".vscode", ".idea", "_organizado", ".update_state.json")
    $items = Get-ChildItem -Path $SourceRoot -Force

    foreach ($item in $items) {
        if ($skipNames -contains $item.Name) { continue }
        $targetPath = Join-Path $DestRoot $item.Name

        if ($item.PSIsContainer) {
            if (-not (Test-Path $targetPath)) {
                New-Item -ItemType Directory -Path $targetPath -Force | Out-Null
            }
            Copy-UpdateTree -SourceRoot $item.FullName -DestRoot $targetPath
        }
        else {
            # Evitar reescribir DLLs/EXEs idénticos en lib\ si tienen el mismo tamaño
            $isBinaryLib = $targetPath -match '\\lib\\'
            if ($isBinaryLib -and (Test-Path $targetPath)) {
                $existing = Get-Item $targetPath
                if ($existing.Length -eq $item.Length) {
                    continue
                }
            }
            Copy-Item -Path $item.FullName -Destination $targetPath -Force
        }
    }
}

# Modo solo verificación (usado por UI o diagnóstico)
if ($CheckOnly) {
    $localState = Get-LocalState
    $currentSha = if ($IsGitRepo) { Get-LocalGitSha } elseif ($localState -and $localState.sha) { [string]$localState.sha } else { "" }

    try {
        $remote = Get-RemoteCommitInfo
        $hasUpdate = [string]::IsNullOrWhiteSpace($currentSha) -or ($currentSha -ne $remote.sha)
        $result = [ordered]@{
            ok            = $true
            offline       = $false
            isGitRepo     = $IsGitRepo
            hasUpdate     = $hasUpdate
            currentSha    = $currentSha
            latestSha     = $remote.sha
            latestMessage = $remote.message
            latestDate    = $remote.date
        }
        Write-Output ($result | ConvertTo-Json -Depth 4 -Compress)
        exit 0
    }
    catch {
        $result = [ordered]@{
            ok         = $false
            offline    = $true
            isGitRepo  = $IsGitRepo
            hasUpdate  = $false
            currentSha = $currentSha
            error      = $_.Exception.Message
        }
        Write-Output ($result | ConvertTo-Json -Depth 4 -Compress)
        exit 0
    }
}

# En modo -Auto al arrancar, no sobrescribir un repositorio Git de desarrollo
if ($Auto -and $IsGitRepo -and (-not $Force)) {
    exit 0
}

try {
    $remote = Get-RemoteCommitInfo
}
catch {
    if ($Auto) { exit 0 }
    Write-Error "No se pudo consultar GitHub para buscar actualizaciones: $($_.Exception.Message)"
    exit 1
}

$localState = Get-LocalState
$currentSha = if ($localState -and $localState.sha) { [string]$localState.sha } else { "" }

if ((-not $Force) -and $currentSha -and ($currentSha -eq $remote.sha)) {
    if (-not $Auto) {
        Write-Host "La aplicación ya está actualizada (commit $($remote.sha.Substring(0, 7)))." -ForegroundColor Green
    }
    exit 0
}

if ($WaitPid -gt 0) {
    Wait-ForProcessExit -TargetPid $WaitPid
}

$tempBase = Join-Path ([System.IO.Path]::GetTempPath()) ("organizador_upd_" + [Guid]::NewGuid().ToString("N").Substring(0, 8))
$zipPath = "$tempBase.zip"

try {
    if (-not $Auto) {
        Write-Host "Descargando actualización ($($remote.sha.Substring(0, 7)): $($remote.message))..." -ForegroundColor Cyan
    }

    New-Item -ItemType Directory -Path $tempBase -Force | Out-Null
    Invoke-WebRequest -Uri $ZipUrl -OutFile $zipPath -TimeoutSec 45 -UseBasicParsing

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $tempBase)

    $extractedRoot = Get-ChildItem -Path $tempBase -Directory | Select-Object -First 1
    if (-not $extractedRoot) {
        throw "El paquete descargado no contiene archivos válidos."
    }

    Copy-UpdateTree -SourceRoot $extractedRoot.FullName -DestRoot $ScriptRoot
    Save-LocalState -Sha $remote.sha -Message $remote.message -Date $remote.date

    if (-not $Auto) {
        Write-Host "Actualización aplicada correctamente." -ForegroundColor Green
    }
}
catch {
    if (-not $Auto) {
        Write-Error "Error al aplicar la actualización: $($_.Exception.Message)"
        exit 1
    }
}
finally {
    if (Test-Path $zipPath) { Remove-Item $zipPath -Force -ErrorAction SilentlyContinue }
    if (Test-Path $tempBase) { Remove-Item $tempBase -Recurse -Force -ErrorAction SilentlyContinue }
}

if ($RelaunchUI) {
    $uiBat = Join-Path $ScriptRoot "Organizador_UI.bat"
    if (Test-Path $uiBat) {
        Start-Process -FilePath $uiBat -WorkingDirectory $ScriptRoot
    }
}
