// rdes WebUI ZAMR module repository panel and installed-modules lists.
// --- ZAMR repository: load module index and install via the active root ------
const zamrModule = document.getElementById('zamrModule');
let _zamrAll = [];
let zamrInfoTimer = null;
function scheduleZamrInfo() {
  if (zamrInfoTimer) clearTimeout(zamrInfoTimer);
  zamrInfoTimer = setTimeout(() => { showZamrInfo(); loadZamrVersions(); }, 400);
}
function fillZamrModule() {
  const q = (document.getElementById('zamrFilterCat') || {}).value
    ? document.getElementById('zamrFilterCat').value.trim().toLowerCase() : '';
  const f = q ? _zamrAll.filter(p =>
    (p.name + ' ' + (p.version || '') + ' ' + (p.author || '') + ' ' +
      (p.desc || '')).toLowerCase().includes(q)) : _zamrAll;
  zamrModule.innerHTML = '';
  if (!f.length) { zamrModule.appendChild(new Option(t('none'), '')); return; }
  f.forEach(p => {
    const idx = _zamrAll.indexOf(p);
    const o = new Option(p.name + ' ' + p.version + ' · ' + p.author, String(idx + 1));
    o.title = p.desc;
    o.dataset.name = p.name;
    o.dataset.author = p.author;
    zamrModule.appendChild(o);
  });
}
async function loadZamr(skipFetch) {
  busy(true);
  try {
    if (!skipFetch) payloadMsg(await execRoot(HELPER + ' zamr-fetch'));
    const data = await execJson(HELPER + ' zamr-list');
    _zamrAll = data.list || [];
    fillZamrModule();
    showZamrInfo();
    loadZamrVersions();
  } catch (e) { sayRaw(localizeOut(String(e.message || e)), 'err'); }
  finally { busy(false); }
}
document.getElementById('btnZamrFetch').onclick = () => loadZamr(false);
document.getElementById('btnZamrUpdate').onclick = async () => {
  busy(true);
  try {
    payloadMsg(await execRoot(HELPER + ' zamr-update'));
    await loadZamr(true);
    sayT('zamrUpdated', 'ok');
  } catch (e) { sayRaw(localizeOut(String(e.message || e)), 'err'); }
  finally { busy(false); }
};
document.getElementById('btnZamrClean').onclick = async () => {
  busy(true);
  try {
    payloadMsg(await execRoot(HELPER + ' zamr-clean'));
    showNoteTemp(document.getElementById('zamrNote'), t('zamrCacheCleared'), 'ok');
    sayT('zamrCacheCleared', 'ok');
    zamrModule.innerHTML = '';
    document.getElementById('zamrVersion').innerHTML = '';
    document.getElementById('zamrInfo').textContent = '';
    document.getElementById('zamrVersionCount').hidden = true;
    document.getElementById('modsInstalled').innerHTML = '';
    document.getElementById('modsUpdates').innerHTML = '';
  } catch (e) { sayRaw(localizeOut(String(e.message || e)), 'err'); }
  finally { busy(false); }
};
zamrModule.onchange = () => { Promise.all([showZamrInfo(), loadZamrVersions()]); };
async function moduleAction(act) {
  const id = act === 'enable' ? modsDisabledSelect.value : modsInstalled.value;
  if (!id) { sayT('modsEmpty', 'err'); return; }
  const actKey = act === 'disable' ? t('modsDisable')
    : act === 'enable' ? t('modsEnable') : t('modsRemove');
  if (!await ask(actKey, t('modsActionConfirm', actKey, id), t('confirm'))) return;
  busy(true);
  try {
    payloadMsg(await execRoot(HELPER + ' module-action ' + act + ' ' + shQuote(id)));
    sayT('modsActionDone', 'ok', actKey);
    if (act === 'enable') document.getElementById('btnZamrReboot').hidden = false;
    await loadInstalledModules();
    try {
      const rawL = payloadMsg(await execRoot(HELPER + ' zamr-log'));
      const lm = rawL.match(/LOG_B64=([A-Za-z0-9+/=]+)/);
      if (lm) {
        zamrLog.hidden = false;
        zamrLog.textContent = decodeB64(lm[1]);
        zamrLog.scrollTop = zamrLog.scrollHeight;
      }
    } catch (_) {}
  } catch (e) { sayRaw(localizeOut(String(e.message || e)), 'err'); }
  finally { busy(false); }
}
document.getElementById('btnModDisable').onclick = () => moduleAction('disable');
document.getElementById('btnModEnable').onclick = () => moduleAction('enable');
document.getElementById('btnModRemove').onclick = () => moduleAction('remove');
const zamrLog = document.getElementById('zamrLog');
const btnZamrReboot = document.getElementById('btnZamrReboot');
let zamrTimer = null;
let zamrPoll = 0;
let zamrPollFail = 0;
async function showZamrProgress() {
  let s = {};
  try {
    const rawS = payloadMsg(await execRoot(HELPER + ' zamr-status'));
    s = parseKv(rawS);
    const pct = Math.max(0, Math.min(100, Number(s.PCT) || 0));
    const nm = s.NAME || '';
    setPct(document.getElementById('zamrProgress'), pct,
      t('otaProgress', String(pct), otaMiB(s.GOT), otaMiB(s.TOTAL || 0), nm) +
      etaLine(Number(s.GOT) || 0, Number(s.TOTAL || 0), 'zamr'));
    zamrPollFail = 0;
  } catch (e) {
    if (++zamrPollFail >= 5) {
      const zp = document.getElementById('zamrProgress');
      setProgState(zp, 'err');
      zp.textContent = t('zamrTimeout');
      hideElSoon(zp);
      sayRaw(localizeOut(String(e.message || e)), 'err');
      if (zamrTimer) { clearTimeout(zamrTimer); zamrTimer = null; }
      return;
    }
  }
  if (s.STATE === 'running') {
    if (++zamrPoll >= 600) {
      const zp = document.getElementById('zamrProgress');
      clearTimeout(zamrTimer);
      zamrTimer = null;
      zamrPoll = 0;
      setProgState(zp, 'err');
      zp.textContent = t('zamrTimeout');
      hideElSoon(zp);
      sayRaw(localizeOut(t('zamrTimeout')), 'err');
      return;
    }
    zamrTimer = setTimeout(showZamrProgress, 1000);
    return;
  }
  zamrPoll = 0;
  // Only at the end: read the install log once.
  try {
    const rawL = payloadMsg(await execRoot(HELPER + ' zamr-log'));
    const lm = rawL.match(/LOG_B64=([A-Za-z0-9+/=]+)/);
    if (lm) {
      zamrLog.textContent = decodeB64(lm[1]);
      zamrLog.scrollTop = zamrLog.scrollHeight;
    }
  } catch (e) {}
  if (s.STATE === 'done') {
    btnZamrReboot.hidden = false;
    const zp = document.getElementById('zamrProgress');
    setProgState(zp, 'ok');
    hideElSoon(zp);
    showNoteTemp(document.getElementById('zamrNote'), t('zamrOk'), 'ok');
    sayT('zamrOk', 'ok');
    return;
  }
  if (s.STATE === 'failed') {
    const txt = localizeOut('ZAMR_INSTALL_FAILED');
    const zp = document.getElementById('zamrProgress');
    setProgState(zp, 'err');
    hideElSoon(zp);
    showNoteTemp(document.getElementById('zamrNote'), txt, 'err');
    sayRaw(txt, 'err');
    return;
  }
  if (++zamrPoll < 120) {
    zamrTimer = setTimeout(showZamrProgress, 1000);
  } else {
    const zp = document.getElementById('zamrProgress');
    setProgState(zp, 'err');
    zp.textContent = t('zamrTimeout');
    hideElSoon(zp);
    sayRaw(t('zamrTimeout'), 'err');
  }
}
async function showZamrInfo(latestVer) {
  const n = zamrModule.value;
  const info = document.getElementById('zamrInfo');
  if (!n) { info.textContent = ''; return; }
  try {
    const raw = payloadMsg(await execRoot(HELPER + ' zamr-info ' + n));
    const r = parseKv(raw);
    let txt = (r.NAME || '') + ' ' + (latestVer || r.VERSION || '') + ' · ' + (r.AUTHOR || '');
    if (r.INSTALLED && r.INSTALLED !== 'none') {
      txt += ' · ' + t('modsInstalled') + ': ' + r.INSTALLED;
      if (r.UPDATE === 'yes') txt += ' (' + t('modsUpdates') + ')';
    }
    info.textContent = txt;
  } catch (e) { info.textContent = ''; }
}
let zamrVersSeq = 0;
async function loadZamrVersions() {
  const seq = ++zamrVersSeq;
  const n = zamrModule.value;
  const sv = document.getElementById('zamrVersion');
  const cnt = document.getElementById('zamrVersionCount');
  sv.innerHTML = '';
  if (cnt) cnt.hidden = true;
  if (!n) { sv.appendChild(new Option(t('none'), '')); return; }
  try {
    const data = await execJson(HELPER + ' zamr-versions ' + n);
    if (seq !== zamrVersSeq) return;
    const rows = data.list || [];
    if (!rows.length) { sv.appendChild(new Option(t('none'), '')); return; }
    let html = '';
    let shown = 0;
    rows.forEach((p, i) => {
      if (/debug/i.test(p.version) || /debug/i.test(p.url)) return;
      const v = String(p.version).replace(/&/g, '&amp;').replace(/</g, '&lt;');
      const file = String((p.url || '').split('/').pop() || '')
        .replace(/&/g, '&amp;').replace(/</g, '&lt;');
      html += '<option data-version="' + v.replace(/"/g, '&quot;') + '" value="' +
        (i + 1) + '">' + v +
        (file ? ' · ' + file : '') + '</option>';
      shown++;
    });
    sv.innerHTML = html;
    if (cnt) { cnt.hidden = false; cnt.textContent = shown + ' · ' + t('zamrVersions'); }
    // Show the latest real release in the module dropdown and info line.
    const firstOpt = sv.options[0];
    const latestVer = firstOpt ? firstOpt.dataset.version : '';
    if (latestVer) {
      const opt = zamrModule.selectedOptions && zamrModule.selectedOptions[0];
      if (opt && opt.dataset.name) {
        opt.textContent = opt.dataset.name + ' ' + latestVer + ' · ' +
          (opt.dataset.author || '');
      }
      showZamrInfo(latestVer);
    }
  } catch (e) {
    if (seq !== zamrVersSeq) return;
    sv.appendChild(new Option(t('none'), ''));
    sayRaw(localizeOut(String(e.message || e)), 'err');
  }
}
async function doZamrInstall(n, v, label) {
  if (!n) { sayT('zamrIdle', 'err'); return; }
  if (!await ask(t('zamrInstall'), t('zamrConfirm', label), t('confirm'))) return;
  busy(true);
  try {
    payloadMsg(await execRoot(HELPER + ' zamr-install ' + n + ' ' + v));
    zamrLog.hidden = false;
    zamrLog.textContent = t('loading');
    btnZamrReboot.hidden = true;
    setPct(document.getElementById('zamrProgress'), 0, t('otaProgress', '0',
      '0', '0', label || ''));
    zamrPoll = 0;
    delete dlStats.zamr;
    if (zamrTimer) { clearTimeout(zamrTimer); zamrTimer = null; }
    showZamrProgress();
  } catch (e) {
    const txt = localizeOut(String(e.message || e));
    zamrLog.hidden = false;
    zamrLog.textContent = txt;
    showNoteTemp(document.getElementById('zamrNote'), txt, 'err');
    sayRaw(txt, 'err');
  } finally { busy(false); }
}
document.getElementById('btnZamrInstall').onclick = () => {
  const n = zamrModule.value;
  const v = document.getElementById('zamrVersion').value || '1';
  const opt = zamrModule.selectedOptions && zamrModule.selectedOptions[0];
  doZamrInstall(n, v, opt ? opt.textContent : n);
};
document.getElementById('btnModsUpdatesInstall').onclick = () => {
  const sel = document.getElementById('modsUpdates');
  const opt = sel.selectedOptions && sel.selectedOptions[0];
  doZamrInstall(sel.value, '1', opt ? opt.textContent : sel.value);
};
btnZamrReboot.onclick = async () => {
  if (!await ask(t('cRebootTitle'), t('cRebootText'), t('cRebootOk'))) return;
  busy(true);
  try {
    await execRoot('/system/bin/reboot');
    sayT('msgReboot', 'ok');
  } catch (e) { sayRaw(String(e.message || e), 'err'); }
  finally { busy(false); }
};
const modsInstalled = document.getElementById('modsInstalled');
const modsDisabledSelect = document.getElementById('modsDisabledSelect');
let _modsAll = [];
function fillMods() {
  const q = (document.getElementById('zamrFilterMods') || {}).value
    ? document.getElementById('zamrFilterMods').value.trim().toLowerCase() : '';
  const f = q ? _modsAll.filter(m => !m.disabled && m.label.toLowerCase().includes(q))
              : _modsAll.filter(m => !m.disabled);
  modsInstalled.innerHTML = '';
  if (!f.length) { modsInstalled.appendChild(new Option(t('modsEmpty'), '')); return; }
  f.forEach(m => modsInstalled.appendChild(new Option(m.label, m.id)));
}
function fillModsDisabled() {
  const q = (document.getElementById('zamrFilterDisabled') || {}).value
    ? document.getElementById('zamrFilterDisabled').value.trim().toLowerCase() : '';
  const list = q
    ? _modsAll.filter(m => m.disabled &&
        (m.name + ' ' + m.version).toLowerCase().includes(q))
    : _modsAll.filter(m => m.disabled);
  modsDisabledSelect.innerHTML = '';
  if (!list.length) { modsDisabledSelect.appendChild(new Option(t('modsDisabledList') + ' 0', '')); return; }
  list.forEach(m => modsDisabledSelect.appendChild(new Option(m.name + ' ' + m.version, m.id)));
}
async function loadInstalledModules() {
  try {
    const data = await execJson(HELPER + ' modules-list');
    _modsAll = (data.list || []).map(p => ({
      id: p.id,
      name: p.name,
      version: p.version,
      disabled: p.enabled === 'no',
      label: p.name + ' ' + p.version +
        (p.enabled === 'no' ? ' (' + t('modsDisabled') + ')' : ''),
    }));
    fillMods();
    fillModsDisabled();
  } catch (e) { sayRaw(localizeOut(String(e.message || e)), 'err'); }
}
const modsUpdatesSel = document.getElementById('modsUpdates');
const zamrBusy = document.getElementById('zamrBusy');
let _updAll = [];
function fillUpd() {
  const q = (document.getElementById('zamrFilterUpd') || {}).value
    ? document.getElementById('zamrFilterUpd').value.trim().toLowerCase() : '';
  const f = q ? _updAll.filter(u => u.label.toLowerCase().includes(q)) : _updAll;
  modsUpdatesSel.innerHTML = '';
  if (!_updAll.length) {
    modsUpdatesSel.appendChild(new Option(t('modsUpToDate'), ''));
    document.getElementById('modsUpdatesInstallRow').hidden = true;
    return;
  }
  if (!f.length) {
    modsUpdatesSel.appendChild(new Option(t('none'), ''));
    document.getElementById('modsUpdatesInstallRow').hidden = true;
    return;
  }
  f.forEach(u => modsUpdatesSel.appendChild(new Option(u.label, u.id)));
  document.getElementById('modsUpdatesInstallRow').hidden = false;
}
async function loadModuleUpdates() {
  zamrBusy.hidden = false;
  try {
    const data = await execJson(HELPER + ' zamr-updates');
    const un = (data.list || []).length;
    const checked = data.checked || 0;
    _updAll = (data.list || []).map(u => ({
      id: u.id,
      label: u.name + ': ' + u.installed + ' → ' + u.available,
    }));
    fillUpd();
    if (!un) {
      document.getElementById('modsUpdatesInstallRow').hidden = true;
    }
  } catch (e) { sayRaw(localizeOut(String(e.message || e)), 'err'); }
  finally { zamrBusy.hidden = true; }
}
document.getElementById('btnModsInstalled').onclick = () => loadInstalledModules();
document.getElementById('btnModsUpdates').onclick = () => loadModuleUpdates();

// Live mode: load the installed-module lists when the section opens (or right
// away) and refresh them every 20 s while the WebUI is visible.
const zamrSectionEl = document.getElementById('zamrSection');
let zamrLiveTimer = null;
function startZamrLive() {
  if (zamrLiveTimer) return;
  if (!zamrSectionEl || zamrSectionEl.open) {
    loadInstalledModules();
    loadModuleUpdates();
  }
  zamrLiveTimer = setInterval(() => {
    if (document.visibilityState !== 'visible') return;
    if (zamrSectionEl && !zamrSectionEl.open) return;
    loadInstalledModules();
    loadModuleUpdates();
  }, 20000);
}
startZamrLive();
const _zamrFilterCat = document.getElementById('zamrFilterCat');
if (_zamrFilterCat) {
  _zamrFilterCat.addEventListener('input', () => { fillZamrModule(); scheduleZamrInfo(); });
}
const _zamrFilterMods = document.getElementById('zamrFilterMods');
if (_zamrFilterMods) {
  _zamrFilterMods.addEventListener('input', () => fillMods());
}
const _zamrFilterDisabled = document.getElementById('zamrFilterDisabled');
if (_zamrFilterDisabled) {
  _zamrFilterDisabled.addEventListener('input', () => fillModsDisabled());
}
const _zamrFilterUpd = document.getElementById('zamrFilterUpd');
if (_zamrFilterUpd) {
  _zamrFilterUpd.addEventListener('input', () => fillUpd());
}
