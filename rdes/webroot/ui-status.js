// rdes WebUI status rendering: status row map, space check, doctor render,
// message/toast rendering and the toast timer helpers.
function statusRow(label, value, cls) {
  const row = document.createElement('div');
  row.className = 'drow';
  const k = document.createElement('span');
  k.className = 'k';
  k.textContent = label;
  const v = document.createElement('span');
  v.className = 'v' + (cls ? ' ' + cls : '');
  v.textContent = value;
  row.append(k, v);
  return row;
}

let spaceDataMib = null;
let spaceSdMib = null;

function freeSpaceLabel() {
  if (spaceDataMib === null || spaceSdMib === null) return t('none');
  return '/data ' + spaceDataMib + ' MiB · SD ' + spaceSdMib + ' MiB';
}

function spaceEnough(need) {
  if (!need || need <= 0) return true;
  if (spaceDataMib === null || spaceSdMib === null) return true;
  const free = Math.min(spaceDataMib, spaceSdMib);
  if (free < need) {
    sayRaw(t('spaceLow', String(free), String(need)), 'err');
    return false;
  }
  return true;
}

// Warn before a download or a flash when the battery is below 30% and not
// charging, or when no Wi-Fi is connected. The checks are warnings only - the
// action is not blocked, the user decides.
async function envWarn() {
  const s = await refresh(true);
  if (!s) return;
  const pct = Number(s.BAT_PCT);
  if (Number.isFinite(pct) && pct < 30 && s.BAT_CHARGING !== 'yes') {
    sayT('batteryWarn', 'warn', String(pct));
    return;
  }
  if (s.WIFI === 'no') sayT('wifiWarn', 'warn');
}
function renderStatus() {
  if (statusState.kind === 'loading') { statusBox.textContent = t('loading'); return; }
  if (statusState.kind === 'error') { statusBox.textContent = t('unexpected'); return; }
  const s = statusState.s;
  const yes = x => x === 'yes';
  const slotRaw = String(s.SLOT || '').replace(/^_/, '');
  const slotOk = slotRaw === 'a' || slotRaw === 'b';
  const targetSlot = slotOk ? (slotRaw === 'a' ? 'b' : 'a') : '';
  const hookPending = yes(s.PENDING) || yes(s.ORS);
  statusBox.replaceChildren();
  const rows = [
    [t('sSlot'), s.SLOT || '?', slotOk ? 'pass' : ''],
    ...(targetSlot ? [[t('sTarget'), '_' + targetSlot, 'warn']] : []),
    [t('sBoot'), s.BOOT || '?', ''],
    [t('sBootState'), s.BOOT_STATE || '?', s.BOOT_STATE === 'on' ? 'pass' : 'warn'],
    [t('sOff'), (s.OFF_IMG || '?') + '  [' + (yes(s.OFF_OK) ? t('ok') : t('missing')) + ']', yes(s.OFF_OK) ? 'pass' : 'fail'],
    [t('sOn'), (s.ON_IMG || '?') + '  [' + (yes(s.ON_OK) ? t('ok') : t('missing')) + ']', yes(s.ON_OK) ? 'pass' : 'fail'],
    [t('sZip'), yes(s.ZIP) ? t('present') : t('missing'), yes(s.ZIP) ? 'pass' : 'skip'],
    [t('sOrs'), yes(s.ORS) ? t('set') : t('none'), yes(s.ORS) ? 'warn' : 'skip'],
    [t('sEnc'), yes(s.ENCRYPTED) ? t('yesFbe') : t('no'), ''],
    [t('sHook'), hookPending ?
       (yes(s.HOOK) ? t('hookOk') : t('hookNo')) : t('no'),
       hookPending ?
       (yes(s.HOOK) ? 'pass' : 'fail') : 'skip'],
    [t('sPending'), yes(s.PENDING) ? t('pendYes') : t('no'), yes(s.PENDING) ? 'warn' : 'skip'],
    [t('sDefaults'), 'on=' + (s.DEFAULT_ON || '?') + ' off=' + (s.DEFAULT_OFF || '?'), ''],
    [t('sKeybox'), (yes(s.KB_IMPORTED) ? t('kbOn') : t('kbOff')) +
                   ' [' + (s.KB_KEY && s.KB_KEY !== 'none' ? s.KB_KEY : t('none')) + ']',
                   yes(s.KB_IMPORTED) ? 'pass' : 'skip'],
    [t('pifLabel'), yes(s.KB_PIF) ? t('present') : t('none'), yes(s.KB_PIF) ? 'pass' : 'skip'],
    [t('freeSpace'), freeSpaceLabel(), '']
  ];
  if (s.SU_DONE === 'a' || s.SU_DONE === 'b') {
    rows.push([t('sysupdTitle'), t('sysupdDone', s.SU_DONE), 'warn']);
  }
  if (s.LOS_DONE === 'a' || s.LOS_DONE === 'b') {
    rows.push([t('losupdTitle'), t('sysupdDone', s.LOS_DONE), 'warn']);
  }
  for (const r of rows) statusBox.append(statusRow(r[0], r[1], r[2]));
}

