Set-StrictMode -Version Latest

function Read-JsonFileUtf8 {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "No se encontró el archivo de reglas: $Path"
    }
    $raw = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    return ($raw | ConvertFrom-Json)
}

function Get-OptionalProp {
    param($Obj, [string]$Name, $Default = $null)
    if ($null -eq $Obj) { return $Default }
    $prop = $Obj.PSObject.Properties[$Name]
    if ($null -ne $prop) { return $prop.Value }
    return $Default
}

function Get-OrganizadorRuleCatalog {
    param([Parameter(Mandatory = $true)][string]$RulesRoot)

    $resolved = (Resolve-Path -LiteralPath $RulesRoot -ErrorAction Stop).ProviderPath
    $base = Read-JsonFileUtf8 -Path (Join-Path $resolved "base.json")

    $epsDir = Join-Path $resolved "eps"
    $epsList = New-Object System.Collections.Generic.List[object]
    if (Test-Path -LiteralPath $epsDir -PathType Container) {
        foreach ($f in (Get-ChildItem -LiteralPath $epsDir -Filter "*.json" -File | Sort-Object Name)) {
            $epsList.Add((Read-JsonFileUtf8 -Path $f.FullName))
        }
    }

    $ingDir = Join-Path $resolved "ingresos"
    $ingList = New-Object System.Collections.Generic.List[object]
    if (Test-Path -LiteralPath $ingDir -PathType Container) {
        foreach ($f in (Get-ChildItem -LiteralPath $ingDir -Filter "*.json" -File | Sort-Object Name)) {
            $ingList.Add((Read-JsonFileUtf8 -Path $f.FullName))
        }
    }

    return [PSCustomObject]@{
        RulesRoot   = $resolved
        Base        = $base
        EpsList     = $epsList.ToArray()
        IngresoList = $ingList.ToArray()
    }
}

function Format-OutputFilename {
    param(
        [Parameter(Mandatory = $true)][string]$Template,
        [Parameter(Mandatory = $true)][string]$Nit,
        [Parameter(Mandatory = $true)][string]$Factura
    )
    return $Template.Replace("{NIT}", $Nit).Replace("{FACTURA}", $Factura)
}

function Get-TemplateRegex {
    param([Parameter(Mandatory = $true)][string]$Template)
    $tokenized = $Template.Replace("{NIT}", "__ORG_NIT__").Replace("{FACTURA}", "__ORG_FACTURA__")
    $escaped = [regex]::Escape($tokenized)
    $pattern = $escaped.Replace("__ORG_NIT__", "[0-9]+").Replace("__ORG_FACTURA__", "FEV[0-9]+")
    return "^$pattern$"
}

function Get-DetectionScore {
    param(
        $RuleObj,
        [string[]]$DocTypesPresent,
        [string]$CollapsedNormText
    )
    $detect = Get-OptionalProp -Obj $RuleObj -Name "detectar"
    if (-not $detect) { return 0 }

    $score = 0
    $nits = @(Get-OptionalProp -Obj $detect -Name "nitPagador" -Default @())
    foreach ($n in $nits) {
        if ($n -and $CollapsedNormText -match ("\b" + [regex]::Escape($n.ToUpperInvariant()) + "\b")) {
            $score += 12
        }
    }

    $tipos = @(Get-OptionalProp -Obj $detect -Name "tiposDocumento" -Default @())
    foreach ($t in $tipos) {
        if ($t -and ($DocTypesPresent -contains $t)) {
            $score += 10
        }
    }

    $textos = @(Get-OptionalProp -Obj $detect -Name "texto" -Default @())
    foreach ($kw in $textos) {
        if ($kw -and $CollapsedNormText.Contains($kw.ToUpperInvariant())) {
            $score += 3
        }
    }

    return $score
}

