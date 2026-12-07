// rdes WebUI GApps downloader panel (provider, versions, releases, variants).
// --- GApps downloader: MindTheGapps / NikGapps, metadata + SHA-256 ----------
const gappsVendor = document.getElementById('gappsVendor');
const gappsAndroid = document.getElementById('gappsAndroid');
const gappsVariant = document.getElementById('gappsVariant');
const gappsReleaseWrap = document.getElementById('gappsReleaseWrap');
const gappsRelease = document.getElementById('gappsRelease');
const gappsThreads = document.getElementById('gappsThreads');
const gappsTarget = document.getElementById('gappsTarget');
const gappsProgress = document.getElementById('gappsProgress');
const gappsInfo = document.getElementById('gappsInfo');
const gappsScheduleTime = document.getElementById('gappsScheduleTime');
const btnGappsSchedule = document.getElementById('btnGappsSchedule');
let gappsScheduleTimer = null;

// Start the GApps download later at a chosen wall-clock time. Same pattern as
// the crDroid OTA schedule, with its own localStorage key and timer.
btnGappsSchedule.onclick = () => {
  const val = gappsScheduleTime.value;
  if (!val) { sayT('scheduleSet', 'err', t('none')); return; }
  const [h, m] = val.split(':').map(Number);
  const now = new Date();
  const target = new Date(now);
  target.setHours(h, m, 0, 0);
  let delta = target.getTime() - now.getTime();
  if (delta < 0) delta += 86400000;
  localStorage.setItem('rdes.gapps.schedule', val);
  if (gappsScheduleTimer) { clearTimeout(gappsScheduleTimer); gappsScheduleTimer = null; }
  gappsScheduleTimer = setTimeout(() => {
    localStorage.removeItem('rdes.gapps.schedule');
    sayT('scheduleSet', 'ok', val);
    downloadGapps();
  }, delta);
  sayT('scheduleSet', 'ok', val);
};
(function () {
  const saved = localStorage.getItem('rdes.gapps.schedule');
  if (!saved) return;
  const [h, m] = saved.split(':').map(Number);
  const now = new Date();
  const target = new Date(now);
  target.setHours(h, m, 0, 0);
  let delta = target.getTime() - now.getTime();
  if (delta < 0) delta += 86400000;
  gappsScheduleTimer = setTimeout(() => {
    localStorage.removeItem('rdes.gapps.schedule');
    downloadGapps();
  }, delta);
})();
const gappsPackages = document.getElementById('gappsPackages');
const gappsPackagesWrap = document.getElementById('gappsPackagesWrap');
let gappsData = null;
let gappsArch = '';
let gappsTimer = null;
let gappsReleaseSeq = 0;

async function loadGappsVersions(silent, keepSelected) {
  try {
    const prev = keepSelected ? (gappsAndroid.value || '') : '';
    const vendor = gappsVendor.value || 'mindthegapps';
    const info = await execJson(HELPER + ' gapps-info');
    gappsArch = info.arch || '';
    const data = await execJson(HELPER + ' gapps-versions ' + shQuote(vendor) + ' ' + shQuote(gappsArch));
    const vers = data.versions || [];
    const cur = data.current || info.version || '';
    gappsAndroid.innerHTML = '';
    vers.forEach(v => {
      const o = document.createElement('option');
      o.value = v;
      o.textContent = 'Android ' + v;
      gappsAndroid.appendChild(o);
    });
    if (vers.length) {
      if (prev && vers.indexOf(prev) >= 0) gappsAndroid.value = prev;
      else gappsAndroid.value = vers.indexOf(cur) >= 0 ? cur : vers[0];
    }
    return vers;
  } catch (e) {
    if (!silent) sayRaw(localizeOut(String(e.message || e)), 'err');
    return [];
  }
}

function formatGappsRelease(folder) {
  const m = /^(\d{2})-([A-Za-z]{3})-(\d{4})$/.exec(folder || '');
  if (!m) return folder || '';
  const months = {
    Jan: '01', Feb: '02', Mar: '03', Apr: '04', May: '05', Jun: '06',
    Jul: '07', Aug: '08', Sep: '09', Oct: '10', Nov: '11', Dec: '12'
  };
  const mm = months[m[2]];
  return mm ? `${m[3]}-${mm}-${m[1]}` : folder;
}

function gappsReleaseArg() {
  const v = gappsVendor.value || '';
  return (v === 'nikgapps' || v === 'mindthegapps') ? (gappsRelease.value || '') : '';
}

