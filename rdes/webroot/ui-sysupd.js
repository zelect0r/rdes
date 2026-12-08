// rdes WebUI System Updater - crDroid panel + shared preflash runner.
const sysupdSection = document.getElementById('sysupdSection');
const sysupdSource = document.getElementById('sysupdSource');
const sysupdProgress = document.getElementById('sysupdProgress');
const sysupdAfter = document.getElementById('sysupdAfter');
const btnSysupdCancel = document.getElementById('btnSysupdCancel');
const btnSysupdBoot = document.getElementById('btnSysupdBoot');
const sysupdBootLabel = document.getElementById('sysupdBootLabel');
const sysupdBootRow = document.getElementById('sysupdBootRow');
const btnSysupdRecovery = document.getElementById('btnSysupdRecovery');
const btnSysupdRecoveryScan = document.getElementById('btnSysupdRecoveryScan');
const btnSysupdBootScan = document.getElementById('btnSysupdBootScan');
const sysupdRecovery = document.getElementById('sysupdRecovery');
const sysupdBoot = document.getElementById('sysupdBoot');
const sysupdRecoveryNote = document.getElementById('sysupdRecoveryNote');
const sysupdBootNote = document.getElementById('sysupdBootNote');
let sysupdTimer = null;
let sysupdPollFail = 0;
let sysupdDoneSlot = '';
let sysupdRoot = '';
let sysupdRunning = false;

function fillSysupdTarget(select, list, types) {
  select.innerHTML = '';
  list.forEach((p, i) => {
    const o = document.createElement('option');
    o.value = p;
    const kind = (types && types[i]) ? types[i] : '';
    o.textContent = kind ? p + ' (' + kind + ')' : p;
    select.appendChild(o);
  });
}

function applySysupdTargets(raw) {
  const rec = ((raw.match(/RECOVERY=([^\s]*)/) || [])[1] || '')
    .split('|').filter(Boolean);
  const recTypes = ((raw.match(/RECOVERY_TYPES=([^\s]*)/) || [])[1] || '')
    .split('|').filter(Boolean);
  const boots = ((raw.match(/BOOTS=([^\s]*)/) || [])[1] || '')
    .split('|').filter(Boolean);
  fillSysupdTarget(sysupdRecovery, rec, recTypes);
  fillSysupdTarget(sysupdBoot, boots);
}

async function refreshSysupdTargets() {
  try {
    applySysupdTargets(payloadMsg(await execRoot(HELPER + ' sysupd-src')));
  } catch (e) { /* keep the current selection */ }
}

async function scanSysupdTargets(kind) {
  busy(true);
  try {
    const raw = payloadMsg(await execRoot(HELPER + ' sysupd-src'));
    applySysupdTargets(raw);
    const sel = kind === 'boot' ? sysupdBoot : sysupdRecovery;
    showToast('sysupdScanDone', String(sel.options.length), 0, 'ok');
  } catch (e) {
    sayRaw(localizeOut(String(e.message || e)), 'err');
  } finally { busy(false); }
}

// The post-flash row (recovery, optional root boot image, reboot) only
// appears after the ROM was written successfully to the inactive slot.
function sysupdButtons(doneSlot) {
  sysupdDoneSlot = (doneSlot === 'a' || doneSlot === 'b') ? doneSlot : '';
  sysupdAfter.hidden = !sysupdDoneSlot;
  // Success notices are per flash and reset with the row state.
  sysupdRecoveryNote.hidden = true;
  sysupdBootNote.hidden = true;
  // APatch, KernelSU and Magisk all patch the boot image, so the label,
  // select and button are offered for every root system that was detected.
  const showBoot = !!(sysupdDoneSlot && sysupdRoot);
  sysupdBootLabel.hidden = !showBoot;
  sysupdBootRow.hidden = !showBoot;
  btnSysupdBoot.hidden = !showBoot;
}