function Merge-ProfileLayer {
    param(
        [hashtable]$SlotsMap,
        [hashtable]$ValidacionesMap,
        $LayerObj
    )
    if ($null -eq $LayerObj) { return }

    $excluir = @(Get-OptionalProp -Obj $LayerObj -Name "excluirEntregables" -Default @())
    foreach ($slotToRemove in $excluir) {
        if ($slotToRemove -and $SlotsMap.ContainsKey($slotToRemove)) {
            $SlotsMap.Remove($slotToRemove)
        }
    }

    $entregables = Get-OptionalProp -Obj $LayerObj -Name "entregables"
    if ($entregables) {
        foreach ($prop in $entregables.PSObject.Properties) {
            $slotKey = $prop.Name
            $patch = $prop.Value
            if (-not $SlotsMap.ContainsKey($slotKey)) {
                $SlotsMap[$slotKey] = @{
                    slot        = Get-OptionalProp -Obj $patch -Name "slot" -Default $slotKey
                    orden       = [int](Get-OptionalProp -Obj $patch -Name "orden" -Default 900)
                    descripcion = [string](Get-OptionalProp -Obj $patch -Name "descripcion" -Default $slotKey)
                    plantilla   = [string](Get-OptionalProp -Obj $patch -Name "plantilla" -Default "${slotKey}_{NIT}_{FACTURA}.pdf")
                    fuentes     = @(Get-OptionalProp -Obj $patch -Name "fuentes" -Default @($slotKey))
                    fuenteLista = [string](Get-OptionalProp -Obj $patch -Name "fuenteLista" -Default "")
                    obligatorio = [bool](Get-OptionalProp -Obj $patch -Name "obligatorio" -Default $false)
                }
            } else {
                $target = $SlotsMap[$slotKey]
                foreach ($field in @("slot", "orden", "descripcion", "plantilla", "fuentes", "fuenteLista", "obligatorio")) {
                    $p = $patch.PSObject.Properties[$field]
                    if ($null -ne $p) {
                        if ($field -eq "fuentes") {
                            $target[$field] = @($p.Value)
                        } else {
                            $target[$field] = $p.Value
                        }
                    }
                }
            }
        }
    }

    $vals = Get-OptionalProp -Obj $LayerObj -Name "validaciones"
    if ($vals) {
        foreach ($prop in $vals.PSObject.Properties) {
            $ValidacionesMap[$prop.Name] = [string]$prop.Value
        }
    }
}

