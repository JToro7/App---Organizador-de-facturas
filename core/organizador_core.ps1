Set-StrictMode -Version Latest

$script:CoreDir = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $script:CoreDir "reglas_engine.ps1")

$script:QpdfExe = $null
$script:ToolsInitialized = $false
$script:OcrInitialized = $false
$script:OcrEngine = $null
$script:AsTaskGeneric = $null
$script:AsTaskAction = $null

function Initialize-OrganizadorTools {
    param(
        [Parameter(Mandatory = $true)]
        [string]$LibRoot
    )

    $resolvedLib = (Resolve-Path -LiteralPath $LibRoot -ErrorAction Stop).ProviderPath
    $pdfPigDir = Join-Path $resolvedLib "pdfpig"
    $qpdfExe = Join-Path $resolvedLib "qpdf\qpdf.exe"

    if (-not (Test-Path -LiteralPath $qpdfExe -PathType Leaf)) {
        throw "No se encontró qpdf.exe en: $qpdfExe"
    }
    if (-not (Test-Path -LiteralPath $pdfPigDir -PathType Container)) {
        throw "No se encontró la librería PdfPig en: $pdfPigDir"
    }

    $script:QpdfExe = $qpdfExe

    $loadedNames = @([AppDomain]::CurrentDomain.GetAssemblies() | ForEach-Object { $_.GetName().Name })
    Get-ChildItem -LiteralPath $pdfPigDir -Filter "*.dll" |
    Sort-Object { if ($_.Name -eq "UglyToad.PdfPig.dll") { 1 } else { 0 } } |
    ForEach-Object {
        $asmName = [System.IO.Path]::GetFileNameWithoutExtension($_.Name)
        if ($loadedNames -notcontains $asmName) {
            [System.Reflection.Assembly]::LoadFrom($_.FullName) | Out-Null
        }
    }

    $script:ToolsInitialized = $true
}

function Initialize-WindowsOcr {
    if ($script:OcrInitialized) { return }
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $script:AsTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
            $_.Name -eq "AsTask" -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq "IAsyncOperation``1"
        })[0]
    $script:AsTaskAction = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
            $_.Name -eq "AsTask" -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq "IAsyncAction"
        })[0]

    [Windows.Data.Pdf.PdfDocument, Windows.Data.Pdf, ContentType = WindowsRuntime] | Out-Null
    [Windows.Data.Pdf.PdfPageRenderOptions, Windows.Data.Pdf, ContentType = WindowsRuntime] | Out-Null
    [Windows.Storage.Streams.InMemoryRandomAccessStream, Windows.Storage.Streams, ContentType = WindowsRuntime] | Out-Null
    [Windows.Storage.Streams.DataWriter, Windows.Storage.Streams, ContentType = WindowsRuntime] | Out-Null
    [Windows.Graphics.Imaging.BitmapDecoder, Windows.Graphics.Imaging, ContentType = WindowsRuntime] | Out-Null
    [Windows.Graphics.Imaging.SoftwareBitmap, Windows.Graphics.Imaging, ContentType = WindowsRuntime] | Out-Null
    [Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime] | Out-Null
    [Windows.Media.Ocr.OcrResult, Windows.Foundation, ContentType = WindowsRuntime] | Out-Null
    [Windows.Globalization.Language, Windows.Globalization, ContentType = WindowsRuntime] | Out-Null

    $langs = [Windows.Media.Ocr.OcrEngine]::AvailableRecognizerLanguages
    $esLang = $langs | Where-Object { $_.LanguageTag -like "es*" } | Select-Object -First 1
    if ($esLang) {
        $script:OcrEngine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($esLang)
    }
    else {
        $script:OcrEngine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
    }
    $script:OcrInitialized = $true
}

function Invoke-WinRtAsync($WinRtTask, $ResultType) {
    $asTask = $script:AsTaskGeneric.MakeGenericMethod($ResultType)
    $netTask = $asTask.Invoke($null, @($WinRtTask))
    $netTask.Wait(-1) | Out-Null
    return $netTask.Result
}

function Invoke-WinRtAction($WinRtTask) {
    $netTask = $script:AsTaskAction.Invoke($null, @($WinRtTask))
    $netTask.Wait(-1) | Out-Null
}

function Get-PdfOcrText {
    param([string]$PdfPath)
    Initialize-WindowsOcr
    if (-not $script:OcrEngine) { return "" }

    $bytes = [System.IO.File]::ReadAllBytes($PdfPath)
    $pdfStream = [Windows.Storage.Streams.InMemoryRandomAccessStream]::new()
    $dw = [Windows.Storage.Streams.DataWriter]::new($pdfStream.GetOutputStreamAt(0))
    $dw.WriteBytes($bytes)
    $null = Invoke-WinRtAsync ($dw.StoreAsync()) ([uint32])
    $null = Invoke-WinRtAsync ($dw.FlushAsync()) ([bool])

    $pdfDoc = Invoke-WinRtAsync ([Windows.Data.Pdf.PdfDocument]::LoadFromStreamAsync($pdfStream)) ([Windows.Data.Pdf.PdfDocument])
    $sb = New-Object System.Text.StringBuilder
    for ($i = 0; $i -lt $pdfDoc.PageCount; $i++) {
        $page = $pdfDoc.GetPage([uint32]$i)
        $opts = [Windows.Data.Pdf.PdfPageRenderOptions]::new()
        $opts.DestinationWidth = [uint32]([Math]::Min(2400, $page.Size.Width * 2))
        $imgStream = [Windows.Storage.Streams.InMemoryRandomAccessStream]::new()
        Invoke-WinRtAction ($page.RenderToStreamAsync($imgStream, $opts))
        $decoder = Invoke-WinRtAsync ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($imgStream)) ([Windows.Graphics.Imaging.BitmapDecoder])
        $bitmap = Invoke-WinRtAsync ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
        $res = Invoke-WinRtAsync ($script:OcrEngine.RecognizeAsync($bitmap)) ([Windows.Media.Ocr.OcrResult])
        [void]$sb.AppendLine($res.Text)
        $bitmap.Dispose()
        $imgStream.Dispose()
        $page.Dispose()
    }
    $dw.Dispose()
    $pdfStream.Dispose()
    return $sb.ToString()
}

function Get-PdfPageCount {
    param([string]$PdfPath)
    $doc = [UglyToad.PdfPig.PdfDocument]::Open($PdfPath)
    try {
        return $doc.NumberOfPages
    }
    finally {
        $doc.Dispose()
    }
}

function Get-PdfInfo {
    param([string]$PdfPath)
    $fullText = ""
    $pageTexts = New-Object System.Collections.Generic.List[string]
    $extractFailed = $false

    $doc = [UglyToad.PdfPig.PdfDocument]::Open($PdfPath)
    try {
        $pageCount = $doc.NumberOfPages
        try {
            foreach ($p in $doc.GetPages()) {
                $pt = [UglyToad.PdfPig.DocumentLayoutAnalysis.TextExtractor.ContentOrderTextExtractor]::GetText($p)
                $pageTexts.Add($pt)
            }
            $fullText = $pageTexts -join "`n"
        }
        catch {
            $extractFailed = $true
        }
    }
    finally {
        $doc.Dispose()
    }

    $usedOcr = $false
    $cleanLen = ($fullText -replace '\s+', '').Length
    if ($extractFailed -or $cleanLen -lt 40) {
        $fullText = Get-PdfOcrText -PdfPath $PdfPath
        $usedOcr = $true
        $pageTexts = New-Object System.Collections.Generic.List[string]
        $pageTexts.Add($fullText)
    }

    return [PSCustomObject]@{
        Path      = $PdfPath
        Name      = Split-Path -Leaf $PdfPath
        Pages     = $pageCount
        Text      = $fullText
        PageTexts = $pageTexts
        UsedOcr   = $usedOcr
    }
}

function Normalize-Text {
    param([string]$s)
    if ([string]::IsNullOrEmpty($s)) { return "" }
    $formD = $s.Normalize([System.Text.NormalizationForm]::FormD)
    $sb = New-Object System.Text.StringBuilder
    foreach ($ch in $formD.ToCharArray()) {
        if ([System.Globalization.CharUnicodeInfo]::GetUnicodeCategory($ch) -ne [System.Globalization.UnicodeCategory]::NonSpacingMark) {
            [void]$sb.Append($ch)
        }
    }
    return $sb.ToString().Normalize([System.Text.NormalizationForm]::FormC).ToUpperInvariant()
}

function Merge-PdfFiles {
    param(
        [string[]]$InputFiles,
        [string]$OutputFile
    )
    if (-not $script:QpdfExe) {
        throw "Herramientas no inicializadas. Llama a Initialize-OrganizadorTools primero."
    }

    $argsList = New-Object System.Collections.Generic.List[string]
    $argsList.Add("--empty")
    $argsList.Add("--pages")
    foreach ($f in $InputFiles) {
        $argsList.Add($f)
    }
    $argsList.Add("--")
    $argsList.Add($OutputFile)

    $prevErrPref = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    $output = & $script:QpdfExe @argsList 2>&1
    $exitCode = $LASTEXITCODE
    $ErrorActionPreference = $prevErrPref

    # qpdf devuelve 0 (éxito) o 3 (éxito con advertencias menores de estructura PDF)
    if ($exitCode -ne 0 -and $exitCode -ne 3) {
        throw "Error al unir PDFs hacia '$OutputFile' (código $exitCode): $($output -join ' ')"
    }
}

