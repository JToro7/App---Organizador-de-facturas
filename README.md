# GabaFolio — Organizador de Paquetes de Facturación (Clínica Maicao)

Herramienta portable y reutilizable para validar, unir y renombrar paquetes de facturación médica usando un motor extensible de perfiles por **EPS** y **tipo de ingreso**.

## Motor de reglas (`reglas/`)
Las reglas se configuran en archivos JSON componibles sin modificar el código base:

1. **`reglas/base.json`**: Reglas base de Clínica Maicao (coincidencia Factura/Anexo, admisión, documento del paciente y severidades por defecto).
2. **`reglas/eps/*.json`**: Reglas por aseguradora/pagador:
   - `sanitas.json` *(por defecto)*: `FEV_<FACTURA>.pdf` y `PDE_<NIT>_<FACTURA>.pdf` (Validadores EPS → `S` → ADRES → Oficio).
   - `fomag.json`: `FEV_<NIT>_<FACTURA>.pdf`, `CRC`, `OPF`, `PDE` (solo Autorización FOMAG), y `OTR_<NIT>_<FACTURA>.pdf` (Certificado de plataforma FOMAG y otros soportes), todos obligatorios.
3. **`reglas/ingresos/*.json`**: Reglas por tipo de ingreso o atención:
   - `ambulatorio_cirugia.json` *(por defecto)*: Incluye `DQX_<NIT>_<FACTURA>.pdf` (Informe quirúrgico) y `RAN_<NIT>_<FACTURA>.pdf` (Anestesia).
   - `consulta_externa.json`: Excluye `DQX`/`RAN` e incluye `PDX_<NIT>_<FACTURA>.pdf` (Ayudas e imágenes diagnósticas).

Para agregar una nueva EPS o tipo de ingreso, crea un archivo `.json` en `reglas/eps/` o `reglas/ingresos/` definiendo `detectar`, `entregables`, `excluirEntregables` y `validaciones`.

## Validaciones automáticas
- **Detección automática de perfil:** Identifica la EPS pagadora y el tipo de ingreso por carpeta (o permite forzarlos desde la UI o CLI).
- **Factura y Anexo:** verifica coincidencia de código de factura, N° de admisión y documento del paciente.
- **Admisión y Paciente:** valida coincidencia en todos los soportes del paquete (`CRC`, `OPF`, `PDX`, `DQX`, `RAN`, `Validadores`, `S`, `ADRES`, autorización y certificado FOMAG).
- **OCR automático:** si un PDF viene escaneado como imagen (o falla la extracción directa), utiliza el OCR nativo en español de Windows automáticamente.
- **Autorizaciones:**
  - En **Sanitas**, valida que la autorización seleccionada en cada validador esté `APROBADA`, no esté duplicada y cubra los CUPS del Anexo.
  - En **FOMAG**, cruza el N° de orden y CUPS de la autorización contra la factura y verifica el estado del certificado FOMAG.

## Cómo usarlo

El sistema detecta automáticamente si le pasas:
- **Una sola carpeta de factura** (ej. `FEV346730`), o
- **Una carpeta de lote** (ej. `\\Serverinfo\...\0100131428` o `NOVIEMBRE\`) que contiene múltiples subcarpetas de facturas: procesa cada subcarpeta como espacio independiente, omite las que ya cumplen su perfil y aísla errores críticos sin detener el resto.

### Opción 1 — Interfaz gráfica de escritorio (recomendada)
Haz doble clic en `Organizador_UI.bat` (o arrastra una carpeta de factura o lote sobre `Organizador_UI.bat`).

Desde la ventana gráfica puedes:
- Seleccionar carpetas locales o de red con el diálogo nativo de Windows (`Examinar`).
- Abrir el editor visual **Reglas** para crear, duplicar, editar o eliminar perfiles de EPS y de tipo de ingreso (criterios de detección, entregables, plantillas de nombre y severidades de validación) sin editar archivos JSON manualmente.
- Dejar `EPS` e `Ingreso` en `Automático` o elegir un perfil específico.
- Alternar entre **tema claro** y **tema oscuro**.
- Ejecutar **Simular auditoría** antes de modificar archivos y revisar errores, advertencias, cruce de CUPS y el plano de ensamblaje.
- Abrir la carpeta o cualquier PDF directamente con un clic, re-auditar tras corregir un archivo u organizar una sola factura o todo el lote.

### Opción 2 — Consola rápida (arrastrar y soltar)
Arrastra la carpeta de una factura o de un lote completo directamente sobre `Organizar_Carpeta.bat`, o haz doble clic en `Organizar_Carpeta.bat` y pega la ruta (local o de red `\\Servidor\...`).

### Opción 3 — Desde PowerShell
```powershell
# Detección automática de EPS y tipo de ingreso:
.\organizar_factura.ps1 -Carpeta "C:\Users\HGABALO\Desktop\Prueba\FEV345580" -Simular

# Forzar perfil específico de EPS o ingreso:
.\organizar_factura.ps1 -Carpeta "C:\Ruta\FEV345580" -PerfilEps fomag -TipoIngreso consulta_externa

# Organizar en subcarpeta "_organizado" conservando originales:
.\organizar_factura.ps1 -Carpeta "C:\Ruta\FEV346730" -ConservarOriginales

# Forzar ejecución aunque existan errores críticos:
.\organizar_factura.ps1 -Carpeta "C:\Ruta\FEV346730" -Forzar
```

## Requisitos
- Windows 10 / 11 (usa PowerShell, Microsoft Edge en modo aplicación y OCR nativo de Windows).
- No requiere instalar Python, Node.js ni programas adicionales: las librerías (`PdfPig` y `qpdf`) están incluidas en la subcarpeta `lib\`.

## Actualizaciones automáticas
Las copias portables (descargadas sin `.git`) verifican automáticamente si hay nuevos commits en la rama `main` del repositorio público al abrir `Organizador_UI.bat` o `Organizar_Carpeta.bat`, descargan los cambios y conservan las reglas personalizadas en `reglas/`. También puedes ejecutar `.\actualizar.ps1` manualmente desde PowerShell.
