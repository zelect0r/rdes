// rdes WebUI actions: compact toggle, clear-staged, OrangeFox hook update,
// payload dumper and recovery reflash flows.
// Compact view: when enabled, opening a top-level section closes all others.
let compactMode = true;
const btnCompact = document.getElementById('btnCompact');
const topDetails = [...document.querySelectorAll('details')]
  .filter(d => !(d.closest ? d.closest('details') : null));
btnCompact.classList.toggle('active', compactMode);
btnCompact.onclick = () => {
  compactMode = !compactMode;
  btnCompact.classList.toggle('active', compactMode);
};
topDetails.forEach(d => d.addEventListener('toggle', () => {
  if (!compactMode || !d.open) return;
  topDetails.forEach(o => { if (o !== d && o.open) o.open = false; });
}));
const clearStagedBtn = document.getElementById('btnClearStaged');
let clearHoldTimer = null;
let clearHoldFired = false;
const clearHoldStart = e => {
  if (e.type === 'mousedown' && e.button !== 0) return;
  clearHoldFired = false;
  clearHoldTimer = setTimeout(() => {
    clearHoldTimer = null;
    clearHoldFired = true;
    showToast('staleRestoreHelp', null, 9000);
  }, 450);
};
const clearHoldEnd = () => {
  if (clearHoldTimer) { clearTimeout(clearHoldTimer); clearHoldTimer = null; }
};
clearStagedBtn.addEventListener('touchstart', clearHoldStart, { passive: true });
clearStagedBtn.addEventListener('touchend', clearHoldEnd);
clearStagedBtn.addEventListener('touchmove', clearHoldEnd);
clearStagedBtn.addEventListener('touchcancel', clearHoldEnd);
clearStagedBtn.addEventListener('mousedown', clearHoldStart);
clearStagedBtn.addEventListener('mouseup', clearHoldEnd);
clearStagedBtn.addEventListener('mouseleave', clearHoldEnd);
clearStagedBtn.onclick = async () => {
  if (clearHoldFired) { clearHoldFired = false; return; }
  const s = await refresh(true);
  if (s && s.PENDING === 'yes') { sayT('errClearStagedPending', 'err'); return; }
  if (!await ask(t('cClearStagedTitle'), t('cClearStagedText'), t('confirm'))) return;
  await run('clear-staged', 'msgClearStaged');
  await doctor();
};
document.getElementById('btnPrep').onclick = () => run('prepare', 'msgPrep');
document.getElementById('btnDefaults').onclick = () => run('restore', 'msgDefaults');

document.getElementById('btnKeybox').onclick = async () => {
  const s = await refresh(true);
  if (!s) { sayT('errStatus', 'err'); return; }
  if (s.KB_SOURCE !== 'yes') {
    showToast('toastKbMissing', null, 0, 'err');
    sayT('errKb', 'err');
    return;
  }
  showToast('toastKbFound', s.KB_PATH || '', 0, 'ok');
  let d = {};
  try { d = parseKv(await execRoot(HELPER + ' crdroid')); } catch (e) { /* no signature info */ }
  // The keybox handoff is crDroid-only. Refuse the import on other ROMs
  // instead of writing Secure keys that nothing reads.
  if (d.CRDROID !== 'yes') {
    showToast('toastNoCrdroid');
    sayT('kbWarn', 'err');
    return;
  }
  if (!await ask(t('cKbTitle'), t('cKbText'), t('confirm'))) return;
  await run('keybox-import', 'msgKbIn');
};

document.getElementById('btnPlayReset').onclick = async () => {
  if (!await ask(t('cPlayTitle'), t('cPlayText'), t('cPlayOk'))) return;
  await run('play-reset', 'msgPlayReset');
};

document.getElementById('btnDumpOn').onclick = async () => {
  if (!await ask(t('cDumpTitle'), t('cDumpText'), t('cDumpOk'))) return;
  await run('dump-on', 'msgDumpOn');
};

document.getElementById('btnExport').onclick = () => run('export', 'msgExport');

