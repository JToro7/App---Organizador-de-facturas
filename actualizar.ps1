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
    $form.Size = New-Object System.Drawing.Size(440, 270)
    $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
    $form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $form.BackColor = [System.Drawing.Color]::FromArgb(255, 255, 255)
    $form.TopMost = $true
    $form.ShowInTaskbar = $true

    # Logo vectorial exacto de Propuesta 3 (3 capas hexagonales convergentes + esquina esmeralda sobre fondo blanco)
    $form.Add_Paint({
        param($sender, $e)
        $g = $e.Graphics
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias

        $borderPen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(226, 232, 240), 1)
        $g.DrawRectangle($borderPen, 0, 0, $sender.Width - 1, $sender.Height - 1)
        $borderPen.Dispose()

        # Área del logo: 96x96 centrado arriba (x=172, y=22), espacio de coordenadas 0..64 (escala 1.5)
        $g.TranslateTransform(172, 22)
        $g.ScaleTransform(1.5, 1.5)

        # Capa 1 (Exterior): Azul marino oscuro (#0F172A) - G hexagonal con barra horizontal superior derecha
        $navyBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(15, 23, 42))
        $layer1 = New-Object System.Drawing.Drawing2D.GraphicsPath
        $layer1.AddPolygon([System.Drawing.PointF[]]@(
            [System.Drawing.PointF]::new(11, 22),
            [System.Drawing.PointF]::new(17.5, 18.2),
            [System.Drawing.PointF]::new(17.5, 21.5),
            [System.Drawing.PointF]::new(16, 22.4),
            [System.Drawing.PointF]::new(16, 40.5),
            [System.Drawing.PointF]::new(32, 49.8),
            [System.Drawing.PointF]::new(48, 40.5),
            [System.Drawing.PointF]::new(48, 36.2),
            [System.Drawing.PointF]::new(36.5, 36.2),
            [System.Drawing.PointF]::new(31.5, 31.5),
            [System.Drawing.PointF]::new(53, 31.5),
            [System.Drawing.PointF]::new(53, 43.4),
            [System.Drawing.PointF]::new(32, 55.6),
            [System.Drawing.PointF]::new(11, 43.4)
        ))
        $g.FillPath($navyBrush, $layer1)
        $navyBrush.Dispose()
        $layer1.Dispose()

        # Capa 2 (Intermedia): Azul cobalto medio (#1D4ED8)
        $cobaltMid = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(29, 78, 216))
        $layer2 = New-Object System.Drawing.Drawing2D.GraphicsPath
        $layer2.AddPolygon([System.Drawing.PointF[]]@(
            [System.Drawing.PointF]::new(18.5, 14.5),
            [System.Drawing.PointF]::new(22.5, 14.5),
            [System.Drawing.PointF]::new(22.5, 37.2),
            [System.Drawing.PointF]::new(32, 42.8),
            [System.Drawing.PointF]::new(41.5, 37.2),
            [System.Drawing.PointF]::new(41.5, 36.8),
            [System.Drawing.PointF]::new(36, 36.8),
            [System.Drawing.PointF]::new(45.5, 36.8),
            [System.Drawing.PointF]::new(45.5, 39.6),
            [System.Drawing.PointF]::new(32, 47.4),
            [System.Drawing.PointF]::new(18.5, 39.6)
        ))
        $g.FillPath($cobaltMid, $layer2)
        $cobaltMid.Dispose()
        $layer2.Dispose()

        # Capa 3 (Interior): Azul cobalto brillante (#2563EB) - hoja superior
        $cobaltBright = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(37, 99, 235))
        $layer3 = New-Object System.Drawing.Drawing2D.GraphicsPath
        $layer3.AddPolygon([System.Drawing.PointF[]]@(
            [System.Drawing.PointF]::new(24, 9.5),
            [System.Drawing.PointF]::new(36.5, 9.5),
            [System.Drawing.PointF]::new(36.5, 13.5),
            [System.Drawing.PointF]::new(28, 13.5),
            [System.Drawing.PointF]::new(28, 34),
            [System.Drawing.PointF]::new(32, 36.4),
            [System.Drawing.PointF]::new(36.5, 33.8),
            [System.Drawing.PointF]::new(42, 33.8),
            [System.Drawing.PointF]::new(32, 40.5),
            [System.Drawing.PointF]::new(24, 35.8)
        ))
        $g.FillPath($cobaltBright, $layer3)
        $layer3.Dispose()

        # Segmento vertical derecho de la hoja interior debajo del pliegue
        $g.FillRectangle($cobaltBright, 39.5, 19.5, 3.8, 10.0)
        $cobaltBright.Dispose()

        # Esquina doblada verde esmeralda (#10B981)
        $greenBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(16, 185, 129))
        $tri = [System.Drawing.PointF[]]@(
            [System.Drawing.PointF]::new(37.5, 9.5),
            [System.Drawing.PointF]::new(45, 17.5),
            [System.Drawing.PointF]::new(37.5, 17.5)
        )
        $g.FillPolygon($greenBrush, $tri)
        $greenBrush.Dispose()

        $g.ResetTransform()
    })

    $title = New-Object System.Windows.Forms.Label
    $title.Text = "GabaFolio"
    $title.Font = New-Object System.Drawing.Font("Segoe UI", 19, [System.Drawing.FontStyle]::Bold)
    $title.ForeColor = [System.Drawing.Color]::FromArgb(15, 23, 42)
    $title.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $title.Location = New-Object System.Drawing.Point(20, 126)
    $title.Size = New-Object System.Drawing.Size(400, 36)
    $form.Controls.Add($title)

    $subtitle = New-Object System.Windows.Forms.Label
    $subtitle.Text = "Clínica Maicao · Organizador de Facturación"
    $subtitle.Font = New-Object System.Drawing.Font("Segoe UI", 9.5)
    $subtitle.ForeColor = [System.Drawing.Color]::FromArgb(100, 116, 139)
    $subtitle.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $subtitle.Location = New-Object System.Drawing.Point(20, 162)
    $subtitle.Size = New-Object System.Drawing.Size(400, 20)
    $form.Controls.Add($subtitle)

    $status = New-Object System.Windows.Forms.Label
    $status.Text = "Iniciando GabaFolio..."
    $status.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $status.ForeColor = [System.Drawing.Color]::FromArgb(71, 85, 105)
    $status.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $status.Location = New-Object System.Drawing.Point(30, 200)
    $status.Size = New-Object System.Drawing.Size(380, 20)
    $form.Controls.Add($status)

    $barBg = New-Object System.Windows.Forms.Panel
    $barBg.Location = New-Object System.Drawing.Point(50, 226)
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

