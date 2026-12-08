// rdes WebUI System Updater - LineageOS panel (owns losupd state).
// --- LineageOS system updater: same engine, own state -----------------------
const losupdSection = document.getElementById('losupdSection');
const losupdSource = document.getElementById('losupdSource');
const losupdProgress = document.getElementById('losupdProgress');
const losupdAfter = document.getElementById('losupdAfter');
const btnLosupdCancel = document.getElementById('btnLosupdCancel');
const btnLosupdBoot = document.getElementById('btnLosupdBoot');
const losupdBootLabel = document.getElementById('losupdBootLabel');
const losupdBootRow = document.getElementById('losupdBootRow');
const btnLosupdRecovery = document.getElementById('btnLosupdRecovery');
const btnLosupdRecoveryScan = document.getElementById('btnLosupdRecoveryScan');
const btnLosupdBootScan = document.getElementById('btnLosupdBootScan');
const losupdRecovery = document.getElementById('losupdRecovery');
const losupdBoot = document.getElementById('losupdBoot');
const losupdRecoveryNote = document.getElementById('losupdRecoveryNote');
const losupdBootNote = document.getElementById('losupdBootNote');
let losupdTimer = null;
let losupdPollFail = 0;
let losupdDoneSlot = '';
let losupdRoot = '';
let losupdRunning = false;

function applyLosupdTargets(raw) {
  const rec = ((raw.match(/RECOVERY=([^\s]*)/) || [])[1] || '')
    .split('|').filter(Boolean);
  const recTypes = ((raw.match(/RECOVERY_TYPES=([^\s]*)/) || [])[1] || '')
    .split('|').filter(Boolean);
  const boots = ((raw.match(/BOOTS=([^\s]*)/) || [])[1] || '')
    .split('|').filter(Boolean);
  fillSysupdTarget(losupdRecovery, rec, recTypes);
  fillSysupdTarget(losupdBoot, boots);
}

async function refreshLosupdTargets() {
  try {
    applyLosupdTargets(payloadMsg(await execRoot(HELPER + ' losupd-src')));
  } catch (e) { /* keep the current selection */ }
}

async function scanLosupdTargets(kind) {
  busy(true);
  try {
    const raw = payloadMsg(await execRoot(HELPER + ' losupd-src'));
    applyLosupdTargets(raw);
    const sel = kind === 'boot' ? losupdBoot : losupdRecovery;
    showToast('sysupdScanDone', String(sel.options.length), 0, 'ok');
  } catch (e) {
    sayRaw(localizeOut(String(e.message || e)), 'err');
  } finally { busy(false); }
}

function losupdButtons(doneSlot) {
  losupdDoneSlot = (doneSlot === 'a' || doneSlot === 'b') ? doneSlot : '';
  losupdAfter.hidden = !losupdDoneSlot;
  const showBoot = !!(losupdDoneSlot && losupdRoot);
  losupdBootLabel.hidden = !showBoot;
  losupdBootRow.hidden = !showBoot;
  btnLosupdBoot.hidden = !showBoot;
  losupdRecoveryNote.hidden = true;
  losupdBootNote.hidden = true;
}

async function scanLosupd(silent) {
  if (!silent) busy(true);
  try {
    const raw = payloadMsg(await execRoot(HELPER + ' losupd-src'));
    const sources = ((raw.match(/SOURCES=([^\s]*)/) || [])[1] || '')
      .split('|').filter(Boolean);
    const done = (raw.match(/DONE=([^\s]+)/) || [])[1] || 'none';
    const root = (raw.match(/ROOT=([^\s]+)/) || [])[1] || 'none';
    losupdRoot = root !== 'none' ? root : '';
    applyLosupdTargets(raw);
    losupdSource.innerHTML = '';
    sources.forEach(p => {
      const o = document.createElement('option');
      o.value = p;
      o.textContent = p;
      losupdSource.appendChild(o);
    });
    const doneSlot = (done === 'a' || done === 'b') ? done : '';
    if (sources.length) await showLosupdInfo(losupdSource.value);
    losupdButtons(doneSlot);
    losupdProgress.textContent = doneSlot ? t('sysupdDone', doneSlot)
      : (sources.length ? t('losupdFound', String(sources.length)) : t('losupdIdle'));
    if (!silent) sayT(sources.length ? 'losupdFound' : 'losupdNoSrc',
                      sources.length ? 'ok' : 'err', String(sources.length));
    const st = parseKv(payloadMsg(await execRoot(HELPER + ' losupd-status')));
    if (st.STATE === 'running' && !losupdRunning) {
      losupdRunning = true;
      btnLosupdCancel.hidden = false;
      losupdButtons('');
      losupdProgress.textContent = t('sysupdRunning', st.PCT || '0');
      showLosupdProgress();
    }
    return sources;
  } catch (e) {
    sayRaw(localizeOut(String(e.message || e)), 'err');
    return [];
  } finally { if (!silent) busy(false); }
}