async function loadGappsReleases(keep, silent) {
  const seq = ++gappsReleaseSeq;
  gappsRelease.innerHTML = '';
  const vendor = gappsVendor.value || '';
  const showRel = vendor === 'nikgapps' || vendor === 'mindthegapps';
  gappsReleaseWrap.hidden = !showRel;
  if (!showRel) return;
  const version = gappsAndroid.value || '';
  if (!version) return;
  gappsRelease.disabled = true;
  try {
    const raw = payloadMsg(await execRoot(
      HELPER + ' gapps-releases ' + shQuote(gappsVendor.value) + ' ' +
      shQuote(version)));
    if (seq !== gappsReleaseSeq) return;
    const rel = ((raw.match(/RELEASES=([^\s]*)/) || [])[1] || '')
      .split(',').filter(Boolean);
    gappsRelease.innerHTML = '';
    rel.forEach(f => {
      const o = document.createElement('option');
      o.value = f;
      o.textContent = vendor === 'nikgapps' ? formatGappsRelease(f) : f;
      gappsRelease.appendChild(o);
    });
    if (keep && rel.indexOf(keep) >= 0) gappsRelease.value = keep;
    else if (rel.length) gappsRelease.selectedIndex = 0;
  } catch (e) {
    if (seq === gappsReleaseSeq && !silent) {
      sayRaw(localizeOut(String(e.message || e)), 'err');
    }
  } finally {
    if (seq === gappsReleaseSeq) gappsRelease.disabled = false;
  }
}

async function waitGappsFetch() {
  for (let i = 0; i < 600; i++) {
    const st = parseKv(payloadMsg(await execRoot(HELPER + ' gapps-fetch-status')));
    if (st.STATE === 'done') return;
    if (st.STATE === 'failed') throw new Error(t('gappsFetchFail'));
    if (st.DETAIL && st.DETAIL !== 'idle') {
      setPct(gappsProgress, st.PCT,
        fetchLine(st.PCT, st.DETAIL, t('gappsFetching'), 'gapps'));
    }
    await new Promise(r => setTimeout(r, 500));
  }
  throw new Error(t('gappsFetchFail'));
}

function resetGappsList() {
  gappsData = null;
  gappsVariant.innerHTML = '';
  gappsInfo.innerHTML = '';
  gappsPackages.innerHTML = '';
  gappsProgress.textContent = t('gappsIdle');
}

function renderGappsInfo() {
  gappsInfo.innerHTML = '';
  if (!gappsData) return;
  const d = gappsData;
  const rows = [
    ['gappsProvider', d.vendor],
    ['gappsVersion', d.version],
    ['gappsArch', d.arch],
    ['gappsDevice', d.device],
    ['gappsReleaseDate', d.releaseDate],
    ['gappsReleaseVersion', d.releaseVersion],
    ['gappsReleaseTag', d.releaseTag]
  ];
  rows.forEach(pair => {
    const row = document.createElement('div');
    row.className = 'drow';
    const k = document.createElement('span');
    k.className = 'k';
    k.textContent = t(pair[0]);
    const v = document.createElement('span');
    v.className = 'v';
    v.textContent = String(pair[1] || '-');
    row.appendChild(k);
    row.appendChild(v);
    gappsInfo.appendChild(row);
  });
}

function renderGappsPackages() {
  gappsPackages.innerHTML = '';
  if (!gappsData) return;
  const idx = (parseInt(gappsVariant.value, 10) || 1) - 1;
  const v = (gappsData.variants || [])[idx];
  if (!v) return;
  const pkgs = v.packages || [];
  if (!pkgs.length) {
    const chip = document.createElement('span');
    chip.className = 'gpkg';
    chip.textContent = t('gappsPkgsUnknown');
    gappsPackages.appendChild(chip);
  } else {
    pkgs.forEach(p => {
      const chip = document.createElement('span');
      chip.className = 'gpkg';
      chip.textContent = p;
      gappsPackages.appendChild(chip);
    });
  }
}

