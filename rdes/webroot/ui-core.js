// rdes WebUI core: globals, DOM refs, state, i18n binding, language/theme/
// accent menus. Loaded after i18n.js and i18n-rdes.js.
const HELPER = '/data/adb/modules/rdes/tools/webui.sh';
document.addEventListener('click', function (e) {
  const el = e.target;
  if (!el || !el.id) return;
  if (el.id === 'btnSysupdMetaCheck') {
    showSysupdInfo(document.getElementById('sysupdSource').value, 'sysupdInfo');
  } else if (el.id === 'btnGlobalPreflash') {
    (async () => {
      const ctx = document.getElementById('globalPreflashNote');
      busy(true);
      try {
        ctx.hidden = false;
        ctx.textContent = t('loading');
        const lines = [];
        const okAll = [];
        for (const img of ['off', 'on']) {
          const note = { textContent: '', className: '', hidden: false };
          const ok = await runPreflash('boot-active', img, note);
          const label = (img === 'off' ? t('dStock') : t('dPatched'));
          lines.push(label + ': ' + (note.textContent || t('preflashNo', '?')));
          okAll.push(ok);
        }
        showNoteTemp(ctx, lines.join('\n'), okAll.every(Boolean) ? 'ok' : 'err');
      } finally { busy(false); }
    })();
  }
}, true);
const msg = document.getElementById('msg');

// Compact view (default on): opening a top-level section closes all others.
// Delegated and written for maximum WebView compatibility (no closest()).
document.addEventListener('click', function (e) {
  var el = e.target;
  while (el && el.tagName !== 'SUMMARY') el = el.parentNode;
  if (!el) return;
  var d = el.parentNode;
  if (!d || d.tagName !== 'DETAILS') return;
  if (d.parentNode && d.parentNode.tagName === 'DETAILS') return; // nested
  var all = document.getElementsByTagName('details');
  for (var i = 0; i < all.length; i++) {
    var o = all[i];
    if (o === d) continue;
    if (o.parentNode && o.parentNode.tagName === 'DETAILS') continue; // nested
    o.open = false;
  }
});
let msgTimer = null;
const statusBox = document.getElementById('status');
const rawBox = document.getElementById('raw');
const statePill = document.getElementById('statePill');
const btnLang = document.getElementById('btnLang');
const langMenu = document.getElementById('langMenu');
const btnTheme = document.getElementById('btnTheme');
const themeMenu = document.getElementById('themeMenu');
const btnAccent = document.getElementById('btnAccent');
const accentMenu = document.getElementById('accentMenu');
const doctorRows = document.getElementById('doctorRows');
const doctorVerdict = document.getElementById('doctorVerdict');
const confirmModal = document.getElementById('confirmModal');
const confirmTitle = document.getElementById('confirmTitle');
const confirmText = document.getElementById('confirmText');
const confirmOk = document.getElementById('confirmOk');
const toastBox = document.getElementById('toast');

let toastTimer = null;
let toastState = null;
let disableArmed = false;
let confirmResolve = null;
let lastStatus = null;
let statusState = { kind: 'loading', s: null };
let doctorState = { kind: 'idle', s: null };
let msgState = { kind: 'raw', value: '', cls: '' };

// localStorage is not always available (private mode, quota, WebView
// config). Every access goes through these guarded helpers so a single
// failure can never break the bootstrap.
function lsGet(k) { try { return localStorage.getItem(k); } catch (e) { return null; } }
function lsSet(k, v) { try { localStorage.setItem(k, v); } catch (e) {} }
function lsDel(k) { try { localStorage.removeItem(k); } catch (e) {} }