async function showLosupdProgress() {
  for (let poll = 0; poll < 600; poll++) {
    let st = {};
    try {
      st = parseKv(payloadMsg(await execRoot(HELPER + ' losupd-status')));
    } catch (e) {
      if (++losupdPollFail >= 5) {
        losupdPollFail = 0;
        sayRaw(localizeOut(String(e.message || e)), 'err');
        losupdRunning = false;
        btnLosupdCancel.hidden = true;
        return;
      }
      await sleepMs(1000);
      continue;
    }
    losupdPollFail = 0;
    if (st.STATE === 'running') {
      losupdRunning = true;
      btnLosupdCancel.hidden = false;
      losupdButtons('');
      const pct = Number(st.PCT) || 0;
      const size = Number(st.SIZE) || 0;
      const phase = otaPhase(String(st.DETAIL || ''));
      const eta = size > 0 ? etaLine((pct / 100) * size, size, 'losupd') : '';
      setPct(losupdProgress, pct, (phase ? phase + ' · ' : '') +
        t('sysupdRunning', String(pct)) + eta);
      await sleepMs(1000);
      continue;
    }
    losupdRunning = false;
    btnLosupdCancel.hidden = true;
    if (st.STATE === 'done') {
      const s = (st.SLOT === 'a' || st.SLOT === 'b') ? st.SLOT : '';
      await refreshLosupdTargets();
      losupdButtons(s);
      losupdProgress.textContent = t('sysupdDone', s || '?');
      setProgState(losupdProgress, 'ok');
      hideElSoon(losupdProgress);
      sayT('sysupdDone', 'ok', s || '?');
      return;
    }
    if (st.STATE === 'notactive') {
      await refreshLosupdTargets();
      losupdButtons(st.SLOT === 'a' || st.SLOT === 'b' ? st.SLOT : '');
      losupdProgress.textContent = t('sysupdNotActive');
      setProgState(losupdProgress, 'err');
      hideElSoon(losupdProgress);
      sayT('sysupdNotActive', 'err');
      return;
    }
    if (st.STATE === 'cancelled') {
      losupdProgress.textContent = t('sysupdCancelled');
      setProgState(losupdProgress, 'err');
      hideElSoon(losupdProgress);
      sayT('sysupdCancelled', 'ok');
      return;
    }
    if (st.STATE === 'failed') {
      const detail = String(st.DETAIL || '');
      if (detail === 'INTERRUPTED') {
        losupdProgress.textContent = t('sysupdInterrupted');
        setProgState(losupdProgress, 'err');
        hideElSoon(losupdProgress);
        sayT('sysupdInterrupted', 'err');
      } else {
        losupdProgress.textContent = t('sysupdFailed', detail);
        setProgState(losupdProgress, 'err');
        hideElSoon(losupdProgress);
        sayRaw(t('sysupdFailed', detail), 'err');
      }
      return;
    }
    losupdProgress.textContent = t('losupdIdle');
    await sleepMs(1000);
  }
  // Poll budget exhausted while the backend still reported running. Leave a
  // clean state (no stale Cancel button, no stuck resume guard).
  losupdRunning = false;
  btnLosupdCancel.hidden = true;
}

async function losupdCheck(path) {
  const raw = payloadMsg(await execRoot(HELPER + ' losupd-meta ' + shQuote(path)));
  return parseKv(raw);
}

async function showLosupdInfo(path) {
  const box = document.getElementById('losupdInfo');
  if (!box) return;
  if (!path) { box.textContent = ''; return; }
  try {
    const info = await losupdCheck(path);
    if (info.DG === '2') {
      box.textContent = t('losupdOldBuild');
      return;
    }
    const spl = (info.SPL && info.SPL !== 'none') ? info.SPL : '?';
    const inst = (info.INST_SPL && info.INST_SPL !== 'none') ? info.INST_SPL : '?';
    box.textContent = t('sysupdSPL', spl, inst) +
      (info.DG === '1' ? ' ' + t('sysupdDowngrade') : '');
  } catch (e) {
    box.textContent = localizeOut(String(e.message || e));
  }
}

async function flashLosupd() {
  const src = losupdSource.value;
  if (!src) { sayT('losupdNoSrc', 'err'); return; }
  let info = null;
  try {
    info = await losupdCheck(src);
  } catch (e) {
    sayRaw(localizeOut(String(e.message || e)), 'err');
    return;
  }
  if (info.DG === '2') { sayT('losupdOldBuild', 'err'); return; }
  await envWarn();
  const text = t('losupdConfirm') +
    (info.DG === '1' ? ' ' + t('sysupdDowngrade') : '');
  if (!await ask(t('sysupdFlash'), text, t('confirm'))) return;
  busy(true);
  try {
    const raw = payloadMsg(await execRoot(HELPER + ' losupd-start ' + shQuote(src)));
    if (!/STARTED=1|RUNNING=1/.test(raw)) {
      throw new Error(raw.trim() || t('sysupdFailed', ''));
    }
    losupdRunning = true;
    btnLosupdCancel.hidden = false;
    losupdButtons('');
    delete dlStats.losupd;
    losupdProgress.textContent = t('sysupdRunning', '0');
    sayT('sysupdStarted', 'ok');
    losupdTimer = setTimeout(() => showLosupdProgress(), 500);
  } catch (e) {
    sayRaw(localizeOut(String(e.message || e)), 'err');
  } finally { busy(false); }
}