function dcell(flag, optional) {
  if (flag === 'yes') return [t('dPass'), 'pass'];
  if (flag === 'no') return [optional ? t('dWarn') : t('dFail'), optional ? 'warn' : 'fail'];
  return [t('dSkip'), 'skip'];
}

function renderDoctor() {
  if (!doctorRows) return;
  doctorRows.innerHTML = '';
  const clearBtn = document.getElementById('btnClearStaged');
  const hookBtn = document.getElementById('btnHookUpdate');
  const hookHelp = document.getElementById('hookUpdateHelp');
  if (doctorState.kind !== 'ok') {
    doctorRows.textContent = doctorState.kind === 'loading' ? t('doctorRunning') : t('dHint');
    doctorVerdict.textContent = '';
    doctorVerdict.className = '';
    clearBtn.hidden = true;
    hookBtn.hidden = true;
    hookHelp.hidden = true;
    return;
  }
  const s = doctorState.s;
  const enc = s.ENCRYPTED === 'yes';
  const pending = s.PENDING === 'yes';
  const rootOn = s.BOOT_STATE === 'yes';
  const staged = s.STAGED_MAGIC === 'yes';
  const hash = s.HASH_TOOL === 'yes';
  const stale = staged && s.RESTORE_MATCH === 'no' && !pending;
  clearBtn.hidden = !stale;
  const hookMissing = enc && s.RECOVERY_HOOK === 'no';
  const scriptMissing = pending && s.HOOK !== 'yes';
  hookBtn.hidden = !(hookMissing || scriptMissing);
  hookHelp.hidden = hookBtn.hidden;
  let fails = 0;
  let warns = 0;

  const add = (key, value, cls) => {
    const row = document.createElement('div');
    row.className = 'drow';
    const k = document.createElement('span');
    k.className = 'k';
    k.textContent = key;
    const v = document.createElement('span');
    v.className = 'v' + (cls ? ' ' + cls : '');
    v.textContent = value;
    row.appendChild(k);
    row.appendChild(v);
    doctorRows.appendChild(row);
  };
  const check = (key, flag, optional) => {
    const [value, cls] = dcell(flag, optional);
    if (cls === 'fail') fails++;
    if (cls === 'warn') warns++;
    add(key, value, cls);
  };

  if (s.SLOT && s.SLOT !== 'unknown') add(t('dSlot'), s.SLOT, 'pass');
  else { add(t('dSlot'), t('dFail'), 'fail'); fails++; }
  check(t('dBootDev'), s.DEV_OK);
  check(t('dBoot'), s.BOOT_MAGIC);
  check(t('dStock'), s.OFF_MAGIC);
  check(t('dPatched'), s.ON_MAGIC);
  add(t('dExpected'), rootOn ? t('rootOn') : t('rootOff'), '');
  check(t('dBootExpected'), s.BOOT_MATCH, true);

  // Boot history monitor verdict (recorded on every Safety Check run).
  if (s.HEALTH === 'ok') add(t('dHealth'), t('healthOk'), 'pass');
  else if (s.HEALTH === 'warn') {
    const hk = s.HEALTH_DETAIL === 'pending-root-on' ? 'healthWarnPending'
      : s.HEALTH_DETAIL === 'root-lost' ? 'healthWarnLost' : 'healthWarnImage';
    add(t('dHealth'), t(hk), 'warn');
    warns++;
  } else if (s.HEALTH === 'first') add(t('dHealth'), t('healthFirst'), 'skip');
  else add(t('dHealth'), t('healthUnknown'), 'skip');

  if (staged) check(t('dStaged'), 'yes');
  else if (pending) check(t('dStaged'), 'no');
  else add(t('dStaged'), t('dWillStage'), 'skip');

  if (stale) {
    add(t('dRestore'), t('dStagedStale'), 'warn'); warns++;
  } else if (staged) check(t('dRestore'), s.RESTORE_MATCH);
  else if (pending) check(t('dRestore'), 'no');
  else add(t('dRestore'), t('dWillStage'), 'skip');

  if (!staged) {
    add(t('dBootStaged'), pending ? t('dFail') : t('dWillStage'), pending ? 'fail' : 'skip');
    if (pending) fails++;
  } else if (!hash || s.BOOT_VS_STAGED === 'skip') {
    add(t('dBootStaged'), t('dSkip'), 'skip');
  } else if (s.BOOT_VS_STAGED === 'yes') {
    add(t('dBootStaged'), t('dPass'), 'pass');
  } else if (rootOn) {
    add(t('dBootStaged'), t('dFail'), 'fail');
    fails++;
  } else {
    add(t('dBootStaged'), t('dExpectedOff'), 'warn');
    warns++;
  }

  add(t('dPending'), pending ? t('pendYes') : t('no'), '');
  if (pending) {
    if (s.HOOK === 'yes') add(t('dRestoreScript'), t('dPass'), 'pass');
    else { add(t('dRestoreScript'), t('dWarn'), 'warn'); warns++; }
  }
  if (enc) {
    if (s.ORS_WRITABLE === 'no') { add(t('dOrs'), t('dWarn'), 'warn'); warns++; }
    else add(t('dOrs'), s.ORS_WRITABLE === 'yes' ? t('dPass') : t('dSkip'),
             s.ORS_WRITABLE === 'yes' ? 'pass' : 'skip');
  } else check(t('dOrs'), s.ORS_WRITABLE);
  if (enc && s.RECOVERY_HOOK === 'no') check(t('dHook'), 'no', true);
  else if (enc && s.RECOVERY_HOOK === 'yes') check(t('dHook'), 'yes');
  else add(t('dHook'), t('dSkip'), 'skip');
  add(t('dEncrypted'), enc ? t('yesFbe') : t('no'), '');
  if (hash) add(t('dHash'), t('dPass'), 'pass');
  else { add(t('dHash'), t('dWarn'), 'warn'); warns++; }

  add(t('dSelinux'), s.SELINUX_MODE || t('none'), '');
  add(t('dSelinuxBoot'), s.SELINUX_BOOT || t('none'), '');
  add(t('dSelinuxCmd'), s.SELINUX_ARG === 'yes' ? t('present') : t('none'), '');
  add(t('dXml'), s.KB_XML_OK === 'yes' ? t('present') : t('none'), '');
  add(t('dTarget'), s.KB_TARGET_OK === 'yes' ? t('present') : t('none'), '');
  add(t('dPifCfg'), s.KB_PIF_OK === 'yes' ? t('present') : t('none'), '');
  add(t('dCrdroid'), s.CRDROID === 'yes' ? t('present') : t('none'), '');

  doctorVerdict.className = fails ? 'bad' : warns ? 'warn' : 'good';
  doctorVerdict.textContent = (fails ? t('doctorBad') : warns ? t('doctorWarn') : t('doctorGood')) +
    ' · ' + t('doctorSummary') + ': ' + warns + '/' + fails;
}