async function scanSysupd(silent) {
  if (!silent) busy(true);
  try {
    const raw = payloadMsg(await execRoot(HELPER + ' sysupd-src'));
    const sources = ((raw.match(/SOURCES=([^\s]*)/) || [])[1] || '')
      .split('|').filter(Boolean);
    const done = (raw.match(/DONE=([^\s]+)/) || [])[1] || 'none';
    const root = (raw.match(/ROOT=([^\s]+)/) || [])[1] || 'none';
    sysupdRoot = root !== 'none' ? root : '';
    applySysupdTargets(raw);
    sysupdSource.innerHTML = '';
    sources.forEach(p => {
      const o = document.createElement('option');
      o.value = p;
      o.textContent = p;
      sysupdSource.appendChild(o);
    });
    const doneSlot = (done === 'a' || done === 'b') ? done : '';
    sysupdButtons(doneSlot);
    sysupdProgress.textContent = doneSlot ? t('sysupdDone', doneSlot)
      : (sources.length ? t('sysupdFound', String(sources.length)) : t('sysupdIdle'));
    if (!silent) sayT(sources.length ? 'sysupdFound' : 'sysupdNoSrc',
                      sources.length ? 'ok' : 'err', String(sources.length));
    // Resume a flash that is still running after reopening the WebUI.
    const st = parseKv(payloadMsg(await execRoot(HELPER + ' sysupd-status')));
    if (st.STATE === 'running' && !sysupdRunning) {
      sysupdRunning = true;
      btnSysupdCancel.hidden = false;
      sysupdButtons('');
      sysupdProgress.textContent = t('sysupdRunning', st.PCT || '0');
      showSysupdProgress();
    }
    return sources;
  } catch (e) {
    sayRaw(localizeOut(String(e.message || e)), 'err');
    return [];
  } finally { if (!silent) busy(false); }
}

async function showSysupdProgress() {
  for (let poll = 0; poll < 600; poll++) {
    let st = {};
    try {
      st = parseKv(payloadMsg(await execRoot(HELPER + ' sysupd-status')));
    } catch (e) {
      if (++sysupdPollFail >= 5) {
        sysupdPollFail = 0;
        sayRaw(localizeOut(String(e.message || e)), 'err');
        sysupdRunning = false;
        btnSysupdCancel.hidden = true;
        return;
      }
      await sleepMs(1000);
      continue;
    }
    sysupdPollFail = 0;
    if (st.STATE === 'running') {
      sysupdRunning = true;
      btnSysupdCancel.hidden = false;
      sysupdButtons('');
      const pct = Number(st.PCT) || 0;
      const size = Number(st.SIZE) || 0;
      const phase = otaPhase(String(st.DETAIL || ''));
      const eta = size > 0 ? etaLine((pct / 100) * size, size, 'sysupd') : '';
      setPct(sysupdProgress, pct, (phase ? phase + ' · ' : '') +
        t('sysupdRunning', String(pct)) + eta);
      await sleepMs(1000);
      continue;
    }
    sysupdRunning = false;
    btnSysupdCancel.hidden = true;
    if (st.STATE === 'done') {
      const s = (st.SLOT === 'a' || st.SLOT === 'b') ? st.SLOT : '';
      await refreshSysupdTargets();
      sysupdButtons(s);
      setPct(sysupdProgress, 100, t('sysupdDone', s || '?'));
      setProgState(sysupdProgress, 'ok');
      hideElSoon(sysupdProgress);
      sayT('sysupdDone', 'ok', s || '?');
      return;
    }
    if (st.STATE === 'notactive') {
      await refreshSysupdTargets();
      sysupdButtons(st.SLOT === 'a' || st.SLOT === 'b' ? st.SLOT : '');
      sysupdProgress.textContent = t('sysupdNotActive');
      setProgState(sysupdProgress, 'err');
      hideElSoon(sysupdProgress);
      sayT('sysupdNotActive', 'err');
      return;
    }
    if (st.STATE === 'cancelled') {
      sysupdProgress.textContent = t('sysupdCancelled');
      setProgState(sysupdProgress, 'err');
      hideElSoon(sysupdProgress);
      sayT('sysupdCancelled', 'ok');
      return;
    }
    if (st.STATE === 'failed') {
      const detail = String(st.DETAIL || '');
      if (detail === 'INTERRUPTED') {
        sysupdProgress.textContent = t('sysupdInterrupted');
        setProgState(sysupdProgress, 'err');
        hideElSoon(sysupdProgress);
        sayT('sysupdInterrupted', 'err');
      } else {
        sysupdProgress.textContent = t('sysupdFailed', detail);
        setProgState(sysupdProgress, 'err');
        hideElSoon(sysupdProgress);
        sayRaw(t('sysupdFailed', detail), 'err');
      }
      return;
    }
    sysupdProgress.textContent = t('sysupdIdle');
    await sleepMs(1000);
  }
  // Poll budget exhausted while the backend still reported running. Leave a
  // clean state (no stale Cancel button, no stuck resume guard).
  sysupdRunning = false;
  btnSysupdCancel.hidden = true;
}