function Extract-ValidatorData {
    param($PdfInfo)
    $txt = $PdfInfo.Text
    $norm = Normalize-Text $txt

    $pacDoc = $null
    if ($norm -match 'NUMERO\s+DOCUMENTO\s*:\s*([0-9]{5,15})') {
        $pacDoc = $Matches[1]
    }

    $authTable = @{}
    $authMatches = [regex]::Matches($norm, '(?s)\b([0-9]{7,12})\s+(?:NORMAL|URGENCIA|PRIORITARIA|INTEGRAL)\s+\d{2}/\d{2}/\d{4}\s+\d{2}/\d{2}/\d{4}\s+(APROBADA|ANULADA|VENCIDA|PENDIENTE|UTILIZADA)\b(.*?)(?=\b[0-9]{7,12}\s+(?:NORMAL|URGENCIA|PRIORITARIA|INTEGRAL)|NUMERO\s+DE\s+AUTORIZACION|$)')
    foreach ($m in $authMatches) {
        $authNum = $m.Groups[1].Value
        $estado = $m.Groups[2].Value
        $block = $m.Groups[3].Value
        $cupsListAuth = New-Object System.Collections.Generic.List[string]
        $descListAuth = New-Object System.Collections.Generic.List[string]

        $svcBlock = $block
        if ($block -match '(?s)MOSTRAR\s*(.*)$') {
            $svcBlock = $Matches[1]
        }

        foreach ($cm in [regex]::Matches($svcBlock, '(?m)(?:^|\s)([0-9]{6})(?:[A-Z]{1,4})?[ \t]+([A-Z][A-Z0-9 \t\-\[\]\(\)/,\.]{3,})')) {
            $c = $cm.Groups[1].Value
            $d = ($cm.Groups[2].Value -replace '\s+', ' ').Trim()
            if (-not $cupsListAuth.Contains($c)) {
                $cupsListAuth.Add($c)
                $descListAuth.Add($d)
            }
        }

        $authTable[$authNum] = [PSCustomObject]@{
            Autorizacion = $authNum
            Estado       = $estado
            Cups         = if ($cupsListAuth.Count -gt 0) { $cupsListAuth[0] } else { $null }
            CupsList     = $cupsListAuth.ToArray()
            Descripcion  = ($descListAuth -join "; ")
        }
    }

    $selectedAuth = $null
    if ($norm -match 'NUMERO\s+DE\s+AUTORIZACION\s+SELECCIONADA\s*:\s*([0-9]{7,12})') {
        $selectedAuth = $Matches[1]
    }
    else {
        $doc = [UglyToad.PdfPig.PdfDocument]::Open($PdfInfo.Path)
        try {
            foreach ($pg in $doc.GetPages()) {
                $words = @($pg.GetWords())
                $labelWord = $words | Where-Object { (Normalize-Text $_.Text) -match 'SELECCIONADA' } | Select-Object -First 1
                if ($labelWord) {
                    $ly = $labelWord.BoundingBox.Bottom
                    $lx = $labelWord.BoundingBox.Right
                    $candidates = @($words | Where-Object {
                            $_.Text -match '^[0-9]{7,12}$' -and
                            [Math]::Abs($_.BoundingBox.Bottom - $ly) -lt 25 -and
                            $_.BoundingBox.Left -gt ($lx - 10)
                        } | Sort-Object { [Math]::Abs($_.BoundingBox.Bottom - $ly) + ($_.BoundingBox.Left - $lx) * 0.1 })
                    if ($candidates.Count -gt 0) {
                        $selectedAuth = $candidates[0].Text
                        break
                    }
                }
            }
        }
        finally {
            $doc.Dispose()
        }

        if (-not $selectedAuth) {
            $tailNums = [regex]::Matches($norm, '(?:[1-9]\s+DE\s+[1-9][^\r\n]*\r?\n\s*)([0-9]{7,12})\b')
            if ($tailNums.Count -gt 0) {
                $selectedAuth = $tailNums[0].Groups[1].Value
            }
        }
    }

    $grupoServicio = $null
    if ($norm -match '\b(0[1-9]-[A-Z\s]+?)(?:\r?\n|0\s+SELECCION|$)') {
        $grupoServicio = $Matches[1].Trim()
    }

    return [PSCustomObject]@{
        PacienteDoc         = $pacDoc
        AutorizacionSel     = $selectedAuth
        TablaAutorizaciones = $authTable
        GrupoServicio       = $grupoServicio
    }
}