let gappsFetchGen = 0;
async function fetchGapps(silent) {
  delete fetchEtaPrev.gapps;
  const gen = ++gappsFetchGen;
  resetGappsList();
  busy(true);
  window.__gappsFetching = true;
  try {
    const vendor = gappsVendor.value || 'mindthegapps';
    const version = gappsAndroid.value || '';
    const release = gappsReleaseArg();
    gappsProgress.textContent = t('gappsFetching');
    payloadMsg(await execRoot(
      HELPER + ' gapps-fetch-start ' + shQuote(vendor) + ' ' +
      shQuote(version) + ' ' + shQuote(gappsArch) + ' ' + shQuote(release)));
    await waitGappsFetch();
    if (gen !== gappsFetchGen) return null;
    const data = await execJson(
      HELPER + ' gapps-list ' + shQuote(vendor) + ' ' +
      shQuote(version) + ' ' + shQuote(gappsArch) + ' ' + shQuote(release));
    gappsData = data;
    const rf = data.releaseFolder;
    if (rf && rf !== '-' && (vendor === 'nikgapps' || vendor === 'mindthegapps')) {
      const val = vendor === 'mindthegapps' ? (data.releaseTag || rf) : rf;
      if (!Array.from(gappsRelease.options).some(o => o.value === val)) {
        const o = document.createElement('option');
        o.value = val;
        o.textContent = vendor === 'nikgapps' ? formatGappsRelease(val) : val;
        gappsRelease.appendChild(o);
      }
      gappsRelease.value = val;
    }
    gappsVariant.innerHTML = '';
    (data.variants || []).forEach((v, i) => {
      const o = document.createElement('option');
      o.value = String(i + 1);
      o.textContent = v.label + ' · ' + otaMiB(v.size) + ' MiB · ' +
                      (v.count >= 0 ? v.count : '?') + ' ' + t('gappsPkgs');
      o.dataset.mib = String(Math.round(v.size / 1048576));
      gappsVariant.appendChild(o);
    });
    renderGappsInfo();
    renderGappsPackages();
    const n = (data.variants || []).length;
    gappsProgress.textContent = t('gappsFound', String(n));
    if (!silent) sayT('gappsFound', 'ok', String(n));
    loadMirrors('gapps', true, true);
    return data;
  } catch (e) {
    if (gen === gappsFetchGen) {
      hideElSoon(gappsProgress, 3000);
      sayRaw(localizeOut(String(e.message || e)), 'err');
    }
    return null;
  } finally { window.__gappsFetching = false; busy(false); }
}

let gappsPollFail = 0;
async function showGappsProgress(arg) {
  if (gappsTimer) { clearTimeout(gappsTimer); gappsTimer = null; }
  let raw;
  try { raw = payloadMsg(await execRoot(HELPER + ' gapps-status')); }
  catch (e) {
    if (++gappsPollFail >= 5) { gappsPollFail = 0; document.getElementById('btnGappsCancel').hidden = true; sayRaw(localizeOut(String(e.message || e)), 'err'); return; }
    gappsTimer = setTimeout(() => showGappsProgress(arg), 1000);
    return;
  }
  gappsPollFail = 0;
  const s = parseKv(raw);
  const name = s.NAME || (arg && arg.name) || '';
  setPct(gappsProgress, s.PCT, t('otaProgress', s.PCT || '0',
    otaMiB(s.GOT), otaMiB(s.TOTAL || (arg && arg.size)), name) +
    etaLine(Number(s.GOT) || 0, Number(s.TOTAL || (arg && arg.size)) || 0, 'gapps'));
  if (s.STATE === 'running') {
    document.getElementById('btnGappsCancel').hidden = false;
    gappsTimer = setTimeout(() => showGappsProgress(arg), 1000);
  } else if (s.STATE === 'done') {
    document.getElementById('btnGappsCancel').hidden = true;
    gappsProgress.textContent = t('otaDone', name);
    setProgState(gappsProgress, 'ok');
    hideElSoon(gappsProgress);
    sayT('otaDone', 'ok', name);
  } else if (s.STATE === 'cancelled') {
    document.getElementById('btnGappsCancel').hidden = true;
    setProgState(gappsProgress, 'err');
    hideElSoon(gappsProgress);
    sayT('otaCancelled', 'ok', name);
  } else if (s.STATE === 'idle') {
    document.getElementById('btnGappsCancel').hidden = true;
    setProgState(gappsProgress, 'err');
    hideElSoon(gappsProgress);
    if (!arg || !arg.quiet) sayT('otaFailed', 'err', s.DETAIL || 'idle');
  } else {
    document.getElementById('btnGappsCancel').hidden = true;
    setProgState(gappsProgress, 'err');
    hideElSoon(gappsProgress);
    sayT('otaFailed', 'err', s.DETAIL || 'failed');
  }
}

