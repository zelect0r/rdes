// rdes WebUI rdes Updater panel (module self-update downloader).
// --- rdes Updater: download module release ZIPs from GitHub ------------------
const rdesUpdRel = document.getElementById('rdesUpdRel');
const rdesUpdLine = document.getElementById('rdesUpdLine');
const rdesUpdProgress = document.getElementById('rdesUpdProgress');
const rdesUpdTarget = document.getElementById('rdesUpdTarget');
const rdesUpdThreads = document.getElementById('rdesUpdThreads');
let rdesUpdTimer = null;

async function fetchRdesUpd(silent) {
  if (!silent) busy(true);
  try {
    const data = await execJson(HELPER + ' rdes-upd-list');
    const rel = (data.releases || []).filter(r => r.version && r.size && r.url);
    rdesUpdRel.innerHTML = '';
    rel.forEach((r, i) => {
      const o = document.createElement('option');
      o.value = String(i + 1);
      o.textContent = r.version + ' · ' + (r.date || '?') + ' · ' +
                      otaMiB(r.size) + ' MiB';
      o.dataset.mib = String(Math.round(r.size / 1048576));
      rdesUpdRel.appendChild(o);
    });
    const cur = data.current || '';
    rdesUpdLine.textContent = t('rdesUpdFound', String(rel.length)) +
      (cur ? ' · ' + t('rdesUpdCurrent', cur) : '');
    return rel;
  } catch (e) {
    sayRaw(localizeOut(String(e.message || e)), 'err');
    return [];
  } finally { if (!silent) busy(false); }
}

let rdesUpdPollFail = 0;
async function showRdesUpdProgress(arg) {
  if (rdesUpdTimer) { clearTimeout(rdesUpdTimer); rdesUpdTimer = null; }
  let raw;
  try { raw = payloadMsg(await execRoot(HELPER + ' rdes-upd-status')); }
  catch (e) {
    if (++rdesUpdPollFail >= 5) { rdesUpdPollFail = 0; document.getElementById('btnRdesUpdCancel').hidden = true; sayRaw(localizeOut(String(e.message || e)), 'err'); return; }
    rdesUpdTimer = setTimeout(() => showRdesUpdProgress(arg), 1000);
    return;
  }
  rdesUpdPollFail = 0;
  const s = parseKv(raw);
  const name = s.NAME || (arg && arg.name) || '';
  if (s.STATE === 'done') {
    document.getElementById('btnRdesUpdCancel').hidden = true;
    setPct(rdesUpdProgress, 100, t('rdesUpdDone', name));
    setProgState(rdesUpdProgress, 'ok');
    hideElSoon(rdesUpdProgress);
    sayT('rdesUpdDone', 'ok', name);
    return;
  }
  setPct(rdesUpdProgress, s.PCT, t('otaProgress', s.PCT || '0',
    otaMiB(s.GOT), otaMiB(s.TOTAL || (arg && arg.size)), name) +
    etaLine(Number(s.GOT) || 0, Number(s.TOTAL || (arg && arg.size)) || 0, 'rdes'));
  if (s.STATE === 'running') {
    document.getElementById('btnRdesUpdCancel').hidden = false;
    rdesUpdTimer = setTimeout(() => showRdesUpdProgress(arg), 1000);
  } else if (s.STATE === 'cancelled') {
    document.getElementById('btnRdesUpdCancel').hidden = true;
    setProgState(rdesUpdProgress, 'err');
    hideElSoon(rdesUpdProgress);
    sayT('otaCancelled', 'ok');
  } else if (s.STATE === 'idle') {
    document.getElementById('btnRdesUpdCancel').hidden = true;
    setProgState(rdesUpdProgress, 'err');
    hideElSoon(rdesUpdProgress);
    if (!arg || !arg.quiet) sayT('otaFailed', 'err', s.DETAIL || 'idle');
  } else {
    document.getElementById('btnRdesUpdCancel').hidden = true;
    setProgState(rdesUpdProgress, 'err');
    hideElSoon(rdesUpdProgress);
    sayT('otaFailed', 'err', s.DETAIL || 'failed');
  }
}

async function downloadRdesUpd() {
  const entry = rdesUpdRel.value;
  if (!entry) { sayT('rdesUpdNoSel', 'err'); return; }
  const threads = parseInt(rdesUpdThreads.value, 10);
  if (!threads || threads < 1 || threads > 16) {
    sayT('otaBadThreads', 'err', '16');
    return;
  }
  const opt = rdesUpdRel.selectedOptions && rdesUpdRel.selectedOptions[0];
  if (!spaceEnough(parseInt((opt && opt.dataset && opt.dataset.mib) || '0', 10))) return;
  await envWarn();
  const target = rdesUpdTarget.value.trim() || '/sdcard/Download/rdes';
  if (!await ask(t('otaDownload'), t('rdesUpdConfirm', target), t('confirm'))) return;
  busy(true);
  try {
    const raw = payloadMsg(await execRoot(
      HELPER + ' rdes-upd-download ' + entry + ' ' + threads + ' ' + shQuote(target)));
    const name = (raw.match(/NAME=([^\s]+)/) || [])[1] || '';
    const size = (raw.match(/SIZE=(\d+)/) || [])[1] || '0';
    sayT('otaStarted', 'ok', name);
    delete dlStats.rdes;
    rdesUpdPollFail = 0;
    document.getElementById('btnRdesUpdCancel').hidden = false;
    setPct(rdesUpdProgress, 0, t('otaProgress', '0', '0', otaMiB(size), name));
    showRdesUpdProgress({ name, size });
  } catch (e) { sayRaw(localizeOut(String(e.message || e)), 'err'); }
  finally { busy(false); }
}

async function verifyRdesUpd() {
  const entry = rdesUpdRel.value;
  if (!entry) { sayT('rdesUpdNoSel', 'err'); return; }
  const target = rdesUpdTarget.value.trim() || '/sdcard/Download/rdes';
  busy(true);
  try {
    const raw = payloadMsg(await execRoot(
      HELPER + ' rdes-upd-verify ' + entry + ' ' + shQuote(target)));
    const m = raw.match(/OK_VERIFY:(\d+):(.+)/);
    if (!m) throw new Error(t('rdesUpdFail'));
    showNoteTemp(document.getElementById('rdesUpdVerifyNote'), t('otaVerifyOk', m[2]), 'ok');
    sayT('otaVerifyOk', 'ok', m[2]);
  } catch (e) {
    const txt = localizeOut(String(e.message || e));
    showNoteTemp(document.getElementById('rdesUpdVerifyNote'), txt, 'err');
    sayRaw(txt, 'err');
  }
  finally { busy(false); }
}

async function cancelRdesUpd() {
  if (rdesUpdTimer) { clearTimeout(rdesUpdTimer); rdesUpdTimer = null; }
  try {
    payloadMsg(await execRoot(HELPER + ' rdes-upd-cancel'));
    document.getElementById('btnRdesUpdCancel').hidden = true;
    sayT('otaCancelled', 'ok');
    rdesUpdProgress.textContent = t('rdesUpdIdle');
  } catch (e) { sayRaw(localizeOut(String(e.message || e)), 'err'); }
}

document.getElementById('btnRdesUpdFetch').onclick = () => fetchRdesUpd(false);
document.getElementById('btnRdesUpdDownload').onclick = () => downloadRdesUpd();
document.getElementById('btnRdesUpdVerify').onclick = () => verifyRdesUpd();
document.getElementById('btnRdesUpdCancel').onclick = () => cancelRdesUpd();