async function updateOrangeFoxHook() {
  const s = doctorState.s || {};
  const scriptOnly = s.PENDING === 'yes' && s.HOOK !== 'yes' && s.RECOVERY_HOOK === 'yes';
  const task = scriptOnly ? 'restore-script-update' : 'hook-update';
  busy(true);
  setPct(doctorVerdict, 0, t('hookUpdateRunning') + ' 0%');
  doctorVerdict.className = 'warn';
  let updated = false;
  try {
    const started = (await execRoot(HELPER + ' hook-update-start ' + task)).trim();
    if (!/^(STARTED=1|RUNNING=1)$/.test(started)) throw new Error(started || t('unexpected'));

    let state;
    let polls = 0;
    do {
      await new Promise(resolve => setTimeout(resolve, 650));
      state = parseKv(await execRoot(HELPER + ' hook-update-status'));
      const pct = Number(state.PCT);
      if (Number.isFinite(pct)) {
        const p = Math.max(0, Math.min(100, pct));
        setPct(doctorVerdict, p, t('hookUpdateRunning') + ' ' + p + '%');
      }
      if (++polls >= 300) throw new Error('HOOK_UPDATE_FAILED');
    } while (!state.STATE || state.STATE === 'idle' || state.STATE === 'running');

    const result = (await execRoot(HELPER + ' hook-update-result')).trim();
    const logMatch = result.match(/LOG_B64=([A-Za-z0-9+/=]+)/);
    if (logMatch) {
      renderRaw(decodeB64(logMatch[1]));
    } else {
      renderRaw(result);
    }
    if (/^ERROR:/.test(result)) throw new Error(result);
    if (state.STATE !== 'done') {
      throw new Error(state.DETAIL || 'HOOK_UPDATE_FAILED');
    }
    updated = true;
    sayT('msgHookUpdate', 'ok');
    showToast('msgHookUpdate', null, 5000, 'ok');
  } catch (e) {
    sayRaw(localizeOut(String(e.message || e)), 'err');
  } finally {
    if (updated && doctorState.kind === 'ok') {
      if (task === 'restore-script-update') {
        doctorState.s.HOOK = 'yes';
      } else {
        doctorState.s.RECOVERY_HOOK = 'yes';
        if (doctorState.s.PENDING === 'yes') doctorState.s.HOOK = 'yes';
      }
      renderDoctor();
    } else {
      await doctor();
    }
    busy(false);
  }
}
document.getElementById('btnHookUpdate').onclick = async () => {
  if (!await ask(t('hookUpdate'), t('hookUpdateConfirm'), t('confirm'))) return;
  await updateOrangeFoxHook();
};

// --- OTA payload tools: source discovery, partition list, extraction -------
const payloadSource = document.getElementById('payloadSource');
const payloadChecks = document.getElementById('payloadChecks');
const payloadParts = document.getElementById('payloadParts');
const payloadTarget = document.getElementById('payloadTarget');
let payloadNames = [];