function Resolve-EffectiveProfile {
    param(
        [Parameter(Mandatory = $true)]$Catalog,
        [Parameter(Mandatory = $true)][object[]]$ClassifiedDocs,
        [string]$EpsOverride = "auto",
        [string]$IngresoOverride = "auto"
    )

    $docTypes = @($ClassifiedDocs | ForEach-Object { $_.Type } | Select-Object -Unique)
    $normChunks = @($ClassifiedDocs | Where-Object { $_.NormText } | ForEach-Object { $_.NormText })
    $collapsedNorm = (($normChunks -join " ") -replace '\s+', ' ').Trim()

    # 1. Resolver EPS
    $selectedEps = $null
    $epsAuto = $true
    if (-not [string]::IsNullOrWhiteSpace($EpsOverride) -and $EpsOverride -ne "auto") {
        $selectedEps = $Catalog.EpsList | Where-Object { $_.id -eq $EpsOverride } | Select-Object -First 1
        if (-not $selectedEps) {
            throw "Perfil de EPS no encontrado: $EpsOverride"
        }
        $epsAuto = $false
    } else {
        $bestScore = 0
        foreach ($eps in $Catalog.EpsList) {
            if (Get-OptionalProp -Obj $eps -Name "esDefecto" -Default $false) { continue }
            $sc = Get-DetectionScore -RuleObj $eps -DocTypesPresent $docTypes -CollapsedNormText $collapsedNorm
            if ($sc -gt $bestScore) {
                $bestScore = $sc
                $selectedEps = $eps
            }
        }
        if (-not $selectedEps) {
            $selectedEps = $Catalog.EpsList | Where-Object { Get-OptionalProp -Obj $_ -Name "esDefecto" -Default $false } | Select-Object -First 1
        }
        if (-not $selectedEps -and $Catalog.EpsList.Count -gt 0) {
            $selectedEps = $Catalog.EpsList[0]
        }
    }

    # 2. Resolver Tipo de Ingreso
    $selectedIngreso = $null
    $ingresoAuto = $true
    if (-not [string]::IsNullOrWhiteSpace($IngresoOverride) -and $IngresoOverride -ne "auto") {
        $selectedIngreso = $Catalog.IngresoList | Where-Object { $_.id -eq $IngresoOverride } | Select-Object -First 1
        if (-not $selectedIngreso) {
            throw "Perfil de ingreso no encontrado: $IngresoOverride"
        }
        $ingresoAuto = $false
    } else {
        $bestIngScore = 0
        foreach ($ing in $Catalog.IngresoList) {
            if (Get-OptionalProp -Obj $ing -Name "esDefecto" -Default $false) { continue }
            $sc = Get-DetectionScore -RuleObj $ing -DocTypesPresent $docTypes -CollapsedNormText $collapsedNorm
            if ($sc -gt $bestIngScore) {
                $bestIngScore = $sc
                $selectedIngreso = $ing
            }
        }
        # Si hay DQX/RAN y no hay PDX, preferir perfil quirúrgico aunque la factura tenga texto neutro
        $defaultIng = $Catalog.IngresoList | Where-Object { Get-OptionalProp -Obj $_ -Name "esDefecto" -Default $false } | Select-Object -First 1
        if ($selectedIngreso -and $defaultIng) {
            $defaultScore = Get-DetectionScore -RuleObj $defaultIng -DocTypesPresent $docTypes -CollapsedNormText $collapsedNorm
            if ($defaultScore -ge $bestIngScore) {
                $selectedIngreso = $defaultIng
            }
        }
        if (-not $selectedIngreso) {
            $selectedIngreso = $defaultIng
        }
        if (-not $selectedIngreso -and $Catalog.IngresoList.Count -gt 0) {
            $selectedIngreso = $Catalog.IngresoList[0]
        }
    }

    # 3. Componer capas: Base -> EPS -> Ingreso
    $slotsMap = @{}
    $valsMap  = @{}
    Merge-ProfileLayer -SlotsMap $slotsMap -ValidacionesMap $valsMap -LayerObj $Catalog.Base
    Merge-ProfileLayer -SlotsMap $slotsMap -ValidacionesMap $valsMap -LayerObj $selectedEps
    Merge-ProfileLayer -SlotsMap $slotsMap -ValidacionesMap $valsMap -LayerObj $selectedIngreso

    $orderedSlots = @(
        $slotsMap.Values |
        Sort-Object { $_.orden }, { $_.slot } |
        ForEach-Object { [PSCustomObject]$_ }
    )

    $epsNombre = if ($selectedEps) { $selectedEps.nombre } else { "Base" }
    $ingNombre = if ($selectedIngreso) { $selectedIngreso.nombre } else { "Estándar" }

    return [PSCustomObject]@{
        EpsId         = if ($selectedEps) { $selectedEps.id } else { "base" }
        EpsNombre     = $epsNombre
        EpsAuto       = $epsAuto
        IngresoId     = if ($selectedIngreso) { $selectedIngreso.id } else { "general" }
        IngresoNombre = $ingNombre
        IngresoAuto   = $ingresoAuto
        Label         = "$epsNombre · $ingNombre"
        NitDefecto    = [string](Get-OptionalProp -Obj $Catalog.Base -Name "nitDefecto" -Default "839000356")
        Entregables   = $orderedSlots
        Validaciones  = $valsMap
    }
}

function Test-FolderMatchesProfile {
    param(
        [System.IO.FileInfo[]]$PdfFiles,
        [Parameter(Mandatory = $true)]$Profile
    )
    if ($PdfFiles.Count -eq 0) { return $false }

    $slotPatterns = @()
    foreach ($ent in $Profile.Entregables) {
        $slotPatterns += [PSCustomObject]@{
            Slot  = $ent.slot
            Regex = Get-TemplateRegex -Template $ent.plantilla
        }
    }

    $hasFev = $false
    $slotsSeen = New-Object System.Collections.Generic.HashSet[string]([StringComparer]::OrdinalIgnoreCase)

    foreach ($f in $PdfFiles) {
        $matchedSlot = $null
        foreach ($sp in $slotPatterns) {
            if ($f.Name -match $sp.Regex) {
                $matchedSlot = $sp.Slot
                break
            }
        }
        if (-not $matchedSlot) { return $false }
        if (-not $slotsSeen.Add($matchedSlot)) { return $false }
        if ($matchedSlot -eq "FEV") { $hasFev = $true }
    }

    return $hasFev
}