function Classify-PdfDocument {
    param($PdfInfo)
    $norm = Normalize-Text $PdfInfo.Text
    $nameNorm = Normalize-Text $PdfInfo.Name

    $type = "DESCONOCIDO"
    $admision = $null
    $pacDoc = $null
    $facturaCod = $null
    $nitFound = $null
    $cupsList = @()
    $authsHeader = @()
    $validatorData = $null
    $atencionNum = $null
    $estadoAdres = $null

    if ($norm -match 'FACTURA\s+ELECTRONICA\s+DE\s+VENTA' -and $norm -match 'ANEXO\s+A\s+FACTURA') {
        $type = "FEV_LISTO"
        if ($norm -match '\b(FEV[0-9]{4,12})\b') { $facturaCod = $Matches[1] }
        if ($norm -match 'NIT\s*:\s*([0-9]{7,12})') { $nitFound = $Matches[1] }
        elseif ($norm -match 'CLINICA\s+MAICAO\s+S\.?A\.?\s+([0-9]{7,12})') { $nitFound = $Matches[1] }
        if ($norm -match 'ADMISION\s+(?:NO|NRO)\.?\s*[:.]?\s*([0-9]{6,14})') { $admision = $Matches[1] }
        elseif ($norm -match 'COD\s*:\s*01\s*-\s*(?:SALUD|CE|URG|HOSP)\s*-\s*([0-9]{6,14})') { $admision = $Matches[1] }
        if ($norm -match 'ID\.?\s*AFILIADO\s*:\s*([0-9]{5,15})') { $pacDoc = $Matches[1] }
        elseif ($norm -match '\b(?:CC|TI|RC|CE|PA|PT|PE|AS|MS)\s+([0-9]{5,15})\b') { $pacDoc = $Matches[1] }
        if ($norm -match '\b(?:CC|TI|RC|CE|PA|PT|PE|AS|MS)\s+[0-9]{5,15}\s+([0-9]{6,12})\b') {
            $authsHeader = @($Matches[1])
        }
        elseif ($norm -match '(?s)AUTORIZ(?:ION|ACION)\s*:.*?(?:NOTAS\s*:)(.*?)(?:CODIGO\s+DESCRIPCION|AREA\s+FUNCIONAL)') {
            $patientBlock = $Matches[1]
            foreach ($am in [regex]::Matches($patientBlock, '(?m)^\s*([0-9]{7,12}(?:\s*[-,/]\s*[0-9]{7,12})*)\s*$')) {
                $nums = @([regex]::Matches($am.Groups[1].Value, '[0-9]{7,12}') | ForEach-Object { $_.Value })
                $validNums = @($nums | Where-Object { $_ -ne $nitFound -and $_ -ne $admision -and $_ -ne $pacDoc })
                if ($validNums.Count -gt 0) {
                    $authsHeader = $validNums
                    break
                }
            }
        }
        $cupsSet = New-Object System.Collections.Generic.List[string]
        foreach ($m in [regex]::Matches($norm, '(?:CIRUGIAS?\s*:\s*([0-9]{6})\b|20\d{2}-\d{2}-\d{2}\s+\d{4}\s+([0-9]{6})\b|\d{2}/\d{2}/20\d{2}\s+([0-9]{6})\b)')) {
            $c = if ($m.Groups[1].Success) { $m.Groups[1].Value } elseif ($m.Groups[2].Success) { $m.Groups[2].Value } else { $m.Groups[3].Value }
            if (-not $cupsSet.Contains($c)) { $cupsSet.Add($c) }
        }
        $cupsList = $cupsSet.ToArray()
    }
    elseif ($norm -match 'FOMAG|FIDUPREVISORA|FONDO\s+NACIONAL\s+DE\s+PRESTACIONES\s+SOCIALES\s+DEL\s+MAGISTERIO' -and $norm -match 'NUMERO\s+DE\s+ORDEN|GESTION\s+DE\s+RED|TRANSCRIPCION' -and $norm -notmatch 'CERTIFICACION') {
        $type = "AUTORIZACION_FOMAG"
        if ($norm -match '\b(?:CC|TI|RC|CE|PA|PT|PE|AS|MS)\s*[-:]?\s*([0-9]{5,15})\b') { $pacDoc = $Matches[1] }
        if ($norm -match 'NUMERO\s+DE\s+ORDEN\s*:\s*([0-9]{6,14})') { $authsHeader = @($Matches[1]) }
        $cupsSet = New-Object System.Collections.Generic.List[string]
        foreach ($m in [regex]::Matches($norm, '(?m)\b[0-9]{6,10}\s+([0-9]{6})\s+[A-Z]{3,}')) {
            $c = $m.Groups[1].Value
            if (-not $cupsSet.Contains($c)) { $cupsSet.Add($c) }
        }
        $cupsList = $cupsSet.ToArray()
    }
    elseif ($norm -match 'CERTIFICACION' -and $norm -match 'FOMAG|MAGISTERIO|FIDUPREVISORA') {
        $type = "CERTIFICADO_FOMAG"
        if ($norm -match '(?:CEDULA\s+CIUDADANIA|IDENTIFICADO\(A\)\s+CON[^\r\n0-9]{1,35})\s*(?:N[°O]?\s*)?([0-9]{5,15})') { $pacDoc = $Matches[1] }
        if ($norm -match 'ESTADO\s+(ACTIVO|INACTIVO|RETIRADO|SUSPENDIDO)') { $estadoAdres = $Matches[1] }
    }
    elseif ($nameNorm -match '^PDE_[0-9]+_FEV[0-9]+\.PDF$') {
        $type = "PDE_LISTO"
    }
    elseif ($norm -match 'FACTURA\s+ELECTRONICA\s+DE\s+VENTA' -and $norm -notmatch 'ANEXO\s+A\s+FACTURA') {
        $type = "FACTURA"
        if ($norm -match '\b(FEV[0-9]{4,12})\b') { $facturaCod = $Matches[1] }
        if ($norm -match 'NIT\s*:\s*([0-9]{7,12})') { $nitFound = $Matches[1] }
        elseif ($norm -match 'CLINICA\s+MAICAO\s+S\.?A\.?\s+([0-9]{7,12})') { $nitFound = $Matches[1] }
        if ($norm -match 'COD\s*:\s*01\s*-\s*(?:SALUD|CE|URG|HOSP)\s*-\s*([0-9]{6,14})') { $admision = $Matches[1] }
        elseif ($norm -match '(?:N[°O]?\s*ADMISION|ADMISION)\s*[:.]?\s*([0-9]{6,14})') { $admision = $Matches[1] }
        elseif ($norm -match '(?m)[A-Z]+\s+([0-9]{8,12})\s*$' ) { $admision = $Matches[1] }
        if ($norm -match '\b(?:CC|TI|RC|CE|PA|PT|PE|AS|MS)\s+([0-9]{5,15})\b') { $pacDoc = $Matches[1] }
        if ($norm -match '\b(?:CC|TI|RC|CE|PA|PT|PE|AS|MS)\s+[0-9]{5,15}\s+([0-9]{6,12})\b') {
            $authsHeader = @($Matches[1])
        }
        elseif ($norm -match '(?s)AUTORIZ(?:ION|ACION)\s*:.*?(?:NOTAS\s*:)(.*?)(?:CODIGO\s+DESCRIPCION|AREA\s+FUNCIONAL)') {
            $patientBlock = $Matches[1]
            foreach ($am in [regex]::Matches($patientBlock, '(?m)^\s*([0-9]{7,12}(?:\s*[-,/]\s*[0-9]{7,12})*)\s*$')) {
                $nums = @([regex]::Matches($am.Groups[1].Value, '[0-9]{7,12}') | ForEach-Object { $_.Value })
                $validNums = @($nums | Where-Object { $_ -ne $nitFound -and $_ -ne $admision -and $_ -ne $pacDoc })
                if ($validNums.Count -gt 0) {
                    $authsHeader = $validNums
                    break
                }
            }
        }
    }
    elseif ($norm -match 'ANEXO\s+A\s+FACTURA') {
        $type = "ANEXO"
        if ($norm -match 'ANEXO\s+A\s+FACTURA\s*:?\s*(FEV[0-9]{4,12})') { $facturaCod = $Matches[1] }
        if ($norm -match 'ADMISION\s+(?:NO|NRO)\.?\s*[:.]?\s*([0-9]{6,14})') { $admision = $Matches[1] }
        if ($norm -match 'ID\.?\s*AFILIADO\s*:\s*([0-9]{5,15})') { $pacDoc = $Matches[1] }
        $cupsSet = New-Object System.Collections.Generic.List[string]
        foreach ($m in [regex]::Matches($norm, '(?:CIRUGIAS?\s*:\s*([0-9]{6})\b|20\d{2}-\d{2}-\d{2}\s+\d{4}\s+([0-9]{6})\b|\d{2}/\d{2}/20\d{2}\s+([0-9]{6})\b)')) {
            $c = if ($m.Groups[1].Success) { $m.Groups[1].Value } elseif ($m.Groups[2].Success) { $m.Groups[2].Value } else { $m.Groups[3].Value }
            if (-not $cupsSet.Contains($c)) { $cupsSet.Add($c) }
        }
        $cupsList = $cupsSet.ToArray()
    }
    elseif ($norm -match 'COMPROBANTE\s+DE\s+PRESTACION\s+DE\s+SERVICIOS?|COMPROBANTE\s+DE\s+INGRESO' -or $nameNorm -match '^CRC(?:[_\-\s0-9]|\.PDF$)') {
        $type = "CRC"
        if ($norm -match 'ADMISION\s*[:.]?\s*([0-9]{6,14})') { $admision = $Matches[1] }
        elseif ($norm -match 'SOLICITUD\s+NO\.?\s*[:.]?\s*([0-9]{6,14})') { $admision = $Matches[1] }
        elseif ($norm -match '\*\s*([0-9]{6,14})\s*\*') { $admision = $Matches[1] }
        if ($norm -match '\b(?:CC|TI|RC|CE|PA|PT|PE|AS|MS)\s*[-:]?\s*([0-9]{5,15})\b') { $pacDoc = $Matches[1] }
    }
    elseif ($norm -match 'REGISTRO\s+DE\s+ANESTESIA|HOJA\s+DE\s+ANESTESIA|INFORME\s+DE\s+ANESTESIA|RECORD\s+ANESTESICO' -or $nameNorm -match '^RAN_') {
        $type = "RAN"
        if ($norm -match 'NO\.?\s*ADMISION\s*:\s*([0-9]{6,14})') { $admision = $Matches[1] }
        elseif ($norm -match 'ADMISION\s*[:.]?\s*([0-9]{6,14})') { $admision = $Matches[1] }
        if ($norm -match 'IDENTIFICACION\s*:\s*(?:CC|TI|RC|CE|PA|PT|PE|AS|MS)?\s*[-:]?\s*([0-9]{5,15})') { $pacDoc = $Matches[1] }
    }
    elseif ($nameNorm -match '^PDX(?:[_\-\s0-9]|\.PDF$)' -or $norm -match 'INGRESO\s+EN\s+APOYO\s+DX') {
        $type = "PDX"
        if ($norm -match 'NO\.?\s*(?:ADMISION\s*:\s*NO\.?\s*PRESTACION|PRESTACION|ADMISION)\s*:\s*([0-9]{6,14})') { $admision = $Matches[1] }
        if ($norm -match 'IDENTIFICACION\s*:\s*(?:CC|TI|RC|CE|PA|PT|PE|AS|MS)?\s*[-:]?\s*([0-9]{5,15})') { $pacDoc = $Matches[1] }
        if ($norm -match 'NO\.?\s*AUTORIZACION\s*:\s*([0-9]{6,12})') { $authsHeader = @($Matches[1]) }
        $cupsSet = New-Object System.Collections.Generic.List[string]
        foreach ($m in [regex]::Matches($norm, '(?m)(?:^|\s)([0-9]{6})\s*-\s*[A-Z]{3,}')) {
            if (-not $cupsSet.Contains($m.Groups[1].Value)) { $cupsSet.Add($m.Groups[1].Value) }
        }
        $cupsList = $cupsSet.ToArray()
    }
    elseif ($norm -match 'INFORME\s+DE\s+PROCEDIMIENTO|DESCRIPCION\s+QUIRURGICA' -or $nameNorm -match '^DQX_') {
        $type = "DQX"
        if ($norm -match 'NO\.?\s*ADMISION\s*:\s*([0-9]{6,14})') { $admision = $Matches[1] }
        if ($norm -match 'IDENTIFICACION\s*:\s*(?:CC|TI|RC|CE|PA|PT|PE|AS|MS)?\s*[-:]?\s*([0-9]{5,15})') { $pacDoc = $Matches[1] }
        if ($norm -match 'ATENCION\s+N[°O]?\s*([0-9]{6,14})') { $atencionNum = $Matches[1] }
        if ($norm -match 'AUTORIZACION\s*:\s*([0-9]{7,12}(?:\s*[-,/]\s*[0-9]{7,12})*)') {
            $authsHeader = @([regex]::Matches($Matches[1], '[0-9]{7,12}') | ForEach-Object { $_.Value })
        }
        $cupsSet = New-Object System.Collections.Generic.List[string]
        foreach ($m in [regex]::Matches($norm, 'PROCEDIMIENTO\s+\d+\s*:\s*([0-9]{6})\b')) {
            if (-not $cupsSet.Contains($m.Groups[1].Value)) { $cupsSet.Add($m.Groups[1].Value) }
        }
        $cupsList = $cupsSet.ToArray()
    }
    elseif ($norm -match 'FORMULA\s+MEDICA|SOLICITUD\s+DE\s+PROCEDIMIENTOS|ORDEN\s+MEDICA|ORDEN\s+DE\s+PROCEDIMIENTOS' -or $nameNorm -match '^OPF(?:[_\-\s0-9]|\.PDF$)') {
        $type = "OPF"
        if ($norm -match 'IDENTIFICACION\s*:\s*(?:CC|TI|RC|CE|PA|PT|PE|AS|MS)?\s*[-:]?\s*([0-9]{5,15})') { $pacDoc = $Matches[1] }
        elseif ($norm -match 'PACIENTE\s*:\s*(?:CC|TI|RC|CE|PA|PT|PE|AS|MS)\s*[-:]?\s*([0-9]{5,15})') { $pacDoc = $Matches[1] }
        elseif ($norm -match 'HISTORIA\s+CLINICA\s*:\s*([0-9]{5,15})') { $pacDoc = $Matches[1] }
        $cupsSet = New-Object System.Collections.Generic.List[string]
        foreach ($m in [regex]::Matches($norm, '(?m)(?:^|\s)([0-9]{6})(?:[A-Z]{1,4})?\s+(?:-\s*)?[A-Z]{3,}')) {
            $c = $m.Groups[1].Value
            if ($c -ne "000000" -and -not $cupsSet.Contains($c)) { $cupsSet.Add($c) }
        }
        $cupsList = $cupsSet.ToArray()
    }
    elseif ($norm -match 'ADMINISTRADORA\s+DE\s+LOS\s+RECURSOS\s+DEL\s+SISTEMA\s+GENERAL|BASE\s+DE\s+DATOS\s+UNICA\s+DE\s+AFILIADOS' -or $nameNorm -match '^ADRESS?\.PDF$') {
        $type = "ADRES"
        if ($norm -match 'IDENTIFICACION\s+(?:CC|TI|RC|CE|PA|PT|PE|AS|MS)\s+NUMERO\s+DE\s+([0-9]{5,15})') { $pacDoc = $Matches[1] }
        elseif ($norm -match 'NUMERO\s+DE\s+IDENTIFICACION\s*[:.]?\s*([0-9]{5,15})') { $pacDoc = $Matches[1] }
        elseif ($norm -match 'NUMERO\s+DE\s+([0-9]{5,15})\s+IDENTIFICACION') { $pacDoc = $Matches[1] }
        if ($norm -match '\b(ACTIVO|RETIRADO|SUSPENDIDO|FALLECIDO)\b') { $estadoAdres = $Matches[1] }
    }
    elseif ($nameNorm -eq 'S.PDF' -or ($norm -match 'INFORMACION\s+ENTIDAD\s+PROMOTORA\s+DE\s+SALUD' -and $norm -notmatch 'NUMERO\s+DE\s+AUTORIZACION\s+SELECCIONADA')) {
        $type = "DOC_S"
        if ($norm -match 'NUMERO\s+DOCUMENTO\s*:\s*([0-9]{5,15})') { $pacDoc = $Matches[1] }
    }
    elseif ($norm -match 'VALIDADOR\s+DE\s+USUARIOS|NUMERO\s+DE\s+AUTORIZACION\s+SELECCIONADA|VALIDACION\s+DE\s+DERECHOS' -or $nameNorm -match 'VALIDADOR') {
        $type = "VALIDADOR"
        $validatorData = Extract-ValidatorData -PdfInfo $PdfInfo
        $pacDoc = $validatorData.PacienteDoc
    }
    elseif ($norm -match 'PROPUESTA\s+DE\s+OFERTA\s+DE\s+SERVICIOS|ACTUALIZACION\s+DE\s+TARIFAS|TRAZABILIDAD|PROCESO\s+CONTRACTUAL|ACUERDO\s+DE\s+VOLUNTADES' -or $nameNorm -match 'OFICIO|TRAZAB|PROPUESTA') {
        $type = "OFICIO"
    }
    elseif ($nameNorm -match '^OTR(?:[_\-\s0-9]|\.PDF$)') {
        $type = "OTRO_SOPORTE"
    }

    return [PSCustomObject]@{
        File          = $PdfInfo
        Type          = $type
        NormText      = $norm
        FacturaCodigo = $facturaCod
        Nit           = $nitFound
        Admision      = $admision
        PacienteDoc   = $pacDoc
        CupsList      = $cupsList
        AuthsHeader   = $authsHeader
        ValidatorData = $validatorData
        AtencionNum   = $atencionNum
        EstadoAdres   = $estadoAdres
    }
}

