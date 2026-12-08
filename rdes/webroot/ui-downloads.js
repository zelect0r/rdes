// rdes WebUI OTA / LineageOS downloader panels and shared progress helpers.
const otaDevice = document.getElementById('otaDevice');
const otaBranch = document.getElementById('otaBranch');
const otaEntry = document.getElementById('otaEntry');
const otaThreads = document.getElementById('otaThreads');
const otaTarget = document.getElementById('otaTarget');
const otaProgress = document.getElementById('otaProgress');
const otaScheduleTime = document.getElementById('otaScheduleTime');
const btnOtaSchedule = document.getElementById('btnOtaSchedule');
let otaTimer = null;
let otaScheduleTimer = null;

// Start the OTA download later at a chosen wall-clock time. The WebView must
// stay open until then; the pending time is remembered in localStorage so a
// reload can reschedule it.
btnOtaSchedule.onclick = () => {
  const val = otaScheduleTime.value;
  if (!val) { sayT('scheduleSet', 'err', t('none')); return; }
  const [h, m] = val.split(':').map(Number);
  const now = new Date();
  const target = new Date(now);
  target.setHours(h, m, 0, 0);
  let delta = target.getTime() - now.getTime();
  if (delta < 0) delta += 86400000;
  lsSet('rdes.ota.schedule', val);
  if (otaScheduleTimer) { clearTimeout(otaScheduleTimer); otaScheduleTimer = null; }
  otaScheduleTimer = setTimeout(() => {
    lsDel('rdes.ota.schedule');
    sayT('scheduleSet', 'ok', val);
    downloadOta();
  }, delta);
  sayT('scheduleSet', 'ok', val);
};
(function () {
  const saved = lsGet('rdes.ota.schedule');
  if (!saved) return;
  const [h, m] = saved.split(':').map(Number);
  const now = new Date();
  const target = new Date(now);
  target.setHours(h, m, 0, 0);
  let delta = target.getTime() - now.getTime();
  if (delta < 0) delta += 86400000;
  otaScheduleTimer = setTimeout(() => {
    lsDel('rdes.ota.schedule');
    downloadOta();
  }, delta);
})();

// --- LineageOS OTA downloader: same engine, official updater API -----------
const losDevice = document.getElementById('losDevice');
const losBranch = document.getElementById('losBranch');
const losEntry = document.getElementById('losEntry');
const losThreads = document.getElementById('losThreads');
const losTarget = document.getElementById('losTarget');
const losProgress = document.getElementById('losProgress');
const losScheduleTime = document.getElementById('losScheduleTime');
const btnLosSchedule = document.getElementById('btnLosSchedule');
let losScheduleTimer = null;

// Start the LOS download later at a chosen wall-clock time. Same pattern as
// the crDroid OTA schedule, with its own localStorage key and timer.
btnLosSchedule.onclick = () => {
  const val = losScheduleTime.value;
  if (!val) { sayT('scheduleSet', 'err', t('none')); return; }
  const [h, m] = val.split(':').map(Number);
  const now = new Date();
  const target = new Date(now);
  target.setHours(h, m, 0, 0);
  let delta = target.getTime() - now.getTime();
  if (delta < 0) delta += 86400000;
  lsSet('rdes.los.schedule', val);
  if (losScheduleTimer) { clearTimeout(losScheduleTimer); losScheduleTimer = null; }
  losScheduleTimer = setTimeout(() => {
    lsDel('rdes.los.schedule');
    sayT('scheduleSet', 'ok', val);
    downloadLos();
  }, delta);
  sayT('scheduleSet', 'ok', val);
};
(function () {
  const saved = lsGet('rdes.los.schedule');
  if (!saved) return;
  const [h, m] = saved.split(':').map(Number);
  const now = new Date();
  const target = new Date(now);
  target.setHours(h, m, 0, 0);
  let delta = target.getTime() - now.getTime();
  if (delta < 0) delta += 86400000;
  losScheduleTimer = setTimeout(() => {
    lsDel('rdes.los.schedule');
    downloadLos();
  }, delta);
})();
let losTimer = null;

function otaMiB(bytes) {
  const n = Number(bytes || 0);
  return (n / 1048576).toFixed(n >= 1048576 ? 0 : 1);
}