// Read only pre-check. Shows the security patch level of the selected ZIP
// against the level of the installed ROM and blocks a ZIP that must not be
// flashed.
async function sysupdCheck(path) {
  const raw = payloadMsg(await execRoot(HELPER + ' sysupd-meta ' + shQuote(path)));
  return parseKv(raw);
}

async function showSysupdInfo(path, boxId) {
  const box = document.getElementById(boxId || 'sysupdInfo');
  if (!path) { sayT('sysupdNoSrc', 'err'); return; }
  if (box) box.textContent = t('loading');
  try {
    const raw = payloadMsg(await execRoot(HELPER + ' sysupd-meta ' + shQuote(path)));
    const info = parseKv(raw);
    if (info.DG === '2') {
      showNoteTemp(box, t('sysupdOldBuild'), 'err');
      return;
    }
    const spl = (info.SPL && info.SPL !== 'none') ? info.SPL : '?';
    const inst = (info.INST_SPL && info.INST_SPL !== 'none') ? info.INST_SPL : '?';
    const verdict = info.DG === '1'
      ? t('ok') + ' (' + t('sysupdDowngrade') + ')'
      : t('ok');
    const m = verdict + '\n' + t('sysupdSPL', spl, inst);
    showNoteTemp(box, m, 'ok');
  } catch (e) {
    showNoteTemp(box, localizeOut(String(e.message || e)), 'err');
  }
}

async function flashSysupd() {
  const src = sysupdSource.value;
  if (!src) { sayT('sysupdNoSrc', 'err'); return; }
  let info = null;
  try {
    info = await sysupdCheck(src);
  } catch (e) {
    sayRaw(localizeOut(String(e.message || e)), 'err');
    return;
  }
  if (info.DG === '2') { sayT('sysupdOldBuild', 'err'); return; }
  await envWarn();
  const spl = (info.SPL && info.SPL !== 'none') ? info.SPL : '?';
  const inst = (info.INST_SPL && info.INST_SPL !== 'none') ? info.INST_SPL : '?';
  const text = t('sysupdConfirm') + '\n\n' + t('sysupdSPL', spl, inst) +
    (info.DG === '1' ? ' ' + t('sysupdDowngrade') : '');
  if (!await ask(t('sysupdFlash'), text, t('confirm'))) return;
  busy(true);
  try {
    const raw = payloadMsg(await execRoot(HELPER + ' sysupd-start ' + shQuote(src)));
    if (!/STARTED=1|RUNNING=1/.test(raw)) {
      throw new Error(raw.trim() || t('sysupdFailed', ''));
    }
    sysupdRunning = true;
    btnSysupdCancel.hidden = false;
    sysupdButtons('');
    delete dlStats.sysupd;
    sysupdProgress.textContent = t('sysupdRunning', '0');
    sayT('sysupdStarted', 'ok');
    sysupdTimer = setTimeout(() => showSysupdProgress(), 500);
  } catch (e) {
    sayRaw(localizeOut(String(e.message || e)), 'err');
  } finally { busy(false); }
}

async function reflashSysupdRecovery() {
  if (!sysupdDoneSlot) return;
  const src = sysupdRecovery.value;
  if (!src) { sayT('sysupdRecoveryMissing', 'err'); return; }
  runPreflash('sysupd-recovery', src, sysupdRecoveryNote);
  if (!await ask(t('sysupdReflashRecovery'),
                 t('sysupdRecoveryConfirm', sysupdDoneSlot), t('confirm'))) return;
  busy(true);
  try {
    const raw = payloadMsg(await execRoot(HELPER + ' sysupd-recovery ' + shQuote(src)));
    const m = raw.match(/OK_SYSUPD_RECOVERY:([^:]+):(.*)/);
    if (!m) throw new Error(t('recoveryInvalid'));
    sysupdProgress.textContent = t('sysupdRecoveryDone', m[1]);
    sysupdRecoveryNote.textContent = t('sysupdRecoveryDone', m[1]);
    sysupdRecoveryNote.hidden = false;
    sayT('sysupdRecoveryDone', 'ok', m[1]);
  } catch (e) { sayRaw(localizeOut(String(e.message || e)), 'err'); }
  finally { busy(false); }
}