function Test-FolderAlreadyOrganized {
    param([System.IO.FileInfo[]]$PdfFiles)
    if ($PdfFiles.Count -eq 0) { return $false }

    $hasFev = $false
    $prefixesSeen = New-Object System.Collections.Generic.HashSet[string]([StringComparer]::OrdinalIgnoreCase)

    foreach ($f in $PdfFiles) {
        if ($f.Name -match '^FEV_(?:[0-9]+_)?FEV[0-9]+\.pdf$') {
            $hasFev = $true
            if (-not $prefixesSeen.Add("FEV")) { return $false }
        }
        elseif ($f.Name -match '^(CRC|OPF|PDE|DQX|RAN|PDX|OTR)_[0-9]+_FEV[0-9]+\.pdf$') {
            $pref = $Matches[1].ToUpperInvariant()
            if (-not $prefixesSeen.Add($pref)) { return $false }
        }
        else {
            return $false
        }
    }
    return $hasFev
}

function Get-OrganizedSlotPrefix {
    param([string]$FileName)
    if ($FileName -match '^FEV_(?:[0-9]+_)?FEV[0-9]+\.pdf$') { return "FEV" }
    if ($FileName -match '^(CRC|OPF|PDE|DQX|RAN|PDX|OTR)_[0-9]+_FEV[0-9]+\.pdf$') {
        return $Matches[1].ToUpperInvariant()
    }
    return ""
}