// Download throughput and remaining-time estimate. State is kept per provider
// key so two concurrent downloaders (e.g. a scheduled and a manual one) do not
// corrupt each other's ETA samples. The resets before a download are dropped
// because a fresh key or the overwritten sample covers that.
const dlStats = {};

// Map the update_engine status names to translated phase labels. Anything
// unknown is shown raw so a new phase still identifies itself.
function otaPhase(detail) {
  switch (detail) {
    case 'UPDATE_STATUS_DOWNLOADING': return t('phaseDownloading');
    case 'UPDATE_STATUS_VERIFYING': return t('phaseVerifying');
    case 'UPDATE_STATUS_FINALIZING': return t('phaseFinalizing');
    default: return detail;
  }
}

// Render a text progress element as a bar with a percent marker. The bar is
// rebuilt lazily, so a plain textContent assignment elsewhere keeps working
// and the next poll redraws it. The text passed in already contains the
// formatted percent (the translation keys embed %s% and the number), so it
// is used verbatim, and the bar width mirrors the same value.
function setPct(el, pct, text) {
  el.style.display = '';
  el.classList.remove('pg-ok', 'pg-err', 'pg-indet');
  if (el._h) { clearTimeout(el._h); el._h = null; }
  let bar = el.querySelector('.pg');
  if (!bar) {
    el.textContent = '';
    bar = document.createElement('span');
    bar.className = 'pg';
    const fill = document.createElement('i');
    bar.appendChild(fill);
    el.appendChild(bar);
  }
  const fill = bar.firstElementChild;
  const p = Math.max(0, Math.min(100, Number(pct) || 0));
  fill.style.width = p + '%';
  let tx = el.querySelector('.pg-text');
  if (!tx) {
    tx = document.createElement('span');
    tx.className = 'pg-text';
    el.appendChild(tx);
  }
  tx.textContent = text || '';
}

function etaLine(got, total, key) {
  const k = key || 'default';
  let st = dlStats[k];
  if (!st) st = dlStats[k] = { ts: 0, got: -1 };
  const now = Date.now();
  let speed = 0;
  if (st.ts && st.got >= 0 && now > st.ts) {
    const dt = (now - st.ts) / 1000;
    if (dt > 0 && got >= st.got) speed = (got - st.got) / dt;
  }
  st.ts = now;
  st.got = got;
  if (!(total > 0) || !(speed > 0)) return '';
  const rem = Math.max(0, total - got);
  const eta = Math.round(rem / speed);
  const etaS = eta <= 0 ? '0s'
    : (eta >= 3600
       ? Math.floor(eta / 3600) + 'h ' + Math.floor((eta % 3600) / 60) + 'm'
       : eta >= 60
         ? Math.floor(eta / 60) + 'm ' + (eta % 60) + 's'
         : eta + 's');
  return ' · ' + (speed / 1048576).toFixed(1) + ' MiB/s · ' + t('eta', etaS);
}

// Fetch progress ETA: derive a percent-per-second rate from poll intervals and
// project the remaining percent. Shares the 'eta' translation key with the
// download view. Mirrors etaLine() so both progress styles read the same.
const fetchEtaPrev = {};
let otaFetchGen = 0;
let losFetchGen = 0;
function fetchEta(pct, key) {
  const k = key || 'default';
  const now = Date.now();
  const p = Number(pct) || 0;
  const prev = fetchEtaPrev[k];
  let rem = '';
  if (prev && p >= prev.pct && now > prev.ts) {
    const dt = (now - prev.ts) / 1000;
    const dp = p - prev.pct;
    if (dt > 0 && dp > 0) {
      const secs = Math.round(Math.max(0, 100 - p) / (dp / dt));
      const etaS = secs <= 0 ? '0s'
        : secs >= 3600
          ? Math.floor(secs / 3600) + 'h ' + Math.floor((secs % 3600) / 60) + 'm'
          : secs >= 60
            ? Math.floor(secs / 60) + 'm ' + (secs % 60) + 's'
            : secs + 's';
      rem = ' · ' + t('eta', etaS);
    }
  }
  fetchEtaPrev[k] = { ts: now, pct: p };
  return rem;
}

function fetchLine(pct, detail, label, key) {
  return (Number(pct) || 0) + '% · ' + (label || t('otaFetching')) + ' · ' +
    String(detail).replace(/-/g, ' ') + fetchEta(pct, key);
}