async function downloadGapps() {
  if (!gappsData || !gappsVariant.value) {
    sayT('gappsIdle', 'err');
    return;
  }
  const entry = gappsVariant.value;
  const threads = parseInt(gappsThreads.value, 10);
  if (!threads || threads < 1 || threads > 16) {
    sayT('otaBadThreads', 'err', '16');
    return;
  }
  const opt = gappsVariant.selectedOptions && gappsVariant.selectedOptions[0];
  if (!spaceEnough(parseInt((opt && opt.dataset && opt.dataset.mib) || '0', 10))) return;
  await envWarn();
  const target = gappsTarget.value.trim() || '/sdcard/Download/rdes';
  if (!await ask(t('otaDownload'), t('otaConfirm', target), t('confirm'))) return;
  busy(true);
  try {
    const cmd = HELPER + ' gapps-download ' + entry + ' ' + threads +
                ' ' + shQuote(target) + ' ' + shQuote(gappsVendor.value || 'mindthegapps') +
                ' ' + shQuote(gappsAndroid.value || '') + ' ' + shQuote(gappsArch) +
                ' ' + shQuote(gappsReleaseArg()) +
                ' ' + shQuote(document.getElementById('gappsMirror').value || '0');
    const raw = payloadMsg(await execRoot(cmd));
    const name = (raw.match(/NAME=([^\s]+)/) || [])[1] || '';
    const size = (raw.match(/SIZE=(\d+)/) || [])[1] || '0';
    sayT('otaStarted', 'ok', name);
    delete dlStats.gapps;
    gappsPollFail = 0;
    document.getElementById('btnGappsCancel').hidden = false;
    showGappsProgress({ name, size });
  } catch (e) { sayRaw(localizeOut(String(e.message || e)), 'err'); }
  finally { busy(false); }
}

async function verifyGapps() {
  if (!gappsData || !gappsVariant.value) {
    sayT('gappsIdle', 'err');
    return;
  }
  const entry = gappsVariant.value;
  const target = gappsTarget.value.trim() || '/sdcard/Download/rdes';
  busy(true);
  try {
    const cmd = HELPER + ' gapps-verify ' + entry + ' ' + shQuote(target) +
                ' ' + shQuote(gappsVendor.value || 'mindthegapps') +
                ' ' + shQuote(gappsAndroid.value || '') + ' ' + shQuote(gappsArch) +
                ' ' + shQuote(gappsReleaseArg());
    const raw = payloadMsg(await execRoot(cmd));
    const name = (raw.match(/NAME=([^\s]+)/) || [])[1] || '';
    showNoteTemp(document.getElementById('gappsVerifyNote'), t('otaVerifyOk', name), 'ok');
    sayT('otaVerifyOk', 'ok', name);
  } catch (e) {
    const txt = localizeOut(String(e.message || e));
    showNoteTemp(document.getElementById('gappsVerifyNote'), txt, 'err');
    sayRaw(txt, 'err');
  }
  finally { busy(false); }
}

async function cancelGapps() {
  if (gappsTimer) { clearTimeout(gappsTimer); gappsTimer = null; }
  try {
    payloadMsg(await execRoot(HELPER + ' gapps-cancel'));
    document.getElementById('btnGappsCancel').hidden = true;
    sayT('otaCancelled', 'ok');
    gappsProgress.textContent = t('gappsIdle');
  } catch (e) { sayRaw(localizeOut(String(e.message || e)), 'err'); }
}

document.getElementById('btnGappsFetch').onclick = async () => {
  busy(true);
  try {
    await loadGappsVersions(false, true);
    await loadGappsReleases(gappsRelease.value, false);
    await fetchGapps(false);
  } finally { busy(false); }
};
gappsVendor.onchange = async () => {
  gappsFetchGen++;
  gappsReleaseSeq++;
  resetGappsList();
  await loadGappsVersions(true);
  await loadGappsReleases('', true);
};
gappsAndroid.onchange = async () => {
  gappsFetchGen++;
  resetGappsList();
  await loadGappsReleases('', true);
};
gappsRelease.onchange = () => {
  gappsFetchGen++;
  resetGappsList();
};
gappsVariant.onchange = () => renderGappsPackages();
document.getElementById('btnGappsDownload').onclick = () => downloadGapps();
document.getElementById('btnGappsVerify').onclick = () => verifyGapps();
document.getElementById('btnGappsCancel').onclick = () => cancelGapps();
// GApps catalog init moved to ui-main.js lazy section-open loader.
