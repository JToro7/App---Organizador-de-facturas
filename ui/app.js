(function () {
  "use strict";

  var boot = window.__ORG_BOOT__ || {};
  var SESSION_TOKEN = boot.token || "";

  var DEFAULT_SLOT_DEFS = [
    { slot: "FEV", desc: "Factura + Anexo" },
    { slot: "CRC", desc: "Comprobante" },
    { slot: "OPF", desc: "Fórmula médica" },
    { slot: "PDE", desc: "Soportes EPS" },
    { slot: "OTR", desc: "Otros soportes" },
    { slot: "PDX", desc: "Ayudas DX" },
    { slot: "DQX", desc: "Procedimiento" },
    { slot: "RAN", desc: "Anestesia" }
  ];

  var state = {
    rootPath: "",
    mode: "SINGLE",
    folders: [],
    resultsByFolder: {},
    selectedFolder: "",
    filter: "ALL",
    search: "",
    activeJobId: null,
    pollTimer: null,
    isOrganizingWrite: false,
    pendingConfirmAction: null,
    viewMode: "packages"
  };

  var els = {
    pathForm: document.getElementById("pathForm"),
    folderInput: document.getElementById("folderInput"),
    btnBrowse: document.getElementById("btnBrowse"),
    btnScan: document.getElementById("btnScan"),
    nitInput: document.getElementById("nitInput"),
    selectEps: document.getElementById("selectEps"),
    selectIngreso: document.getElementById("selectIngreso"),
    btnRulesView: document.getElementById("btnRulesView"),
    btnUpdate: document.getElementById("btnUpdate"),
    btnBackToPackages: document.getElementById("btnBackToPackages"),
    packagesSubbar: document.getElementById("packagesSubbar"),
    packagesWorkspace: document.getElementById("packagesWorkspace"),
    rulesWorkspace: document.getElementById("rulesWorkspace"),
    btnTheme: document.getElementById("btnTheme"),
    btnSimulate: document.getElementById("btnSimulate"),
    btnOrganize: document.getElementById("btnOrganize"),
    chkKeepOriginals: document.getElementById("chkKeepOriginals"),
    chkForce: document.getElementById("chkForce"),
    forceCaution: document.getElementById("forceCaution"),
    scopeIndicator: document.getElementById("scopeIndicator"),
    btnOpenRoot: document.getElementById("btnOpenRoot"),
    searchInput: document.getElementById("searchInput"),
    filterBar: document.getElementById("filterBar"),
    cntAll: document.getElementById("cntAll"),
    cntErr: document.getElementById("cntErr"),
    cntWarn: document.getElementById("cntWarn"),
    cntOk: document.getElementById("cntOk"),
    cntSkip: document.getElementById("cntSkip"),
    queueList: document.getElementById("queueList"),
    alertBanner: document.getElementById("alertBanner"),
    alertText: document.getElementById("alertText"),
    btnDismissAlert: document.getElementById("btnDismissAlert"),
    emptyState: document.getElementById("emptyState"),
    btnEmptyBrowse: document.getElementById("btnEmptyBrowse"),
    batchSection: document.getElementById("batchSection"),
    statTotal: document.getElementById("statTotal"),
    statOk: document.getElementById("statOk"),
    statWarn: document.getElementById("statWarn"),
    statErr: document.getElementById("statErr"),
    progressPanel: document.getElementById("progressPanel"),
    progressPhase: document.getElementById("progressPhase"),
    progressFolder: document.getElementById("progressFolder"),
    progressFile: document.getElementById("progressFile"),
    progressCounter: document.getElementById("progressCounter"),
    progressFill: document.getElementById("progressFill"),
    btnStopJob: document.getElementById("btnStopJob"),
    inspector: document.getElementById("inspector"),
    inspFactura: document.getElementById("inspFactura"),
    inspStatusBadge: document.getElementById("inspStatusBadge"),
    inspProfileBadge: document.getElementById("inspProfileBadge"),
    inspPath: document.getElementById("inspPath"),
    inspNit: document.getElementById("inspNit"),
    inspAdmision: document.getElementById("inspAdmision"),
    inspPaciente: document.getElementById("inspPaciente"),
    inspCups: document.getElementById("inspCups"),
    btnInspOpenFolder: document.getElementById("btnInspOpenFolder"),
    btnInspReaudit: document.getElementById("btnInspReaudit"),
    btnInspOrganizeOne: document.getElementById("btnInspOrganizeOne"),
    issuesGrid: document.getElementById("issuesGrid"),
    errCard: document.getElementById("errCard"),
    errCount: document.getElementById("errCount"),
    errList: document.getElementById("errList"),
    warnCard: document.getElementById("warnCard"),
    warnCount: document.getElementById("warnCount"),
    warnList: document.getElementById("warnList"),
    blueprintSubtitle: document.getElementById("blueprintSubtitle"),
    planSummaryCount: document.getElementById("planSummaryCount"),
    blueprintRows: document.getElementById("blueprintRows"),
    unclassifiedCard: document.getElementById("unclassifiedCard"),
    unclassifiedCount: document.getElementById("unclassifiedCount"),
    unclassifiedList: document.getElementById("unclassifiedList"),
    confirmModal: document.getElementById("confirmModal"),
    modalTitle: document.getElementById("modalTitle"),
    modalScopeText: document.getElementById("modalScopeText"),
    modalModeText: document.getElementById("modalModeText"),
    modalForceText: document.getElementById("modalForceText"),
    btnModalCancel: document.getElementById("btnModalCancel"),
    btnModalConfirm: document.getElementById("btnModalConfirm")
  };

  function asArray(val) {
    if (Array.isArray(val)) return val;
    if (val === null || val === undefined) return [];
    return [val];
  }

  function clearEl(el) {
    while (el.firstChild) {
      el.removeChild(el.firstChild);
    }
  }

  function showError(msg) {
    els.alertText.textContent = msg;
    els.alertBanner.classList.remove("hidden");
  }

  function hideError() {
    els.alertBanner.classList.add("hidden");
    els.alertText.textContent = "";
  }

  function apiFetch(url, options) {
    var opts = options || {};
    var headers = Object.assign({}, opts.headers || {}, {
      "X-Session-Token": SESSION_TOKEN
    });
    if (opts.body && !headers["Content-Type"]) {
      headers["Content-Type"] = "application/json";
    }
    return fetch(url, {
      method: opts.method || "GET",
      headers: headers,
      body: opts.body
    }).then(function (resp) {
      return resp.json().catch(function () { return {}; }).then(function (data) {
        if (!resp.ok) {
          throw new Error(data.error || ("Error HTTP " + resp.status));
        }
        return data;
      });
    });
  }

  function classifyResultCategory(folderInfo, res) {
    if (!res) {
      return folderInfo.AlreadyOrganized ? "OMITIDA" : "PENDING";
    }
    if (res.Status === "ERROR") return "ERROR";
    if (res.Status === "OMITIDA") return "OMITIDA";
    var warns = asArray(res.Advertencias);
    if (res.Status === "OK_ADVERTENCIAS" || (res.Status === "SIMULACION_OK" && warns.length > 0)) {
      return "WARN";
    }
    if (res.Status === "OK" || res.Status === "SIMULACION_OK") return "OK";
    return "PENDING";
  }

  function statusLabel(folderInfo, res) {
    if (!res) {
      return folderInfo.AlreadyOrganized ? "Ya organizada" : "Sin auditar";
    }
    switch (res.Status) {
      case "OK": return "Organizada";
      case "OK_ADVERTENCIAS": return "Organizada con advertencias";
      case "SIMULACION_OK":
        return asArray(res.Advertencias).length > 0 ? "Simulación con advertencias" : "Simulación correcta";
      case "OMITIDA": return "Omitida (ya lista)";
      case "ERROR": return "Con errores críticos";
      case "CANCELADA": return "Cancelada";
      default: return res.Status || "Pendiente";
    }
  }

  function dotClassForCategory(cat) {
    if (cat === "OK") return "dot-ok";
    if (cat === "WARN") return "dot-warn";
    if (cat === "ERROR") return "dot-err";
    return "dot-skip";
  }

  function badgeClassForCategory(cat) {
    if (cat === "OK") return "status-ok";
    if (cat === "WARN") return "status-warn";
    if (cat === "ERROR") return "status-err";
    return "status-skip";
  }

  function formatActionLabel(action) {
    switch (action) {
      case "UNIR": return "Unir PDFs";
      case "RENOMBRAR": return "Renombrar";
      case "CONSERVAR": return "Conservar";
      case "YA_ORGANIZADA": return "Ya lista";
      default: return action || "";
    }
  }

  function updateControlsEnabled() {
    var hasFolders = state.folders.length > 0;
    var running = Boolean(state.activeJobId);

    els.btnBrowse.disabled = running;
    els.btnScan.disabled = running;
    els.folderInput.disabled = running;
    els.nitInput.disabled = running;
    els.selectEps.disabled = running;
    els.selectIngreso.disabled = running;
    els.btnRulesView.disabled = running;
    els.chkKeepOriginals.disabled = running;
    els.chkForce.disabled = running;

    els.btnSimulate.disabled = !hasFolders || running;
    els.btnOrganize.disabled = !hasFolders || running;
    els.btnOpenRoot.disabled = !state.rootPath;

    var hasSelected = Boolean(state.selectedFolder);
    els.btnInspReaudit.disabled = !hasSelected || running;
    els.btnInspOrganizeOne.disabled = !hasSelected || running;
    els.btnInspOpenFolder.disabled = !hasSelected;
  }

  function renderSummary() {
    var hasFolders = state.folders.length > 0;
    els.emptyState.classList.toggle("hidden", hasFolders);
    els.batchSection.classList.toggle("hidden", !hasFolders);

    if (!hasFolders) return;

    var audited = 0;
    var ok = 0;
    var warn = 0;
    var err = 0;
    var skip = 0;

    state.folders.forEach(function (f) {
      var res = state.resultsByFolder[f.FolderPath];
      if (!res) {
        if (f.AlreadyOrganized) skip++;
        return;
      }
      audited++;
      var cat = classifyResultCategory(f, res);
      if (cat === "OK") ok++;
      else if (cat === "WARN") warn++;
      else if (cat === "ERROR") err++;
      else if (cat === "OMITIDA") skip++;
    });

    els.statTotal.textContent = String(state.folders.length);
    els.statOk.textContent = String(ok + skip);
    els.statWarn.textContent = String(warn);
    els.statErr.textContent = String(err);

    els.cntAll.textContent = String(state.folders.length);
    els.cntErr.textContent = String(err);
    els.cntWarn.textContent = String(warn);
    els.cntOk.textContent = String(ok);
    els.cntSkip.textContent = String(skip);
  }

  function renderQueue() {
    clearEl(els.queueList);
    if (state.folders.length === 0) {
      var empty = document.createElement("div");
      empty.className = "queue-empty";
      empty.textContent = "Selecciona una carpeta para explorar sus facturas";
      els.queueList.appendChild(empty);
      return;
    }

    var q = state.search.trim().toLowerCase();
    var filtered = state.folders.filter(function (f) {
      var res = state.resultsByFolder[f.FolderPath];
      var cat = classifyResultCategory(f, res);
      if (state.filter !== "ALL" && cat !== state.filter) return false;
      if (q) {
        var hay = (f.RelativePath + " " + f.Name + " " + (res && res.Factura ? res.Factura : "")).toLowerCase();
        if (hay.indexOf(q) === -1) return false;
      }
      return true;
    });

    if (filtered.length === 0) {
      var noMatch = document.createElement("div");
      noMatch.className = "queue-empty";
      noMatch.textContent = "Ninguna factura coincide con el filtro actual";
      els.queueList.appendChild(noMatch);
      return;
    }

    filtered.forEach(function (f) {
      var res = state.resultsByFolder[f.FolderPath];
      var cat = classifyResultCategory(f, res);

      var btn = document.createElement("button");
      btn.type = "button";
      btn.className = "queue-item" + (f.FolderPath === state.selectedFolder ? " is-selected" : "");
      btn.setAttribute("role", "option");
      btn.setAttribute("aria-selected", f.FolderPath === state.selectedFolder ? "true" : "false");

      var left = document.createElement("div");
      left.className = "queue-item-left";

      var dot = document.createElement("span");
      dot.className = "status-dot " + dotClassForCategory(cat);

      var name = document.createElement("span");
      name.className = "queue-item-name mono";
      name.textContent = f.RelativePath;

      left.appendChild(dot);
      left.appendChild(name);

      var meta = document.createElement("span");
      meta.className = "queue-item-meta mono";
      if (res) {
        var errCount = asArray(res.Errores).length;
        var warnCount = asArray(res.Advertencias).length;
        if (errCount > 0) meta.textContent = errCount + " err";
        else if (warnCount > 0) meta.textContent = warnCount + " adv";
        else if (res.Status === "OMITIDA") meta.textContent = "Lista";
        else meta.textContent = "OK";
      } else {
        meta.textContent = f.PdfCount + " PDF";
      }

      btn.appendChild(left);
      btn.appendChild(meta);
      btn.addEventListener("click", function () {
        state.selectedFolder = f.FolderPath;
        renderQueue();
        renderInspector();
        updateControlsEnabled();
      });

      els.queueList.appendChild(btn);
    });
  }

  function createDocChip(src, clickable) {
    var chip = document.createElement("button");
    chip.type = "button";
    chip.className = "source-chip";
    chip.disabled = !clickable;

    var typeSpan = document.createElement("span");
    typeSpan.className = "source-type";
    typeSpan.textContent = src.Type || "PDF";

    var nameSpan = document.createElement("span");
    nameSpan.textContent = src.Name;

    chip.appendChild(typeSpan);
    chip.appendChild(nameSpan);

    if (typeof src.Pages === "number") {
      var pagesSpan = document.createElement("span");
      pagesSpan.className = "source-pages";
      pagesSpan.textContent = src.Pages + " p.";
      chip.appendChild(pagesSpan);
    }

    if (src.UsedOcr) {
      var ocrSpan = document.createElement("span");
      ocrSpan.className = "ocr-tag";
      ocrSpan.textContent = "OCR";
      chip.appendChild(ocrSpan);
    }

    if (clickable && src.Path) {
      chip.title = "Abrir PDF en visor predeterminado";
      chip.addEventListener("click", function () {
        openLocalPath(src.Path, "pdf");
      });
    }
    return chip;
  }

  function renderBlueprintFromPending(folderInfo) {
    clearEl(els.blueprintRows);
    var files = asArray(folderInfo.Files);
    els.planSummaryCount.textContent = files.length + " archivos detectados";
    els.blueprintSubtitle.textContent = folderInfo.AlreadyOrganized
      ? "Carpeta ya organizada según la estructura estándar"
      : "Pendiente de auditoría — ejecuta Simular auditoría para ver el plan completo";

    var pendingSlots = DEFAULT_SLOT_DEFS.filter(function (def) {
      if (def.slot === "OTR" || def.slot === "PDX") {
        return files.some(function (f) { return f.SlotPrefix === def.slot; });
      }
      return true;
    });

    pendingSlots.forEach(function (def) {
      var matched = files.filter(function (f) { return f.SlotPrefix === def.slot; });
      var row = document.createElement("div");
      row.className = "bp-row" + (matched.length === 0 ? " is-empty" : "");

      var slotCol = document.createElement("div");
      slotCol.className = "bp-slot";
      var tag = document.createElement("span");
      tag.className = "slot-tag mono";
      tag.textContent = def.slot;
      var desc = document.createElement("span");
      desc.className = "bp-slot-desc";
      desc.textContent = def.desc;
      slotCol.appendChild(tag);
      slotCol.appendChild(desc);

      var targetCol = document.createElement("div");
      targetCol.className = "bp-target";
      var targetName = document.createElement("span");
      targetName.className = "bp-target-name mono";
      targetName.textContent = matched.length > 0 ? matched[0].Name : "Sin analizar";
      targetCol.appendChild(targetName);

      var srcCol = document.createElement("div");
      srcCol.className = "bp-sources";
      if (matched.length > 0) {
        matched.forEach(function (m) {
          srcCol.appendChild(createDocChip({ Name: m.Name, Path: m.Path, Type: def.slot }, true));
        });
      }

      var actCol = document.createElement("div");
      var actTag = document.createElement("span");
      actTag.className = "action-tag";
      actTag.textContent = matched.length > 0 ? "Ya lista" : "Pendiente";
      actCol.appendChild(actTag);

      row.appendChild(slotCol);
      row.appendChild(targetCol);
      row.appendChild(srcCol);
      row.appendChild(actCol);
      els.blueprintRows.appendChild(row);
    });

    if (!folderInfo.AlreadyOrganized && files.length > 0) {
      els.unclassifiedCard.classList.remove("hidden");
      els.unclassifiedCount.textContent = String(files.length);
      clearEl(els.unclassifiedList);
      document.querySelector("#unclassifiedCard .section-title").textContent = "Archivos en la carpeta";
      document.querySelector("#unclassifiedCard .section-subtitle").textContent = "Haz clic en cualquier documento para abrirlo antes de auditar";
      files.forEach(function (f) {
        els.unclassifiedList.appendChild(createDocChip({ Name: f.Name, Path: f.Path, Type: "PDF" }, true));
      });
    } else {
      els.unclassifiedCard.classList.add("hidden");
    }
  }

  function renderInspector() {
    var folderInfo = state.folders.find(function (f) { return f.FolderPath === state.selectedFolder; });
    if (!folderInfo) {
      els.inspector.classList.add("hidden");
      return;
    }

    els.inspector.classList.remove("hidden");
    var res = state.resultsByFolder[folderInfo.FolderPath];
    var cat = classifyResultCategory(folderInfo, res);

    els.inspFactura.textContent = (res && res.Factura) ? res.Factura : folderInfo.Name;
    els.inspPath.textContent = folderInfo.FolderPath;
    els.inspStatusBadge.className = "status-badge " + badgeClassForCategory(cat);
    els.inspStatusBadge.textContent = statusLabel(folderInfo, res);

    if (!res) {
      els.inspProfileBadge.classList.add("hidden");
      els.inspProfileBadge.textContent = "";
      els.inspNit.textContent = els.nitInput.value || "839000356";
      els.inspAdmision.textContent = "—";
      els.inspPaciente.textContent = "—";
      clearEl(els.inspCups);
      var pendingNote = document.createElement("span");
      pendingNote.className = "meta-label";
      pendingNote.textContent = "Sin auditar";
      els.inspCups.appendChild(pendingNote);
      els.issuesGrid.classList.add("hidden");
      renderBlueprintFromPending(folderInfo);
      return;
    }

    if (res.Profile && res.Profile.Label) {
      els.inspProfileBadge.textContent = res.Profile.Label;
      els.inspProfileBadge.classList.remove("hidden");
    } else {
      els.inspProfileBadge.classList.add("hidden");
    }

    els.inspNit.textContent = res.Nit || "—";
    els.inspAdmision.textContent = res.Admision || "—";
    els.inspPaciente.textContent = res.Paciente || "—";

    clearEl(els.inspCups);
    var cupsFact = asArray(res.CupsFacturados);
    var cupsVal = asArray(res.CupsValidados);
    if (cupsFact.length === 0) {
      var noCups = document.createElement("span");
      noCups.className = "meta-label";
      noCups.textContent = res.Status === "OMITIDA" ? "No aplica (ya organizada)" : "Ninguno detectado";
      els.inspCups.appendChild(noCups);
    } else {
      var hasVals = cupsVal.length > 0 || asArray(res.Documents).some(function (d) {
        return d.Type === "VALIDADOR" || d.Type === "AUTORIZACION_FOMAG";
      });
      cupsFact.forEach(function (c) {
        var chip = document.createElement("span");
        var covered = cupsVal.indexOf(c) !== -1;
        chip.className = "cups-chip mono" + (hasVals ? (covered ? " is-covered" : " is-missing") : "");
        chip.textContent = c;
        els.inspCups.appendChild(chip);
      });
    }

    var errs = asArray(res.Errores);
    var warns = asArray(res.Advertencias);
    els.issuesGrid.classList.toggle("hidden", errs.length === 0 && warns.length === 0);

    els.errCard.classList.toggle("hidden", errs.length === 0);
    els.errCount.textContent = String(errs.length);
    clearEl(els.errList);
    errs.forEach(function (msg) {
      var li = document.createElement("li");
      li.textContent = msg;
      els.errList.appendChild(li);
    });

    els.warnCard.classList.toggle("hidden", warns.length === 0);
    els.warnCount.textContent = String(warns.length);
    clearEl(els.warnList);
    warns.forEach(function (msg) {
      var li = document.createElement("li");
      li.textContent = msg;
      els.warnList.appendChild(li);
    });

    var plan = asArray(res.Plan);
    els.planSummaryCount.textContent = plan.length + " entregables";
    els.blueprintSubtitle.textContent = res.Status === "OMITIDA"
      ? "Paquete ya organizado — haz clic en cualquier archivo para abrirlo"
      : (res.Simulated
        ? "Vista previa de simulación (no se han modificado archivos)"
        : "Resultado generado en: " + (res.OutputDir || res.Folder));

    clearEl(els.blueprintRows);
    var planBySlot = {};
    plan.forEach(function (p) { planBySlot[p.Slot] = p; });

    var activeSlotDefs = asArray(res.SlotDefs);
    if (activeSlotDefs.length === 0) {
      activeSlotDefs = DEFAULT_SLOT_DEFS;
    }

    activeSlotDefs.forEach(function (def) {
      var p = planBySlot[def.slot];
      var row = document.createElement("div");
      row.className = "bp-row" + (p ? "" : " is-empty");

      var slotCol = document.createElement("div");
      slotCol.className = "bp-slot";
      var tag = document.createElement("span");
      tag.className = "slot-tag mono";
      tag.textContent = def.slot;
      var desc = document.createElement("span");
      desc.className = "bp-slot-desc";
      desc.textContent = def.desc;
      slotCol.appendChild(tag);
      slotCol.appendChild(desc);

      var targetCol = document.createElement("div");
      targetCol.className = "bp-target";
      if (p) {
        if (p.OutputPath && p.Generated) {
          var linkBtn = document.createElement("button");
          linkBtn.type = "button";
          linkBtn.className = "bp-target-link";
          linkBtn.textContent = p.Target;
          linkBtn.title = "Abrir PDF generado";
          linkBtn.addEventListener("click", function () {
            openLocalPath(p.OutputPath, "pdf");
          });
          targetCol.appendChild(linkBtn);
        } else {
          var tName = document.createElement("span");
          tName.className = "bp-target-name mono";
          tName.textContent = p.Target;
          targetCol.appendChild(tName);
        }
        var tMeta = document.createElement("span");
        tMeta.className = "bp-target-meta mono";
        var pagesText = (p.VerifiedPages !== null && p.VerifiedPages !== undefined)
          ? (p.VerifiedPages + " páginas verificadas")
          : (p.TotalPages + " páginas previstas");
        tMeta.textContent = pagesText;
        targetCol.appendChild(tMeta);
      } else {
        var noneText = document.createElement("span");
        noneText.className = "bp-target-meta";
        noneText.textContent = "No presente en la carpeta";
        targetCol.appendChild(noneText);
      }

      var srcCol = document.createElement("div");
      srcCol.className = "bp-sources";
      if (p) {
        var originalsMoved = Boolean(p.Generated && res.OutputDir === res.Folder && p.Action !== "YA_ORGANIZADA");
        asArray(p.Sources).forEach(function (src) {
          srcCol.appendChild(createDocChip(src, !originalsMoved));
        });
      }

      var actCol = document.createElement("div");
      var actTag = document.createElement("span");
      actTag.className = "action-tag";
      actTag.textContent = p ? formatActionLabel(p.Action) : (def.obligatorio ? "Obligatorio" : "Opcional");
      actCol.appendChild(actTag);

      row.appendChild(slotCol);
      row.appendChild(targetCol);
      row.appendChild(srcCol);
      row.appendChild(actCol);
      els.blueprintRows.appendChild(row);
    });

    var unclass = asArray(res.Unclassified);
    els.unclassifiedCard.classList.toggle("hidden", unclass.length === 0);
    if (unclass.length > 0) {
      document.querySelector("#unclassifiedCard .section-title").textContent = "Archivos no clasificados";
      document.querySelector("#unclassifiedCard .section-subtitle").textContent = "Estos archivos no coinciden con las reglas del paquete y nunca serán eliminados";
      els.unclassifiedCount.textContent = String(unclass.length);
      clearEl(els.unclassifiedList);
      unclass.forEach(function (u) {
        els.unclassifiedList.appendChild(createDocChip({
          Name: u.Name,
          Path: u.Path,
          Type: "OTRO",
          Pages: u.Pages,
          UsedOcr: u.UsedOcr
        }, true));
      });
    }
  }

  function scanFolder(folderPath) {
    hideError();
    if (!folderPath || !folderPath.trim()) {
      showError("Ingresa o selecciona una ruta de carpeta.");
      return Promise.resolve();
    }
    return apiFetch("/api/scan", {
      method: "POST",
      body: JSON.stringify({ folder: folderPath.trim() })
    }).then(function (data) {
      state.rootPath = data.rootPath || folderPath.trim();
      state.mode = data.mode || "SINGLE";
      state.folders = asArray(data.folders);
      state.resultsByFolder = {};
      els.folderInput.value = state.rootPath;

      els.scopeIndicator.textContent = state.folders.length === 1
        ? "Carpeta individual (1 factura)"
        : ("Lote (" + state.folders.length + " carpetas)");

      state.selectedFolder = state.folders.length > 0 ? state.folders[0].FolderPath : "";
      renderSummary();
      renderQueue();
      renderInspector();
      updateControlsEnabled();
    }).catch(function (err) {
      showError(err.message);
    });
  }

  function openLocalPath(path, kind) {
    hideError();
    apiFetch("/api/open-path", {
      method: "POST",
      body: JSON.stringify({ path: path, kind: kind })
    }).catch(function (err) {
      showError(err.message);
    });
  }

  function startJob(mode, targetFolders) {
    hideError();
    if (!state.rootPath) return;

    state.isOrganizingWrite = (mode === "organizar");
    els.progressPanel.classList.remove("hidden");
    els.progressPhase.textContent = mode === "simular" ? "Simulando" : "Organizando";
    els.progressFolder.textContent = "";
    els.progressFile.textContent = "Iniciando...";
    els.progressCounter.textContent = "0 / " + (targetFolders ? targetFolders.length : state.folders.length);
    els.progressFill.style.transform = "scaleX(0)";

    apiFetch("/api/jobs/run", {
      method: "POST",
      body: JSON.stringify({
        rootFolder: state.rootPath,
        targetFolders: targetFolders || [],
        mode: mode,
        nit: els.nitInput.value.trim() || "839000356",
        epsProfile: els.selectEps.value || "auto",
        ingresoProfile: els.selectIngreso.value || "auto",
        conservarOriginales: els.chkKeepOriginals.checked,
        forzar: els.chkForce.checked
      })
    }).then(function (data) {
      state.activeJobId = data.jobId;
      updateControlsEnabled();
      pollJobStatus();
    }).catch(function (err) {
      state.isOrganizingWrite = false;
      els.progressPanel.classList.add("hidden");
      showError(err.message);
      updateControlsEnabled();
    });
  }

  function pollJobStatus() {
    if (!state.activeJobId) return;
    apiFetch("/api/jobs/" + encodeURIComponent(state.activeJobId)).then(function (job) {
      var total = job.total || 1;
      var completed = job.completed || 0;
      var ratio = Math.min(1, Math.max(0, completed / total));

      els.progressPhase.textContent = job.currentPhase || "Procesando";
      els.progressFolder.textContent = job.currentFolder || "";
      els.progressFile.textContent = job.currentFile || "";
      els.progressCounter.textContent = completed + " / " + total;
      els.progressFill.style.transform = "scaleX(" + ratio + ")";

      var items = asArray(job.items);
      items.forEach(function (item) {
        state.resultsByFolder[item.Folder] = item;
      });

      renderSummary();
      renderQueue();
      renderInspector();

      if (job.status === "Running") {
        state.pollTimer = setTimeout(pollJobStatus, 350);
      } else {
        state.activeJobId = null;
        state.isOrganizingWrite = false;
        els.progressPanel.classList.add("hidden");
        if (job.status === "Failed" && job.error) {
          showError(job.error);
        }
        updateControlsEnabled();
      }
    }).catch(function (err) {
      state.activeJobId = null;
      state.isOrganizingWrite = false;
      els.progressPanel.classList.add("hidden");
      showError(err.message);
      updateControlsEnabled();
    });
  }

  function openGenericConfirm(cfg) {
    els.modalTitle.textContent = cfg.title || "Confirmar acción";
    els.modalScopeText.textContent = cfg.scopeText || "";
    els.modalModeText.textContent = cfg.modeText || "";
    if (cfg.cautionText) {
      els.modalForceText.textContent = cfg.cautionText;
      els.modalForceText.classList.remove("hidden");
    } else {
      els.modalForceText.classList.add("hidden");
    }
    els.btnModalConfirm.textContent = cfg.confirmLabel || "Confirmar";
    state.pendingConfirmAction = cfg.onConfirm || null;
    els.confirmModal.classList.remove("hidden");
    els.btnModalConfirm.focus();
  }

  function openConfirmModal(targetFolders) {
    var count = targetFolders && targetFolders.length > 0 ? targetFolders.length : state.folders.length;
    var keep = els.chkKeepOriginals.checked;
    var force = els.chkForce.checked;

    openGenericConfirm({
      title: "Confirmar organización de archivos",
      scopeText: count === 1
        ? "Se procesará 1 carpeta de factura."
        : ("Se procesarán " + count + " carpetas del lote (las carpetas ya organizadas se omitirán)."),
      modeText: keep
        ? "Los archivos generados se guardarán en la subcarpeta _organizado conservando los originales intactos."
        : "Los archivos originales clasificados serán reemplazados por los PDFs consolidados tras verificar el conteo de páginas.",
      cautionText: force
        ? "Atención: la opción 'Forzar con errores' está activa. Se generarán los PDFs incluso si existen errores críticos de validación."
        : "",
      confirmLabel: "Confirmar y organizar",
      onConfirm: function () {
        startJob("organizar", targetFolders);
      }
    });
  }

  function closeConfirmModal() {
    els.confirmModal.classList.add("hidden");
    state.pendingConfirmAction = null;
  }

  function browseFolder() {
    hideError();
    apiFetch("/api/browse-folder", {
      method: "POST",
      body: JSON.stringify({ currentPath: els.folderInput.value.trim() || state.rootPath })
    }).then(function (data) {
      if (!data.canceled && data.path) {
        els.folderInput.value = data.path;
        scanFolder(data.path);
      }
    }).catch(function (err) {
      showError(err.message);
    });
  }

  // Event wiring
  els.pathForm.addEventListener("submit", function (e) {
    e.preventDefault();
    scanFolder(els.folderInput.value);
  });

  els.btnBrowse.addEventListener("click", browseFolder);
  els.btnEmptyBrowse.addEventListener("click", browseFolder);
  els.btnDismissAlert.addEventListener("click", hideError);

  els.btnTheme.addEventListener("click", function () {
    var current = document.documentElement.getAttribute("data-theme") === "dark" ? "dark" : "light";
    var next = current === "dark" ? "light" : "dark";
    document.documentElement.setAttribute("data-theme", next);
    try { localStorage.setItem("org_theme", next); } catch (e) {}
  });

  els.chkForce.addEventListener("change", function () {
    els.forceCaution.classList.toggle("hidden", !els.chkForce.checked);
  });

  els.btnOpenRoot.addEventListener("click", function () {
    if (state.rootPath) openLocalPath(state.rootPath, "folder");
  });

  els.btnSimulate.addEventListener("click", function () {
    startJob("simular", []);
  });

  els.btnOrganize.addEventListener("click", function () {
    openConfirmModal([]);
  });

  els.btnInspOpenFolder.addEventListener("click", function () {
    if (state.selectedFolder) openLocalPath(state.selectedFolder, "folder");
  });

  els.btnInspReaudit.addEventListener("click", function () {
    if (state.selectedFolder) startJob("simular", [state.selectedFolder]);
  });

  els.btnInspOrganizeOne.addEventListener("click", function () {
    if (state.selectedFolder) openConfirmModal([state.selectedFolder]);
  });

  els.btnStopJob.addEventListener("click", function () {
    if (!state.activeJobId) return;
    apiFetch("/api/jobs/" + encodeURIComponent(state.activeJobId) + "/cancel", { method: "POST" }).catch(function () {});
  });

  els.btnModalCancel.addEventListener("click", closeConfirmModal);
  els.btnModalConfirm.addEventListener("click", function () {
    var fn = state.pendingConfirmAction;
    closeConfirmModal();
    if (fn) fn();
  });

  els.confirmModal.addEventListener("click", function (e) {
    if (e.target === els.confirmModal) closeConfirmModal();
  });

  document.addEventListener("keydown", function (e) {
    if (e.key === "Escape" && !els.confirmModal.classList.contains("hidden")) {
      closeConfirmModal();
    }
  });

  els.searchInput.addEventListener("input", function () {
    state.search = els.searchInput.value;
    renderQueue();
  });

  els.filterBar.addEventListener("click", function (e) {
    var btn = e.target.closest(".filter-chip");
    if (!btn) return;
    state.filter = btn.getAttribute("data-filter") || "ALL";
    Array.prototype.forEach.call(els.filterBar.querySelectorAll(".filter-chip"), function (c) {
      c.classList.toggle("is-active", c === btn);
    });
    renderQueue();
  });

  // Heartbeat and clean shutdown
  setInterval(function () {
    apiFetch("/api/heartbeat", { method: "POST" }).catch(function () {});
  }, 4000);

  window.addEventListener("beforeunload", function (e) {
    if (state.isOrganizingWrite && state.activeJobId) {
      e.preventDefault();
      e.returnValue = "";
    }
  });

  window.addEventListener("pagehide", function () {
    if (navigator.sendBeacon) {
      navigator.sendBeacon("/api/shutdown?token=" + encodeURIComponent(SESSION_TOKEN));
    }
  });

  function setViewMode(mode, ruleScope, ruleId) {
    state.viewMode = mode;
    var isRules = (mode === "rules");
    els.packagesSubbar.classList.toggle("hidden", isRules);
    els.packagesWorkspace.classList.toggle("hidden", isRules);
    els.rulesWorkspace.classList.toggle("hidden", !isRules);
    if (isRules && rulesEditor) {
      rulesEditor.open(ruleScope, ruleId);
    }
  }

  function populateSelectOptions(selectEl, items) {
    var prev = selectEl.value || "auto";
    clearEl(selectEl);
    var autoOpt = document.createElement("option");
    autoOpt.value = "auto";
    autoOpt.textContent = "Automático";
    selectEl.appendChild(autoOpt);

    var stillExists = (prev === "auto");
    asArray(items).forEach(function (item) {
      var opt = document.createElement("option");
      opt.value = item.id;
      opt.textContent = item.nombre;
      selectEl.appendChild(opt);
      if (item.id === prev) stillExists = true;
    });
    selectEl.value = stillExists ? prev : "auto";
  }

  function applyRulesCatalog(data) {
    populateSelectOptions(els.selectEps, data.eps);
    populateSelectOptions(els.selectIngreso, data.ingresos);
  }

  var rulesEditor = window.OrgRulesEditor
    ? window.OrgRulesEditor.init({
        apiFetch: apiFetch,
        openConfirm: openGenericConfirm,
        onRulesUpdated: function (freshRules) {
          applyRulesCatalog(freshRules);
        }
      })
    : null;

  els.btnRulesView.addEventListener("click", function () {
    setViewMode(state.viewMode === "rules" ? "packages" : "rules");
  });

  els.btnBackToPackages.addEventListener("click", function () {
    setViewMode("packages");
  });

  function loadRuleCatalog() {
    return apiFetch("/api/rules").then(function (data) {
      applyRulesCatalog(data);
      if (rulesEditor) {
        rulesEditor.setCatalog(data);
      }
    }).catch(function () {});
  }

  function checkForUpdates() {
    if (!els.btnUpdate) return;
    apiFetch("/api/update/check").then(function (data) {
      if (!data || !data.ok || !data.hasUpdate || data.isGitRepo) {
        els.btnUpdate.hidden = true;
        return;
      }
      var shortSha = data.latestSha ? String(data.latestSha).slice(0, 7) : "";
      var msg = data.latestMessage ? " — " + data.latestMessage : "";
      els.btnUpdate.title = "Nueva versión disponible (" + shortSha + msg + ")";
      els.btnUpdate.dataset.sha = shortSha;
      els.btnUpdate.dataset.message = data.latestMessage || "";
      els.btnUpdate.hidden = false;
    }).catch(function () {});
  }

  if (els.btnUpdate) {
    els.btnUpdate.addEventListener("click", function () {
      var sha = els.btnUpdate.dataset.sha || "";
      var msg = els.btnUpdate.dataset.message || "";
      var detail = sha ? ("Versión " + sha + (msg ? ": " + msg : "") + ". ") : "";
      openGenericConfirm({
        title: "Actualizar aplicación",
        body: detail + "Se descargará la última versión desde GitHub y la ventana se reiniciará automáticamente. Tus reglas personalizadas se conservarán.",
        confirmLabel: "Actualizar ahora",
        onConfirm: function () {
          els.btnUpdate.disabled = true;
          apiFetch("/api/update/apply", { method: "POST", body: "{}" })
            .then(function () {
              document.body.innerHTML = '<div style="display:flex;align-items:center;justify-content:center;height:100vh;font-family:system-ui,sans-serif;color:var(--text-primary,#1f2937)">Actualizando aplicación, reiniciando en unos segundos…</div>';
            })
            .catch(function (err) {
              els.btnUpdate.disabled = false;
              alert((err && err.message) ? err.message : "No se pudo iniciar la actualización.");
            });
        }
      });
    });
  }

  // Initial state
  updateControlsEnabled();
  checkForUpdates();
  loadRuleCatalog().then(function () {
    var h = window.location.hash || "";
    if (h.indexOf("#reglas") === 0) {
      var parts = h.split("/");
      setViewMode("rules", parts[1] || "", parts[2] || "");
    }
  });
  if (boot.initialFolder) {
    els.folderInput.value = boot.initialFolder;
    scanFolder(boot.initialFolder);
  }
})();