function decodeB64(text) {
  try {
    const bin = atob(text);
    const bytes = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
    try { return new TextDecoder().decode(bytes); }
    catch (e) { return decodeURIComponent(escape(bin)); }
  } catch (e) { return ''; }
}

async function fetchOtaDevices(silent) {
  busy(true);
  try {
    const data = await execJson(HELPER + ' ota-devices');
    const names = (data.devices || data.list || [])
      .map(e => {
        const n = (e && typeof e === 'object') ? String(e.name || '') : String(e || '');
        return n.replace(/\.json$/i, '');
      })
      .filter(Boolean)
      .sort();
    otaDevice.innerHTML = '';
    names.forEach(n => {
      const o = document.createElement('option');
      o.value = n;
      o.textContent = n;
      otaDevice.appendChild(o);
    });
    const current = data.current || '';
    if (current && names.indexOf(current) >= 0) otaDevice.value = current;
    if (!silent) sayT(names.length ? 'otaDevicesFound' : 'otaNoDevices',
                      names.length ? 'ok' : 'err', String(names.length));
    return names;
  } catch (e) {
    sayRaw(localizeOut(String(e.message || e)), 'err');
    return [];
  } finally { busy(false); }
}

async function fetchOtaBranches() {
  try {
    const data = await execJson(HELPER + ' ota-branches');
    const list = data.branches || [];
    otaBranch.innerHTML = '';
    const all = document.createElement('option');
    all.value = '';
    all.textContent = t('otaAllVersions');
    otaBranch.appendChild(all);
    list.forEach(v => {
      const o = document.createElement('option');
      o.value = v;
      o.textContent = 'Android ' + v;
      otaBranch.appendChild(o);
    });
    const cur = data.current || '';
    if (cur && list.indexOf(cur) >= 0) otaBranch.value = cur;
  } catch (e) {
    sayRaw(localizeOut(String(e.message || e)), 'err');
  }
}

async function waitOtaFetch(show, isStale) {
  // Poll before sleeping so a fast fetch does not sit through an extra 500 ms.
  for (let i = 0; i < 120; i++) {
    const st = parseKv(payloadMsg(await execRoot(HELPER + ' ota-fetch-status')));
    if (show) show(st);
    if (isStale && isStale()) return;
    if (st.STATE === 'done') return st;
    if (st.STATE === 'failed') throw new Error(t('otaFetchFail'));
    await new Promise(r => setTimeout(r, 500));
  }
  throw new Error(t('otaFetchFail'));
}

function showOtaFetchBar(st) {
  const fl = document.getElementById('otaFetchLine');
  if (!fl || !st || st.STATE !== 'running') return;
  fl.classList.remove('pg-indet');
  const txt = fetchLine(st.PCT, st.DETAIL || 'starting', null, 'ota');
  // Keep the bar visible even at 0% so a running fetch is always recognizable.
  setPct(fl, Math.max(2, Number(st.PCT) || 0), txt);
}

async function fetchOta(silent, force) {
  delete fetchEtaPrev.ota;
  const gen = ++otaFetchGen;
  busy(true);
  window.__otaFetching = true;
  try {
    const dev = otaDevice.value || '';
    const br = otaBranch.value || '';
    const fl0 = document.getElementById('otaFetchLine');
    if (fl0) {
      fl0.textContent = t('otaFetching');
      setPct(fl0, 0, t('otaFetching'));
    }
    payloadMsg(await execRoot(
      HELPER + ' ota-fetch-start ' + shQuote(dev) + ' ' + shQuote(br) +
      (force ? ' 1' : '')));
    const last = await waitOtaFetch(gen === otaFetchGen ? showOtaFetchBar : () => {}, () => gen !== otaFetchGen);
    if (gen !== otaFetchGen) return [];
    const ffl = document.getElementById('otaFetchLine');
    if (last && last.DETAIL === 'cached' && ffl) {
      // Fresh-cache shortcut: the list is served instantly. Show a short
      // 100% confirmation instead of a silently vanishing bar.
      setPct(ffl, 100, t('otaCached'));
      hideElSoon(ffl, 800);
    } else if (ffl) {
      ffl.textContent = '';
    }
    const cmd = HELPER + ' ota-list ' + shQuote(dev) + ' ' + shQuote(br);
    const data = await execJson(cmd);
    const list = (data.list || []).filter(e =>
      e.filename && e.download && e.sha256 && e.size);
    otaEntry.innerHTML = '';
    list.forEach((e, i) => {
      const o = document.createElement('option');
      o.value = String(i + 1);
      o.textContent = e.filename + ' · v' + (e.version || '?') +
                      ' · ' + otaMiB(e.size) + ' MiB' +
                      (e.buildtype === 'SourceForge' ? ' · [SF]' : '');
      o.dataset.mib = String(Math.round(e.size / 1048576));
      otaEntry.appendChild(o);
    });
    const ch = data.channel || '';
    const shown = data.device || dev;
    const filter = data.filter || '';
    otaProgress.textContent = shown + ' · ' + (filter || t('otaAllVersions')) +
                              ' · ' + t('otaFound', String(list.length));
    if (!silent) sayT(list.length ? 'otaFound' : 'otaNoEntries',
                      list.length ? 'ok' : 'err', String(list.length));
    loadMirrors('ota', true, true);
    return list;
  } catch (e) {
    if (gen === otaFetchGen) {
      const fl0 = document.getElementById('otaFetchLine');
      if (fl0) hideElSoon(fl0, 3000);
      sayRaw(localizeOut(String(e.message || e)), 'err');
    }
    return [];
  } finally { window.__otaFetching = false; busy(false); }
}