function Write-UpdateErrorLog {
    param([string]$Message)
    try {
        $logPath = Join-Path ([System.IO.Path]::GetTempPath()) "gabafolio_update_error.log"
        $stamp = [DateTime]::Now.ToString("yyyy-MM-dd HH:mm:ss")
        [System.IO.File]::AppendAllText($logPath, "[$stamp] $Message`r`n", [System.Text.Encoding]::UTF8)
    }
    catch {}
}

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
    $resp = Invoke-RestMethod -Uri $ApiCommitUrl -Headers $headers -TimeoutSec 5 -UseBasicParsing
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
    $req = [System.Net.HttpWebRequest]::Create($Url)
    $req.UserAgent = "GabaFolio-Updater"
    $req.Timeout = 30000
    $req.ReadWriteTimeout = 30000
    $req.AllowAutoRedirect = $true

    $resp = $req.GetResponse()
    $totalBytes = $resp.ContentLength
    $inStream = $resp.GetResponseStream()
    $outStream = [System.IO.File]::Create($Destination)

    try {
        $buffer = New-Object byte[] 65536
        [long]$downloaded = 0
        $lastUiTick = [DateTime]::UtcNow

        while ($true) {
            $read = $inStream.Read($buffer, 0, $buffer.Length)
            if ($read -le 0) { break }
            $outStream.Write($buffer, 0, $read)
            $downloaded += $read

            if ($Splash -and (([DateTime]::UtcNow - $lastUiTick).TotalMilliseconds -ge 80)) {
                $mb = [Math]::Round($downloaded / 1MB, 1)
                if ($totalBytes -gt 0) {
                    $pct = [int]([Math]::Min(100, [Math]::Round(($downloaded * 100.0) / $totalBytes)))
                    $barPct = 15 + [int]([Math]::Round($pct * 0.6))
                    Update-Splash -Text "Descargando actualización ($pct% · $mb MB)..." -Percent $barPct
                }
                else {
                    # GitHub zipballs suelen omitir Content-Length: estimar sobre ~14.6 MB
                    $estPct = [int]([Math]::Min(95, [Math]::Round(($downloaded * 100.0) / 15300000.0)))
                    $barPct = 15 + [int]([Math]::Round($estPct * 0.6))
                    Update-Splash -Text "Descargando actualización ($mb MB)..." -Percent $barPct
                }
                $lastUiTick = [DateTime]::UtcNow
            }
        }
    }
    finally {
        $outStream.Close()
        $outStream.Dispose()
        $inStream.Close()
        $resp.Close()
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
    $argList = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-WindowStyle", "Hidden", "-STA", "-File", "`"$uiServer`"")
    if (-not [string]::IsNullOrWhiteSpace($InitialFolder)) {
        $argList += @("-InitialFolder", "`"$InitialFolder`"")
    }
    Start-Process -FilePath "powershell.exe" -ArgumentList $argList -WorkingDirectory $ScriptRoot -WindowStyle Hidden | Out-Null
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
            Start-Sleep -Milliseconds 600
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
        Write-UpdateErrorLog -Message "Error consultando GitHub: $($_.Exception.Message)"
        if ($Auto) {
            Update-Splash -Text "Iniciando GabaFolio..." -Percent 100
            if ($LaunchUI) {
                Start-MainUI
                Start-Sleep -Milliseconds 500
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
        Write-UpdateErrorLog -Message "Error aplicando actualización: $($_.Exception.Message)"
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
        Start-Sleep -Milliseconds 600
    }
}
finally {
    Close-Splash
}
