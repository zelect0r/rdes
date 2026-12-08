// rdes WebUI info/status extras: integrity visibility, timeline, system diff,
// backup inventory, mirrors and the auto update check.
async function applyIntegrityVisibility() {
  try {
    const r = parseKv(await execRoot(HELPER + ' crdroid'));
    const crdroid = r.CRDROID === 'yes';
    document.getElementById('btnKeybox').style.display = crdroid ? '' : 'none';
    sysupdSection.style.display = crdroid ? '' : 'none';
    const r2 = parseKv(await execRoot(HELPER + ' status'));
    const lineage = r2.LOS === 'yes';
    losupdSection.style.display = lineage ? '' : 'none';
  } catch (e) { /* detection failed: keep the controls available */ }
}

// Event timeline: newest backend events, rendered newest first.
const TL_ICONS = {
  root: '◉', restore: '↶', hook: '✚', keybox: '◆', dump: '⇧',
  recovery: '⟳', sysupd: '⇪', losupd: '⇪', staged: '▤', diff: '⇄',
};
function tlRow(ts, type, msg) {
  const div = document.createElement('div');
  div.className = 'row timeline-row';
  const t = document.createElement('span');
  t.className = 'tl-time';
  t.textContent = ts;
  const k = document.createElement('span');
  k.className = 'tl-type';
  k.textContent = (TL_ICONS[type] || '·') + ' ' + type;
  const m = document.createElement('span');
  m.className = 'tl-msg';
  m.textContent = msg;
  div.append(t, k, m);
  return div;
}
async function loadTimeline(silent) {
  try {
    const flt = document.getElementById('tlFilter').value;
    const raw = decodeB64(payloadMsg(await execRoot(HELPER + ' timeline' + (flt ? ' ' + shQuote(flt) : ''))));
    const box = document.getElementById('timelineBox');
    box.textContent = '';
    const lines = raw.split('\n').filter(Boolean).reverse();
    if (!lines.length) {
      box.textContent = t('timelineEmpty');
      return;
    }
    for (const line of lines) {
      const p1 = line.indexOf('|');
      if (p1 < 0) continue;
      const p2 = line.indexOf('|', p1 + 1);
      const type = p2 < 0 ? '' : line.slice(p1 + 1, p2);
      const msg = p2 < 0 ? line.slice(p1 + 1) : line.slice(p2 + 1);
      box.appendChild(tlRow(line.slice(0, p1), type, msg));
    }
  } catch (e) {
    if (!silent) sayRaw(localizeOut(String(e.message || e)), 'err');
  }
}
document.getElementById('btnTimelineRefresh').onclick = () => loadTimeline(false);
const tlTypes = ['root','restore','hook','keybox','dump','recovery','sysupd','losupd','staged','diff','health','preflash'];
const tlSel = document.getElementById('tlFilter');
tlTypes.forEach(tp => { const o = document.createElement('option'); o.value = tp; o.textContent = tp; tlSel.appendChild(o); });
tlSel.onchange = () => loadTimeline(true);
document.getElementById('btnTimelineClear').onclick = async () => {
  if (!await ask(t('timelineTitle'), t('timelineClearConfirm'), t('confirm'))) return;
  busy(true);
  try { payloadMsg(await execRoot(HELPER + ' timeline clear')); sayRaw(t('okTimelineCleared'), 'ok'); loadTimeline(true); }
  catch (e) { sayRaw(localizeOut(String(e.message || e)), 'err'); }
  finally { busy(false); }
};

// --- System Diff: capture and compare hash snapshots ------------------------
const sysdiffNote = document.getElementById('sysdiffNote');
async function captureSnap() {
  busy(true);
  try {
    const raw = payloadMsg(await execRoot(HELPER + ' snap'));
    showNoteTemp(sysdiffNote, t('diffNew', raw.replace(/^OK_SNAP:/, '')), 'ok');
  } catch (e) { sayRaw(localizeOut(String(e.message || e)), 'err'); }
  finally { busy(false); }
}
async function runDiff() {
  busy(true);
  try {
    const raw = payloadMsg(await execRoot(HELPER + ' sysdiff'));
    const r = parseKv(raw);
    if (r.DIFF === 'no') {
      showNoteTemp(sysdiffNote, t('diffSame'), 'ok');
    } else if (r.DIFF === 'yes') {
      showNoteTemp(sysdiffNote, t('diffChanged', String(r.CHANGED || '').split('|').join(', ')), 'err');
    } else {
      sysdiffNote.hidden = false;
      sysdiffNote.textContent = t('sysdiffNone');
      sysdiffNote.className = '';
      hideElSoon(sysdiffNote);
    }
  } catch (e) { sayRaw(localizeOut(String(e.message || e)), 'err'); }
  finally { busy(false); }
}
document.getElementById('btnSnap').onclick = captureSnap;
document.getElementById('btnDiff').onclick = runDiff;