let otaPollFail = 0;
let otaIdle = 0;
async function showOtaProgress(arg) {
  if (otaTimer) { clearTimeout(otaTimer); otaTimer = null; }
  let raw;
  try { raw = payloadMsg(await execRoot(HELPER + ' ota-status')); }
  catch (e) {
    if (++otaPollFail >= 5) { otaPollFail = 0; document.getElementById('btnOtaCancel').hidden = true; sayRaw(localizeOut(String(e.message || e)), 'err'); return; }
    otaTimer = setTimeout(() => showOtaProgress(arg), 1000);
    return;
  }
  otaPollFail = 0;
  const s = parseKv(raw);
  const name = s.NAME || (arg && arg.name) || '';
  setPct(otaProgress, s.PCT, t('otaProgress', s.PCT || '0',
    otaMiB(s.GOT), otaMiB(s.TOTAL || (arg && arg.size)), name) +
    etaLine(Number(s.GOT) || 0, Number(s.TOTAL || (arg && arg.size)) || 0, 'ota'));
  if (s.STATE === 'running') {
    otaIdle = 0;
    document.getElementById('btnOtaCancel').hidden = false;
    otaTimer = setTimeout(() => showOtaProgress(arg), 1000);
  } else if (s.STATE === 'done') {
    otaIdle = 0;
    document.getElementById('btnOtaCancel').hidden = true;
    setPct(otaProgress, 100, t('otaDone', name));
    setProgState(otaProgress, 'ok');
    hideElSoon(otaProgress);
    sayT('otaDone', 'ok', name);
  } else if (s.STATE === 'cancelled') {
    otaIdle = 0;
    document.getElementById('btnOtaCancel').hidden = true;
    setProgState(otaProgress, 'err');
    hideElSoon(otaProgress);
    sayT('otaCancelled', 'ok');
  } else if (s.STATE === 'idle') {
    if (++otaIdle < 3) { otaTimer = setTimeout(() => showOtaProgress(arg), 1000); return; }
    otaIdle = 0;
    document.getElementById('btnOtaCancel').hidden = true;
    setProgState(otaProgress, 'err');
    hideElSoon(otaProgress);
    if (!arg || !arg.quiet) sayT('otaFailed', 'err', s.DETAIL || 'idle');
  } else {
    document.getElementById('btnOtaCancel').hidden = true;
    setProgState(otaProgress, 'err');
    hideElSoon(otaProgress);
    sayT('otaFailed', 'err', s.DETAIL || 'failed');
  }
}