// Render the raw backend line into the Raw Helper Output box. Key=value
// tokens are highlighted via DOM nodes only (no innerHTML), so no escaping
// bug can slip through. ERROR and OK lines get a role color.
function renderRaw(text) {
  rawBox.textContent = '';
  const src = String(text == null ? '' : text);
  const lines = src.split('\n');
  for (const line of lines) {
    const row = document.createElement('span');
    row.className = 'raw-line';
    const tl = line.trim();
    if (/^ERROR[=:]/.test(tl)) row.className += ' raw-err';
    else if (/^OK\b/.test(tl)) row.className += ' raw-ok';
    const parts = line.split(' ');
    for (let i = 0; i < parts.length; i++) {
      if (i > 0) row.append(document.createTextNode(' '));
      const tok = parts[i];
      const m = tok.match(/^([A-Za-z_][A-Za-z0-9_]*=)(.*)$/);
      if (m) {
        const k = document.createElement('span');
        k.className = 'raw-key';
        k.textContent = m[1];
        const v = document.createElement('span');
        v.className = 'raw-val';
        v.textContent = m[2];
        row.append(k, v);
      } else {
        row.append(document.createTextNode(tok));
      }
    }
    rawBox.appendChild(row);
  }
}

const i18n = makeI18n(I18N, 'rdes-lang', {
  vars: () => ({ SLOT: (lastStatus && lastStatus.SLOT) || '' })
});
function t(key, ...args) { return i18n.t(key, ...args); }
function setDisableArmed(armed) {
  disableArmed = armed;
  const btn = document.getElementById('btnDisable');
  btn.textContent = disableArmed ? t('armBtn') : t('disable');
  btn.classList.toggle('armed', disableArmed);
}
function labelPreflashButtons() {
  const off = document.getElementById('btnPreflashOff');
  const on = document.getElementById('btnPreflashOn');
  if (off) off.textContent = t('preflash') + ' (' + t('dStock') + ')';
  if (on) on.textContent = t('preflash') + ' (' + t('dPatched') + ')';
}
function applyLang() {
  i18n.apply(btnLang, langMenu);
  labelPreflashButtons();
  ['invFilter', 'zamrFilterCat', 'zamrFilterMods', 'zamrFilterDisabled', 'zamrFilterUpd'].forEach(id => {
    const el = document.getElementById(id);
    if (el) el.placeholder = t('filterPh');
  });
  btnLang.textContent = '';
  const langIcon = document.createElement('span');
  langIcon.className = 'mini-icon';
  langIcon.setAttribute('aria-hidden', 'true');
  langIcon.textContent = '🌐';
  const langText = document.createElement('span');
  langText.textContent = i18n.lang.toUpperCase();
  btnLang.appendChild(langIcon);
  btnLang.appendChild(langText);
  applyTheme();
  setDisableArmed(disableArmed);
  renderStatus();
  renderDoctor();
  renderMsg();
  renderToast();
}
function setLang(code) { i18n.setLang(code, btnLang, langMenu); }
i18n.bind(btnLang, langMenu);
btnLang.onclick = () => {
  const show = langMenu.hidden;
  closeMenus('lang');
  langMenu.hidden = !show;
  btnLang.setAttribute('aria-expanded', String(show));
};

