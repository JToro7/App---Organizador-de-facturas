[CmdletBinding()]
param(
    [switch]$Auto,
    [switch]$CheckOnly,
    [switch]$RelaunchUI,
    [switch]$LaunchUI,
    [switch]$Splash,
    [switch]$Force,
    [int]$WaitPid = 0,
    [string]$InitialFolder = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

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

#region Splash UI (WinForms + GDI+)
$script:SplashForm = $null
$script:SplashStatus = $null
$script:SplashBarFill = $null
$script:SplashBarWidth = 340

function Show-SplashScreen {
    if (-not $Splash) { return }
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()

    $form = New-Object System.Windows.Forms.Form
    $form.Text = "GabaFolio"
    $form.Size = New-Object System.Drawing.Size(440, 260)
    $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
    $form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $form.BackColor = [System.Drawing.Color]::FromArgb(248, 250, 252)
    $form.TopMost = $true
    $form.ShowInTaskbar = $true

    # Borde sutil y logo vectorial grande de GabaFolio (Propuesta 3)
    $form.Add_Paint({
        param($sender, $e)
        $g = $e.Graphics
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias

        $borderPen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(203, 213, 225), 1)
        $g.DrawRectangle($borderPen, 0, 0, $sender.Width - 1, $sender.Height - 1)
        $borderPen.Dispose()

        # Contenedor redondeado del logo (88x88 centrado arriba)
        $lx = 176; $ly = 28; $ls = 88; $r = 20
        $tilePath = New-Object System.Drawing.Drawing2D.GraphicsPath
        $tilePath.AddArc($lx, $ly, $r, $r, 180, 90)
        $tilePath.AddArc($lx + $ls - $r, $ly, $r, $r, 270, 90)
        $tilePath.AddArc($lx + $ls - $r, $ly + $ls - $r, $r, $r, 0, 90)
        $tilePath.AddArc($lx, $ly + $ls - $r, $r, $r, 90, 90)
        $tilePath.CloseFigure()

        $navyBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(15, 23, 42))
        $g.FillPath($navyBrush, $tilePath)
        $navyBrush.Dispose()
        $tilePath.Dispose()

        # Escala interna 64x64 -> 88x88 (factor 1.375)
        $scale = $ls / 64.0
        $g.TranslateTransform($lx, $ly)
        $g.ScaleTransform($scale, $scale)

        # Marco G blanco
        $whiteBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(248, 250, 252))
        $gPath = New-Object System.Drawing.Drawing2D.GraphicsPath
        $gPath.AddPolygon([System.Drawing.PointF[]]@(
            [System.Drawing.PointF]::new(46, 14),
            [System.Drawing.PointF]::new(16, 14),
            [System.Drawing.PointF]::new(12, 18),
            [System.Drawing.PointF]::new(12, 46),
            [System.Drawing.PointF]::new(16, 50),
            [System.Drawing.PointF]::new(48, 50),
            [System.Drawing.PointF]::new(52, 46),
            [System.Drawing.PointF]::new(52, 30),
            [System.Drawing.PointF]::new(32, 30),
            [System.Drawing.PointF]::new(32, 37),
            [System.Drawing.PointF]::new(44, 37),
            [System.Drawing.PointF]::new(44, 43),
            [System.Drawing.PointF]::new(19, 43),
            [System.Drawing.PointF]::new(19, 21),
            [System.Drawing.PointF]::new(46, 21)
        ))
        $g.FillPath($whiteBrush, $gPath)
        $whiteBrush.Dispose()
        $gPath.Dispose()

        # Barras convergentes azul cobalto (proporciones finas Nivel 1)
        $blue1 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(96, 165, 250))
        $blue2 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(59, 130, 246))
        $g.FillRectangle($blue1, 24, 24.5, 16, 4.0)
        $g.FillRectangle($blue2, 24, 32.0, 8.5, 4.0)
        $blue1.Dispose()
        $blue2.Dispose()

        # Esquina doblada verde esmeralda
        $greenBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(16, 185, 129))
        $tri = [System.Drawing.PointF[]]@(
            [System.Drawing.PointF]::new(42, 14),
            [System.Drawing.PointF]::new(52, 24),
            [System.Drawing.PointF]::new(42, 24)
        )
        $g.FillPolygon($greenBrush, $tri)
        $greenBrush.Dispose()
        $g.ResetTransform()
    })

    $title = New-Object System.Windows.Forms.Label
    $title.Text = "GabaFolio"
    $title.Font = New-Object System.Drawing.Font("Segoe UI", 18, [System.Drawing.FontStyle]::Bold)
    $title.ForeColor = [System.Drawing.Color]::FromArgb(15, 23, 42)
    $title.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $title.Location = New-Object System.Drawing.Point(20, 126)
    $title.Size = New-Object System.Drawing.Size(400, 34)
    $form.Controls.Add($title)

    $subtitle = New-Object System.Windows.Forms.Label
    $subtitle.Text = "Clínica Maicao · Organizador de Facturación"
    $subtitle.Font = New-Object System.Drawing.Font("Segoe UI", 9.5)
    $subtitle.ForeColor = [System.Drawing.Color]::FromArgb(100, 116, 139)
    $subtitle.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $subtitle.Location = New-Object System.Drawing.Point(20, 160)
    $subtitle.Size = New-Object System.Drawing.Size(400, 20)
    $form.Controls.Add($subtitle)

    $status = New-Object System.Windows.Forms.Label
    $status.Text = "Iniciando GabaFolio..."
    $status.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $status.ForeColor = [System.Drawing.Color]::FromArgb(71, 85, 105)
    $status.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $status.Location = New-Object System.Drawing.Point(30, 196)
    $status.Size = New-Object System.Drawing.Size(380, 20)
    $form.Controls.Add($status)

    $barBg = New-Object System.Windows.Forms.Panel
    $barBg.Location = New-Object System.Drawing.Point(50, 222)
    $barBg.Size = New-Object System.Drawing.Size($script:SplashBarWidth, 6)
    $barBg.BackColor = [System.Drawing.Color]::FromArgb(226, 232, 240)
    $form.Controls.Add($barBg)

    $barFill = New-Object System.Windows.Forms.Panel
    $barFill.Location = New-Object System.Drawing.Point(0, 0)
    $barFill.Size = New-Object System.Drawing.Size(40, 6)
    $barFill.BackColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
    $barBg.Controls.Add($barFill)

    $script:SplashForm = $form
    $script:SplashStatus = $status
    $script:SplashBarFill = $barFill

    $form.Show()
    [System.Windows.Forms.Application]::DoEvents()
}

