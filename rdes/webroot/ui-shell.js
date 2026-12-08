// rdes WebUI shell: log/flash-stats loading, toasts, localizeOut, confirm
// modal, busy counter, manager bridges, execRoot/execJson, doctor/refresh/run.
const logSelect = document.getElementById('logSelect');
const logBox = document.getElementById('logBox');
const btnLogRefresh = document.getElementById('btnLogRefresh');
const flashStats = document.getElementById('flashStats');
const sleepMs = ms => new Promise(r => setTimeout(r, ms));
async function loadFlashStats() {
  try {
    const raw = payloadMsg(await execRoot(HELPER + ' flash-stats'));
    const s = parseKv(raw);
    flashStats.textContent = t('flashStatsText', s.FLASHES || '0', s.LAST || 'none', s.RATE || '0');
  } catch (e) {
    flashStats.textContent = localizeOut(String(e.message || e));
  }
}
async function loadLog() {
  busy(true);
  try {
    const raw = payloadMsg(await execRoot(HELPER + ' log ' + shQuote(logSelect.value)));
    const b64 = (raw.match(/LOG_B64=([A-Za-z0-9+/=]+)/) || [])[1];
    if (!b64) {
      if (/^LOG_B64=$/.test(raw.trim())) { logBox.textContent = t('logMissing'); }
      else { logBox.textContent = localizeOut(raw.trim() || t('none')); }
      return;
    }
    logBox.textContent = decodeB64(b64) || t('none');
  } catch (e) {
    logBox.textContent = localizeOut(String(e.message || e));
  } finally { busy(false); }
}
btnLogRefresh.onclick = () => loadLog();
logSelect.onchange = () => loadLog();
document.getElementById('btnLogClear').onclick = async () => {
  busy(true);
  try {
    payloadMsg(await execRoot(HELPER + ' log-clear ' + shQuote(logSelect.value)));
    logBox.textContent = '';
    sayT('okLogCleared', 'ok');
  } catch (e) { sayRaw(localizeOut(String(e.message || e)), 'err'); }
  finally { busy(false); }
};
function showToast(key, arg, ms, cls) {
  toastState = { key, arg, cls: cls || '' };
  toastBox.textContent = t(key, arg);
  toastBox.className = 'toast show' + (cls ? ' ' + cls : '');
  clearTimeout(toastTimer);
  if (ms !== 0) {
    toastTimer = setTimeout(() => {
      toastBox.className = 'toast';
      toastState = null;
    }, ms || 2600);
  }
}
function renderToast() {
  if (toastState) {
    toastBox.textContent = t(toastState.key, toastState.arg);
    toastBox.className = 'toast show' + (toastState.cls ? ' ' + toastState.cls : '');
  }
}