async function downloadOta() {
  const entry = otaEntry.value || '1';
  const threads = parseInt(otaThreads.value, 10);
  if (!threads || threads < 1 || threads > 16) {
    sayT('otaBadThreads', 'err', '16');
    return;
  }
  const opt = otaEntry.selectedOptions && otaEntry.selectedOptions[0];
  if (!spaceEnough(parseInt((opt && opt.dataset && opt.dataset.mib) || '0', 10))) return;
  await envWarn();
  const target = otaTarget.value.trim() || '/sdcard/Download/rdes';
  if (!await ask(t('otaDownload'), t('otaConfirm', target), t('confirm'))) return;
  busy(true);
  try {
    const dev = otaDevice.value || '';
    const cmd = HELPER + ' ota-download ' + entry + ' ' + threads +
                ' ' + shQuote(dev) + ' ' + shQuote(target) +
                ' ' + shQuote(otaBranch.value || '') +
                ' ' + shQuote(document.getElementById('otaMirror').value || '0');
    const raw = payloadMsg(await execRoot(cmd));
    const name = (raw.match(/NAME=([^\s]+)/) || [])[1] || '';
    const size = (raw.match(/SIZE=(\d+)/) || [])[1] || '0';
    sayT('otaStarted', 'ok', name);
    delete dlStats.ota;
    otaPollFail = 0;
    document.getElementById('btnOtaCancel').hidden = false;
    showOtaProgress({ name, size });
  } catch (e) { sayRaw(localizeOut(String(e.message || e)), 'err'); }
  finally { busy(false); }
}

async function verifyOta() {
  const entry = otaEntry.value || '1';
  const target = otaTarget.value.trim() || '/sdcard/Download/rdes';
  busy(true);
  try {
    const dev = otaDevice.value || '';
    const cmd = HELPER + ' ota-verify ' + entry + ' ' + shQuote(dev) + ' ' +
                shQuote(target) + ' ' + shQuote(otaBranch.value || '');
    const raw = payloadMsg(await execRoot(cmd));
    const name = (raw.match(/NAME=([^\s]+)/) || [])[1] || '';
    showNoteTemp(document.getElementById('otaVerifyNote'), t('otaVerifyOk', name), 'ok');
    sayT('otaVerifyOk', 'ok', name);
  } catch (e) {
    const txt = localizeOut(String(e.message || e));
    showNoteTemp(document.getElementById('otaVerifyNote'), txt, 'err');
    sayRaw(txt, 'err');
  }
  finally { busy(false); }
}

async function cancelOta() {
  if (otaTimer) { clearTimeout(otaTimer); otaTimer = null; }
  try {
    payloadMsg(await execRoot(HELPER + ' ota-cancel'));
    document.getElementById('btnOtaCancel').hidden = true;
    sayT('otaCancelled', 'ok');
    otaProgress.textContent = t('otaIdle');
  } catch (e) { sayRaw(localizeOut(String(e.message || e)), 'err'); }
}

async function fetchLosVersions() {
  try {
    const data = await execJson(HELPER + ' los-devices');
    const versions = data.versions || [];
    losBranch.innerHTML = '';
    const all = document.createElement('option');
    all.value = '';
    all.textContent = t('otaAllVersions');
    losBranch.appendChild(all);
    versions.forEach(v => {
      const o = document.createElement('option');
      o.value = v;
      o.textContent = 'Android ' + v;
      losBranch.appendChild(o);
    });
    if (versions.length) losBranch.value = versions[0];
    await fetchLosDevices();
  } catch (e) {
    sayRaw(localizeOut(String(e.message || e)), 'err');
  }
}

async function fetchLosDevices() {
  try {
    const ver = losBranch.value || '';
    const data = await execJson(HELPER + ' los-device-list ' + shQuote(ver));
    const names = (data.devices || []).filter(Boolean).sort();
    const prev = losDevice.value || '';
    losDevice.innerHTML = '';
    names.forEach(n => {
      const o = document.createElement('option');
      o.value = n;
      o.textContent = n;
      losDevice.appendChild(o);
    });
    const current = data.current || otaDevice.value || '';
    if (prev && names.indexOf(prev) >= 0) losDevice.value = prev;
    else if (current && names.indexOf(current) >= 0) losDevice.value = current;
  } catch (e) {
    sayRaw(localizeOut(String(e.message || e)), 'err');
  }
}

async function waitLosFetch(show, isStale) {
  for (let i = 0; i < 120; i++) {
    const st = parseKv(payloadMsg(await execRoot(HELPER + ' los-fetch-status')));
    if (show) show(st);
    if (isStale && isStale()) return;
    if (st.STATE === 'done') return;
    if (st.STATE === 'failed') throw new Error(t('otaFetchFail'));
    await new Promise(r => setTimeout(r, 500));
  }
  throw new Error(t('otaFetchFail'));
}

