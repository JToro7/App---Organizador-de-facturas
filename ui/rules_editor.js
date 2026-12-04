(function () {
  "use strict";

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

  function cloneObj(obj) {
    return JSON.parse(JSON.stringify(obj));
  }

  function severityLabel(sev) {
    if (sev === "error") return "Error crítico";
    if (sev === "warning") return "Advertencia";
    if (sev === "off") return "Desactivada";
    return sev || "—";
  }

  window.OrgRulesEditor = {
    init: function (deps) {
      var apiFetch = deps.apiFetch;
      var onRulesUpdated = deps.onRulesUpdated;
      var openConfirm = deps.openConfirm;

      var state = {
        catalog: null,
        selectedScope: "base",
        selectedId: "base",
        isNew: false,
        draft: null
      };

      var els = {
        navBase: document.getElementById("rulesNavBase"),
        navEps: document.getElementById("rulesNavEps"),
        navIngresos: document.getElementById("rulesNavIngresos"),
        btnNewEps: document.getElementById("btnNewEps"),
        btnNewIngreso: document.getElementById("btnNewIngreso"),
        banner: document.getElementById("rulesBanner"),
        bannerText: document.getElementById("rulesBannerText"),
        btnDismissBanner: document.getElementById("btnDismissRulesBanner"),
        title: document.getElementById("ruleEditorTitle"),
        scopeBadge: document.getElementById("ruleScopeBadge"),
        subtitle: document.getElementById("ruleEditorSubtitle"),
        btnDuplicate: document.getElementById("btnRuleDuplicate"),
        btnDelete: document.getElementById("btnRuleDelete"),
        btnSave: document.getElementById("btnRuleSave"),
        idInput: document.getElementById("ruleIdInput"),
        nameInput: document.getElementById("ruleNameInput"),
        baseNitWrap: document.getElementById("ruleBaseNitWrap"),
        baseNitInput: document.getElementById("ruleBaseNitInput"),
        defaultWrap: document.getElementById("ruleDefaultWrap"),
        defaultChk: document.getElementById("ruleDefaultChk"),
        detectSection: document.getElementById("ruleDetectSection"),
        nitsWrap: document.getElementById("ruleNitsWrap"),
        nitsInput: document.getElementById("ruleNitsInput"),
        keywordsInput: document.getElementById("ruleKeywordsInput"),
        detectDocTypes: document.getElementById("ruleDetectDocTypes"),
        previewStrip: document.getElementById("rulePreviewStrip"),
        deliverablesList: document.getElementById("ruleDeliverablesList"),
        btnAddDeliverable: document.getElementById("btnAddDeliverable"),
        excludeSection: document.getElementById("ruleExcludeSection"),
        excludeGrid: document.getElementById("ruleExcludeGrid"),
        validationsBody: document.getElementById("ruleValidationsBody")
      };

      function showBanner(msg, isSuccess) {
        els.bannerText.textContent = msg;
        els.banner.classList.remove("hidden");
        els.banner.classList.toggle("banner-ok", Boolean(isSuccess));
      }

      function hideBanner() {
        els.banner.classList.add("hidden");
        els.banner.classList.remove("banner-ok");
        els.bannerText.textContent = "";
      }

      function normalizeRuleForDraft(scope, raw) {
        var r = cloneObj(raw || {});
        var entRows = [];
        if (r.entregables) {
          Object.keys(r.entregables).forEach(function (key) {
            var v = r.entregables[key] || {};
            entRows.push({
              slot: (v.slot || key || "").toUpperCase(),
              orden: typeof v.orden === "number" ? v.orden : null,
              descripcion: v.descripcion || "",
              plantilla: v.plantilla || "",
              fuentes: asArray(v.fuentes),
              fuenteLista: v.fuenteLista || "",
              obligatorio: typeof v.obligatorio === "boolean" ? v.obligatorio : false
            });
          });
        }
        entRows.sort(function (a, b) { return (a.orden !== null ? a.orden : 999) - (b.orden !== null ? b.orden : 999); });

        var det = r.detectar || {};
        return {
          scope: scope,
          id: r.id || "",
          nombre: r.nombre || "",
          nitDefecto: r.nitDefecto || "839000356",
          esDefecto: Boolean(r.esDefecto),
          detectar: {
            nitPagador: asArray(det.nitPagador),
            texto: asArray(det.texto),
            tiposDocumento: asArray(det.tiposDocumento)
          },
          entregables: entRows,
          excluirEntregables: asArray(r.excluirEntregables),
          validaciones: cloneObj(r.validaciones || {})
        };
      }

      function findRule(scope, id) {
        if (!state.catalog) return null;
        if (scope === "base") return state.catalog.base;
        var list = scope === "eps" ? asArray(state.catalog.eps) : asArray(state.catalog.ingresos);
        return list.find(function (x) { return x.id === id; }) || null;
      }

      function selectProfile(scope, id) {
        hideBanner();
        var found = findRule(scope, id);
        if (!found) return;
        state.selectedScope = scope;
        state.selectedId = id;
        state.isNew = false;
        state.draft = normalizeRuleForDraft(scope, found);
        renderAll();
      }

      function createNewProfile(scope) {
        hideBanner();
        state.selectedScope = scope;
        state.selectedId = "";
        state.isNew = true;
        state.draft = normalizeRuleForDraft(scope, {
          id: "",
          nombre: "",
          esDefecto: false,
          detectar: { nitPagador: [], texto: [], tiposDocumento: [] },
          entregables: {},
          excluirEntregables: [],
          validaciones: {}
        });
        renderAll();
        els.idInput.focus();
      }

      function duplicateCurrent() {
        if (!state.draft) return;
        hideBanner();
        var targetScope = state.selectedScope === "base" ? "eps" : state.selectedScope;
        var copy = cloneObj(state.draft);
        copy.scope = targetScope;
        copy.id = (copy.id ? copy.id + "_copia" : "nuevo_perfil").replace(/[^a-z0-9_-]/g, "_");
        copy.nombre = (copy.nombre || "Nuevo perfil") + " (Copia)";
        copy.esDefecto = false;
        state.selectedScope = targetScope;
        state.selectedId = copy.id;
        state.isNew = true;
        state.draft = copy;
        renderAll();
        els.idInput.focus();
      }

      function renderNavGroup(container, scope, items) {
        clearEl(container);
        items.forEach(function (item) {
          var btn = document.createElement("button");
          btn.type = "button";
          var selected = !state.isNew && state.selectedScope === scope && state.selectedId === item.id;
          btn.className = "rules-nav-item" + (selected ? " is-selected" : "");

          var nameSpan = document.createElement("span");
          nameSpan.className = "rules-nav-name";
          nameSpan.textContent = item.nombre || item.id;
          btn.appendChild(nameSpan);

          if (item.esDefecto) {
            var tag = document.createElement("span");
            tag.className = "rules-nav-tag";
            tag.textContent = "Defecto";
            btn.appendChild(tag);
          }

          btn.addEventListener("click", function () {
            selectProfile(scope, item.id);
          });
          container.appendChild(btn);
        });
      }

      function renderNav() {
        if (!state.catalog) return;
        renderNavGroup(els.navBase, "base", [state.catalog.base]);
        renderNavGroup(els.navEps, "eps", asArray(state.catalog.eps));
        renderNavGroup(els.navIngresos, "ingresos", asArray(state.catalog.ingresos));
      }

      function getAllKnownSlots() {
        var map = {};
        var order = [];
        if (state.catalog && state.catalog.base && state.catalog.base.entregables) {
          Object.keys(state.catalog.base.entregables).forEach(function (k) {
            map[k] = state.catalog.base.entregables[k].descripcion || k;
            order.push(k);
          });
        }
        ["OTR", "PDX", "DQX", "RAN"].forEach(function (k) {
          if (!map[k]) {
            map[k] = k;
            order.push(k);
          }
        });
        return order.map(function (k) { return { slot: k, desc: map[k] }; });
      }

      function renderPreview() {
        clearEl(els.previewStrip);
        if (!state.draft || !state.catalog) return;

        var nitSample = (state.catalog.base && state.catalog.base.nitDefecto) || "839000356";
        var factSample = "FEV123456";
        var effective = {};

        if (state.draft.scope !== "base" && state.catalog.base && state.catalog.base.entregables) {
          Object.keys(state.catalog.base.entregables).forEach(function (k) {
            var b = state.catalog.base.entregables[k];
            effective[k] = { slot: k, plantilla: b.plantilla, orden: b.orden || 90 };
          });
        }

        asArray(state.draft.excluirEntregables).forEach(function (ex) {
          delete effective[ex];
        });

        state.draft.entregables.forEach(function (row) {
          if (!row.slot) return;
          var prev = effective[row.slot] || { slot: row.slot, orden: row.orden !== null ? row.orden : 90 };
          effective[row.slot] = {
            slot: row.slot,
            plantilla: row.plantilla || prev.plantilla || (row.slot + "_{NIT}_{FACTURA}.pdf"),
            orden: row.orden !== null ? row.orden : prev.orden
          };
        });

        var list = Object.keys(effective).map(function (k) { return effective[k]; });
        list.sort(function (a, b) { return a.orden - b.orden; });

        if (list.length === 0) {
          var empty = document.createElement("span");
          empty.className = "meta-label";
          empty.textContent = "Sin entregables configurados";
          els.previewStrip.appendChild(empty);
          return;
        }

        list.forEach(function (item) {
          var pill = document.createElement("span");
          pill.className = "preview-item mono";
          pill.textContent = (item.plantilla || "").replace("{NIT}", nitSample).replace("{FACTURA}", factSample);
          els.previewStrip.appendChild(pill);
        });
      }

      function renderDeliverables() {
        clearEl(els.deliverablesList);
        if (!state.draft) return;

        var docTypes = asArray(state.catalog && state.catalog.metadata && state.catalog.metadata.documentTypes);

        if (state.draft.entregables.length === 0) {
          var empty = document.createElement("div");
          empty.className = "meta-label";
          empty.textContent = state.draft.scope === "base"
            ? "Agrega entregables base."
            : "Este perfil hereda todos los entregables base. Pulsa 'Agregar entregable' solo si deseas sobrescribir o añadir uno nuevo.";
          els.deliverablesList.appendChild(empty);
          renderPreview();
          return;
        }

        state.draft.entregables.forEach(function (row, idx) {
          var card = document.createElement("div");
          card.className = "deliverable-editor-row";

          var top = document.createElement("div");
          top.className = "deliv-row-top";

          // Slot
          var fSlot = document.createElement("div");
          fSlot.className = "form-field";
          var lSlot = document.createElement("label");
          lSlot.className = "field-label";
          lSlot.textContent = "Prefijo";
          var iSlot = document.createElement("input");
          iSlot.className = "input mono";
          iSlot.value = row.slot;
          iSlot.placeholder = "PDX";
          iSlot.addEventListener("input", function () {
            row.slot = iSlot.value.toUpperCase().replace(/[^A-Z0-9_]/g, "");
            iSlot.value = row.slot;
            renderPreview();
          });
          fSlot.appendChild(lSlot);
          fSlot.appendChild(iSlot);

          // Descripcion
          var fDesc = document.createElement("div");
          fDesc.className = "form-field";
          var lDesc = document.createElement("label");
          lDesc.className = "field-label";
          lDesc.textContent = "Descripción";
          var iDesc = document.createElement("input");
          iDesc.className = "input";
          iDesc.value = row.descripcion;
          iDesc.placeholder = "ej. Ayudas DX";
          iDesc.addEventListener("input", function () {
            row.descripcion = iDesc.value;
          });
          fDesc.appendChild(lDesc);
          fDesc.appendChild(iDesc);

          // Plantilla
          var fTpl = document.createElement("div");
          fTpl.className = "form-field";
          var lTpl = document.createElement("label");
          lTpl.className = "field-label";
          lTpl.textContent = "Plantilla de nombre";
          var iTpl = document.createElement("input");
          iTpl.className = "input mono";
          iTpl.value = row.plantilla;
          iTpl.placeholder = "{SLOT}_{NIT}_{FACTURA}.pdf";
          iTpl.addEventListener("input", function () {
            row.plantilla = iTpl.value;
            renderPreview();
          });
          fTpl.appendChild(lTpl);
          fTpl.appendChild(iTpl);

          // Orden
          var fOrd = document.createElement("div");
          fOrd.className = "form-field";
          var lOrd = document.createElement("label");
          lOrd.className = "field-label";
          lOrd.textContent = "Orden";
          var iOrd = document.createElement("input");
          iOrd.className = "input mono";
          iOrd.type = "number";
          iOrd.placeholder = "Hereda";
          iOrd.value = row.orden !== null ? String(row.orden) : "";
          iOrd.addEventListener("input", function () {
            var parsed = parseInt(iOrd.value, 10);
            row.orden = isNaN(parsed) ? null : parsed;
            renderPreview();
          });
          fOrd.appendChild(lOrd);
          fOrd.appendChild(iOrd);

          // Obligatorio
          var fObl = document.createElement("div");
          fObl.className = "form-field form-field-check";
          var lObl = document.createElement("label");
          lObl.className = "toggle-control";
          var cObl = document.createElement("input");
          cObl.type = "checkbox";
          cObl.checked = Boolean(row.obligatorio);
          cObl.addEventListener("change", function () {
            row.obligatorio = cObl.checked;
          });
          var sObl = document.createElement("span");
          sObl.textContent = "Obligatorio";
          lObl.appendChild(cObl);
          lObl.appendChild(sObl);
          fObl.appendChild(lObl);

          // Delete row
          var fDel = document.createElement("div");
          fDel.className = "form-field";
          var btnRemove = document.createElement("button");
          btnRemove.type = "button";
          btnRemove.className = "btn btn-ghost btn-sm btn-danger-ghost";
          btnRemove.textContent = "Quitar";
          btnRemove.addEventListener("click", function () {
            state.draft.entregables.splice(idx, 1);
            renderDeliverables();
          });
          fDel.appendChild(btnRemove);

          top.appendChild(fSlot);
          top.appendChild(fDesc);
          top.appendChild(fTpl);
          top.appendChild(fOrd);
          top.appendChild(fObl);
          top.appendChild(fDel);

          // Sources bar
          var srcBar = document.createElement("div");
          srcBar.className = "deliv-sources-bar";

          var orderList = document.createElement("div");
          orderList.className = "source-order-list";

          var srcLabel = document.createElement("span");
          srcLabel.className = "field-label";
          srcLabel.textContent = "Fuentes en orden:";
          orderList.appendChild(srcLabel);

          row.fuentes.forEach(function (srcId, sIdx) {
            var chip = document.createElement("span");
            chip.className = "source-order-chip mono";

            var txt = document.createElement("span");
            txt.textContent = srcId;
            chip.appendChild(txt);

            if (sIdx > 0) {
              var bLeft = document.createElement("button");
              bLeft.type = "button";
              bLeft.className = "chip-mini-btn";
              bLeft.textContent = "<";
              bLeft.title = "Mover antes";
              bLeft.addEventListener("click", function () {
                var tmp = row.fuentes[sIdx - 1];
                row.fuentes[sIdx - 1] = row.fuentes[sIdx];
                row.fuentes[sIdx] = tmp;
                renderDeliverables();
              });
              chip.appendChild(bLeft);
            }
            if (sIdx < row.fuentes.length - 1) {
              var bRight = document.createElement("button");
              bRight.type = "button";
              bRight.className = "chip-mini-btn";
              bRight.textContent = ">";
              bRight.title = "Mover después";
              bRight.addEventListener("click", function () {
                var tmp = row.fuentes[sIdx + 1];
                row.fuentes[sIdx + 1] = row.fuentes[sIdx];
                row.fuentes[sIdx] = tmp;
                renderDeliverables();
              });
              chip.appendChild(bRight);
            }
            var bRem = document.createElement("button");
            bRem.type = "button";
            bRem.className = "chip-mini-btn";
            bRem.textContent = "x";
            bRem.title = "Quitar fuente";
            bRem.addEventListener("click", function () {
              row.fuentes.splice(sIdx, 1);
              renderDeliverables();
            });
            chip.appendChild(bRem);

            orderList.appendChild(chip);
          });

          var addGroup = document.createElement("div");
          addGroup.className = "add-source-group";
          var selAdd = document.createElement("select");
          selAdd.className = "select-input";
          var optPlaceholder = document.createElement("option");
          optPlaceholder.value = "";
          optPlaceholder.textContent = "Agregar fuente";
          selAdd.appendChild(optPlaceholder);
          docTypes.forEach(function (dt) {
            if (row.fuentes.indexOf(dt.id) === -1) {
              var o = document.createElement("option");
              o.value = dt.id;
              o.textContent = dt.id + " — " + dt.label;
              selAdd.appendChild(o);
            }
          });
          selAdd.addEventListener("change", function () {
            if (selAdd.value) {
              row.fuentes.push(selAdd.value);
              renderDeliverables();
            }
          });
          addGroup.appendChild(selAdd);

          srcBar.appendChild(orderList);
          srcBar.appendChild(addGroup);

          card.appendChild(top);
          card.appendChild(srcBar);
          els.deliverablesList.appendChild(card);
        });

        renderPreview();
      }

      function renderDetectDocTypes() {
        clearEl(els.detectDocTypes);
        if (!state.draft || !state.catalog) return;
        var docTypes = asArray(state.catalog.metadata && state.catalog.metadata.documentTypes);
        docTypes.forEach(function (dt) {
          var lbl = document.createElement("label");
          lbl.className = "check-pill";
          var chk = document.createElement("input");
          chk.type = "checkbox";
          chk.checked = state.draft.detectar.tiposDocumento.indexOf(dt.id) !== -1;
          chk.addEventListener("change", function () {
            var arr = state.draft.detectar.tiposDocumento;
            var pos = arr.indexOf(dt.id);
            if (chk.checked && pos === -1) arr.push(dt.id);
            if (!chk.checked && pos !== -1) arr.splice(pos, 1);
          });
          var span = document.createElement("span");
          span.textContent = dt.id + " (" + dt.label + ")";
          lbl.appendChild(chk);
          lbl.appendChild(span);
          els.detectDocTypes.appendChild(lbl);
        });
      }

      function renderExcludeGrid() {
        clearEl(els.excludeGrid);
        if (!state.draft || state.draft.scope === "base") return;
        getAllKnownSlots().forEach(function (item) {
          if (item.slot === "FEV") return;
          var lbl = document.createElement("label");
          lbl.className = "check-pill";
          var chk = document.createElement("input");
          chk.type = "checkbox";
          chk.checked = state.draft.excluirEntregables.indexOf(item.slot) !== -1;
          chk.addEventListener("change", function () {
            var arr = state.draft.excluirEntregables;
            var pos = arr.indexOf(item.slot);
            if (chk.checked && pos === -1) arr.push(item.slot);
            if (!chk.checked && pos !== -1) arr.splice(pos, 1);
            renderPreview();
          });
          var span = document.createElement("span");
          span.textContent = item.slot + " — " + item.desc;
          lbl.appendChild(chk);
          lbl.appendChild(span);
          els.excludeGrid.appendChild(lbl);
        });
      }

      function renderValidations() {
        clearEl(els.validationsBody);
        if (!state.draft || !state.catalog) return;

        var valCatalog = asArray(state.catalog.metadata && state.catalog.metadata.validationCatalog);
        var baseVals = (state.catalog.base && state.catalog.base.validaciones) || {};
        var isBase = state.draft.scope === "base";

        valCatalog.forEach(function (v) {
          var tr = document.createElement("tr");

          var tdInfo = document.createElement("td");
          var nDiv = document.createElement("div");
          nDiv.className = "val-name";
          nDiv.textContent = v.label;
          var dDiv = document.createElement("div");
          dDiv.className = "val-desc";
          dDiv.textContent = v.description;
          tdInfo.appendChild(nDiv);
          tdInfo.appendChild(dDiv);

          var tdBase = document.createElement("td");
          var basePill = document.createElement("span");
          basePill.className = "val-base-pill";
          basePill.textContent = isBase ? "—" : severityLabel(baseVals[v.key] || "off");
          tdBase.appendChild(basePill);

          var tdCtrl = document.createElement("td");
          var sel = document.createElement("select");
          sel.className = "select-input";

          var opts = isBase
            ? [
                { val: "error", txt: "Error crítico" },
                { val: "warning", txt: "Advertencia" },
                { val: "off", txt: "Desactivada" }
              ]
            : [
                { val: "__inherit__", txt: "Heredar" },
                { val: "error", txt: "Error crítico" },
                { val: "warning", txt: "Advertencia" },
                { val: "off", txt: "Desactivada" }
              ];

          opts.forEach(function (o) {
            var opt = document.createElement("option");
            opt.value = o.val;
            opt.textContent = o.txt;
            sel.appendChild(opt);
          });

          var currentVal = state.draft.validaciones[v.key];
          sel.value = currentVal ? currentVal : (isBase ? "off" : "__inherit__");
          sel.addEventListener("change", function () {
            if (sel.value === "__inherit__") {
              delete state.draft.validaciones[v.key];
            } else {
              state.draft.validaciones[v.key] = sel.value;
            }
          });
          tdCtrl.appendChild(sel);

          tr.appendChild(tdInfo);
          tr.appendChild(tdBase);
          tr.appendChild(tdCtrl);
          els.validationsBody.appendChild(tr);
        });
      }

      function renderAll() {
        renderNav();
        if (!state.draft) return;

        var d = state.draft;
        var isBase = d.scope === "base";

        els.title.textContent = state.isNew
          ? (d.scope === "eps" ? "Nuevo perfil de EPS" : "Nuevo perfil de ingreso")
          : (d.nombre || d.id);

        els.scopeBadge.textContent = isBase ? "Base" : (d.scope === "eps" ? "EPS" : "Ingreso");
        els.btnDelete.classList.toggle("hidden", isBase || state.isNew);
        els.btnDelete.disabled = Boolean(d.esDefecto);

        els.idInput.value = d.id;
        els.idInput.disabled = !state.isNew;
        els.nameInput.value = d.nombre;

        els.baseNitWrap.classList.toggle("hidden", !isBase);
        els.baseNitInput.value = d.nitDefecto;

        els.defaultWrap.classList.toggle("hidden", isBase);
        els.defaultChk.checked = Boolean(d.esDefecto);

        els.detectSection.classList.toggle("hidden", isBase);
        els.nitsWrap.classList.toggle("hidden", d.scope !== "eps");
        els.nitsInput.value = d.detectar.nitPagador.join(", ");
        els.keywordsInput.value = d.detectar.texto.join(", ");

        els.excludeSection.classList.toggle("hidden", isBase);

        renderDetectDocTypes();
        renderDeliverables();
        renderExcludeGrid();
        renderValidations();
      }

      function buildPayloadFromDraft() {
        var d = state.draft;
        var entObj = {};
        d.entregables.forEach(function (row) {
          if (!row.slot) return;
          var item = {
            slot: row.slot,
            descripcion: row.descripcion,
            plantilla: row.plantilla,
            fuentes: row.fuentes,
            obligatorio: Boolean(row.obligatorio)
          };
          if (row.orden !== null) {
            item.orden = row.orden;
          }
          if (row.fuenteLista) {
            item.fuenteLista = row.fuenteLista;
          }
          entObj[row.slot] = item;
        });

        if (d.scope === "base") {
          return {
            id: "base",
            nombre: d.nombre.trim(),
            nitDefecto: els.baseNitInput.value.trim(),
            entregables: entObj,
            validaciones: d.validaciones
          };
        }

        var nits = els.nitsInput.value.split(",").map(function (s) { return s.trim(); }).filter(Boolean);
        var kws = els.keywordsInput.value.split(",").map(function (s) { return s.trim().toUpperCase(); }).filter(Boolean);

        return {
          id: els.idInput.value.trim().toLowerCase(),
          nombre: els.nameInput.value.trim(),
          esDefecto: Boolean(els.defaultChk.checked),
          detectar: {
            nitPagador: d.scope === "eps" ? nits : [],
            texto: kws,
            tiposDocumento: d.detectar.tiposDocumento
          },
          entregables: entObj,
          excluirEntregables: d.excluirEntregables,
          validaciones: d.validaciones
        };
      }

      // Bind static controls
      els.btnDismissBanner.addEventListener("click", hideBanner);
      els.btnNewEps.addEventListener("click", function () { createNewProfile("eps"); });
      els.btnNewIngreso.addEventListener("click", function () { createNewProfile("ingresos"); });
      els.btnDuplicate.addEventListener("click", duplicateCurrent);

      els.idInput.addEventListener("input", function () {
        if (state.draft) state.draft.id = els.idInput.value.trim().toLowerCase();
      });
      els.nameInput.addEventListener("input", function () {
        if (state.draft) state.draft.nombre = els.nameInput.value;
      });
      els.baseNitInput.addEventListener("input", function () {
        if (state.draft) state.draft.nitDefecto = els.baseNitInput.value;
      });
      els.defaultChk.addEventListener("change", function () {
        if (state.draft) state.draft.esDefecto = els.defaultChk.checked;
      });

      els.btnAddDeliverable.addEventListener("click", function () {
        if (!state.draft) return;
        state.draft.entregables.push({
          slot: "DOC",
          orden: 90,
          descripcion: "Nuevo entregable",
          plantilla: "DOC_{NIT}_{FACTURA}.pdf",
          fuentes: [],
          fuenteLista: "",
          obligatorio: false
        });
        renderDeliverables();
      });

      els.btnSave.addEventListener("click", function () {
        if (!state.draft) return;
        hideBanner();
        var payload = buildPayloadFromDraft();
        els.btnSave.disabled = true;
        apiFetch("/api/rules/save", {
          method: "POST",
          body: JSON.stringify({ scope: state.draft.scope, rule: payload })
        }).then(function (resp) {
          state.catalog = resp.rules;
          state.isNew = false;
          state.selectedScope = resp.scope;
          state.selectedId = resp.id;
          var saved = findRule(resp.scope, resp.id);
          state.draft = normalizeRuleForDraft(resp.scope, saved);
          renderAll();
          showBanner("Regla guardada correctamente en reglas/", true);
          if (onRulesUpdated) onRulesUpdated(resp.rules);
        }).catch(function (err) {
          showBanner(err.message, false);
        }).finally(function () {
          els.btnSave.disabled = false;
        });
      });

      els.btnDelete.addEventListener("click", function () {
        if (!state.draft || state.draft.scope === "base" || state.isNew) return;
        var delScope = state.draft.scope;
        var delId = state.selectedId;
        var delName = state.draft.nombre || delId;

        openConfirm({
          title: "Eliminar perfil de regla",
          scopeText: "Se eliminará permanentemente el perfil '" + delName + "' (" + delId + ".json).",
          modeText: "Las carpetas ya organizadas no se modifican, pero este perfil dejará de aplicarse a futuras auditorías.",
          cautionText: "",
          confirmLabel: "Eliminar perfil",
          onConfirm: function () {
            hideBanner();
            apiFetch("/api/rules/delete", {
              method: "POST",
              body: JSON.stringify({ scope: delScope, id: delId })
            }).then(function (resp) {
              state.catalog = resp.rules;
              selectProfile("base", "base");
              showBanner("Perfil eliminado correctamente", true);
              if (onRulesUpdated) onRulesUpdated(resp.rules);
            }).catch(function (err) {
              showBanner(err.message, false);
            });
          }
        });
      });

      return {
        setCatalog: function (rulesData) {
          state.catalog = rulesData;
          if (!state.draft && rulesData && rulesData.base) {
            selectProfile("base", "base");
          } else {
            renderAll();
          }
        },
        open: function (scope, id) {
          if (state.catalog && scope && id) {
            selectProfile(scope, id);
          } else if (state.catalog && !state.draft) {
            selectProfile("base", "base");
          } else {
            renderAll();
          }
        }
      };
    }
  };
})();