function localizeOut(raw) {
  const s = String(raw || '').trim();
  if (s === 'OK') return t('msgPrep');
  if (s === 'OK_CLEAR_STAGED') return t('msgClearStaged');
  if (s === 'OK_HOOK_UPDATED') return t('msgHookUpdate');
  const dump = s.match(/^OK_DUMP:(.*)$/);
  if (dump) return t('msgDumpOn', dump[1]);
  const exp = s.match(/^OK_EXPORT:(.*)$/);
  if (exp) return t('msgExport', exp[1]);
  if (s === 'SELECTION_MISSING') return t('payloadNoSel');
  if (s === 'SOURCE_MISSING' || s === 'SOURCE_INVALID') return t('payloadNoSrc');
  if (s === 'BAD_TARGET') return t('otaBadTarget');
  if (s === 'RECOVERY_WRONG_SLOT') return t('recoveryWrongSlot');
  if (s === 'RECOVERY_BAD_TARGET') return t('recoveryBadTarget');
  if (s === 'RECOVERY_INVALID' || s === 'RECOVERY_BAD_SOURCE') return t('recoveryInvalid');
  if (s === 'RECOVERY_SOURCE_MISSING') return t('recoveryNoSrc');
  if (s === 'RECOVERY_VERIFY') return t('sysupdVerifyFailed');
  if (/^(RECOVERY_DEVICE_MISSING|RECOVERY_DD_FAILED|NO_SLOT)$/.test(s)) return t('otaErr', s);
  // Backend keybox errors are German plain text; map them to the i18n keys so
  // the message is shown in the active language.
  if (/(keine keybox\.xml gefunden\.)/.test(s)) return t('errKb');
  if (/(keybox\.xml ist kein XML\.)/.test(s)) return t('errKbKey');
  if (/(Keybox konnte nicht kodiert werden\.)/.test(s)) return t('errKbKey');
  if (/(crDroid-Keybox-Key unbekannt\.)/.test(s)) return t('errKbKey');
  if (/(Backup der Keybox fehlgeschlagen\.)/.test(s)) return t('errKbRestore');
  if (/(Settings\.Secure nicht schreibbar\.)/.test(s)) return t('errKbRestore');
  if (/(Target\/Patch nicht übernommen\.)/.test(s)) return t('errKbRestore');
  if (s === 'SYSUPD_NO_CRDROID') return t('sysupdNoCrdroid');
  if (s === 'SYSUPD_SOURCE_MISSING') return t('sysupdNoSrc');
  if (s === 'SYSUPD_NOT_FLASHED') return t('sysupdNotFlashed');
  if (s === 'SYSUPD_INVALID' || s === 'SYSUPD_WRONG_DEVICE') return t('sysupdInvalid');
  if (s === 'SYSUPD_OLD_BUILD') return t('sysupdOldBuild');
  if (s === 'SYSUPD_NO_CLIENT') return t('sysupdNoClient');
  if (s === 'SYSUPD_NOT_ACTIVE') return t('sysupdNotActive');
  if (s === 'SYSUPD_BAD_TARGET' || s === 'SYSUPD_WRONG_SLOT') return t('sysupdBadTarget');
  if (s === 'SYSUPD_RECOVERY_MISSING') return t('sysupdRecoveryMissing');
  if (s === 'SYSUPD_NO_APATCH') return t('sysupdNoApatch');
  if (s === 'SYSUPD_NO_BOOT' || s === 'SYSUPD_BOOT_INVALID') return t('sysupdBootInvalid');
  if (s === 'SYSUPD_BOOT_VERIFY') return t('sysupdVerifyFailed');
  if (s === 'OK_ZAMR_INSTALLED') return t('zamrOk');
  if (s === 'OK_ZAMR_CACHE_CLEARED') return t('zamrCacheCleared');
  if (/^ZAMR_/.test(s)) return t('zamrErr', s.replace(/^ZAMR_/, ''));
  if (s === 'RDES_UPD_API_ERROR') return t('rdesUpdApiError');
  if (s === 'RDES_UPD_FAILED') return t('rdesUpdFail');
  if (s === 'LOG_UNKNOWN' || s === 'LOG_MISSING') return t('logMissing');
  if (s === 'HOOK_UPDATE_FAILED' || s === 'INTERRUPTED') return t('otaErr', s);
  if (/^SYSUPD_[A-Z_]+$/.test(s)) return t('otaErr', s);
  if (s === 'BAD_MIRROR') return t('otaErr', s);
  if (/^(SYSUPD_WORK_FAILED|SYSUPD_NO_SETSID|SYSUPD_BOOT_DEV_MISSING)$/.test(s)) return t('sysupdFailed', s);
  if (s === 'SNAPSHOT_DIR') return t('otaErr', s);
  if (/^(OTA_[A-Z_]+|GAPPS_[A-Z_]+|BAD_ENTRY|BAD_THREADS|DIR_FAILED|PART_SIZE|SIZE_HASH|SIZE_MISMATCH|HASH_MISMATCH|VERIFY_MISSING|HTTP_[0-9]+)$/.test(s))
    return t('otaErr', s);
  if (/CRDROID=no/.test(s) && /Keybox nach crDroid importiert/.test(s)) {
    return t('msgKbIn') + ' ' + t('kbWarn');
  }
  if (/^OK: Stock-Image geflasht/.test(s)) return t('hDisable');
  if (/^OK: Root-Image geflasht/.test(s)) {
    return /Keybox an TrickyStore zurueckgegeben/.test(s)
      ? t('hEnable') + ' ' + t('msgKbBack') : t('hEnable');
  }
  if (/^ERROR: aktives Boot-Image/.test(s)) return t('errDumpOn');
  if (/^ERROR: Bericht/.test(s)) return t('errExport');
  if (/^OK: Defaults in den Ordner kopiert/.test(s)) return t('hRestore');
  if (/Keybox nach crDroid importiert/.test(s)) return t('msgKbIn');
  if (/Original-Keybox wiederhergestellt/.test(s)) return t('msgKbOut');
  if (/Keybox an TrickyStore zurueckgegeben/.test(s)) return t('msgKbBack');
  if (/Play Store und Play Services zurueckgesetzt/.test(s)) return t('msgPlayReset');
  if (/Play-Daten konnten nicht geloescht werden/.test(s)) return t('errPlayReset');
  if (/keine keybox.xml gefunden/.test(s)) return t('errKb');
  if (/Root-Image geflasht, aber|Keybox-Restore unvollständig/.test(s)) return t('errKbRestore');
  if (/Keybox konnte nicht kodiert/.test(s)) return t('errKbKey');
  if (/kein gueltiges boot.img/.test(s)) return t('errOffInvalid');
  if (/kein gueltiges gepatchtes Image/.test(s)) return t('errOnInvalid');
  if (/Boot-Slot unbekannt/.test(s)) return t('errNoSlot');
  const dev = s.match(/ERROR:\s*(.*)\s*fehlt/);
  if (dev) return t('errDev', dev[1]);
  if (/ORS nicht schreibbar/.test(s)) return t('errOrs');
  if (/dd fehlgeschlagen/.test(s)) return t('errDd');
  if (/^usage:/.test(s.trim())) return t('errUsage');
  if (/^ERROR:/.test(s)) return t('error') + ': ' + s.replace(/^ERROR:\s*/, '');
  if (/No root WebUI bridge/.test(s)) return t('errNoBridge');
  return s;
}