function shQuote(s) {
  return "'" + String(s).replace(/'/g, "'\\''") + "'";
}

function payloadMsg(raw) {
  const m = raw.match(/^ERROR=(.*)/);
  if (m) throw new Error(localizeOut(m[1]));
  return raw;
}

async function scanPayload(silent) {
  if (!silent) busy(true);
  try {
    const raw = payloadMsg(await execRoot(HELPER + ' payload-src'));
    const m = raw.match(/SOURCES=(.*)/);
    const sources = m ? m[1].split('|').filter(Boolean) : [];
    payloadSource.innerHTML = '';
    sources.forEach(p => {
      const o = document.createElement('option');
      o.value = p;
      o.textContent = p;
      payloadSource.appendChild(o);
    });
    const inRdes = sources.find(p => p.indexOf('/sdcard/Download/rdes/') === 0);
    if (inRdes) payloadSource.value = inRdes;
    if (!silent) sayT(sources.length ? 'payloadFound' : 'payloadNoSrc',
                      sources.length ? 'ok' : 'err', String(sources.length));
    return sources;
  } catch (e) {
    sayRaw(localizeOut(String(e.message || e)), 'err');
    return [];
  } finally { if (!silent) busy(false); }
}

function renderPayloadChecks() {
  payloadChecks.innerHTML = '';
  payloadNames.forEach(name => {
    const label = document.createElement('label');
    const cb = document.createElement('input');
    cb.type = 'checkbox';
    cb.value = name;
    cb.checked = false;
    const text = document.createElement('span');
    text.textContent = name;
    label.append(cb, text);
    payloadChecks.append(label);
  });
}

function setPayloadChecks(on) {
  payloadChecks.querySelectorAll('input[type="checkbox"]').forEach(cb => {
    cb.checked = on;
  });
}

async function listPayload() {
  const src = payloadSource.value;
  if (!src) { sayT('payloadNoSrc', 'err'); return; }
  busy(true);
  try {
    const data = await execJson(HELPER + ' payload-list ' + shQuote(src));
    payloadNames = (data.partitions || []).filter(Boolean);
    renderPayloadChecks();
    payloadParts.textContent = t('payloadParts', payloadNames.join(', '));
    sayT('payloadListed', 'ok', String(payloadNames.length));
  } catch (e) { sayRaw(localizeOut(String(e.message || e)), 'err'); }
  finally { busy(false); }
}

async function dumpPayload() {
  const src = payloadSource.value;
  if (!src) { sayT('payloadNoSrc', 'err'); return; }
  const sel = Array.from(payloadChecks.querySelectorAll('input:checked'))
    .map(cb => cb.value).join(',');
  if (!sel) { sayT('payloadNoSel', 'err'); return; }
  const target = payloadTarget.value.trim() || '/sdcard/Download/rdes';
  if (!await ask(t('payloadDumpBtn'), t('payloadConfirm', target), t('confirm'))) return;
  closeConfirm(true);
  busy(true);
  const payloadProgressWrap = document.getElementById('payloadProgressWrap');
  const payloadProgress = document.getElementById('payloadProgress');
  try {
    payloadMsg(await execRoot(
      HELPER + ' payload-dump ' + shQuote(src) + ' ' + shQuote(sel) +
      ' ' + shQuote(target)));
    payloadProgressWrap.hidden = false;
    payloadProgressWrap.classList.remove('pg-ok', 'pg-err');
    setPct(payloadProgress, 0, '0%');
    let pct = 0;
    let failCount = 0;
    const wrapEl = payloadProgressWrap;
    for (let i = 0; i < 1800; i++) {
      await new Promise(r => setTimeout(r, 300));
      let st;
      try { st = await execRoot(HELPER + ' payload-dump-status'); }
      catch {
        failCount++;
        if (failCount >= 5) {
          setPct(payloadProgress, pct, t('payloadFailed', 'status'));
          setProgState(wrapEl, 'err');
          hideElSoon(wrapEl, 6000);
          throw new Error(t('payloadFailed', 'status'));
        }
        continue;
      }
      failCount = 0;
      const state = (st.match(/STATE=(\w+)/) || [])[1] || '';
      pct = Number((st.match(/PCT=(\d+)/) || [])[1] || '0');
      const got = Number((st.match(/GOT=(\d+)/) || [])[1] || '0');
      const total = Number((st.match(/TOTAL=(\d+)/) || [])[1] || '0');
      const name = (st.match(/NAME=(.*?)(?:\s|$)/) || [])[1] || '';
      const detail = (st.match(/DETAIL=(\S+)/) || [])[1] || '';
      let txt = String(pct) + '%';
      if (name) txt += ' · ' + name;
      if (total > 0 && got >= 0) {
        txt += ' · ' + otaMiB(got) + '/' + otaMiB(total) + ' MiB' + etaLine(got, total, 'flash');
      }
      setPct(payloadProgress, pct, txt);
      if (state === 'done') {
        const raw = payloadMsg(await execRoot(HELPER + ' payload-dump-result'));
        const dumped = (raw.match(/DUMPED=(\d+)/) || [])[1] || '0';
        const bad = (raw.match(/BAD=(\d+)/) || [])[1] || '0';
        const files = (raw.match(/FILES=(.*)/) || [])[1] || '';
        if (bad !== '0') throw new Error(t('payloadBad', bad));
        setPct(payloadProgress, 100, '100%');
        hideElSoon(wrapEl, 3000);
        const names = files.split('|').filter(Boolean);
        payloadParts.classList.remove('err');
        payloadParts.classList.add('ok');
        payloadParts.textContent = names.length
          ? t('payloadDone', names.join(', '))
          : t('payloadDone', files.trim());
        sayT('msgPayloadDump', 'ok', dumped + ' → ' + target);
        return;
      }
      if (state === 'failed') {
        const msg = /INTERRUPTED/.test(detail)
          ? t('payloadInterrupted') : t('payloadFailed', detail);
        setPct(payloadProgress, pct, msg);
        setProgState(wrapEl, 'err');
        hideElSoon(wrapEl, 6000);
        throw new Error(msg);
      }
    }
    setPct(payloadProgress, pct, t('payloadTimeout'));
    setProgState(wrapEl, 'err');
    hideElSoon(wrapEl, 6000);
    throw new Error(t('payloadTimeout'));
  } catch (e) {
    sayRaw(localizeOut(String(e.message || e)), 'err');
    setPct(payloadProgress, pct, String(e.message || e));
    setProgState(payloadProgressWrap, 'err');
    hideElSoon(payloadProgressWrap, 6000);
  } finally { busy(false); }
}

document.getElementById('btnPayloadScan').onclick = () => scanPayload(false);
document.getElementById('btnPayloadList').onclick = () => listPayload();
document.getElementById('btnPayloadAll').onclick = () => setPayloadChecks(true);
document.getElementById('btnPayloadNone').onclick = () => setPayloadChecks(false);
document.getElementById('btnPayloadDump').onclick = () => dumpPayload();

// --- Reflash recovery on the active slot ------------------------------------
const recoverySource = document.getElementById('recoverySource');
const recoveryProgress = document.getElementById('recoveryProgress');
let recoveryActiveSlot = '';

async function scanRecovery(silent) {
  if (!silent) busy(true);
  recoveryActiveSlot = '';
  try {
    const raw = payloadMsg(await execRoot(HELPER + ' recovery-src'));
    const slotMatch = raw.match(/SLOT=([^\s]+)/);
    const srcMatch = raw.match(/SOURCES=([^\s]*)/);
    const typeMatch = raw.match(/TYPES=([^\s]*)/);
    const slotRaw = (slotMatch && slotMatch[1] !== 'unknown') ? slotMatch[1].replace(/^_/, '') : '';
    recoveryActiveSlot = (slotRaw === 'a' || slotRaw === 'b') ? slotRaw : '';
    const sources = srcMatch ? srcMatch[1].split('|').filter(Boolean) : [];
    const types = typeMatch ? typeMatch[1].split('|') : [];
    recoverySource.innerHTML = '';
    sources.forEach((p, idx) => {
      const o = document.createElement('option');
      o.value = p;
      o.textContent = types[idx] ? (p + ' (' + types[idx] + ')') : p;
      recoverySource.appendChild(o);
    });
    const bothSel = document.getElementById('recoveryBothSource');
    if (bothSel) {
      bothSel.innerHTML = '';
      sources.forEach((p, idx) => {
        const o = document.createElement('option');
        o.value = p;
        o.textContent = types[idx] ? (p + ' (' + types[idx] + ')') : p;
        bothSel.appendChild(o);
      });
    }
    if (recoveryActiveSlot) {
      recoveryProgress.textContent = t('recoverySlotHint', recoveryActiveSlot);
    } else if (!sources.length) {
      recoveryProgress.textContent = t('recoveryIdle');
    }
    if (!silent) sayT(sources.length ? 'recoveryFound' : 'recoveryNoSrc',
                      sources.length ? 'ok' : 'err', String(sources.length));
    return sources;
  } catch (e) {
    sayRaw(localizeOut(String(e.message || e)), 'err');
    return [];
  } finally { if (!silent) busy(false); }
}

async function reflashRecovery() {
  const src = recoverySource.value;
  if (!src) { sayT('recoveryNoSrc', 'err'); return; }
  const slotNorm = recoveryActiveSlot.replace(/^_/, '');
  if (/\/recovery_[ab]\.img$/.test(src) &&
      (slotNorm === 'a' || slotNorm === 'b') &&
      !src.endsWith('/recovery_' + slotNorm + '.img')) {
    sayT('recoveryWrongSlot', 'err');
    return;
  }
  const confirmMsg = t('recoveryConfirm').replace(/<\/?code>/g, '');
  runPreflash('recovery-active', src, document.getElementById('recoveryPreflashNote'));
  if (!await ask(t('recoveryReflash'), confirmMsg, t('confirm'))) return;
  busy(true);
  try {
    const raw = payloadMsg(await execRoot(HELPER + ' recovery-reflash ' + shQuote(src)));
    const m = raw.match(/OK_RECOVERY:([^:]+):(.*)/);
    if (!m) throw new Error(t('recoveryInvalid'));
    recoveryProgress.textContent = t('recoveryDone', m[1]);
    setProgState(recoveryProgress, 'ok');
    hideElSoon(recoveryProgress);
    sayT('recoveryDone', 'ok', m[1]);
  } catch (e) {
    sayRaw(localizeOut(String(e.message || e)), 'err');
  } finally { busy(false); }
}

document.getElementById('btnRecoveryScan').onclick = () => scanRecovery(false);
document.getElementById('btnRecoveryReflash').onclick = () => reflashRecovery();

async function reflashRecoveryBoth() {
  const sel = document.getElementById('recoveryBothSource');
  const src = sel ? sel.value : '';
  const note = document.getElementById('recoveryBothNote');
  if (!src) {
    showNoteTemp(note, t('recoveryNoSrc'), 'err');
    return;
  }
  if (!await ask(t('recoveryBothTitle'), t('recoveryBothConfirm'), t('confirm'))) return;
  busy(true);
  try {
    const raw = payloadMsg(await execRoot(HELPER + ' recovery-flash-both ' + shQuote(src)));
    const m = raw.match(/OK_RECOVERY_BOTH:(\d+):(.*)/);
    if (!m) throw new Error(t('recoveryInvalid'));
    showNoteTemp(note, t('recoveryBothDone', m[1]), 'ok');
    sayT('recoveryBothDone', 'ok', m[1]);
  } catch (e) {
    showNoteTemp(note, localizeOut(String(e.message || e)), 'err');
  } finally { busy(false); }
}
document.getElementById('btnRecoveryBothScan').onclick = () => scanRecovery(false);
document.getElementById('btnRecoveryBothFlash').onclick = () => reflashRecoveryBoth();
document.getElementById('btnRecoveryBothPreflash').onclick = () =>
  runPreflash('recovery-both', document.getElementById('recoveryBothSource').value,
    document.getElementById('recoveryBothPreflashNote'));
document.getElementById('btnPreflashOff').onclick = () =>
  runPreflash('boot-active', 'off', document.getElementById('preflashRootNote'));
document.getElementById('btnPreflashOn').onclick = () =>
  runPreflash('boot-active', 'on', document.getElementById('preflashRootNote'));

document.getElementById('btnDisable').onclick = async () => {
  if (!disableArmed) {
    setDisableArmed(true);
    sayT('armMsg', 'err');
    return;
  }
  setDisableArmed(false);
  const s = await refresh(true);
  if (s && s.OFF_OK !== 'yes') { sayT('errNoOff', 'err'); return; }
  try {
    const d = parseKv(await execRoot(HELPER + ' doctor'));
    // Only real doctor failures block. A stale staged image is only fatal
    // while an OrangeFox restore is actually pending.
    const fatal = ['SLOT_OK','DEV_OK','BOOT_MAGIC','OFF_MAGIC','ON_MAGIC'];
    if (d.PENDING === 'yes') fatal.push('RESTORE_MATCH');
    if (fatal.some(k => d[k] === 'no')) { sayT('errDoctorFail', 'err'); return; }
  } catch (e) { /* bridge hiccup: keep the existing manual checks */ }
  if (!await ask(t('cDisableTitle'), t('cDisableText'), t('cDisableOk'))) return;
  await run('disable', 'msgDisable');
};

document.getElementById('btnEnable').onclick = async () => {
  const s = await refresh(true);
  if (s && s.ON_OK !== 'yes') { sayT('errNoOn', 'err'); return; }
  if (!await ask(t('cUndoTitle'), t('cUndoText'), t('cUndoOk'))) return;
  await run('enable', 'msgUndo');
};

document.getElementById('btnReboot').onclick = async () => {
  if (!await ask(t('cRebootTitle'), t('cRebootText'), t('cRebootOk'))) return;
  busy(true);
  try {
    await execRoot('/system/bin/reboot');
    sayT('msgReboot', 'ok');
  } catch (e) { sayRaw(String(e.message || e), 'err'); }
  finally { busy(false); }
};