function showLosFetchBar(st) {
  if (!st || st.STATE !== 'running') return;
  const txt = fetchLine(st.PCT, st.DETAIL || 'starting', null, 'los');
  const fl = document.getElementById('losFetchLine');
  if (fl) {
    fl.classList.remove('pg-indet');
    setPct(fl, st.PCT || 0, txt);
  }
}

async function fetchLos(silent) {
  delete fetchEtaPrev.los;
  const gen = ++losFetchGen;
  busy(true);
  window.__losFetching = true;
  try {
    const dev = losDevice.value || '';
    const br = losBranch.value || '';
    const fl0 = document.getElementById('losFetchLine');
    if (fl0) fl0.textContent = t('otaFetching');
    payloadMsg(await execRoot(
      HELPER + ' los-fetch-start ' + shQuote(dev) + ' ' + shQuote(br)));
    await waitLosFetch(gen === losFetchGen ? showLosFetchBar : () => {}, () => gen !== losFetchGen);
    if (gen !== losFetchGen) return [];
    const ffl = document.getElementById('losFetchLine');
    if (ffl) ffl.textContent = '';
    const data = await execJson(HELPER + ' los-list ' + shQuote(dev) + ' ' + shQuote(br));
    const list = (data.list || []).filter(e =>
      e.filename && e.download && e.sha256 && e.size);
    losEntry.innerHTML = '';
    list.forEach((e, i) => {
      const o = document.createElement('option');
      o.value = String(i + 1);
      o.textContent = e.filename + ' · Android ' + (e.version || '?') +
                      ' · ' + otaMiB(e.size) + ' MiB';
      o.dataset.mib = String(Math.round(e.size / 1048576));
      losEntry.appendChild(o);
    });
    const shown = data.device || dev;
    const filter = data.filter || '';
    losProgress.textContent = shown + ' · ' + (filter || t('otaAllVersions')) +
                              ' · ' + t('otaFound', String(list.length));
    if (!silent) sayT(list.length ? 'otaFound' : 'otaNoEntries',
                      list.length ? 'ok' : 'err', String(list.length));
    loadMirrors('los', true, true);
    return list;
  } catch (e) {
    if (gen === losFetchGen) {
      const fl0 = document.getElementById('losFetchLine');
      if (fl0) hideElSoon(fl0, 3000);
      sayRaw(localizeOut(String(e.message || e)), 'err');
    }
    return [];
  } finally { window.__losFetching = false; busy(false); }
}

let losPollFail = 0;
let losIdle = 0;
async function showLosProgress(arg) {
  if (losTimer) { clearTimeout(losTimer); losTimer = null; }
  let raw;
  try { raw = payloadMsg(await execRoot(HELPER + ' los-status')); }
  catch (e) {
    if (++losPollFail >= 5) { losPollFail = 0; document.getElementById('btnLosCancel').hidden = true; sayRaw(localizeOut(String(e.message || e)), 'err'); return; }
    losTimer = setTimeout(() => showLosProgress(arg), 1000);
    return;
  }
  losPollFail = 0;
  const s = parseKv(raw);
  const name = s.NAME || (arg && arg.name) || '';
  setPct(losProgress, s.PCT, t('otaProgress', s.PCT || '0',
    otaMiB(s.GOT), otaMiB(s.TOTAL || (arg && arg.size)), name) +
    etaLine(Number(s.GOT) || 0, Number(s.TOTAL || (arg && arg.size)) || 0, 'los'));
  if (s.STATE === 'running') {
    losIdle = 0;
    document.getElementById('btnLosCancel').hidden = false;
    losTimer = setTimeout(() => showLosProgress(arg), 1000);
  } else if (s.STATE === 'done') {
    losIdle = 0;
    document.getElementById('btnLosCancel').hidden = true;
    setPct(losProgress, 100, t('otaDone', name));
    setProgState(losProgress, 'ok');
    hideElSoon(losProgress);
    sayT('otaDone', 'ok', name);
  } else if (s.STATE === 'cancelled') {
    losIdle = 0;
    document.getElementById('btnLosCancel').hidden = true;
    setProgState(losProgress, 'err');
    hideElSoon(losProgress);
    sayT('otaCancelled', 'ok');
  } else if (s.STATE === 'idle') {
    if (++losIdle < 3) { losTimer = setTimeout(() => showLosProgress(arg), 1000); return; }
    losIdle = 0;
    document.getElementById('btnLosCancel').hidden = true;
    setProgState(losProgress, 'err');
    hideElSoon(losProgress);
    if (!arg || !arg.quiet) sayT('otaFailed', 'err', s.DETAIL || 'idle');
  } else {
    document.getElementById('btnLosCancel').hidden = true;
    setProgState(losProgress, 'err');
    hideElSoon(losProgress);
    sayT('otaFailed', 'err', s.DETAIL || 'failed');
  }
}