async function reflashSysupdBoot() {
  if (!sysupdDoneSlot || !sysupdRoot) return;
  const img = sysupdBoot.value;
  if (img) runPreflash('sysupd-boot', img, sysupdBootNote);
  if (!await ask(t('sysupdReflashBoot'),
                 t('sysupdBootConfirm', sysupdDoneSlot), t('confirm'))) return;
  busy(true);
  try {
    const cmd = HELPER + ' sysupd-boot' + (img ? ' ' + shQuote(img) : '');
    const raw = payloadMsg(await execRoot(cmd));
    const m = raw.match(/OK_SYSUPD_BOOT:([^:]+):(.*)/);
    if (!m) throw new Error(t('sysupdBootInvalid'));
    sysupdProgress.textContent = t('sysupdBootDone', m[1]);
    sysupdBootNote.textContent = t('sysupdBootDone', m[1]);
    sysupdBootNote.hidden = false;
    sayT('sysupdBootDone', 'ok', m[1]);
  } catch (e) { sayRaw(localizeOut(String(e.message || e)), 'err'); }
  finally { busy(false); }
}

async function cancelSysupd() {
  if (sysupdTimer) { clearTimeout(sysupdTimer); sysupdTimer = null; }
  try {
    payloadMsg(await execRoot(HELPER + ' sysupd-cancel'));
    sysupdRunning = false;
    btnSysupdCancel.hidden = true;
    setProgState(sysupdProgress, 'err');
    sysupdProgress.textContent = t('sysupdCancelled');
    hideElSoon(sysupdProgress);
    sayT('sysupdCancelled', 'ok');
  } catch (e) { sayRaw(localizeOut(String(e.message || e)), 'err'); }
}


// Shared preflash runner (used by both crDroid and LineageOS panels).
// --- Pre-Flash Check: verify one selected image against its target partition --
async function runPreflash(target, img, noteEl) {
  if (!img) {
    showNoteTemp(noteEl, t('recoveryNoSrc'), 'err');
    sayT('recoveryNoSrc', 'err');
    return false;
  }
  try {
    const r = parseKv(payloadMsg(await execRoot(HELPER + ' preflash ' + target + ' ' + shQuote(img))));
    if (r.OK === 'yes') {
      let label;
      if (img === 'off') label = t('preflashLabelStock');
      else if (img === 'on') label = t('preflashLabelRootOn');
      else if (target.indexOf('recovery') === 0 || target === 'sysupd-recovery') label = t('recoveryTitle');
      else label = t('preflashLabelBoot');
      showNoteTemp(noteEl, t('preflashOk', label) + (r.PENDING === 'yes' ? ' · ' + t('pendYes') : ''), 'ok');
      return true;
    }
    showNoteTemp(noteEl, t('preflashNo', r.REASON || ''), 'err');
    return false;
  } catch (e) {
    showNoteTemp(noteEl, localizeOut(String(e.message || e)), 'err');
    return false;
  }
}
document.getElementById('btnRecoveryPreflash').onclick = () =>
  runPreflash('recovery-active', recoverySource.value, document.getElementById('recoveryPreflashNote'));
document.getElementById('btnSysupdRecoveryCheck').onclick = () =>
  runPreflash('sysupd-recovery', sysupdRecovery.value, sysupdRecoveryNote);
document.getElementById('btnSysupdBootCheck').onclick = () =>
  runPreflash('sysupd-boot', sysupdBoot.value, sysupdBootNote);
document.getElementById('btnSysupdReboot').onclick = async () => {
  if (!sysupdDoneSlot) return;
  if (!await ask(t('cRebootTitle'), t('cRebootText'), t('cRebootOk'))) return;
  busy(true);
  try {
    await execRoot('/system/bin/reboot');
    sayT('msgReboot', 'ok');
  } catch (e) { sayRaw(String(e.message || e), 'err'); }
  finally { busy(false); }
};

// --- crDroid OTA downloader: fetch JSON, ranged download, verify SHA-256 ----