let _prevFocus = null;
function ask(title, text, okLabel) {
  return new Promise(resolve => {
    confirmTitle.textContent = title;
    confirmText.textContent = text;
    confirmOk.textContent = okLabel || t('confirm');
    confirmModal.hidden = false;
    confirmModal.style.display = 'flex';
    confirmModal.setAttribute('aria-hidden', 'false');
    confirmModal.classList.add('show');
    confirmResolve = resolve;
    _prevFocus = document.activeElement;
    confirmOk.focus();
  });
}
function closeConfirm(result) {
  confirmModal.classList.remove('show');
  confirmModal.hidden = true;
  confirmModal.style.display = 'none';
  confirmModal.setAttribute('aria-hidden', 'true');
  const r = confirmResolve;
  confirmResolve = null;
  if (r) r(result);
  if (_prevFocus && _prevFocus.focus) { _prevFocus.focus(); }
  _prevFocus = null;
}
document.getElementById('confirmCancel').addEventListener('click', e => { e.preventDefault(); closeConfirm(false); });
confirmOk.addEventListener('click', e => { e.preventDefault(); closeConfirm(true); });
// Some Android WebViews do not reliably synthesize click after a touch on
// buttons inside an overlay. Handle the actual touch/pointer at the dialog.
function handleConfirmAction(e) {
  const button = e.target && e.target.closest ? e.target.closest('button') : null;
  if (!button || (button.id !== 'confirmOk' && button.id !== 'confirmCancel')) return;
  e.preventDefault();
  e.stopPropagation();
  closeConfirm(button.id === 'confirmOk');
}
confirmModal.addEventListener('pointerup', handleConfirmAction, true);
confirmModal.addEventListener('touchend', handleConfirmAction, { capture: true, passive: false });
confirmModal.addEventListener('click', handleConfirmAction, true);
confirmModal.onclick = e => { if (e.target === confirmModal) closeConfirm(false); };
document.addEventListener('keydown', e => {
  if (!confirmModal.classList.contains('show')) return;
  if (e.key === 'Escape') { e.preventDefault(); closeConfirm(false); }
  if (e.key === 'Enter') { e.preventDefault(); closeConfirm(true); }
});