function Get-OrganizadorRuleMetadata {
    $docTypes = @(
        [PSCustomObject]@{ id = "FACTURA"; label = "Factura electrónica" },
        [PSCustomObject]@{ id = "ANEXO"; label = "Anexo de factura" },
        [PSCustomObject]@{ id = "FEV_LISTO"; label = "FEV unificado (Factura + Anexo)" },
        [PSCustomObject]@{ id = "CRC"; label = "Comprobante de ingreso / prestación" },
        [PSCustomObject]@{ id = "OPF"; label = "Fórmula u orden médica" },
        [PSCustomObject]@{ id = "VALIDADOR"; label = "Validador EPS (Sanitas)" },
        [PSCustomObject]@{ id = "DOC_S"; label = "Documento S" },
        [PSCustomObject]@{ id = "ADRES"; label = "Certificado ADRES" },
        [PSCustomObject]@{ id = "OFICIO"; label = "Oficio de trazabilidad / propuesta" },
        [PSCustomObject]@{ id = "PDE_LISTO"; label = "PDE ya consolidado" },
        [PSCustomObject]@{ id = "AUTORIZACION_FOMAG"; label = "Autorización FOMAG" },
        [PSCustomObject]@{ id = "CERTIFICADO_FOMAG"; label = "Certificado de plataforma FOMAG" },
        [PSCustomObject]@{ id = "OTRO_SOPORTE"; label = "Otro soporte (OTR)" },
        [PSCustomObject]@{ id = "OTR_LISTO"; label = "OTR ya consolidado" },
        [PSCustomObject]@{ id = "PDX"; label = "Ayudas e imágenes DX (PDX)" },
        [PSCustomObject]@{ id = "DQX"; label = "Informe quirúrgico (DQX)" },
        [PSCustomObject]@{ id = "RAN"; label = "Registro de anestesia (RAN)" }
    )

    $valCatalog = @(
        [PSCustomObject]@{ key = "factura_anexo_coinciden"; label = "Coincidencia Factura vs Anexo"; description = "Verifica que código FEV, admisión y paciente coincidan entre Factura y Anexo." },
        [PSCustomObject]@{ key = "admision_coincide"; label = "N° de admisión coincidente"; description = "Compara el número de admisión en CRC, DQX, RAN y PDX contra la factura." },
        [PSCustomObject]@{ key = "paciente_coincide"; label = "Documento del paciente coincidente"; description = "Comprueba que el documento del paciente coincida en todos los soportes del paquete." },
        [PSCustomObject]@{ key = "adres_activo"; label = "Estado ADRES activo"; description = "Alerta si el certificado ADRES muestra un estado distinto de ACTIVO." },
        [PSCustomObject]@{ key = "validador_eps"; label = "Validadores EPS vs CUPS facturados"; description = "Verifica estado APROBADA, duplicidad y cobertura de todos los CUPS del Anexo." },
        [PSCustomObject]@{ key = "validador_vs_encabezado"; label = "Validador vs encabezado de Factura"; description = "Compara la autorización seleccionada en el validador contra el encabezado de la factura." },
        [PSCustomObject]@{ key = "validador_grupo_servicio"; label = "Grupo de servicio en validador"; description = "Advierte si un procedimiento quirúrgico aparece bajo 01-CONSULTA EXTERNA." },
        [PSCustomObject]@{ key = "cups_en_dqx"; label = "CUPS en informes DQX"; description = "Verifica si los CUPS facturados aparecen en el texto de los informes quirúrgicos." },
        [PSCustomObject]@{ key = "cups_en_opf"; label = "CUPS en fórmula médica (OPF)"; description = "Verifica si los CUPS facturados se detectan en la fórmula u orden médica." },
        [PSCustomObject]@{ key = "faltante_crc"; label = "Falta comprobante (CRC)"; description = "Controla la ausencia del comprobante de ingreso o prestación de servicios." },
        [PSCustomObject]@{ key = "faltante_opf"; label = "Falta fórmula médica (OPF)"; description = "Controla la ausencia de la fórmula u orden médica." },
        [PSCustomObject]@{ key = "faltante_pde"; label = "Falta autorización / paquete PDE"; description = "Controla la ausencia de la autorización requerida para el entregable PDE." },
        [PSCustomObject]@{ key = "faltante_otr"; label = "Falta certificado / soporte OTR"; description = "Controla la ausencia del certificado o soportes del entregable OTR." },
        [PSCustomObject]@{ key = "faltante_pde_componentes"; label = "Componentes internos del PDE (Sanitas)"; description = "Reporta si falta Validador, documento S, ADRES u Oficio cuando no hay PDE listo." },
        [PSCustomObject]@{ key = "certificado_fomag_activo"; label = "Estado activo en certificado FOMAG"; description = "Verifica que la certificación FOMAG registre estado ACTIVO." },
        [PSCustomObject]@{ key = "autorizacion_fomag_vs_factura"; label = "Autorización FOMAG vs Factura"; description = "Compara el número de orden de la autorización FOMAG contra el encabezado de la factura." },
        [PSCustomObject]@{ key = "autorizacion_fomag_vs_cups"; label = "Autorización FOMAG vs CUPS"; description = "Verifica que el CUPS autorizado en FOMAG coincida con el Anexo facturado." }
    )

    return [PSCustomObject]@{
        documentTypes     = $docTypes
        validationCatalog = $valCatalog
    }
}