// --- Backup Manager: read-only inventory ------------------------------------
function fmtSize(bytes) {
  const b = Number(bytes) || 0;
  if (b >= 1048576) return (b / 1048576).toFixed(1) + ' MiB';
  if (b >= 1024) return Math.round(b / 1024) + ' KB';
  return b + ' B';
}
async function loadInventory(silent) {
  try {
    const data = await execJson(HELPER + ' backup-inv');
    const box = document.getElementById('invBox');
    box.textContent = '';
    const list = data.list || [];
    if (!list.length) { box.textContent = t('invEmpty'); return; }
    for (const it of list) {
      const row = document.createElement('div');
      row.className = 'row timeline-row';
      const parts = it.type ? it.type.split(' / ') : [];
      const type = parts.length > 1 ? parts[1] : (it.type || '');
      const kernel = parts.length > 1 ? parts[0] : '';
      const k = document.createElement('span');
      k.className = 'tl-type';
      k.textContent = it.kind + (type ? ' (' + type + ')' : '');
      const path = document.createElement('span');
      path.className = 'tl-msg';
      path.textContent = it.path;
      const meta = document.createElement('span');
      meta.className = 'tl-time';
      meta.textContent = fmtSize(Number(it.size) || 0) + ' · ' + it.date;
      row.append(k);
      if (kernel) {
        const kv = document.createElement('span');
        kv.style.display = 'block';
        kv.style.whiteSpace = 'normal';
        kv.style.overflowWrap = 'anywhere';
        kv.textContent = kernel;
        row.appendChild(kv);
      }
      row.append(path, meta);
      row.dataset.search = (it.kind + ' ' + (it.type || '') + ' ' + kernel + ' ' +
        (it.path || '')).toLowerCase();
      box.appendChild(row);
    }
    if (!window._invFilterBound) {
      const fi = document.getElementById('invFilter');
      if (fi) {
        fi.addEventListener('input', () => {
          const q = fi.value.trim().toLowerCase();
          [...box.children].forEach(r => {
            r.hidden = !!(q && (!r.dataset.search || r.dataset.search.indexOf(q) < 0));
          });
        });
      }
      window._invFilterBound = true;
    }
  } catch (e) {
    if (!silent) sayRaw(localizeOut(String(e.message || e)), 'err');
  }
}
document.getElementById('btnInv').onclick = () => loadInventory(false);
document.getElementById('btnInvClear').onclick = async () => {
  if (!await ask(t('backupClear'), t('backupClearConfirm'), t('confirm'))) return;
  busy(true);
  try {
    payloadMsg(await execRoot(HELPER + ' backup-clear'));
    sayT('okBackupCleared', 'ok');
  } catch (e) { sayRaw(localizeOut(String(e.message || e)), 'err'); }
  finally { busy(false); }
  loadInventory(true);
};

