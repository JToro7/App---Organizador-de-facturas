[CmdletBinding()]
param(
    [string]$InitialFolder = "",
    [switch]$NoBrowser
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$ScriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$CorePath = Join-Path $ScriptRoot "core\organizador_core.ps1"
$LibRoot = Join-Path $ScriptRoot "lib"
$RulesRoot = Join-Path $ScriptRoot "reglas"
$UiDir = Join-Path $ScriptRoot "ui"
$UpdaterPath = Join-Path $ScriptRoot "actualizar.ps1"

function Show-FatalStartupError {
    param([string]$Message)
    $logPath = Join-Path ([System.IO.Path]::GetTempPath()) "organizador_ui_error.log"
    $stamp = [DateTime]::Now.ToString("yyyy-MM-dd HH:mm:ss")
    [System.IO.File]::AppendAllText($logPath, "[$stamp] $Message`r`n", [System.Text.Encoding]::UTF8)
    if (-not $NoBrowser) {
        try {
            Add-Type -AssemblyName System.Windows.Forms
            [System.Windows.Forms.MessageBox]::Show(
                "No se pudo iniciar la interfaz del Organizador:`n`n$Message`n`nDetalle guardado en: $logPath",
                "GabaFolio — Error",
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Error
            ) | Out-Null
        }
        catch {}
    }
}

try {
    . $CorePath
    Initialize-OrganizadorTools -LibRoot $LibRoot
}
catch {
    Show-FatalStartupError -Message $_.Exception.Message
    throw
}

function New-SessionToken {
    $bytes = New-Object byte[] 32
    $rng = [System.Security.Cryptography.RNGCryptoServiceProvider]::new()
    try {
        $rng.GetBytes($bytes)
    }
    finally {
        $rng.Dispose()
    }
    return ([System.BitConverter]::ToString($bytes) -replace '-', '').ToLowerInvariant()
}

function Get-FreeLoopbackPort {
    $tcp = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    try {
        $tcp.Start()
        return $tcp.LocalEndpoint.Port
    }
    finally {
        $tcp.Stop()
    }
}

function Write-HttpResponse {
    param(
        [System.Net.HttpListenerResponse]$Response,
        [int]$StatusCode,
        [string]$ContentType,
        [byte[]]$BodyBytes
    )
    $Response.StatusCode = $StatusCode
    $Response.ContentType = $ContentType
    $Response.Headers["Cache-Control"] = "no-store, no-cache, must-revalidate"
    $Response.Headers["X-Content-Type-Options"] = "nosniff"
    $Response.ContentLength64 = $BodyBytes.Length
    $Response.OutputStream.Write($BodyBytes, 0, $BodyBytes.Length)
    $Response.OutputStream.Close()
}

function Write-JsonResponse {
    param(
        [System.Net.HttpListenerResponse]$Response,
        [int]$StatusCode,
        $Data
    )
    $json = ConvertTo-Json -InputObject $Data -Depth 10 -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    Write-HttpResponse -Response $Response -StatusCode $StatusCode -ContentType "application/json; charset=utf-8" -BodyBytes $bytes
}

function Read-JsonBody {
    param([System.Net.HttpListenerRequest]$Request)
    if (-not $Request.HasEntityBody) { return @{} }
    $reader = [System.IO.StreamReader]::new($Request.InputStream, [System.Text.Encoding]::UTF8)
    try {
        $raw = $reader.ReadToEnd()
    }
    finally {
        $reader.Dispose()
    }
    if ([string]::IsNullOrWhiteSpace($raw)) { return @{} }
    return ($raw | ConvertFrom-Json)
}

function Show-NativeFolderDialog {
    param([string]$CurrentPath = "")

    $rs = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace()
    $rs.ApartmentState = [System.Threading.ApartmentState]::STA
    $rs.ThreadOptions = [System.Management.Automation.Runspaces.PSThreadOptions]::UseNewThread
    $rs.Open()

    $ps = [PowerShell]::Create()
    $ps.Runspace = $rs

    try {
        $dialogScript = {
            param([string]$SeedPath)
            Set-StrictMode -Version Latest
            $ErrorActionPreference = "Stop"

            Add-Type -AssemblyName System.Windows.Forms
            Add-Type -AssemblyName System.Drawing
            [System.Windows.Forms.Application]::EnableVisualStyles()

            $owner = New-Object System.Windows.Forms.Form
            $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
            try {
                $owner.TopMost = $true
                $owner.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
                $owner.Size = New-Object System.Drawing.Size(1, 1)
                $owner.Opacity = 0
                $owner.ShowInTaskbar = $false

                $dialog.Description = "Selecciona la carpeta de la factura o del lote a organizar"
                $dialog.ShowNewFolderButton = $false
                if (-not [string]::IsNullOrWhiteSpace($SeedPath) -and (Test-Path -LiteralPath $SeedPath -PathType Container)) {
                    $dialog.SelectedPath = $SeedPath
                }

                $owner.Show()
                $owner.Activate()
                $dr = $dialog.ShowDialog($owner)
                if ($dr -eq [System.Windows.Forms.DialogResult]::OK -and -not [string]::IsNullOrWhiteSpace($dialog.SelectedPath)) {
                    return [PSCustomObject]@{
                        canceled = $false
                        path     = [string]$dialog.SelectedPath
                    }
                }
                return [PSCustomObject]@{
                    canceled = $true
                    path     = ""
                }
            }
            finally {
                $dialog.Dispose()
                $owner.Close()
                $owner.Dispose()
            }
        }

        $null = $ps.AddScript($dialogScript).AddArgument($CurrentPath)
        $output = $ps.Invoke()
        if ($ps.HadErrors) {
            $errMsg = ($ps.Streams.Error | ForEach-Object { $_.ToString() }) -join "; "
            throw "Error en diálogo de carpeta: $errMsg"
        }
        $picked = $output | Select-Object -Last 1
        if (-not $picked) {
            return [PSCustomObject]@{ canceled = $true; path = "" }
        }
        return $picked
    }
    finally {
        $ps.Dispose()
        $rs.Close()
        $rs.Dispose()
    }
}

function Test-PathWithinAuthorizedRoot {
    param(
        [string]$CandidatePath,
        [string]$AuthorizedRoot
    )
    if ([string]::IsNullOrWhiteSpace($CandidatePath) -or [string]::IsNullOrWhiteSpace($AuthorizedRoot)) {
        return $false
    }
    try {
        $fullRoot = [System.IO.Path]::GetFullPath($AuthorizedRoot).TrimEnd('\')
        $fullTarget = [System.IO.Path]::GetFullPath($CandidatePath).TrimEnd('\')
        if ($fullTarget.Equals($fullRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
        $prefix = $fullRoot + "\"
        return $fullTarget.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)
    }
    catch {
        return $false
    }
}

function Start-BackgroundJob {
    param(
        [string]$RootFolder,
        [string[]]$TargetFolders,
        [string]$Mode,
        [string]$Nit,
        [bool]$KeepOriginals,
        [bool]$Forzar,
        [string]$EpsProfile = "auto",
        [string]$IngresoProfile = "auto"
    )

    $discovery = Find-InvoiceFolders -RootPath $RootFolder
    $selectedFolders = $discovery.Folders

    if ($TargetFolders -and $TargetFolders.Count -gt 0) {
        $targetSet = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($tf in $TargetFolders) {
            if (-not [string]::IsNullOrWhiteSpace($tf)) {
                [void]$targetSet.Add((Resolve-Path -LiteralPath $tf).ProviderPath)
            }
        }
        $selectedFolders = @($discovery.Folders | Where-Object { $targetSet.Contains($_.FolderPath) })
    }

    if ($selectedFolders.Count -eq 0) {
        throw "No hay carpetas seleccionadas válidas para procesar."
    }

    $jobId = [Guid]::NewGuid().ToString("N").Substring(0, 12)
    $jobState = [hashtable]::Synchronized(@{
            Id              = $jobId
            Mode            = $Mode
            RootPath        = $discovery.RootPath
            Status          = "Running"
            Total           = $selectedFolders.Count
            Completed       = 0
            CurrentFolder   = ""
            CurrentFile     = ""
            CurrentPhase    = "Iniciando"
            CancelRequested = $false
            Items           = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))
            Summary         = $null
            StartedAt       = [DateTime]::UtcNow.ToString("o")
            FinishedAt      = $null
            Error           = $null
        })

    $ps = [PowerShell]::Create()
    $rs = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace()
    $rs.ApartmentState = [System.Threading.ApartmentState]::MTA
    $rs.Open()
    $ps.Runspace = $rs

    $scriptBlock = {
        param(
            [string]$CoreScriptPath,
            [string]$LibPath,
            [string]$RulesPath,
            [hashtable]$State,
            [object[]]$Folders,
            [string]$JobMode,
            [string]$DefaultNit,
            [bool]$KeepOrig,
            [bool]$ForceErrors,
            [string]$EpsProf,
            [string]$IngProf
        )

        Set-StrictMode -Version Latest
        $ErrorActionPreference = "Stop"

        try {
            . $CoreScriptPath
            Initialize-OrganizadorTools -LibRoot $LibPath

            $isSim = ($JobMode -eq "simular")
            $idx = 0
            $total = $Folders.Count

            foreach ($wf in $Folders) {
                if ($State.CancelRequested) {
                    $State.Status = "Cancelled"
                    break
                }

                $idx++
                $label = "[$idx/$total] $($wf.RelativePath)"

                [System.Threading.Monitor]::Enter($State.SyncRoot)
                try {
                    $State.CurrentFolder = $wf.RelativePath
                    $State.CurrentPhase = "Analizando"
                    $State.CurrentFile = ""
                }
                finally {
                    [System.Threading.Monitor]::Exit($State.SyncRoot)
                }

                $progressCb = {
                    param([string]$phase, [string]$fileName)
                    [System.Threading.Monitor]::Enter($State.SyncRoot)
                    try {
                        $State.CurrentPhase = $phase
                        $State.CurrentFile = $fileName
                    }
                    finally {
                        [System.Threading.Monitor]::Exit($State.SyncRoot)
                    }
                }

                $cancelCb = {
                    return [bool]$State.CancelRequested
                }

                $res = Invoke-ProcessInvoiceFolder `
                    -FolderPath $wf.FolderPath `
                    -DisplayLabel $label `
                    -DefaultNit $DefaultNit `
                    -RulesRoot $RulesPath `
                    -EpsProfile $EpsProf `
                    -IngresoProfile $IngProf `
                    -SimularMode:$isSim `
                    -ForzarMode:$ForceErrors `
                    -KeepOriginals:$KeepOrig `
                    -ProgressCallback $progressCb `
                    -CancelCheck $cancelCb

                $res | Add-Member -NotePropertyName "RelativePath" -NotePropertyValue $wf.RelativePath -Force

                [System.Threading.Monitor]::Enter($State.SyncRoot)
                try {
                    [void]$State.Items.Add($res)
                    $State.Completed = $State.Items.Count
                }
                finally {
                    [System.Threading.Monitor]::Exit($State.SyncRoot)
                }

                if ($res.Status -eq "CANCELADA" -or $State.CancelRequested) {
                    $State.Status = "Cancelled"
                    break
                }
            }

            [System.Threading.Monitor]::Enter($State.SyncRoot)
            try {
                $itemsArr = @($State.Items.ToArray())
                $okCount = @($itemsArr | Where-Object { $_.Status -in @("OK", "OK_ADVERTENCIAS", "SIMULACION_OK") }).Count
                $warnCount = @($itemsArr | Where-Object { $_.Status -eq "OK_ADVERTENCIAS" -or ($_.Status -eq "SIMULACION_OK" -and @($_.Advertencias).Count -gt 0) }).Count
                $skipCount = @($itemsArr | Where-Object { $_.Status -eq "OMITIDA" }).Count
                $errCount = @($itemsArr | Where-Object { $_.Status -eq "ERROR" }).Count

                $State.Summary = [PSCustomObject]@{
                    Total        = $itemsArr.Count
                    Listas       = $okCount
                    Advertencias = $warnCount
                    Omitidas     = $skipCount
                    Errores      = $errCount
                }
                if ($State.Status -eq "Running") {
                    $State.Status = "Completed"
                }
                $State.CurrentPhase = "Finalizado"
                $State.CurrentFile = ""
                $State.FinishedAt = [DateTime]::UtcNow.ToString("o")
            }
            finally {
                [System.Threading.Monitor]::Exit($State.SyncRoot)
            }
        }
        catch {
            [System.Threading.Monitor]::Enter($State.SyncRoot)
            try {
                $State.Status = "Failed"
                $State.Error = $_.Exception.Message
                $State.FinishedAt = [DateTime]::UtcNow.ToString("o")
            }
            finally {
                [System.Threading.Monitor]::Exit($State.SyncRoot)
            }
        }
    }

    $null = $ps.AddScript($scriptBlock).
    AddArgument($CorePath).
    AddArgument($LibRoot).
    AddArgument($RulesRoot).
    AddArgument($jobState).
    AddArgument($selectedFolders).
    AddArgument($Mode).
    AddArgument($Nit).
    AddArgument($KeepOriginals).
    AddArgument($Forzar).
    AddArgument($EpsProfile).
    AddArgument($IngresoProfile)

    $asyncResult = $ps.BeginInvoke()

    return [PSCustomObject]@{
        JobId       = $jobId
        State       = $jobState
        PowerShell  = $ps
        Runspace    = $rs
        AsyncResult = $asyncResult
    }
}

function Get-JobSnapshot {
    param([hashtable]$State)
    [System.Threading.Monitor]::Enter($State.SyncRoot)
    try {
        return [PSCustomObject]@{
            id              = $State.Id
            mode            = $State.Mode
            rootPath        = $State.RootPath
            status          = $State.Status
            total           = $State.Total
            completed       = $State.Completed
            currentFolder   = $State.CurrentFolder
            currentFile     = $State.CurrentFile
            currentPhase    = $State.CurrentPhase
            cancelRequested = $State.CancelRequested
            items           = @($State.Items.ToArray())
            summary         = $State.Summary
            startedAt       = $State.StartedAt
            finishedAt      = $State.FinishedAt
            error           = $State.Error
        }
    }
    finally {
        [System.Threading.Monitor]::Exit($State.SyncRoot)
    }
}

function Start-EdgeAppWindow {
    param([string]$Url)

    $candidates = @(
        "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe",
        "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe",
        "$env:LOCALAPPDATA\Microsoft\Edge\Application\msedge.exe"
    )
    $edgeExe = $candidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1

    if ($edgeExe) {
        Start-Process -FilePath $edgeExe -ArgumentList @("--app=$Url", "--window-size=1380,860") | Out-Null
    }
    else {
        Start-Process -FilePath $Url | Out-Null
    }
}

try {
    $SessionToken = New-SessionToken
    $Port = Get-FreeLoopbackPort
    $BaseUrl = "http://127.0.0.1:$Port/"

    $script:AuthorizedRoot = ""
    if (-not [string]::IsNullOrWhiteSpace($InitialFolder)) {
        $trimmedInit = $InitialFolder.Trim().Trim('"')
        if (Test-Path -LiteralPath $trimmedInit -PathType Container) {
            $script:AuthorizedRoot = (Resolve-Path -LiteralPath $trimmedInit).ProviderPath
        }
    }

    $script:Jobs = @{}
    $script:ActiveJobId = $null
    $script:ShutdownRequested = $false
    $script:DisconnectUtc = $null
    $script:HasClientConnected = $false
    $script:StartedUtc = [DateTime]::UtcNow
    $script:LastHeartbeatUtc = [DateTime]::UtcNow

    $listener = [System.Net.HttpListener]::new()
    $listener.Prefixes.Add($BaseUrl)
    $listener.Start()

    if (-not $NoBrowser) {
        Start-EdgeAppWindow -Url $BaseUrl
    }
    else {
        Write-Output "READY $BaseUrl TOKEN=$SessionToken"
    }
}
catch {
    Show-FatalStartupError -Message $_.Exception.Message
    throw
}

try {
    $pendingContext = $listener.BeginGetContext($null, $null)

    while (-not $script:ShutdownRequested) {
        if ($pendingContext.AsyncWaitHandle.WaitOne(1000)) {
            $ctx = $null
            try {
                $ctx = $listener.EndGetContext($pendingContext)
            }
            catch {
                break
            }
            $pendingContext = $listener.BeginGetContext($null, $null)

            $req = $ctx.Request
            $res = $ctx.Response

            try {
                $hostHeader = $req.Headers["Host"]
                if (-not ($hostHeader -match '^(127\.0\.0\.1|localhost)(:\d+)?$')) {
                    Write-JsonResponse -Response $res -StatusCode 403 -Data @{ error = "Host no permitido." }
                    continue
                }

                $path = $req.Url.AbsolutePath

                if ($req.HttpMethod -eq "GET" -and $path -eq "/") {
                    $indexPath = Join-Path $UiDir "index.html"
                    $html = [System.IO.File]::ReadAllText($indexPath, [System.Text.Encoding]::UTF8)
                    $tokenJson = ConvertTo-Json -InputObject $SessionToken -Compress
                    $initJson = ConvertTo-Json -InputObject $script:AuthorizedRoot -Compress
                    $html = $html.Replace('"{{SESSION_TOKEN}}"', $tokenJson).Replace('"{{INITIAL_FOLDER}}"', $initJson)
                    $bytes = [System.Text.Encoding]::UTF8.GetBytes($html)
                    Write-HttpResponse -Response $res -StatusCode 200 -ContentType "text/html; charset=utf-8" -BodyBytes $bytes
                    continue
                }

                if ($req.HttpMethod -eq "GET" -and ($path -eq "/styles.css" -or $path -eq "/app.js" -or $path -eq "/rules_editor.js" -or $path -eq "/favicon.svg")) {
                    $fileName = $path.TrimStart('/')
                    $assetPath = Join-Path $UiDir $fileName
                    $mime = if ($fileName.EndsWith(".css")) { "text/css; charset=utf-8" } elseif ($fileName.EndsWith(".svg")) { "image/svg+xml; charset=utf-8" } else { "application/javascript; charset=utf-8" }
                    $bytes = [System.IO.File]::ReadAllBytes($assetPath)
                    Write-HttpResponse -Response $res -StatusCode 200 -ContentType $mime -BodyBytes $bytes
                    continue
                }

                if ($path.StartsWith("/api/")) {
                    $headerToken = $req.Headers["X-Session-Token"]
                    $queryToken = $req.QueryString["token"]
                    $validToken = ($headerToken -eq $SessionToken) -or ($path -eq "/api/shutdown" -and $queryToken -eq $SessionToken)
                    if (-not $validToken) {
                        Write-JsonResponse -Response $res -StatusCode 401 -Data @{ error = "Token de sesión inválido." }
                        continue
                    }

                    $script:HasClientConnected = $true
                    $script:LastHeartbeatUtc = [DateTime]::UtcNow
                    if ($path -ne "/api/shutdown") {
                        $script:DisconnectUtc = $null
                    }

                    if ($req.HttpMethod -eq "POST" -and $path -eq "/api/heartbeat") {
                        Write-JsonResponse -Response $res -StatusCode 200 -Data @{ ok = $true }
                        continue
                    }

                    if ($req.HttpMethod -eq "POST" -and $path -eq "/api/shutdown") {
                        $immediate = ($req.QueryString["immediate"] -eq "1")
                        if ($immediate) {
                            $script:ShutdownRequested = $true
                        }
                        elseif (-not $NoBrowser) {
                            $script:DisconnectUtc = [DateTime]::UtcNow
                        }
                        Write-JsonResponse -Response $res -StatusCode 200 -Data @{ ok = $true }
                        continue
                    }

                    if ($req.HttpMethod -eq "GET" -and $path -eq "/api/update/check") {
                        if (-not (Test-Path $UpdaterPath)) {
                            Write-JsonResponse -Response $res -StatusCode 200 -Data @{ ok = $false; hasUpdate = $false; error = "No se encontró actualizar.ps1" }
                            continue
                        }
                        try {
                            $rawOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $UpdaterPath -CheckOnly 2>$null
                            $jsonLine = ($rawOut | Select-Object -Last 1)
                            $parsed = $jsonLine | ConvertFrom-Json
                            Write-JsonResponse -Response $res -StatusCode 200 -Data $parsed
                        }
                        catch {
                            Write-JsonResponse -Response $res -StatusCode 200 -Data @{ ok = $false; offline = $true; hasUpdate = $false; error = $_.Exception.Message }
                        }
                        continue
                    }

                    if ($req.HttpMethod -eq "POST" -and $path -eq "/api/update/apply") {
                        if (-not (Test-Path $UpdaterPath)) {
                            Write-JsonResponse -Response $res -StatusCode 404 -Data @{ error = "No se encontró actualizar.ps1." }
                            continue
                        }
                        if (Test-Path (Join-Path $ScriptRoot ".git")) {
                            Write-JsonResponse -Response $res -StatusCode 400 -Data @{ error = "Este directorio es un repositorio Git local; actualiza con 'git pull'." }
                            continue
                        }
                        Start-Process -FilePath "powershell.exe" -ArgumentList @(
                            "-NoProfile", "-ExecutionPolicy", "Bypass", "-WindowStyle", "Hidden", "-STA",
                            "-File", "`"$UpdaterPath`"", "-WaitPid", "$PID", "-Splash", "-RelaunchUI"
                        ) -WorkingDirectory $ScriptRoot
                        $script:ShutdownRequested = $true
                        Write-JsonResponse -Response $res -StatusCode 200 -Data @{ ok = $true; restarting = $true }
                        continue
                    }

                    if ($req.HttpMethod -eq "GET" -and $path -eq "/api/rules") {
                        $catalog = Get-OrganizadorRuleCatalog -RulesRoot $RulesRoot
                        $meta = Get-OrganizadorRuleMetadata
                        Write-JsonResponse -Response $res -StatusCode 200 -Data @{
                            base     = $catalog.Base
                            eps      = @($catalog.EpsList)
                            ingresos = @($catalog.IngresoList)
                            metadata = $meta
                        }
                        continue
                    }

                    if ($req.HttpMethod -eq "POST" -and $path -eq "/api/rules/save") {
                        $body = Read-JsonBody -Request $req
                        $scope = if ($body.PSObject.Properties["scope"]) { [string]$body.scope } else { "" }
                        $rule = if ($body.PSObject.Properties["rule"]) { $body.rule } else { $null }
                        if (-not $rule) {
                            Write-JsonResponse -Response $res -StatusCode 400 -Data @{ error = "Faltan datos de la regla." }
                            continue
                        }
                        try {
                            $savedId = Save-OrganizadorRuleProfile -RulesRoot $RulesRoot -Scope $scope -RuleData $rule
                            $catalog = Get-OrganizadorRuleCatalog -RulesRoot $RulesRoot
                            $meta = Get-OrganizadorRuleMetadata
                            Write-JsonResponse -Response $res -StatusCode 200 -Data @{
                                ok    = $true
                                id    = $savedId
                                scope = $scope
                                rules = @{
                                    base     = $catalog.Base
                                    eps      = @($catalog.EpsList)
                                    ingresos = @($catalog.IngresoList)
                                    metadata = $meta
                                }
                            }
                        } catch {
                            Write-JsonResponse -Response $res -StatusCode 400 -Data @{ error = $_.Exception.Message }
                        }
                        continue
                    }

                    if ($req.HttpMethod -eq "POST" -and $path -eq "/api/rules/delete") {
                        $body = Read-JsonBody -Request $req
                        $scope = if ($body.PSObject.Properties["scope"]) { [string]$body.scope } else { "" }
                        $id = if ($body.PSObject.Properties["id"]) { [string]$body.id } else { "" }
                        try {
                            Remove-OrganizadorRuleProfile -RulesRoot $RulesRoot -Scope $scope -Id $id
                            $catalog = Get-OrganizadorRuleCatalog -RulesRoot $RulesRoot
                            $meta = Get-OrganizadorRuleMetadata
                            Write-JsonResponse -Response $res -StatusCode 200 -Data @{
                                ok    = $true
                                rules = @{
                                    base     = $catalog.Base
                                    eps      = @($catalog.EpsList)
                                    ingresos = @($catalog.IngresoList)
                                    metadata = $meta
                                }
                            }
                        } catch {
                            Write-JsonResponse -Response $res -StatusCode 400 -Data @{ error = $_.Exception.Message }
                        }
                        continue
                    }

                    if ($req.HttpMethod -eq "POST" -and $path -eq "/api/browse-folder") {
                        $body = Read-JsonBody -Request $req
                        $seed = if ($body.PSObject.Properties["currentPath"]) { [string]$body.currentPath } else { $script:AuthorizedRoot }
                        $picked = Show-NativeFolderDialog -CurrentPath $seed
                        if (-not $picked.canceled -and -not [string]::IsNullOrWhiteSpace($picked.path)) {
                            $script:AuthorizedRoot = (Resolve-Path -LiteralPath $picked.path).ProviderPath
                        }
                        Write-JsonResponse -Response $res -StatusCode 200 -Data $picked
                        continue
                    }

                    if ($req.HttpMethod -eq "POST" -and $path -eq "/api/scan") {
                        $body = Read-JsonBody -Request $req
                        $folder = if ($body.PSObject.Properties["folder"]) { [string]$body.folder } else { "" }
                        if ([string]::IsNullOrWhiteSpace($folder)) {
                            Write-JsonResponse -Response $res -StatusCode 400 -Data @{ error = "Debe indicar una ruta de carpeta." }
                            continue
                        }
                        $discovery = Find-InvoiceFolders -RootPath $folder
                        $script:AuthorizedRoot = $discovery.RootPath
                        Write-JsonResponse -Response $res -StatusCode 200 -Data @{
                            rootPath = $discovery.RootPath
                            mode     = $discovery.Mode
                            folders  = @($discovery.Folders)
                        }
                        continue
                    }

                    if ($req.HttpMethod -eq "POST" -and $path -eq "/api/jobs/run") {
                        if ($script:ActiveJobId -and $script:Jobs.ContainsKey($script:ActiveJobId)) {
                            $activeJob = $script:Jobs[$script:ActiveJobId]
                            if ($activeJob.State.Status -eq "Running") {
                                Write-JsonResponse -Response $res -StatusCode 409 -Data @{ error = "Ya hay una tarea en ejecución." }
                                continue
                            }
                        }

                        $body = Read-JsonBody -Request $req
                        $rootFolder = if ($body.PSObject.Properties["rootFolder"]) { [string]$body.rootFolder } else { "" }
                        $mode = if ($body.PSObject.Properties["mode"]) { [string]$body.mode } else { "simular" }
                        $nit = if ($body.PSObject.Properties["nit"] -and -not [string]::IsNullOrWhiteSpace($body.nit)) { [string]$body.nit } else { "839000356" }
                        $keepOrig = if ($body.PSObject.Properties["conservarOriginales"]) { [bool]$body.conservarOriginales } else { $false }
                        $forzar = if ($body.PSObject.Properties["forzar"]) { [bool]$body.forzar } else { $false }
                        $targets = if ($body.PSObject.Properties["targetFolders"] -and $body.targetFolders) { @($body.targetFolders) } else { @() }
                        $epsProfile = if ($body.PSObject.Properties["epsProfile"] -and -not [string]::IsNullOrWhiteSpace($body.epsProfile)) { [string]$body.epsProfile } else { "auto" }
                        $ingresoProfile = if ($body.PSObject.Properties["ingresoProfile"] -and -not [string]::IsNullOrWhiteSpace($body.ingresoProfile)) { [string]$body.ingresoProfile } else { "auto" }

                        if ($mode -notin @("simular", "organizar")) {
                            Write-JsonResponse -Response $res -StatusCode 400 -Data @{ error = "Modo no válido: $mode" }
                            continue
                        }

                        $resolvedCheck = Find-InvoiceFolders -RootPath $rootFolder
                        $script:AuthorizedRoot = $resolvedCheck.RootPath

                        $job = Start-BackgroundJob `
                            -RootFolder $resolvedCheck.RootPath `
                            -TargetFolders $targets `
                            -Mode $mode `
                            -Nit $nit `
                            -KeepOriginals $keepOrig `
                            -Forzar $forzar `
                            -EpsProfile $epsProfile `
                            -IngresoProfile $ingresoProfile

                        $script:Jobs[$job.JobId] = $job
                        $script:ActiveJobId = $job.JobId

                        Write-JsonResponse -Response $res -StatusCode 200 -Data @{ jobId = $job.JobId }
                        continue
                    }

                    if ($req.HttpMethod -eq "GET" -and $path -match '^/api/jobs/([a-fA-F0-9]+)$') {
                        $jid = $Matches[1]
                        if (-not $script:Jobs.ContainsKey($jid)) {
                            Write-JsonResponse -Response $res -StatusCode 404 -Data @{ error = "Trabajo no encontrado." }
                            continue
                        }
                        $job = $script:Jobs[$jid]
                        $snapshot = Get-JobSnapshot -State $job.State
                        Write-JsonResponse -Response $res -StatusCode 200 -Data $snapshot
                        continue
                    }

                    if ($req.HttpMethod -eq "POST" -and $path -match '^/api/jobs/([a-fA-F0-9]+)/cancel$') {
                        $jid = $Matches[1]
                        if (-not $script:Jobs.ContainsKey($jid)) {
                            Write-JsonResponse -Response $res -StatusCode 404 -Data @{ error = "Trabajo no encontrado." }
                            continue
                        }
                        $script:Jobs[$jid].State.CancelRequested = $true
                        Write-JsonResponse -Response $res -StatusCode 200 -Data @{ ok = $true }
                        continue
                    }

                    if ($req.HttpMethod -eq "POST" -and $path -eq "/api/open-path") {
                        $body = Read-JsonBody -Request $req
                        $target = if ($body.PSObject.Properties["path"]) { [string]$body.path } else { "" }
                        $kind = if ($body.PSObject.Properties["kind"]) { [string]$body.kind } else { "folder" }

                        if (-not (Test-PathWithinAuthorizedRoot -CandidatePath $target -AuthorizedRoot $script:AuthorizedRoot)) {
                            Write-JsonResponse -Response $res -StatusCode 403 -Data @{ error = "Ruta fuera de la carpeta autorizada." }
                            continue
                        }

                        if ($kind -eq "folder") {
                            if (-not (Test-Path -LiteralPath $target -PathType Container)) {
                                Write-JsonResponse -Response $res -StatusCode 404 -Data @{ error = "La carpeta no existe." }
                                continue
                            }
                            Start-Process -FilePath "explorer.exe" -ArgumentList @($target) | Out-Null
                        }
                        elseif ($kind -eq "pdf") {
                            if (-not ($target -match '\.pdf$') -or -not (Test-Path -LiteralPath $target -PathType Leaf)) {
                                Write-JsonResponse -Response $res -StatusCode 404 -Data @{ error = "El archivo PDF no existe." }
                                continue
                            }
                            Start-Process -FilePath $target | Out-Null
                        }
                        else {
                            Write-JsonResponse -Response $res -StatusCode 400 -Data @{ error = "Tipo de apertura inválido." }
                            continue
                        }

                        Write-JsonResponse -Response $res -StatusCode 200 -Data @{ ok = $true }
                        continue
                    }

                    Write-JsonResponse -Response $res -StatusCode 404 -Data @{ error = "Endpoint no encontrado." }
                    continue
                }

                Write-JsonResponse -Response $res -StatusCode 404 -Data @{ error = "Recurso no encontrado." }
            }
            catch {
                try {
                    Write-JsonResponse -Response $res -StatusCode 500 -Data @{ error = $_.Exception.Message }
                }
                catch {
                    # Response stream already closed
                }
            }
        }
        else {
            # Limpiar runspaces terminados
            foreach ($k in @($script:Jobs.Keys)) {
                $j = $script:Jobs[$k]
                if ($j.PowerShell -and $j.AsyncResult.IsCompleted) {
                    try { $j.PowerShell.EndInvoke($j.AsyncResult) } catch {}
                    $j.PowerShell.Dispose()
                    $j.Runspace.Close()
                    $j.Runspace.Dispose()
                    $j.PowerShell = $null
                    $j.Runspace = $null
                }
            }

            if (-not $NoBrowser) {
                $now = [DateTime]::UtcNow
                if ($script:DisconnectUtc -and ($now - $script:DisconnectUtc).TotalSeconds -gt 4) {
                    $script:ShutdownRequested = $true
                }
                elseif (-not $script:HasClientConnected) {
                    if (($now - $script:StartedUtc).TotalSeconds -gt 90) {
                        $script:ShutdownRequested = $true
                    }
                }
                elseif (($now - $script:LastHeartbeatUtc).TotalSeconds -gt 30) {
                    $script:ShutdownRequested = $true
                }
            }
        }
    }
}
finally {
    foreach ($k in @($script:Jobs.Keys)) {
        $j = $script:Jobs[$k]
        if ($j.State.Status -eq "Running") {
            $j.State.CancelRequested = $true
        }
        if ($j.PowerShell) {
            try { $j.PowerShell.Stop() } catch {}
            try { $j.PowerShell.Dispose() } catch {}
        }
        if ($j.Runspace) {
            try { $j.Runspace.Close() } catch {}
            try { $j.Runspace.Dispose() } catch {}
        }
    }
    if ($listener.IsListening) {
        $listener.Stop()
    }
    $listener.Close()
}