async function downloadLos() {
  const entry = losEntry.value || '1';
  const threads = parseInt(losThreads.value, 10);
  if (!threads || threads < 1 || threads > 16) {
    sayT('otaBadThreads', 'err', '16');
    return;
  }
  const opt = losEntry.selectedOptions && losEntry.selectedOptions[0];
  if (!spaceEnough(parseInt((opt && opt.dataset && opt.dataset.mib) || '0', 10))) return;
  await envWarn();
  const target = losTarget.value.trim() || '/sdcard/Download/rdes';
  if (!await ask(t('otaDownload'), t('otaConfirm', target), t('confirm'))) return;
  busy(true);
  try {
    const dev = losDevice.value || '';
    const cmd = HELPER + ' los-download ' + entry + ' ' + threads +
                ' ' + shQuote(dev) + ' ' + shQuote(target) +
                ' ' + shQuote(losBranch.value || '') +
                ' ' + shQuote(document.getElementById('losMirror').value || '0');
    const raw = payloadMsg(await execRoot(cmd));
    const name = (raw.match(/NAME=([^\s]+)/) || [])[1] || '';
    const size = (raw.match(/SIZE=(\d+)/) || [])[1] || '0';
    sayT('otaStarted', 'ok', name);
    delete dlStats.los;
    losPollFail = 0;
    document.getElementById('btnLosCancel').hidden = false;
    showLosProgress({ name, size });
  } catch (e) { sayRaw(localizeOut(String(e.message || e)), 'err'); }
  finally { busy(false); }
}

async function verifyLos() {
  const entry = losEntry.value || '1';
  const target = losTarget.value.trim() || '/sdcard/Download/rdes';
  busy(true);
  try {
    const dev = losDevice.value || '';
    const cmd = HELPER + ' los-verify ' + entry + ' ' + shQuote(dev) + ' ' +
                shQuote(target) + ' ' + shQuote(losBranch.value || '');
    const raw = payloadMsg(await execRoot(cmd));
    const name = (raw.match(/NAME=([^\s]+)/) || [])[1] || '';
    showNoteTemp(document.getElementById('losVerifyNote'), t('otaVerifyOk', name), 'ok');
    sayT('otaVerifyOk', 'ok', name);
  } catch (e) {
    const txt = localizeOut(String(e.message || e));
    showNoteTemp(document.getElementById('losVerifyNote'), txt, 'err');
    sayRaw(txt, 'err');
  }
  finally { busy(false); }
}

async function cancelLos() {
  if (losTimer) { clearTimeout(losTimer); losTimer = null; }
  try {
    payloadMsg(await execRoot(HELPER + ' los-cancel'));
    document.getElementById('btnLosCancel').hidden = true;
    sayT('otaCancelled', 'ok');
    losProgress.textContent = t('otaIdle');
  } catch (e) { sayRaw(localizeOut(String(e.message || e)), 'err'); }
}

document.getElementById('btnOtaDevices').onclick = () => fetchOtaDevices(false);
otaDevice.onchange = () => fetchOta(false);
otaBranch.onchange = () => fetchOta(false);
document.getElementById('btnOtaFetch').onclick = () => fetchOta(false, true);
document.getElementById('btnOtaDownload').onclick = () => downloadOta();
document.getElementById('btnOtaVerify').onclick = () => verifyOta();
document.getElementById('btnOtaCancel').onclick = () => cancelOta();

document.getElementById('btnLosDevices').onclick = () => fetchLosDevices();
losBranch.onchange = () => fetchLosDevices();
losDevice.onchange = () => fetchLos(false);
document.getElementById('btnLosFetch').onclick = () => fetchLos(false);
document.getElementById('btnLosDownload').onclick = () => downloadLos();
document.getElementById('btnLosVerify').onclick = () => verifyLos();
document.getElementById('btnLosCancel').onclick = () => cancelLos();