function Test-PathInsideRulesDir {
    param([string]$CandidatePath, [string]$BaseDir)
    $fullBase = [System.IO.Path]::GetFullPath($BaseDir).TrimEnd('\') + "\"
    $fullTarget = [System.IO.Path]::GetFullPath($CandidatePath)
    return $fullTarget.StartsWith($fullBase, [System.StringComparison]::OrdinalIgnoreCase)
}

function Write-RuleJsonAtomic {
    param([string]$TargetPath, $PayloadObj)
    $dir = Split-Path -Parent $TargetPath
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
    $json = ConvertTo-Json -InputObject $PayloadObj -Depth 10
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $tmpPath = Join-Path $dir (".tmp_" + [Guid]::NewGuid().ToString("N").Substring(0, 8) + ".json")
    try {
        [System.IO.File]::WriteAllText($tmpPath, $json, $utf8NoBom)
        Move-Item -LiteralPath $tmpPath -Destination $TargetPath -Force
    } finally {
        if (Test-Path -LiteralPath $tmpPath) {
            Remove-Item -LiteralPath $tmpPath -Force -ErrorAction SilentlyContinue
        }
    }
}

function Save-OrganizadorRuleProfile {
    param(
        [Parameter(Mandatory = $true)][string]$RulesRoot,
        [Parameter(Mandatory = $true)][string]$Scope,
        [Parameter(Mandatory = $true)]$RuleData
    )

    if ($Scope -notin @("base", "eps", "ingresos")) {
        throw "Ámbito de regla inválido: '$Scope'."
    }

    $resolvedRoot = (Resolve-Path -LiteralPath $RulesRoot -ErrorAction Stop).ProviderPath
    $idRaw = [string](Get-OptionalProp -Obj $RuleData -Name "id" -Default "")
    $id = if ($Scope -eq "base") { "base" } else { $idRaw.Trim().ToLowerInvariant() }

    if ($Scope -ne "base" -and -not ($id -match '^[a-z0-9][a-z0-9_-]{1,40}$')) {
        throw "El ID del perfil debe tener entre 2 y 41 caracteres (minúsculas, números, '-' o '_')."
    }

    $nombre = ([string](Get-OptionalProp -Obj $RuleData -Name "nombre" -Default "")).Trim()
    if ([string]::IsNullOrWhiteSpace($nombre)) {
        throw "El nombre del perfil es obligatorio."
    }

    $cleanEntregables = [ordered]@{}
    $rawEnt = Get-OptionalProp -Obj $RuleData -Name "entregables"
    if ($rawEnt) {
        foreach ($prop in $rawEnt.PSObject.Properties) {
            $slotKey = $prop.Name.Trim().ToUpperInvariant()
            if (-not ($slotKey -match '^[A-Z0-9_]{2,12}$')) {
                throw "Código de entregable inválido: '$slotKey'. Usa 2 a 12 caracteres (A-Z, 0-9, _)."
            }
            $val = $prop.Value
            $entry = [ordered]@{}
            if ($Scope -eq "base") {
                $entry["slot"] = $slotKey
            } else {
                $pSlot = Get-OptionalProp -Obj $val -Name "slot"
                if ($null -ne $pSlot) { $entry["slot"] = $slotKey }
            }

            $pOrden = Get-OptionalProp -Obj $val -Name "orden"
            if ($null -ne $pOrden) { $entry["orden"] = [int]$pOrden }

            $pDesc = Get-OptionalProp -Obj $val -Name "descripcion"
            if ($null -ne $pDesc -and -not [string]::IsNullOrWhiteSpace([string]$pDesc)) {
                $entry["descripcion"] = ([string]$pDesc).Trim()
            }

            $pPlantilla = Get-OptionalProp -Obj $val -Name "plantilla"
            if ($null -ne $pPlantilla -and -not [string]::IsNullOrWhiteSpace([string]$pPlantilla)) {
                $tpl = ([string]$pPlantilla).Trim()
                if ($tpl -match '[\\/]' -or $tpl.Contains("..") -or -not $tpl.EndsWith(".pdf", [System.StringComparison]::OrdinalIgnoreCase)) {
                    throw "La plantilla '$tpl' de '$slotKey' debe ser un nombre de archivo .pdf válido sin rutas."
                }
                $entry["plantilla"] = $tpl
            } elseif ($Scope -eq "base") {
                throw "La plantilla del entregable '$slotKey' es obligatoria en base."
            }

            $pFuentes = Get-OptionalProp -Obj $val -Name "fuentes"
            if ($null -ne $pFuentes) {
                $fuentesArr = [string[]]@($pFuentes | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ })
                $entry["fuentes"] = $fuentesArr
            }

            $pLista = Get-OptionalProp -Obj $val -Name "fuenteLista"
            if ($null -ne $pLista -and -not [string]::IsNullOrWhiteSpace([string]$pLista)) {
                $entry["fuenteLista"] = ([string]$pLista).Trim()
            }

            $pOblig = Get-OptionalProp -Obj $val -Name "obligatorio"
            if ($null -ne $pOblig) { $entry["obligatorio"] = [bool]$pOblig }

            if ($entry.Count -gt 0) {
                $cleanEntregables[$slotKey] = [PSCustomObject]$entry
            }
        }
    }

    $cleanVals = [ordered]@{}
    $rawVals = Get-OptionalProp -Obj $RuleData -Name "validaciones"
    if ($rawVals) {
        foreach ($prop in $rawVals.PSObject.Properties) {
            $sev = ([string]$prop.Value).Trim().ToLowerInvariant()
            if ($sev -notin @("error", "warning", "off")) {
                throw "Severidad inválida '$sev' para validación '$($prop.Name)'."
            }
            $cleanVals[$prop.Name] = $sev
        }
    }

    if ($Scope -eq "base") {
        $nitDef = ([string](Get-OptionalProp -Obj $RuleData -Name "nitDefecto" -Default "839000356")).Trim()
        if (-not ($nitDef -match '^[0-9]{5,15}$')) {
            throw "El NIT por defecto debe contener entre 5 y 15 dígitos."
        }
        $payload = [PSCustomObject]@{
            id           = "base"
            nombre       = $nombre
            nitDefecto   = $nitDef
            entregables  = [PSCustomObject]$cleanEntregables
            validaciones = [PSCustomObject]$cleanVals
        }
        $targetFile = Join-Path $resolvedRoot "base.json"
        if (-not (Test-PathInsideRulesDir -CandidatePath $targetFile -BaseDir $resolvedRoot)) {
            throw "Ruta de destino inválida."
        }
        Write-RuleJsonAtomic -TargetPath $targetFile -PayloadObj $payload
        return $id
    }

    $esDefecto = [bool](Get-OptionalProp -Obj $RuleData -Name "esDefecto" -Default $false)
    $rawDet = Get-OptionalProp -Obj $RuleData -Name "detectar"
    $detObj = [ordered]@{}
    if ($Scope -eq "eps") {
        $detObj["nitPagador"] = [string[]]@((Get-OptionalProp -Obj $rawDet -Name "nitPagador" -Default @()) | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ })
    }
    $detObj["texto"] = [string[]]@((Get-OptionalProp -Obj $rawDet -Name "texto" -Default @()) | ForEach-Object { ([string]$_).Trim().ToUpperInvariant() } | Where-Object { $_ })
    $detObj["tiposDocumento"] = [string[]]@((Get-OptionalProp -Obj $rawDet -Name "tiposDocumento" -Default @()) | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ })

    $excluirArr = [string[]]@((Get-OptionalProp -Obj $RuleData -Name "excluirEntregables" -Default @()) | ForEach-Object { ([string]$_).Trim().ToUpperInvariant() } | Where-Object { $_ })

    $payloadMap = [ordered]@{
        id        = $id
        nombre    = $nombre
    }
    if ($Scope -eq "eps") {
        $payloadMap["hereda"] = "base"
    }
    $payloadMap["esDefecto"] = $esDefecto
    $payloadMap["detectar"] = [PSCustomObject]$detObj
    if ($cleanEntregables.Count -gt 0) {
        $payloadMap["entregables"] = [PSCustomObject]$cleanEntregables
    }
    if ($excluirArr.Count -gt 0) {
        $payloadMap["excluirEntregables"] = $excluirArr
    }
    if ($cleanVals.Count -gt 0) {
        $payloadMap["validaciones"] = [PSCustomObject]$cleanVals
    }

    $scopeDir = Join-Path $resolvedRoot $Scope
    if (-not (Test-Path -LiteralPath $scopeDir -PathType Container)) {
        New-Item -ItemType Directory -Force -Path $scopeDir | Out-Null
    }
    $targetFile = Join-Path $scopeDir "$id.json"
    if (-not (Test-PathInsideRulesDir -CandidatePath $targetFile -BaseDir $resolvedRoot)) {
        throw "Ruta de destino fuera del directorio de reglas."
    }

    if ($esDefecto) {
        foreach ($sib in (Get-ChildItem -LiteralPath $scopeDir -Filter "*.json" -File)) {
            $sibObj = Read-JsonFileUtf8 -Path $sib.FullName
            if ($sibObj.id -ne $id -and (Get-OptionalProp -Obj $sibObj -Name "esDefecto" -Default $false)) {
                $sibObj.esDefecto = $false
                Write-RuleJsonAtomic -TargetPath $sib.FullName -PayloadObj $sibObj
            }
        }
    }

    Write-RuleJsonAtomic -TargetPath $targetFile -PayloadObj ([PSCustomObject]$payloadMap)
    return $id
}