function Update-Splash {
    param(
        [string]$Text,
        [int]$Percent = -1
    )
    if (-not $script:SplashForm) { return }
    if ($Text) { $script:SplashStatus.Text = $Text }
    if ($Percent -ge 0) {
        $clamped = [Math]::Max(0, [Math]::Min(100, $Percent))
        $w = [int]([Math]::Round(($script:SplashBarWidth * $clamped) / 100.0))
        $script:SplashBarFill.Width = [Math]::Max(8, $w)
    }
    [System.Windows.Forms.Application]::DoEvents()
}

function Close-Splash {
    if ($script:SplashForm) {
        try {
            $script:SplashForm.Close()
            $script:SplashForm.Dispose()
        }
        catch {}
        $script:SplashForm = $null
    }
}
#endregion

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
        "User-Agent" = "GabaFolio-Updater"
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
        Update-Splash -Text "Cerrando instancia anterior..." -Percent 10
        Start-Sleep -Milliseconds 200
    }
}

function Download-FileWithProgress {
    param(
        [string]$Url,
        [string]$Destination
    )
    $wc = New-Object System.Net.WebClient
    $wc.Headers.Add("User-Agent", "GabaFolio-Updater")
    $script:DlDone = $false
    $script:DlError = $null
    $script:DlPct = 0

    $progressHandler = [System.Net.DownloadProgressChangedEventHandler]{
        param($s, $e)
        $script:DlPct = $e.ProgressPercentage
    }
    $completedHandler = [System.ComponentModel.AsyncCompletedEventHandler]{
        param($s, $e)
        if ($e.Error) { $script:DlError = $e.Error }
        $script:DlDone = $true
    }

    $wc.add_DownloadProgressChanged($progressHandler)
    $wc.add_DownloadFileCompleted($completedHandler)

    try {
        $wc.DownloadFileAsync([Uri]$Url, $Destination)
        while (-not $script:DlDone) {
            if ($Splash) {
                $barPct = 15 + [int]([Math]::Round($script:DlPct * 0.6))
                Update-Splash -Text "Descargando actualización ($($script:DlPct)%)..." -Percent $barPct
            }
            Start-Sleep -Milliseconds 60
        }
        if ($script:DlError) { throw $script:DlError }
    }
    finally {
        $wc.remove_DownloadProgressChanged($progressHandler)
        $wc.remove_DownloadFileCompleted($completedHandler)
        $wc.Dispose()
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

function Start-MainUI {
    $uiServer = Join-Path $ScriptRoot "ui_server.ps1"
    if (-not (Test-Path $uiServer)) { return }
    $argList = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-WindowStyle", "Hidden", "-STA", "-File", $uiServer)
    if (-not [string]::IsNullOrWhiteSpace($InitialFolder)) {
        $argList += @("-InitialFolder", $InitialFolder)
    }
    Start-Process -FilePath "powershell.exe" -ArgumentList $argList -WorkingDirectory $ScriptRoot | Out-Null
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

try {
    Show-SplashScreen

    if ($Auto -and $IsGitRepo -and (-not $Force)) {
        Update-Splash -Text "Iniciando GabaFolio..." -Percent 100
        if ($LaunchUI) {
            Start-MainUI
            Start-Sleep -Milliseconds 700
        }
        Close-Splash
        exit 0
    }

    Update-Splash -Text "Buscando actualizaciones..." -Percent 12

    $remote = $null
    try {
        $remote = Get-RemoteCommitInfo
    }
    catch {
        if ($Auto) {
            Update-Splash -Text "Iniciando GabaFolio..." -Percent 100
            if ($LaunchUI) {
                Start-MainUI
                Start-Sleep -Milliseconds 600
            }
            Close-Splash
            exit 0
        }
        Close-Splash
        Write-Error "No se pudo consultar GitHub para buscar actualizaciones: $($_.Exception.Message)"
        exit 1
    }

    $localState = Get-LocalState
    $currentSha = if ($localState -and $localState.sha) { [string]$localState.sha } else { "" }

    if ((-not $Force) -and $currentSha -and ($currentSha -eq $remote.sha)) {
        Update-Splash -Text "Aplicación actualizada. Iniciando..." -Percent 100
        if (-not $Auto -and -not $Splash) {
            Write-Host "La aplicación ya está actualizada (commit $($remote.sha.Substring(0, 7)))." -ForegroundColor Green
        }
        if ($LaunchUI -or $RelaunchUI) {
            Start-MainUI
            Start-Sleep -Milliseconds 600
        }
        Close-Splash
        exit 0
    }

    if ($WaitPid -gt 0) {
        Wait-ForProcessExit -TargetPid $WaitPid
    }

    $tempBase = Join-Path ([System.IO.Path]::GetTempPath()) ("gabafolio_upd_" + [Guid]::NewGuid().ToString("N").Substring(0, 8))
    $zipPath = "$tempBase.zip"

    try {
        if (-not $Auto -and -not $Splash) {
            Write-Host "Descargando actualización ($($remote.sha.Substring(0, 7)): $($remote.message))..." -ForegroundColor Cyan
        }

        New-Item -ItemType Directory -Path $tempBase -Force | Out-Null
        Download-FileWithProgress -Url $ZipUrl -Destination $zipPath

        Update-Splash -Text "Descomprimiendo actualización..." -Percent 80
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [System.IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $tempBase)

        $extractedRoot = Get-ChildItem -Path $tempBase -Directory | Select-Object -First 1
        if (-not $extractedRoot) {
            throw "El paquete descargado no contiene archivos válidos."
        }

        Update-Splash -Text "Instalando archivos..." -Percent 90
        Copy-UpdateTree -SourceRoot $extractedRoot.FullName -DestRoot $ScriptRoot
        Save-LocalState -Sha $remote.sha -Message $remote.message -Date $remote.date

        Update-Splash -Text "¡Actualizado! Abriendo GabaFolio..." -Percent 100
        if (-not $Auto -and -not $Splash) {
            Write-Host "Actualización aplicada correctamente." -ForegroundColor Green
        }
    }
    catch {
        if (-not $Auto) {
            Close-Splash
            Write-Error "Error al aplicar la actualización: $($_.Exception.Message)"
            exit 1
        }
    }
    finally {
        if (Test-Path $zipPath) { Remove-Item $zipPath -Force -ErrorAction SilentlyContinue }
        if (Test-Path $tempBase) { Remove-Item $tempBase -Recurse -Force -ErrorAction SilentlyContinue }
    }

    if ($LaunchUI -or $RelaunchUI) {
        Start-MainUI
        Start-Sleep -Milliseconds 700
    }
}
finally {
    Close-Splash
}