const MODES = [
  ['dark', 'themeDark'],
  ['light', 'themeLight'],
  ['amoled', 'themeAmoled']
];
const ACCENTS = [
  ['red', 'accentRed'],
  ['orange', 'accentOrange'],
  ['yellow', 'accentYellow'],
  ['lime', 'accentLime'],
  ['green', 'accentGreen'],
  ['mint', 'accentMint'],
  ['teal', 'accentTeal'],
  ['cyan', 'accentCyan'],
  ['blue', 'accentBlue'],
  ['indigo', 'accentIndigo'],
  ['purple', 'accentPurple'],
  ['magenta', 'accentMagenta'],
  ['pink', 'accentPink'],
  ['crimson', 'accentCrimson'],
  ['brown', 'accentBrown'],
  ['slate', 'accentSlate'],
];
let currentTheme = 'dark';
let currentAccent = 'blue';
try {
  const savedTheme = localStorage.getItem('rdes-theme');
  if (MODES.some(x => x[0] === savedTheme)) currentTheme = savedTheme;
  const savedAccent = localStorage.getItem('rdes-accent');
  if (ACCENTS.some(x => x[0] === savedAccent)) currentAccent = savedAccent;
} catch (e) {}
function menuLabel(list, code) {
  const entry = list.find(x => x[0] === code);
  return entry ? t(entry[1]) : code;
}
function smallButton(btn, icon, label, titleKey) {
  btn.textContent = '';
  const i = document.createElement('span');
  i.className = 'mini-icon';
  i.setAttribute('aria-hidden', 'true');
  i.textContent = icon;
  const x = document.createElement('span');
  x.textContent = label;
  btn.appendChild(i);
  btn.appendChild(x);
  btn.title = t(titleKey);
  btn.setAttribute('aria-label', t(titleKey));
}
function fillMenu(menu, list, current, choose, dots) {
  menu.innerHTML = '';
  for (const [code] of list) {
    const b = document.createElement('button');
    b.type = 'button';
    b.dataset.value = code;
    b.classList.toggle('active', code === current);
    if (dots) {
      const dot = document.createElement('span');
      dot.className = 'menu-dot';
      dot.dataset.accent = code;
      dot.setAttribute('aria-hidden', 'true');
      const label = document.createElement('span');
      label.textContent = menuLabel(list, code);
      const check = document.createElement('span');
      check.className = 'menu-check';
      check.setAttribute('aria-hidden', 'true');
      check.textContent = '\u2713';
      b.appendChild(dot);
      b.appendChild(label);
      b.appendChild(check);
    } else {
      b.textContent = menuLabel(list, code);
    }
    b.onclick = () => choose(code);
    menu.appendChild(b);
  }
}
function closeMenus(except) {
  if (except !== 'lang') {
    langMenu.hidden = true;
    btnLang.setAttribute('aria-expanded', 'false');
  }
  if (except !== 'theme') {
    themeMenu.hidden = true;
    btnTheme.setAttribute('aria-expanded', 'false');
  }
  if (except !== 'accent') {
    accentMenu.hidden = true;
    btnAccent.setAttribute('aria-expanded', 'false');
  }
}
function applyTheme() {
  document.body.dataset.theme = currentTheme;
  document.body.dataset.accent = currentAccent;
  smallButton(btnTheme, '🌙', menuLabel(MODES, currentTheme), 'theme');
  smallButton(btnAccent, '🎨', menuLabel(ACCENTS, currentAccent), 'accent');
  fillMenu(themeMenu, MODES, currentTheme, setTheme);
  fillMenu(accentMenu, ACCENTS, currentAccent, setAccent, true);
  const tcm = document.getElementById('themeColorMeta');
  if (tcm) {
    try {
      const c = getComputedStyle(document.body)
        .getPropertyValue('--md-surface-container').trim();
      tcm.setAttribute('content', c || '#000000');
    } catch (e) { }
  }
}
function setTheme(code) {
  currentTheme = code;
  try { localStorage.setItem('rdes-theme', code); } catch (e) {}
  applyTheme();
  closeMenus();
}
function setAccent(code) {
  currentAccent = code;
  try { localStorage.setItem('rdes-accent', code); } catch (e) {}
  applyTheme();
  closeMenus();
}
btnTheme.onclick = () => {
  const show = themeMenu.hidden;
  closeMenus('theme');
  themeMenu.hidden = !show;
  btnTheme.setAttribute('aria-expanded', String(show));
};
btnAccent.onclick = () => {
  const show = accentMenu.hidden;
  closeMenus('accent');
  accentMenu.hidden = !show;
  btnAccent.setAttribute('aria-expanded', String(show));
};
document.addEventListener('click', e => {
  const closest = (el, sel) => (el.closest ? el.closest(sel) : null);
  if (!themeMenu.hidden && !closest(e.target, '.themewrap')) closeMenus();
  if (!accentMenu.hidden && !closest(e.target, '.accentwrap')) closeMenus();
});
document.addEventListener('keydown', e => {
  if (e.key === 'Escape') closeMenus();
});



// Global accordion: opening a nested sub-section closes its direct siblings.
(function () {
  var secs = document.querySelectorAll('details');
  for (var i = 0; i < secs.length; i++) {
    (function (sec) {
      var kids = [];
      for (var j = 0; j < sec.children.length; j++) {
        if (sec.children[j].tagName === 'DETAILS') kids.push(sec.children[j]);
      }
      if (kids.length < 2) return;
      sec.addEventListener('toggle', function (e) {
        var t = e.target;
        if (t === sec || t.tagName !== 'DETAILS' || !t.open) return;
        for (var k = 0; k < kids.length; k++) {
          if (kids[k] !== t) kids[k].open = false;
        }
      }, true);
    })(secs[i]);
  }
})();