let busyDepth = 0;
const BUSY_CONTROLS = [
  'btnRefresh','btnDoctor','btnHookUpdate','btnPrep','btnDefaults','btnKeybox','btnPlayReset','btnDumpOn','btnExport','btnDisable','btnEnable','btnReboot',
  'btnOtaDevices','btnOtaFetch','btnOtaDownload','btnOtaVerify','btnOtaCancel','btnOtaSchedule',
  'otaDevice','otaBranch',
  'btnLosDevices','btnLosFetch','btnLosDownload','btnLosVerify','btnLosCancel','btnLosSchedule',
  'losDevice',
  'btnGappsFetch','btnGappsDownload','btnGappsVerify','btnGappsCancel','btnGappsSchedule',
  'gappsVendor','gappsAndroid','gappsRelease',
  'btnPayloadScan','btnPayloadList','btnPayloadAll','btnPayloadNone','btnPayloadDump',
  'btnRecoveryScan','btnRecoveryReflash',
  'btnSysupdScan','btnSysupdFlash','btnSysupdCancel','btnSysupdRecovery','btnSysupdRecoveryScan','btnSysupdBoot','btnSysupdBootScan','btnSysupdReboot','btnLosupdScan','btnLosupdFlash','btnLosupdCancel','btnLosupdRecovery','btnLosupdRecoveryScan','btnLosupdBoot','btnLosupdBootScan','btnLosupdReboot',
  'btnRdesUpdCancel','btnZamrInstall','btnZamrReboot','btnZamrUpdate','btnZamrFetch','btnZamrClean','btnModsUpdatesInstall','btnClearStaged','btnGlobalPreflash','btnPreflashOff','btnPreflashOn',
  'otaEntry','losEntry','gappsVariant','otaMirror','losMirror','gappsMirror',
  'btnUpdateCheck','btnLogRefresh','btnLogClear','btnTimelineClear','btnTimelineRefresh','btnSnap','btnDiff','btnInv','btnInvClear',
  'btnModsInstalled','btnModRemove','btnModDisable','btnModEnable','btnModsUpdates',
  'btnOtaMirrors','btnLosMirrors','btnGappsMirrors',
  'btnSysupdMetaCheck','btnSysupdRecoveryCheck','btnSysupdBootCheck','btnLosupdMetaCheck','btnLosupdRecoveryCheck','btnLosupdBootCheck',
  'btnRecoveryBothScan','btnRecoveryBothFlash','btnRecoveryBothPreflash'
];
let busyEls = null;
function busy(on) {
  busyDepth = Math.max(0, busyDepth + (on ? 1 : -1));
  const disabled = busyDepth > 0;
  if (!busyEls) {
    // Controls are static markup; resolve them once instead of on every
    // nested busy() call (actions toggle busy several times per click).
    busyEls = [];
    for (const id of BUSY_CONTROLS) {
      const el = document.getElementById(id);
      if (el) busyEls.push(el);
    }
  }
  for (const el of busyEls) el.disabled = disabled;
}

let bridgeCache = null;
function bridgeList() {
  // Resolve once: execRoot() runs on every action and on each 0.5-1 s poll,
  // so re-binding bridge functions and scanning window keys is wasted work.
  if (bridgeCache) return bridgeCache;
  const out = [];
  const names = ['ksu','apatch','magisk','mmrl','kernelsu'];
  for (const name of names) {
    const api = window[name];
    if (api && typeof api.exec === 'function') out.push({ name, exec: api.exec.bind(api) });
  }
  if (!out.length) {
    for (const name of Object.keys(window)) {
      const api = window[name];
      if (api && typeof api === 'object' && typeof api.exec === 'function') {
        out.push({ name, exec: api.exec.bind(api) });
      }
    }
  }
  if (out.length) bridgeCache = out;
  return out;
}

async function execRoot(cmd) {
  const bridges = bridgeList();
  if (!bridges.length) throw new Error(t('errNoBridge'));
  let last;
  for (const br of bridges) {
    try {
      const r = await br.exec(cmd);
      if (r && typeof r === 'object' && r.errno) throw new Error(String(r.stderr || r.errno));
      return r && typeof r === 'object' ? (r.stdout || '') : String(r || '');
    } catch (e) { last = e; }
  }
  throw last;
}

function parseKv(text) {
  const out = {};
  const re = /(\S+)=(?:"([^"]*)"|(\S*))/g;
  let m;
  while ((m = re.exec(text)) !== null) {
    out[m[1]] = m[2] !== undefined ? m[2] : m[3];
    if (m.index === re.lastIndex) re.lastIndex++;
  }
  return out;
}

// Run a backend action that answers with STATUS=ok JSON=<base64> and decode it.
async function execJson(cmd) {
  const raw = payloadMsg(await execRoot(cmd));
  const m = raw.match(/^STATUS=ok\s+JSON=([A-Za-z0-9+/=_\-]+)\s*$/);
  if (!m || !m[1]) throw new Error(raw.trim() || t('errStatus'));
  return JSON.parse(decodeB64(m[1].replace(/-/g, '+').replace(/_/g, '/')));
}