function renderMsg() {
  msg.textContent = msgState.kind === 'key' ? t(msgState.value, msgState.arg)
                                            : localizeOut(msgState.value);
  msg.className = msgState.cls || '';
  if (msgTimer) { clearTimeout(msgTimer); msgTimer = null; }
  msgTimer = setTimeout(() => { msg.textContent = ''; msg.className = ''; }, 10000);
}
function sayT(key, cls, arg) { msgState = { kind: 'key', value: key, arg, cls: cls || '' }; renderMsg(); }
function sayRaw(text, cls) { msgState = { kind: 'raw', value: text, cls: cls || '' }; renderMsg(); }

// Show a transient result note that auto-hides after 10 seconds.
function showNoteTemp(el, text, cls, ms) {
  if (!el) return;
  el.hidden = false;
  el.textContent = text;
  el.className = 'msg ' + (cls || 'ok');
  if (el._t) clearTimeout(el._t);
  el._t = setTimeout(() => { el.hidden = true; el.textContent = ''; }, ms || 10000);
}

// Hide a status element after N seconds (default 10 s).
function hideElSoon(el, ms) {
  if (!el) return;
  if (el.hidden || el.style.display === 'none') return;
  if (el._h) clearTimeout(el._h);
  el._h = setTimeout(() => {
    el.textContent = '';
    el.classList.remove('pg-ok', 'pg-err', 'ok', 'err', 'pg-indet');
    el.style.display = 'none';
  }, ms || 10000);
}

// Set a progress/status element into a consistent state: remove old state
// classes (pg-ok/pg-err/ok/err), keep base classes, and apply the state.
function setProgState(el, state) {
  if (!el) return;
  el.style.display = '';
  if (el._h) { clearTimeout(el._h); el._h = null; }
  el.classList.remove('pg-ok', 'pg-err', 'ok', 'err', 'pg-indet');
  if (state === 'ok') el.classList.add('msg', 'ok', 'pg-ok');
  else if (state === 'err') el.classList.add('msg', 'err', 'pg-err');
  else el.classList.add('msg');
}