async function reflashLosupdRecovery() {
  if (!losupdDoneSlot) return;
  const src = losupdRecovery.value;
  if (!src) { sayT('sysupdRecoveryMissing', 'err'); return; }
  if (!await ask(t('sysupdReflashRecovery'),
                 t('sysupdRecoveryConfirm', losupdDoneSlot), t('confirm'))) return;
  busy(true);
  try {
    const raw = payloadMsg(await execRoot(HELPER + ' losupd-recovery ' + shQuote(src)));
    const m = raw.match(/OK_SYSUPD_RECOVERY:([^:]+):(.*)/);
    if (!m) throw new Error(t('recoveryInvalid'));
    losupdProgress.textContent = t('sysupdRecoveryDone', m[1]);
    losupdRecoveryNote.textContent = t('sysupdRecoveryDone', m[1]);
    losupdRecoveryNote.hidden = false;
    sayT('sysupdRecoveryDone', 'ok', m[1]);
  } catch (e) { sayRaw(localizeOut(String(e.message || e)), 'err'); }
  finally { busy(false); }
}

async function reflashLosupdBoot() {
  if (!losupdDoneSlot || !losupdRoot) return;
  const img = losupdBoot.value;
  if (img) runPreflash('sysupd-boot', img, losupdBootNote);
  if (!await ask(t('sysupdReflashBoot'),
                 t('sysupdBootConfirm', losupdDoneSlot), t('confirm'))) return;
  busy(true);
  try {
    const cmd = HELPER + ' losupd-boot' + (img ? ' ' + shQuote(img) : '');
    const raw = payloadMsg(await execRoot(cmd));
    const m = raw.match(/OK_SYSUPD_BOOT:([^:]+):(.*)/);
    if (!m) throw new Error(t('sysupdBootInvalid'));
    losupdProgress.textContent = t('sysupdBootDone', m[1]);
    losupdBootNote.textContent = t('sysupdBootDone', m[1]);
    losupdBootNote.hidden = false;
    sayT('sysupdBootDone', 'ok', m[1]);
  } catch (e) { sayRaw(localizeOut(String(e.message || e)), 'err'); }
  finally { busy(false); }
}

async function cancelLosupd() {
  if (losupdTimer) { clearTimeout(losupdTimer); losupdTimer = null; }
  try {
    payloadMsg(await execRoot(HELPER + ' losupd-cancel'));
    losupdRunning = false;
    btnLosupdCancel.hidden = true;
    setProgState(losupdProgress, 'err');
    losupdProgress.textContent = t('sysupdCancelled');
    hideElSoon(losupdProgress);
    sayT('sysupdCancelled', 'ok');
  } catch (e) { sayRaw(localizeOut(String(e.message || e)), 'err'); }
}

document.getElementById('losupdSource').onchange = () => showLosupdInfo(losupdSource.value);
document.getElementById('btnLosupdMetaCheck').onclick = () => showLosupdInfo(losupdSource.value);
document.getElementById('btnLosupdRecoveryCheck').onclick = () =>
  runPreflash('sysupd-recovery', losupdRecovery.value, losupdRecoveryNote);
document.getElementById('btnLosupdBootCheck').onclick = () =>
  runPreflash('sysupd-boot', losupdBoot.value, losupdBootNote);
document.getElementById('btnLosupdScan').onclick = () => scanLosupd(false);
document.getElementById('btnLosupdFlash').onclick = () => flashLosupd();
document.getElementById('btnLosupdCancel').onclick = () => cancelLosupd();
document.getElementById('btnLosupdRecovery').onclick = () => reflashLosupdRecovery();
document.getElementById('btnLosupdRecoveryScan').onclick = () => scanLosupdTargets('rec');
document.getElementById('btnLosupdBoot').onclick = () => reflashLosupdBoot();
document.getElementById('btnLosupdBootScan').onclick = () => scanLosupdTargets('boot');
document.getElementById('btnLosupdReboot').onclick = async () => {
  if (!losupdDoneSlot) return;
  if (!await ask(t('cRebootTitle'), t('cRebootText'), t('cRebootOk'))) return;
  busy(true);
  try {
    await execRoot('/system/bin/reboot');
    sayT('msgReboot', 'ok');
  } catch (e) { sayRaw(String(e.message || e), 'err'); }
  finally { busy(false); }
};

document.getElementById('sysupdSource').onchange = () => showSysupdInfo(sysupdSource.value);
document.getElementById('btnSysupdScan').onclick = () => scanSysupd(false);
document.getElementById('btnSysupdFlash').onclick = () => flashSysupd();
document.getElementById('btnSysupdCancel').onclick = () => cancelSysupd();
document.getElementById('btnSysupdRecovery').onclick = () => reflashSysupdRecovery();
document.getElementById('btnSysupdRecoveryScan').onclick = () => scanSysupdTargets('rec');
document.getElementById('btnSysupdBoot').onclick = () => reflashSysupdBoot();
document.getElementById('btnSysupdBootScan').onclick = () => scanSysupdTargets('boot');