async function doctor() {
  busy(true);
  doctorState = { kind: 'loading', s: null };
  renderDoctor();
  try {
    const raw = await execRoot(HELPER + ' doctor');
    renderRaw(raw);
    const s = parseKv(raw);
    if (!('BOOT_STATE' in s)) throw new Error(t('errStatus'));
    doctorState = { kind: 'ok', s };
    renderDoctor();
  } catch (e) {
    doctorState = { kind: 'error', s: null };
    renderDoctor();
    sayRaw(localizeOut(String(e.message || e)), 'err');
  } finally {
    busy(false);
  }
}

async function refresh(silent) {
  if (!silent) busy(true);
  try {
    // Render the last known status immediately from local storage, then
    // refresh it in the background. Makes the first status window appear
    // instantly while the backend data loads.
    try {
      const cached = localStorage.getItem('rdes.status');
      if (cached) {
        const cs = parseKv(cached);
        if ('BOOT_STATE' in cs) {
          lastStatus = cs;
          statusState = { kind: 'status', s: cs };
          renderStatus();
        }
      }
    } catch (e) { /* localStorage unavailable: skip */ }
    const raw = await execRoot(HELPER + ' status');
    renderRaw(raw);
    try { localStorage.setItem('rdes.status', raw); } catch (e) { }
    const s = parseKv(raw);
    if (!('BOOT_STATE' in s)) {
      statusState = { kind: 'error', s: null };
      renderStatus();
      sayT('errStatus', 'err');
      return null;
    }
    lastStatus = s;
    statusState = { kind: 'status', s };
    const bt = document.getElementById('buildTag');
    if (bt) bt.textContent = 'rdes-' + (s.VER || '?') + ' - Build ' + (s.BUILD || '');
    const on = s.BOOT_STATE === 'on';
    statePill.textContent = on ? t('rootOn') : t('rootOff');
    statePill.className = 'pill ' + (on ? 'on' : 'off');
    try {
      const sp = parseKv(await execRoot(HELPER + ' space'));
      spaceDataMib = Number(sp.DATA_FREE_MB) || 0;
      spaceSdMib = Number(sp.SD_FREE_MB) || 0;
    } catch (e) { spaceDataMib = null; spaceSdMib = null; }
    renderStatus();
    loadTimeline(true);
    if (!silent) sayT('refreshed', 'ok');
    return s;
  } catch (e) {
    sayRaw(localizeOut(String(e.message || e)), 'err');
    return null;
  } finally {
    if (!silent) busy(false);
  }
}

async function run(action, okKey) {
  busy(true);
  try {
    let out = await execRoot(HELPER + ' ' + action);
    if (action === 'disable' && /CONFIRM/.test(out)) {
      out = await execRoot(HELPER + ' disable');
    }
    if (/(?:^|\s)(?:ERROR[:=]|usage:)/.test(out)) {
      throw new Error(localizeOut(out.trim().replace(/^ERROR=/, '')));
    }
    renderRaw(out.trim());
    sayRaw(out.trim() || t(okKey), 'ok');
    await refresh(true);
    return true;
  } catch (e) {
    sayRaw(localizeOut(String(e.message || e)), 'err');
    return false;
  } finally { busy(false); }
}

document.getElementById('btnUpdateCheck').addEventListener('click', async () => {
  const note = document.getElementById('globalUpdateNote');
  busy(true);
  try {
    note.hidden = false;
    note.textContent = t('loading');
    const raw = payloadMsg(await execRoot(HELPER + ' update-check'));
    const r = parseKv(raw);
    if (r.UPDATE === 'yes') {
      showNoteTemp(note, t('updateNew', r.LATEST || ''), 'ok');
    } else if (r.UPDATE === 'no') {
      showNoteTemp(note, t('ok') + ' · rdes ' + (r.CURRENT || ''), 'ok');
    } else {
      showNoteTemp(note, t('otaFetchFail'), 'err');
    }
  } catch (e) {
    showNoteTemp(note, localizeOut(String(e.message || e)), 'err');
  } finally { busy(false); }
});
document.getElementById('btnRefresh').onclick = () => refresh(false);
document.getElementById('btnDoctor').onclick = () => doctor();