function Find-InvoiceFolders {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootPath
    )

    $cleaned = $RootPath.Trim().Trim('"')
    if ($cleaned.Length -gt 3 -and -not $cleaned.EndsWith(':\')) {
        $cleaned = $cleaned.TrimEnd('\')
    }
    if (-not (Test-Path -LiteralPath $cleaned -PathType Container)) {
        throw "La carpeta especificada no existe o no es accesible: $cleaned"
    }
    $resolvedRoot = (Resolve-Path -LiteralPath $cleaned).ProviderPath

    $allPdfs = @(Get-ChildItem -LiteralPath $resolvedRoot -Filter "*.pdf" -File -Recurse -ErrorAction Stop | Where-Object {
            $_.DirectoryName -notmatch '\\(_organizado|_tmp_org_[^\\]+)(\\|$)'
        })

    if ($allPdfs.Count -eq 0) {
        throw "No se encontraron archivos PDF en '$resolvedRoot' ni en sus subcarpetas."
    }

    $byDir = @{}
    foreach ($pdf in $allPdfs) {
        if (-not $byDir.ContainsKey($pdf.DirectoryName)) {
            $byDir[$pdf.DirectoryName] = New-Object System.Collections.Generic.List[System.IO.FileInfo]
        }
        $byDir[$pdf.DirectoryName].Add($pdf)
    }

    $workspaceFolders = @($byDir.Keys | Sort-Object)
    $folderItems = New-Object System.Collections.Generic.List[object]

    foreach ($wf in $workspaceFolders) {
        $pdfs = @($byDir[$wf] | Sort-Object Name)
        $rel = if ($wf.Equals($resolvedRoot, [StringComparison]::OrdinalIgnoreCase)) {
            Split-Path -Leaf $wf
        }
        else {
            $wf.Substring($resolvedRoot.Length).TrimStart('\')
        }
        $isOrg = Test-FolderAlreadyOrganized -PdfFiles $pdfs
        $fileDtos = @($pdfs | ForEach-Object {
                [PSCustomObject]@{
                    Name       = $_.Name
                    Path       = $_.FullName
                    SizeBytes  = $_.Length
                    SlotPrefix = Get-OrganizedSlotPrefix -FileName $_.Name
                }
            })

        $folderItems.Add([PSCustomObject]@{
                FolderPath       = $wf
                RelativePath     = $rel
                Name             = Split-Path -Leaf $wf
                PdfCount         = $pdfs.Count
                AlreadyOrganized = $isOrg
                Files            = $fileDtos
            })
    }

    return [PSCustomObject]@{
        RootPath = $resolvedRoot
        Mode     = if ($workspaceFolders.Count -eq 1) { "SINGLE" } else { "BATCH" }
        Folders  = $folderItems.ToArray()
    }
}

function ConvertTo-DocumentDto {
    param($Cls)
    $selAuth = $null
    $authEstado = $null
    $authCupsList = @()

    if ($Cls.ValidatorData) {
        $selAuth = $Cls.ValidatorData.AutorizacionSel
        if ($selAuth -and $Cls.ValidatorData.TablaAutorizaciones.ContainsKey($selAuth)) {
            $row = $Cls.ValidatorData.TablaAutorizaciones[$selAuth]
            $authEstado = $row.Estado
            $authCupsList = @($row.CupsList)
        }
    }

    return [PSCustomObject]@{
        Name          = $Cls.File.Name
        Path          = $Cls.File.Path
        Type          = $Cls.Type
        Pages         = $Cls.File.Pages
        UsedOcr       = [bool]$Cls.File.UsedOcr
        Admision      = $Cls.Admision
        PacienteDoc   = $Cls.PacienteDoc
        FacturaCodigo = $Cls.FacturaCodigo
        CupsList      = @($Cls.CupsList)
        EstadoAdres   = $Cls.EstadoAdres
        SelectedAuth  = $selAuth
        AuthEstado    = $authEstado
        AuthCupsList  = $authCupsList
    }
}

function Add-RuleFinding {
    param(
        [hashtable]$Validaciones,
        [string]$RuleKey,
        [string]$Message,
        [System.Collections.Generic.List[string]]$ErroresList,
        [System.Collections.Generic.List[string]]$AdvertenciasList
    )
    $sev = if ($Validaciones.ContainsKey($RuleKey)) { $Validaciones[$RuleKey] } else { "off" }
    if ($sev -eq "error") {
        $ErroresList.Add($Message)
    }
    elseif ($sev -eq "warning") {
        $AdvertenciasList.Add($Message)
    }
}

function Invoke-ProcessInvoiceFolder {
    param(
        [Parameter(Mandatory = $true)]
        [string]$FolderPath,

        [Parameter(Mandatory = $true)]
        [string]$DisplayLabel,

        [string]$DefaultNit = "839000356",

        [string]$RulesRoot = "",

        [string]$EpsProfile = "auto",

        [string]$IngresoProfile = "auto",

        [switch]$SimularMode,

        [switch]$ForzarMode,

        [switch]$KeepOriginals,

        [scriptblock]$ProgressCallback,

        [scriptblock]$CancelCheck,

        [switch]$EmitConsole
    )

    if ([string]::IsNullOrWhiteSpace($RulesRoot)) {
        $RulesRoot = Join-Path (Split-Path -Parent $script:CoreDir) "reglas"
    }
    $catalog = Get-OrganizadorRuleCatalog -RulesRoot $RulesRoot

    if ($EmitConsole) {
        Write-Host ""
        Write-Host "--------------------------------------------------------------" -ForegroundColor Cyan
        Write-Host "  FACTURA / ESPACIO DE TRABAJO: $DisplayLabel" -ForegroundColor Cyan
        Write-Host "  Ruta: $FolderPath" -ForegroundColor DarkCyan
        Write-Host "--------------------------------------------------------------" -ForegroundColor Cyan
    }

    $errores = New-Object System.Collections.Generic.List[string]
    $advertencias = New-Object System.Collections.Generic.List[string]
    $docDtos = New-Object System.Collections.Generic.List[object]
    $planDtos = New-Object System.Collections.Generic.List[object]
    $unclassDtos = New-Object System.Collections.Generic.List[object]

    $report = {
        param([string]$Phase, [string]$FileName)
        if ($ProgressCallback) {
            & $ProgressCallback $Phase $FileName
        }
    }

    try {
        $pdfFiles = @(Get-ChildItem -LiteralPath $FolderPath -Filter "*.pdf" -File | Sort-Object Name)
        if ($pdfFiles.Count -eq 0) {
            $emptyProfile = Resolve-EffectiveProfile -Catalog $catalog -ClassifiedDocs @() -EpsOverride $EpsProfile -IngresoOverride $IngresoProfile
            $emptySlotDefs = @($emptyProfile.Entregables | ForEach-Object {
                    [PSCustomObject]@{ slot = $_.slot; desc = $_.descripcion; obligatorio = [bool]$_.obligatorio }
                })
            return [PSCustomObject]@{
                Folder         = $FolderPath
                Label          = $DisplayLabel
                Status         = "OMITIDA"
                Factura        = ""
                Nit            = $DefaultNit
                Admision       = $null
                Paciente       = $null
                CupsFacturados = @()
                CupsValidados  = @()
                Profile        = $emptyProfile
                SlotDefs       = $emptySlotDefs
                Errores        = @()
                Advertencias   = @()
                Documents      = @()
                Plan           = @()
                Unclassified   = @()
                OutputDir      = $FolderPath
                Simulated      = [bool]$SimularMode
            }
        }

        if (Test-FolderAlreadyOrganized -PdfFiles $pdfFiles) {
            $fevFile = $pdfFiles | Where-Object { $_.Name -match '^FEV_(?:[0-9]+_)?FEV[0-9]+\.pdf$' } | Select-Object -First 1
            $preClassified = New-Object System.Collections.Generic.List[object]
            $fevCls = $null
            if ($fevFile) {
                $fevInfo = Get-PdfInfo -PdfPath $fevFile.FullName
                $fevCls = Classify-PdfDocument -PdfInfo $fevInfo
                $preClassified.Add($fevCls)
            }
            foreach ($pf in $pdfFiles) {
                $pref = Get-OrganizedSlotPrefix -FileName $pf.Name
                if ($pref -in @("PDX", "DQX", "RAN")) {
                    $preClassified.Add([PSCustomObject]@{ Type = $pref; NormText = "" })
                }
                elseif ($pref -eq "OTR") {
                    $preClassified.Add([PSCustomObject]@{ Type = "OTRO_SOPORTE"; NormText = "" })
                }
            }

            $preProfile = Resolve-EffectiveProfile -Catalog $catalog -ClassifiedDocs $preClassified.ToArray() -EpsOverride $EpsProfile -IngresoOverride $IngresoProfile
            if (Test-FolderMatchesProfile -PdfFiles $pdfFiles -Profile $preProfile) {
                if ($EmitConsole) {
                    Write-Host "  [OMITIDA] Ya organizada ($($preProfile.Label))." -ForegroundColor DarkGray
                }

                $facturaName = if ($fevCls -and $fevCls.FacturaCodigo) { $fevCls.FacturaCodigo } else { Split-Path -Leaf $FolderPath }
                $nitDetected = if ($fevCls -and $fevCls.Nit) { $fevCls.Nit } else { $DefaultNit }
                $admDetected = if ($fevCls) { $fevCls.Admision } else { $null }
                $pacDetected = if ($fevCls) { $fevCls.PacienteDoc } else { $null }
                $cupsDetected = if ($fevCls) { @($fevCls.CupsList) } else { @() }

                foreach ($f in $pdfFiles) {
                    $slot = Get-OrganizedSlotPrefix -FileName $f.Name
                    $pages = Get-PdfPageCount -PdfPath $f.FullName
                    if ($f.Name -match '^FEV_(?:([0-9]+)_)?(FEV[0-9]+)\.pdf$') {
                        if ($Matches[1]) { $nitDetected = $Matches[1] }
                        $facturaName = $Matches[2]
                    }
                    elseif ($f.Name -match '^(?:CRC|OPF|PDE|DQX|RAN|PDX|OTR)_([0-9]+)_(FEV[0-9]+)\.pdf$') {
                        $nitDetected = $Matches[1]
                        $facturaName = $Matches[2]
                    }

                    $srcDto = [PSCustomObject]@{
                        Name    = $f.Name
                        Path    = $f.FullName
                        Type    = $slot
                        Pages   = $pages
                        UsedOcr = $false
                    }
                    $docDtos.Add([PSCustomObject]@{
                            Name          = $f.Name
                            Path          = $f.FullName
                            Type          = $slot
                            Pages         = $pages
                            UsedOcr       = $false
                            Admision      = $admDetected
                            PacienteDoc   = $pacDetected
                            FacturaCodigo = $facturaName
                            CupsList      = @()
                            EstadoAdres   = $null
                            SelectedAuth  = $null
                            AuthEstado    = $null
                            AuthCupsList  = @()
                        })
                    $planDtos.Add([PSCustomObject]@{
                            Slot          = $slot
                            Target        = $f.Name
                            Action        = "YA_ORGANIZADA"
                            Sources       = @($srcDto)
                            TotalPages    = $pages
                            VerifiedPages = $pages
                            OutputPath    = $f.FullName
                            Generated     = $true
                        })
                }

                $preSlotDefs = @($preProfile.Entregables | ForEach-Object {
                        [PSCustomObject]@{ slot = $_.slot; desc = $_.descripcion; obligatorio = [bool]$_.obligatorio }
                    })

                return [PSCustomObject]@{
                    Folder         = $FolderPath
                    Label          = $DisplayLabel
                    Status         = "OMITIDA"
                    Factura        = $facturaName
                    Nit            = $nitDetected
                    Admision       = $admDetected
                    Paciente       = $pacDetected
                    CupsFacturados = $cupsDetected
                    CupsValidados  = @()
                    Profile        = $preProfile
                    SlotDefs       = $preSlotDefs
                    Errores        = @()
                    Advertencias   = @()
                    Documents      = $docDtos.ToArray()
                    Plan           = $planDtos.ToArray()
                    Unclassified   = @()
                    OutputDir      = $FolderPath
                    Simulated      = [bool]$SimularMode
                }
            }
        }

        if ($EmitConsole) {
            Write-Host "`n  [1/4] Analizando $($pdfFiles.Count) archivos PDF..." -ForegroundColor Yellow
        }

        $classified = New-Object System.Collections.Generic.List[object]
        foreach ($f in $pdfFiles) {
            if ($CancelCheck -and (& $CancelCheck)) {
                return [PSCustomObject]@{
                    Folder         = $FolderPath
                    Label          = $DisplayLabel
                    Status         = "CANCELADA"
                    Factura        = (Split-Path -Leaf $FolderPath)
                    Nit            = $DefaultNit
                    Admision       = $null
                    Paciente       = $null
                    CupsFacturados = @()
                    CupsValidados  = @()
                    Profile        = $null
                    SlotDefs       = @()
                    Errores        = @()
                    Advertencias   = @()
                    Documents      = $docDtos.ToArray()
                    Plan           = @()
                    Unclassified   = @()
                    OutputDir      = $FolderPath
                    Simulated      = [bool]$SimularMode
                }
            }

            & $report "Analizando" $f.Name
            $info = Get-PdfInfo -PdfPath $f.FullName
            $cls = Classify-PdfDocument -PdfInfo $info
            $classified.Add($cls)
            $docDtos.Add((ConvertTo-DocumentDto -Cls $cls))

            if ($EmitConsole) {
                $ocrTag = if ($info.UsedOcr) { " [OCR]" } else { "" }
                Write-Host ("    - {0,-18} | {1} ({2} pag.){3}" -f $cls.Type, $f.Name, $info.Pages, $ocrTag)
            }
        }

        $profile = Resolve-EffectiveProfile -Catalog $catalog -ClassifiedDocs $classified.ToArray() -EpsOverride $EpsProfile -IngresoOverride $IngresoProfile
        $slotDefsDto = @($profile.Entregables | ForEach-Object {
                [PSCustomObject]@{ slot = $_.slot; desc = $_.descripcion; obligatorio = [bool]$_.obligatorio }
            })
        $vals = $profile.Validaciones

        $fevListos = @($classified | Where-Object { $_.Type -eq "FEV_LISTO" })
        $pdeListos = @($classified | Where-Object { $_.Type -eq "PDE_LISTO" })
        $facturas = @($classified | Where-Object { $_.Type -eq "FACTURA" })
        $anexos = @($classified | Where-Object { $_.Type -eq "ANEXO" })
        $crcs = @($classified | Where-Object { $_.Type -eq "CRC" })
        $opfs = @($classified | Where-Object { $_.Type -eq "OPF" })
        $dqxs = @($classified | Where-Object { $_.Type -eq "DQX" } | Sort-Object { if ($_.AtencionNum) { $_.AtencionNum } else { $_.File.Name } })
        $rans = @($classified | Where-Object { $_.Type -eq "RAN" } | Sort-Object { $_.File.Name })
        $pdxs = @($classified | Where-Object { $_.Type -eq "PDX" } | Sort-Object { $_.File.Name })
        $validadores = @($classified | Where-Object { $_.Type -eq "VALIDADOR" } | Sort-Object { $_.File.Name })
        $docsS = @($classified | Where-Object { $_.Type -eq "DOC_S" })
        $adresList = @($classified | Where-Object { $_.Type -eq "ADRES" })
        $oficios = @($classified | Where-Object { $_.Type -eq "OFICIO" })
        $authsFomag = @($classified | Where-Object { $_.Type -eq "AUTORIZACION_FOMAG" })
        $certsFomag = @($classified | Where-Object { $_.Type -eq "CERTIFICADO_FOMAG" })
        $otrosSoporte = @($classified | Where-Object { $_.Type -eq "OTRO_SOPORTE" })
        $desconocidos = @($classified | Where-Object { $_.Type -eq "DESCONOCIDO" })

        foreach ($d in $desconocidos) {
            $unclassDtos.Add([PSCustomObject]@{
                    Name    = $d.File.Name
                    Path    = $d.File.Path
                    Pages   = $d.File.Pages
                    UsedOcr = [bool]$d.File.UsedOcr
                })
        }

        if ($EmitConsole) {
            Write-Host "`n  [2/4] Ejecutando validaciones ($($profile.Label))..." -ForegroundColor Yellow
        }

        $usarFevListo = ($fevListos.Count -eq 1 -and $facturas.Count -eq 0 -and $anexos.Count -eq 0)
        $usarPdeListo = ($pdeListos.Count -eq 1 -and $validadores.Count -eq 0 -and $docsS.Count -eq 0 -and $adresList.Count -eq 0 -and $oficios.Count -eq 0 -and $authsFomag.Count -eq 0)

        if (-not $usarFevListo) {
            if ($facturas.Count -ne 1) {
                $errores.Add("Se esperaba exactamente 1 Factura Electrónica y se encontraron $($facturas.Count).")
            }
            if ($anexos.Count -ne 1) {
                $errores.Add("Se esperaba exactamente 1 Anexo de Factura y se encontraron $($anexos.Count).")
            }
        }

        $facturaMaster = if ($usarFevListo) { $fevListos[0] } elseif ($facturas.Count -ge 1) { $facturas[0] } else { $null }
        $anexoMaster = if ($usarFevListo) { $fevListos[0] } elseif ($anexos.Count -ge 1) { $anexos[0] } else { $null }

        $codigoFactura = if ($facturaMaster -and $facturaMaster.FacturaCodigo) {
            $facturaMaster.FacturaCodigo
        }
        elseif ($anexoMaster -and $anexoMaster.FacturaCodigo) {
            $anexoMaster.FacturaCodigo
        }
        else {
            Split-Path -Leaf $FolderPath
        }

        $nitFinal = if ($facturaMaster -and $facturaMaster.Nit) { $facturaMaster.Nit } else { $DefaultNit }
        $admisionMaster = if ($facturaMaster -and $facturaMaster.Admision) { $facturaMaster.Admision } elseif ($anexoMaster) { $anexoMaster.Admision } else { $null }
        $pacienteMaster = if ($facturaMaster -and $facturaMaster.PacienteDoc) { $facturaMaster.PacienteDoc } elseif ($anexoMaster) { $anexoMaster.PacienteDoc } else { $null }
        $cupsFacturados = @(if ($anexoMaster) { $anexoMaster.CupsList })

        if ($EmitConsole) {
            Write-Host "    Datos maestros detectados:" -ForegroundColor Cyan
            Write-Host "      * Perfil:    $($profile.Label)"
            Write-Host "      * Factura:   $codigoFactura"
            Write-Host "      * NIT:       $nitFinal"
            Write-Host "      * Admisión:  $admisionMaster"
            Write-Host "      * Paciente:  $pacienteMaster"
            if (@($cupsFacturados).Count -gt 0) {
                Write-Host ("      * CUPS facturados (Anexo): " + ($cupsFacturados -join ", "))
            }
        }

        if ($facturaMaster -and $anexoMaster) {
            if ($anexoMaster.FacturaCodigo -and $facturaMaster.FacturaCodigo -and $anexoMaster.FacturaCodigo -ne $facturaMaster.FacturaCodigo) {
                Add-RuleFinding -Validaciones $vals -RuleKey "factura_anexo_coinciden" -Message "Código de factura no coincide: Factura='$($facturaMaster.FacturaCodigo)' vs Anexo='$($anexoMaster.FacturaCodigo)'." -ErroresList $errores -AdvertenciasList $advertencias
            }
            if ($anexoMaster.Admision -and $admisionMaster -and $anexoMaster.Admision -ne $admisionMaster) {
                Add-RuleFinding -Validaciones $vals -RuleKey "factura_anexo_coinciden" -Message "Admisión no coincide entre Factura ($admisionMaster) y Anexo ($($anexoMaster.Admision))." -ErroresList $errores -AdvertenciasList $advertencias
            }
            if ($anexoMaster.PacienteDoc -and $pacienteMaster -and $anexoMaster.PacienteDoc -ne $pacienteMaster) {
                Add-RuleFinding -Validaciones $vals -RuleKey "factura_anexo_coinciden" -Message "Documento del paciente no coincide entre Factura ($pacienteMaster) y Anexo ($($anexoMaster.PacienteDoc))." -ErroresList $errores -AdvertenciasList $advertencias
            }
        }

        foreach ($item in ($crcs + $dqxs + $rans + $pdxs)) {
            if (-not $item.Admision) {
                $advertencias.Add("No se pudo leer N° de admisión en '$($item.File.Name)' ($($item.Type)).")
            }
            elseif ($admisionMaster -and $item.Admision -ne $admisionMaster) {
                Add-RuleFinding -Validaciones $vals -RuleKey "admision_coincide" -Message "ADMISI$([char]0x00D3)N NO COINCIDE en '$($item.File.Name)' ($($item.Type)): encontrado '$($item.Admision)', esperado '$admisionMaster'." -ErroresList $errores -AdvertenciasList $advertencias
            }
        }

        foreach ($item in ($crcs + $opfs + $dqxs + $rans + $pdxs + $validadores + $docsS + $adresList + $authsFomag + $certsFomag)) {
            if (-not $item.PacienteDoc) {
                $advertencias.Add("No se pudo leer el documento del paciente en '$($item.File.Name)' ($($item.Type)).")
            }
            elseif ($pacienteMaster -and $item.PacienteDoc -ne $pacienteMaster) {
                Add-RuleFinding -Validaciones $vals -RuleKey "paciente_coincide" -Message "DOCUMENTO DE PACIENTE NO COINCIDE en '$($item.File.Name)' ($($item.Type)): encontrado '$($item.PacienteDoc)', esperado '$pacienteMaster'." -ErroresList $errores -AdvertenciasList $advertencias
            }
        }

        foreach ($a in $adresList) {
            if ($a.EstadoAdres -and $a.EstadoAdres -ne "ACTIVO") {
                Add-RuleFinding -Validaciones $vals -RuleKey "adres_activo" -Message "Estado en ADRES ('$($a.File.Name)') no es ACTIVO: '$($a.EstadoAdres)'." -ErroresList $errores -AdvertenciasList $advertencias
            }
        }

        foreach ($cf in $certsFomag) {
            if ($cf.EstadoAdres -and $cf.EstadoAdres -ne "ACTIVO") {
                Add-RuleFinding -Validaciones $vals -RuleKey "certificado_fomag_activo" -Message "Estado en certificado FOMAG ('$($cf.File.Name)') no es ACTIVO: '$($cf.EstadoAdres)'." -ErroresList $errores -AdvertenciasList $advertencias
            }
        }

        $selectedAuthsSeen = @{}
        $cupsValidados = New-Object System.Collections.Generic.List[string]

        if (($vals["validador_eps"] -ne "off") -or @($validadores).Count -gt 0) {
            foreach ($v in $validadores) {
                $vd = $v.ValidatorData
                $sel = $vd.AutorizacionSel
                if (-not $sel) {
                    Add-RuleFinding -Validaciones $vals -RuleKey "validador_eps" -Message "Validador '$($v.File.Name)': no se pudo identificar el 'Número de Autorización Seleccionada'." -ErroresList $errores -AdvertenciasList $advertencias
                    continue
                }

                if ($selectedAuthsSeen.ContainsKey($sel)) {
                    Add-RuleFinding -Validaciones $vals -RuleKey "validador_eps" -Message "Autorización duplicada en validadores: '$sel' está seleccionada tanto en '$($selectedAuthsSeen[$sel])' como en '$($v.File.Name)'." -ErroresList $errores -AdvertenciasList $advertencias
                }
                else {
                    $selectedAuthsSeen[$sel] = $v.File.Name
                }

                if ($vd.TablaAutorizaciones.ContainsKey($sel)) {
                    $row = $vd.TablaAutorizaciones[$sel]
                    if ($row.Estado -ne "APROBADA") {
                        Add-RuleFinding -Validaciones $vals -RuleKey "validador_eps" -Message "Validador '$($v.File.Name)': la autorización seleccionada '$sel' tiene estado '$($row.Estado)' (esperado: APROBADA)." -ErroresList $errores -AdvertenciasList $advertencias
                    }
                    $rowCups = @($row.CupsList | Where-Object { $_ })
                    if ($rowCups.Count -gt 0) {
                        foreach ($rc in $rowCups) {
                            if (-not $cupsValidados.Contains($rc)) { $cupsValidados.Add($rc) }
                        }
                        if (@($cupsFacturados).Count -gt 0) {
                            $matchedAny = @($rowCups | Where-Object { $cupsFacturados -contains $_ })
                            if ($matchedAny.Count -eq 0) {
                                Add-RuleFinding -Validaciones $vals -RuleKey "validador_eps" -Message "VALIDADOR INCORRECTO en '$($v.File.Name)': tiene seleccionada la autorización '$sel' correspondiente al CUPS '$($rowCups -join ', ')' ($($row.Descripcion)), el cual NO está facturado en el Anexo (CUPS facturados: $($cupsFacturados -join ', '))." -ErroresList $errores -AdvertenciasList $advertencias
                            }
                        }
                    }
                }
                else {
                    $advertencias.Add("Validador '$($v.File.Name)': la autorización seleccionada '$sel' no se encontró en la tabla de autorizaciones del mismo PDF.")
                }

                $factAuths = @(if ($facturaMaster) { $facturaMaster.AuthsHeader })
                if ($factAuths.Count -gt 0 -and ($factAuths -notcontains $sel)) {
                    Add-RuleFinding -Validaciones $vals -RuleKey "validador_vs_encabezado" -Message "Validador '$($v.File.Name)' selecciona la autorización '$sel', pero el encabezado de la Factura lista: '$($factAuths -join '-')'." -ErroresList $errores -AdvertenciasList $advertencias
                }

                if ($vd.GrupoServicio -and $vd.GrupoServicio -match 'CONSULTA EXTERNA' -and $vd.TablaAutorizaciones.ContainsKey($sel)) {
                    $descRow = $vd.TablaAutorizaciones[$sel].Descripcion
                    if ($descRow -and $descRow -notmatch 'CONSULTA') {
                        Add-RuleFinding -Validaciones $vals -RuleKey "validador_grupo_servicio" -Message "Validador '$($v.File.Name)': el servicio '$descRow' (aut. $sel) tiene Grupo de Servicio '$($vd.GrupoServicio)' (verificar si debe ser 04-QUIRURGICO)." -ErroresList $errores -AdvertenciasList $advertencias
                    }
                }
            }
        }

        foreach ($af in $authsFomag) {
            $afCups = @($af.CupsList)
            foreach ($rc in $afCups) {
                if (-not $cupsValidados.Contains($rc)) { $cupsValidados.Add($rc) }
            }
            $factAuths = @(if ($facturaMaster) { $facturaMaster.AuthsHeader })
            $afAuths = @($af.AuthsHeader)
            if ($factAuths.Count -gt 0 -and $afAuths.Count -gt 0) {
                $matchAuth = @($afAuths | Where-Object { $factAuths -contains $_ })
                if ($matchAuth.Count -eq 0) {
                    Add-RuleFinding -Validaciones $vals -RuleKey "autorizacion_fomag_vs_factura" -Message "Autorización FOMAG '$($af.File.Name)' indica orden '$($afAuths -join ', ')' y la factura lista '$($factAuths -join ', ')'." -ErroresList $errores -AdvertenciasList $advertencias
                }
            }
            if (@($cupsFacturados).Count -gt 0 -and $afCups.Count -gt 0) {
                $matchedCups = @($afCups | Where-Object { $cupsFacturados -contains $_ })
                if ($matchedCups.Count -eq 0) {
                    Add-RuleFinding -Validaciones $vals -RuleKey "autorizacion_fomag_vs_cups" -Message "Autorización FOMAG '$($af.File.Name)' lista CUPS '$($afCups -join ', ')', no coincidente con Anexo ($($cupsFacturados -join ', '))." -ErroresList $errores -AdvertenciasList $advertencias
                }
            }
        }

        foreach ($cups in $cupsFacturados) {
            if (@($validadores).Count -gt 0 -and ($cupsValidados -notcontains $cups)) {
                Add-RuleFinding -Validaciones $vals -RuleKey "validador_eps" -Message "Falta validador seleccionado para el CUPS facturado '$cups' (CUPS con validador: $($cupsValidados -join ', '))." -ErroresList $errores -AdvertenciasList $advertencias
            }
            $dqxCups = @($dqxs | ForEach-Object { $_.CupsList })
            if (@($dqxs).Count -gt 0 -and ($dqxCups -notcontains $cups)) {
                Add-RuleFinding -Validaciones $vals -RuleKey "cups_en_dqx" -Message "El CUPS facturado '$cups' no se detectó en el texto de los informes DQX." -ErroresList $errores -AdvertenciasList $advertencias
            }
            $opfCups = @($opfs | ForEach-Object { $_.CupsList })
            if (@($opfs).Count -gt 0 -and ($opfCups -notcontains $cups)) {
                Add-RuleFinding -Validaciones $vals -RuleKey "cups_en_opf" -Message "El CUPS facturado '$cups' no se detectó por OCR en la Fórmula/Orden Médica (OPF)." -ErroresList $errores -AdvertenciasList $advertencias
            }
        }

        $validadoresOrdenados = @($validadores | Sort-Object {
                $sel = $_.ValidatorData.AutorizacionSel
                $idx = 999
                if ($sel -and $_.ValidatorData.TablaAutorizaciones.ContainsKey($sel)) {
                    $c = $_.ValidatorData.TablaAutorizaciones[$sel].Cups
                    $pos = [Array]::IndexOf($cupsFacturados, $c)
                    if ($pos -ge 0) { $idx = $pos }
                }
                "{0:D3}_{1}" -f $idx, $_.File.Name
            })

        $byType = @{}
        foreach ($c in $classified) {
            if (-not $byType.ContainsKey($c.Type)) {
                $byType[$c.Type] = New-Object System.Collections.Generic.List[object]
            }
            $byType[$c.Type].Add($c)
        }

        $plan = New-Object System.Collections.Generic.List[object]

        foreach ($ent in $profile.Entregables) {
            $targetName = Format-OutputFilename -Template $ent.plantilla -Nit $nitFinal -Factura $codigoFactura
            $fuenteLista = [string]$ent.fuenteLista

            if ($ent.slot -eq "FEV") {
                if ($usarFevListo) {
                    $plan.Add([PSCustomObject]@{
                            Slot    = "FEV"
                            Target  = $targetName
                            Sources = @($fevListos[0])
                            Action  = if ($fevListos[0].File.Name -eq $targetName) { "CONSERVAR" } else { "RENOMBRAR" }
                        })
                }
                elseif ($facturaMaster -and $anexoMaster) {
                    $plan.Add([PSCustomObject]@{
                            Slot    = "FEV"
                            Target  = $targetName
                            Sources = @($facturaMaster, $anexoMaster)
                            Action  = "UNIR"
                        })
                }
                continue
            }

            $rawList = New-Object System.Collections.Generic.List[object]
            foreach ($ft in $ent.fuentes) {
                if ($ft -eq "VALIDADOR") {
                    foreach ($x in $validadoresOrdenados) { $rawList.Add($x) }
                }
                elseif ($ft -eq "DQX") {
                    foreach ($x in $dqxs) { $rawList.Add($x) }
                }
                elseif ($byType.ContainsKey($ft)) {
                    foreach ($x in ($byType[$ft] | Sort-Object { $_.File.Name })) { $rawList.Add($x) }
                }
            }

            if ($rawList.Count -eq 0 -and -not [string]::IsNullOrWhiteSpace($fuenteLista) -and $byType.ContainsKey($fuenteLista)) {
                $readyDocs = $byType[$fuenteLista].ToArray()
                $plan.Add([PSCustomObject]@{
                        Slot    = $ent.slot
                        Target  = $targetName
                        Sources = $readyDocs
                        Action  = if ($readyDocs.Count -gt 1) { "UNIR" } elseif ($readyDocs[0].File.Name -eq $targetName) { "CONSERVAR" } else { "RENOMBRAR" }
                    })
            }
            elseif ($rawList.Count -gt 0) {
                $srcArr = $rawList.ToArray()
                $plan.Add([PSCustomObject]@{
                        Slot    = $ent.slot
                        Target  = $targetName
                        Sources = $srcArr
                        Action  = if ($srcArr.Count -gt 1) { "UNIR" } elseif ($srcArr[0].File.Name -eq $targetName) { "CONSERVAR" } else { "RENOMBRAR" }
                    })
            }
        }

        $planSlots = New-Object System.Collections.Generic.HashSet[string]([StringComparer]::OrdinalIgnoreCase)
        foreach ($step in $plan) {
            [void]$planSlots.Add($step.Slot)
        }

        if ($crcs.Count -eq 0) {
            Add-RuleFinding -Validaciones $vals -RuleKey "faltante_crc" -Message "No se encontró Comprobante de Prestación de Servicios (CRC)." -ErroresList $errores -AdvertenciasList $advertencias
        }
        if ($opfs.Count -eq 0) {
            Add-RuleFinding -Validaciones $vals -RuleKey "faltante_opf" -Message "No se encontró Fórmula Médica (OPF)." -ErroresList $errores -AdvertenciasList $advertencias
        }
        foreach ($ent in $profile.Entregables) {
            if ($ent.slot -eq "FEV" -or $planSlots.Contains($ent.slot)) { continue }
            if ($ent.slot -eq "PDE") {
                Add-RuleFinding -Validaciones $vals -RuleKey "faltante_pde" -Message "No se encontraron soportes requeridos para PDE ($($ent.descripcion))." -ErroresList $errores -AdvertenciasList $advertencias
            }
            elseif ($ent.slot -eq "OTR") {
                Add-RuleFinding -Validaciones $vals -RuleKey "faltante_otr" -Message "No se encontró soporte requerido para OTR ($($ent.descripcion))." -ErroresList $errores -AdvertenciasList $advertencias
            }
            elseif ($ent.slot -notin @("CRC", "OPF") -and $ent.obligatorio) {
                $errores.Add("Falta soporte obligatorio '$($ent.slot)' ($($ent.descripcion)).")
            }
        }
        if (-not $usarPdeListo -and $vals["faltante_pde_componentes"] -ne "off") {
            if ($validadores.Count -eq 0) { Add-RuleFinding -Validaciones $vals -RuleKey "faltante_pde_componentes" -Message "No se encontraron Validadores de EPS para el paquete PDE." -ErroresList $errores -AdvertenciasList $advertencias }
            if ($docsS.Count -eq 0) { Add-RuleFinding -Validaciones $vals -RuleKey "faltante_pde_componentes" -Message "No se encontró el documento 'S' para el paquete PDE." -ErroresList $errores -AdvertenciasList $advertencias }
            if ($adresList.Count -eq 0) { Add-RuleFinding -Validaciones $vals -RuleKey "faltante_pde_componentes" -Message "No se encontró el documento ADRES para el paquete PDE." -ErroresList $errores -AdvertenciasList $advertencias }
            if ($oficios.Count -eq 0) { Add-RuleFinding -Validaciones $vals -RuleKey "faltante_pde_componentes" -Message "No se encontró Oficio de trazabilidad/propuesta para el paquete PDE." -ErroresList $errores -AdvertenciasList $advertencias }
        }
        if ($desconocidos.Count -gt 0) {
            foreach ($d in $desconocidos) {
                $advertencias.Add("Archivo no clasificado (NO será eliminado): '$($d.File.Name)'.")
            }
        }

        if ($EmitConsole) {
            if ($errores.Count -eq 0) {
                Write-Host "    [OK] Todas las validaciones críticas pasaron correctamente." -ForegroundColor Green
            }
            else {
                Write-Host "    [ERRORES CRITICOS DETECTADOS ($($errores.Count))]:" -ForegroundColor Red
                foreach ($e in $errores) { Write-Host "      X $e" -ForegroundColor Red }
            }

            if ($advertencias.Count -gt 0) {
                Write-Host "    [ADVERTENCIAS ($($advertencias.Count))]:" -ForegroundColor DarkYellow
                foreach ($w in $advertencias) { Write-Host "      ! $w" -ForegroundColor DarkYellow }
            }

            Write-Host "`n  [3/4] Plan de archivos de salida:" -ForegroundColor Yellow
        }

        foreach ($step in $plan) {
            $stepSources = @($step.Sources | ForEach-Object {
                    [PSCustomObject]@{
                        Name    = $_.File.Name
                        Path    = $_.File.Path
                        Type    = $_.Type
                        Pages   = $_.File.Pages
                        UsedOcr = [bool]$_.File.UsedOcr
                    }
                })
            $totalPages = 0
            foreach ($ss in $stepSources) { $totalPages += $ss.Pages }

            $planDtos.Add([PSCustomObject]@{
                    Slot          = $step.Slot
                    Target        = $step.Target
                    Action        = $step.Action
                    Sources       = $stepSources
                    TotalPages    = $totalPages
                    VerifiedPages = $null
                    OutputPath    = $null
                    Generated     = $false
                })

            if ($EmitConsole) {
                $srcNames = ($stepSources | ForEach-Object { $_.Name }) -join " + "
                Write-Host ("    -> {0,-32} [{1}] <- {2}" -f $step.Target, $step.Action, $srcNames)
            }
        }

        $destDir = if ($KeepOriginals) { Join-Path $FolderPath "_organizado" } else { $FolderPath }

        if ($SimularMode) {
            if ($EmitConsole) {
                Write-Host "`n  [MODO SIMULACION] No se realizaron cambios en '$DisplayLabel'." -ForegroundColor Cyan
            }
            return [PSCustomObject]@{
                Folder         = $FolderPath
                Label          = $DisplayLabel
                Status         = if ($errores.Count -gt 0) { "ERROR" } else { "SIMULACION_OK" }
                Factura        = $codigoFactura
                Nit            = $nitFinal
                Admision       = $admisionMaster
                Paciente       = $pacienteMaster
                CupsFacturados = @($cupsFacturados)
                CupsValidados  = $cupsValidados.ToArray()
                Profile        = $profile
                SlotDefs       = $slotDefsDto
                Errores        = $errores.ToArray()
                Advertencias   = $advertencias.ToArray()
                Documents      = $docDtos.ToArray()
                Plan           = $planDtos.ToArray()
                Unclassified   = $unclassDtos.ToArray()
                OutputDir      = $destDir
                Simulated      = $true
            }
        }

        if ($errores.Count -gt 0 -and -not $ForzarMode) {
            if ($EmitConsole) {
                Write-Host "`n  [DETENIDO] Carpeta '$DisplayLabel' omitida sin cambios por errores críticos." -ForegroundColor Red
            }
            return [PSCustomObject]@{
                Folder         = $FolderPath
                Label          = $DisplayLabel
                Status         = "ERROR"
                Factura        = $codigoFactura
                Nit            = $nitFinal
                Admision       = $admisionMaster
                Paciente       = $pacienteMaster
                CupsFacturados = @($cupsFacturados)
                CupsValidados  = $cupsValidados.ToArray()
                Profile        = $profile
                SlotDefs       = $slotDefsDto
                Errores        = $errores.ToArray()
                Advertencias   = $advertencias.ToArray()
                Documents      = $docDtos.ToArray()
                Plan           = $planDtos.ToArray()
                Unclassified   = $unclassDtos.ToArray()
                OutputDir      = $destDir
                Simulated      = $false
            }
        }

        if ($CancelCheck -and (& $CancelCheck)) {
            return [PSCustomObject]@{
                Folder         = $FolderPath
                Label          = $DisplayLabel
                Status         = "CANCELADA"
                Factura        = $codigoFactura
                Nit            = $nitFinal
                Admision       = $admisionMaster
                Paciente       = $pacienteMaster
                CupsFacturados = @($cupsFacturados)
                CupsValidados  = $cupsValidados.ToArray()
                Profile        = $profile
                SlotDefs       = $slotDefsDto
                Errores        = $errores.ToArray()
                Advertencias   = $advertencias.ToArray()
                Documents      = $docDtos.ToArray()
                Plan           = $planDtos.ToArray()
                Unclassified   = $unclassDtos.ToArray()
                OutputDir      = $destDir
                Simulated      = $false
            }
        }

        if ($EmitConsole) {
            Write-Host "`n  [4/4] Generando archivos finales..." -ForegroundColor Yellow
        }

        $tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ("_tmp_org_" + [Guid]::NewGuid().ToString("N").Substring(0, 8))
        New-Item -ItemType Directory -Force -Path $tmpDir | Out-Null

        $processedOriginals = New-Object System.Collections.Generic.HashSet[string]([StringComparer]::OrdinalIgnoreCase)

        try {
            for ($i = 0; $i -lt $plan.Count; $i++) {
                $step = $plan[$i]
                $dto = $planDtos[$i]
                & $report "Generando" $step.Target

                $sourcePaths = @($step.Sources | ForEach-Object { $_.File.Path })
                $tmpOut = Join-Path $tmpDir $step.Target
                if ($sourcePaths.Count -eq 1) {
                    Copy-Item -LiteralPath $sourcePaths[0] -Destination $tmpOut -Force
                }
                else {
                    Merge-PdfFiles -InputFiles $sourcePaths -OutputFile $tmpOut
                }

                $expectedPages = 0
                foreach ($srcObj in $step.Sources) {
                    $expectedPages += $srcObj.File.Pages
                    [void]$processedOriginals.Add($srcObj.File.Path)
                }

                $actualPages = Get-PdfPageCount -PdfPath $tmpOut
                if ($actualPages -ne $expectedPages) {
                    throw "Error de verificación en '$($step.Target)': esperadas $expectedPages páginas, obtenidas $actualPages."
                }
                $dto.VerifiedPages = $actualPages

                if ($EmitConsole) {
                    Write-Host ("    [OK] {0} ({1} páginas verificadas)" -f $step.Target, $actualPages) -ForegroundColor Green
                }
            }

            if ($KeepOriginals) {
                New-Item -ItemType Directory -Force -Path $destDir | Out-Null
            }
            else {
                foreach ($orig in $processedOriginals) {
                    if (Test-Path -LiteralPath $orig) {
                        Remove-Item -LiteralPath $orig -Force
                    }
                }
            }

            Get-ChildItem -LiteralPath $tmpDir -Filter "*.pdf" -File | ForEach-Object {
                Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $destDir $_.Name) -Force
            }

            foreach ($dto in $planDtos) {
                $dto.OutputPath = Join-Path $destDir $dto.Target
                $dto.Generated = $true
            }
        }
        finally {
            if (Test-Path -LiteralPath $tmpDir) {
                Remove-Item -LiteralPath $tmpDir -Recurse -Force
            }
        }

        return [PSCustomObject]@{
            Folder         = $FolderPath
            Label          = $DisplayLabel
            Status         = if ($advertencias.Count -gt 0) { "OK_ADVERTENCIAS" } else { "OK" }
            Factura        = $codigoFactura
            Nit            = $nitFinal
            Admision       = $admisionMaster
            Paciente       = $pacienteMaster
            CupsFacturados = @($cupsFacturados)
            CupsValidados  = $cupsValidados.ToArray()
            Profile        = $profile
            SlotDefs       = $slotDefsDto
            Errores        = $errores.ToArray()
            Advertencias   = $advertencias.ToArray()
            Documents      = $docDtos.ToArray()
            Plan           = $planDtos.ToArray()
            Unclassified   = $unclassDtos.ToArray()
            OutputDir      = $destDir
            Simulated      = $false
        }
    }
    catch {
        $errores.Add("Excepción al procesar la carpeta: $($_.Exception.Message)")
        if ($EmitConsole) {
            Write-Host "    [ERROR INESPERADO] $($_.Exception.Message)" -ForegroundColor Red
        }
        return [PSCustomObject]@{
            Folder         = $FolderPath
            Label          = $DisplayLabel
            Status         = "ERROR"
            Factura        = (Split-Path -Leaf $FolderPath)
            Nit            = $DefaultNit
            Admision       = $null
            Paciente       = $null
            CupsFacturados = @()
            CupsValidados  = @()
            Profile        = $null
            SlotDefs       = @()
            Errores        = $errores.ToArray()
            Advertencias   = $advertencias.ToArray()
            Documents      = $docDtos.ToArray()
            Plan           = $planDtos.ToArray()
            Unclassified   = $unclassDtos.ToArray()
            OutputDir      = $FolderPath
            Simulated      = [bool]$SimularMode
        }
    }
}