function Remove-OrganizadorRuleProfile {
    param(
        [Parameter(Mandatory = $true)][string]$RulesRoot,
        [Parameter(Mandatory = $true)][string]$Scope,
        [Parameter(Mandatory = $true)][string]$Id
    )

    if ($Scope -eq "base") {
        throw "No se puede eliminar el perfil base."
    }
    if ($Scope -notin @("eps", "ingresos")) {
        throw "Ámbito de regla inválido: '$Scope'."
    }
    $cleanId = $Id.Trim().ToLowerInvariant()
    if (-not ($cleanId -match '^[a-z0-9][a-z0-9_-]{1,40}$')) {
        throw "ID de perfil inválido: '$Id'."
    }

    $resolvedRoot = (Resolve-Path -LiteralPath $RulesRoot -ErrorAction Stop).ProviderPath
    $scopeDir = Join-Path $resolvedRoot $Scope
    $targetFile = Join-Path $scopeDir "$cleanId.json"

    if (-not (Test-PathInsideRulesDir -CandidatePath $targetFile -BaseDir $scopeDir)) {
        throw "Ruta de perfil fuera del directorio permitido."
    }
    if (-not (Test-Path -LiteralPath $targetFile -PathType Leaf)) {
        throw "El perfil '$cleanId' no existe."
    }

    $obj = Read-JsonFileUtf8 -Path $targetFile
    if (Get-OptionalProp -Obj $obj -Name "esDefecto" -Default $false) {
        throw "No se puede eliminar el perfil predeterminado. Marca otro perfil como predeterminado primero."
    }

    Remove-Item -LiteralPath $targetFile -Force
}