// --- Mirror selection: dropdown per provider, built from the backend list ---
const mirrorSeq = { ota: 0, los: 0, gapps: 0 };
async function loadMirrors(provider, silent, probe) {
  const seq = ++mirrorSeq[provider];
  let cmd = '';
  if (provider === 'ota') {
    cmd = HELPER + ' mirrors ota ' + shQuote(otaEntry.value || '1') + ' ' +
          shQuote(otaDevice.value || '') + ' ' + shQuote(otaBranch.value || '');
  } else if (provider === 'los') {
    cmd = HELPER + ' mirrors los ' + shQuote(losEntry.value || '1') + ' ' +
          shQuote(losDevice.value || '') + ' ' + shQuote(losBranch.value || '');
  } else {
    cmd = HELPER + ' mirrors gapps ' + shQuote(gappsVariant.value || '1') + ' ' +
          shQuote(gappsVendor.value || 'mindthegapps') + ' ' +
          shQuote(gappsAndroid.value || '') + ' ' + shQuote(gappsArch) + ' ' +
          shQuote(gappsReleaseArg());
  }
  cmd += ' ' + shQuote(probe ? '1' : '0');
  const el = document.getElementById(provider === 'gapps' ? 'gappsMirror'
    : provider === 'los' ? 'losMirror' : 'otaMirror');
  const line = document.getElementById(provider === 'gapps' ? 'gappsProgress'
    : provider === 'los' ? 'losFetchLine' : 'otaFetchLine');
  // Do not touch a line that is currently owned by an active download/fetch
  // poll, so mirror probing cannot overwrite or hide progress.
  const pollActive = () => provider === 'gapps'
    ? ((typeof gappsTimer !== 'undefined' && !!gappsTimer) || window.__gappsFetching)
    : provider === 'los'
      ? ((typeof losTimer !== 'undefined' && !!losTimer) || window.__losFetching)
      : ((typeof otaTimer !== 'undefined' && !!otaTimer) || window.__otaFetching);
  if (line && probe && !pollActive()) {
    line.style.display = '';
    line.classList.remove('pg-ok', 'pg-err');
    line.classList.add('pg-indet');
    setPct(line, 0, t('mirrorProbing'));
  }
  try {
    const data = await execJson(cmd);
    if (seq !== mirrorSeq[provider]) return;
    if (line && probe && !pollActive()) {
      line.classList.remove('pg-indet');
      hideElSoon(line, 600);
    }
    const list = data.list || [];
    const keep = el.value;
    el.innerHTML = '';
    const off = document.createElement('option');
    off.value = '0';
    off.textContent = t('mirrorOfficial');
    el.appendChild(off);
    list.forEach((p, i) => {
      if (!p || !p.url) return;
      if (String(p.label || '').toLowerCase() === 'official') return;
      const o = document.createElement('option');
      o.value = String(i + 1);
      o.textContent = p.label;
      el.appendChild(o);
    });
    if (keep && [...el.options].some(o => o.value === keep)) el.value = keep;
  } catch (e) {
    if (seq === mirrorSeq[provider] && line && probe && !pollActive()) {
      line.classList.remove('pg-indet');
      setProgState(line, 'err');
      hideElSoon(line, 3000);
      if (!silent) sayRaw(localizeOut(String(e.message || e)), 'err');
    }
  }
}
document.getElementById('otaEntry').onchange = () => loadMirrors('ota', true, true);
document.getElementById('losEntry').onchange = () => loadMirrors('los', true, true);
document.getElementById('gappsVariant').addEventListener('change', () => loadMirrors('gapps', true, true));
document.getElementById('btnOtaMirrors').onclick = () => loadMirrors('ota', false, true);
document.getElementById('btnLosMirrors').onclick = () => loadMirrors('los', false, true);
document.getElementById('btnGappsMirrors').onclick = () => loadMirrors('gapps', false, true);

// --- Auto update checker: every 4h while the WebUI is open -------------------
let rdesAutoUpdTimer = null;
async function autoCheckRdesUpdate() {
  const now = Date.now();
  const last = Number(lsGet('rdes.autoupd.last') || 0);
  if (last && now - last < 3600000) return;
  try {
    const raw = payloadMsg(await execRoot(HELPER + ' update-check'));
    const r = parseKv(raw);
    lsSet('rdes.autoupd.last', String(now));
    if (r.UPDATE !== 'yes' || !r.LATEST) return;
    if (lsGet('rdes.autoupd.notified') === r.LATEST) return;
    lsSet('rdes.autoupd.notified', r.LATEST);
    const note = document.getElementById('rdesAutoUpdNote');
    if (note) {
      note.hidden = false;
      note.textContent = t('rdesAutoUpdNew', r.LATEST);
      note.className = 'msg ok';
    }
    showToast('rdesAutoUpdNew', r.LATEST, 9000, 'ok');
  } catch (e) { /* network failures stay silent */ }
}

