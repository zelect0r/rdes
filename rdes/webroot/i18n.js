/* Shared WebUI language helper for zelect0r modules.
 * Provides the 18-language list and a small controller for language
 * detection, the top-right menu, persistence and translation lookups.
 * Each WebUI supplies its own I18N dictionary (same keys in every language).
 */
const LANGS = [
  ['id', 'Bahasa Indonesia'],
  ['cs', 'Čeština'],
  ['da', 'Dansk'],
  ['de', 'Deutsch'],
  ['en', 'English'],
  ['es', 'Español'],
  ['fr', 'Français'],
  ['it', 'Italiano'],
  ['nl', 'Nederlands'],
  ['no', 'Norsk'],
  ['pl', 'Polski'],
  ['pt', 'Português (BR)'],
  ['fi', 'Suomi'],
  ['sv', 'Svenska'],
  ['tr', 'Türkçe'],
  ['ar', 'العربية'],
  ['el', 'Ελληνικά'],
  ['hi', 'हिन्दी'],
  ['ja', '日本語'],
  ['ko', '한국어'],
  ['ru', 'Русский'],
  ['uk', 'Українська'],
  ['zh', '中文'],
];


function makeI18n(dict, storageKey, hooks) {
  hooks = hooks || {};

  function detect() {
    const tags = (navigator.languages && navigator.languages.length)
      ? navigator.languages : [navigator.language || 'en'];
    for (const tag of tags) {
      const base = String(tag).toLowerCase().split('-')[0];
      if (dict[base]) return base;
    }
    return 'en';
  }

  let lang = 'en';
  let autoMode = true;
  try {
    const saved = localStorage.getItem(storageKey);
    if (saved === 'auto') { autoMode = true; lang = detect(); }
    else if (saved && dict[saved]) { autoMode = false; lang = saved; }
    else { lang = detect(); }
  } catch (e) { lang = detect(); }

  function t(key, ...args) {
    let v = (dict[lang] && dict[lang][key]) || (dict.en && dict.en[key]) || key;
    v = String(v);
    if (hooks.vars) {
      const vars = hooks.vars() || {};
      Object.keys(vars).forEach(k => { v = v.split('{' + k + '}').join(String(vars[k])); });
    }
    args.forEach(a => { v = v.replace('%s', String(a)); });
    return v;
  }

  function buildMenu(menu) {
    if (!menu) return;
    menu.innerHTML = '';
    [['auto', t('auto')]].concat(LANGS).forEach(([code, name]) => {
      const b = document.createElement('button');
      b.type = 'button';
      b.dataset.lang = code;
      b.textContent = name;
      b.onclick = () => setLang(code, menu._btn, menu);
      menu.appendChild(b);
    });
  }

  function apply(btn, menu) {
    document.documentElement.lang = lang;
    document.documentElement.dir = lang === 'ar' ? 'rtl' : 'ltr';
    document.querySelectorAll('[data-i18n]').forEach(el => {
      if (el.classList && el.classList.contains('prog')) return;
      el.innerHTML = t(el.dataset.i18n);
    });
    if (btn) {
      btn.textContent = '🌐 ' + lang.toUpperCase();
      btn.title = t('lang');
      btn.setAttribute('aria-label', t('lang'));
      if (menu) menu._btn = btn;
    }
    buildMenu(menu);
    if (menu) {
      menu.querySelectorAll('button').forEach(b => {
        const active = autoMode ? b.dataset.lang === 'auto' : b.dataset.lang === lang;
        b.classList.toggle('active', active);
        b.setAttribute('aria-selected', active ? 'true' : 'false');
      });
    }
    if (hooks.onApply) hooks.onApply();
  }

  function setLang(code, btn, menu) {
    autoMode = code === 'auto';
    lang = autoMode ? detect() : code;
    try { localStorage.setItem(storageKey, autoMode ? 'auto' : lang); } catch (e) {}
    apply(btn, menu);
    if (menu) {
      menu.hidden = true;
      if (btn) btn.setAttribute('aria-expanded', 'false');
    }
  }

  function bind(btn, menu) {
    if (!btn || !menu) return;
    menu._btn = btn;
    btn.onclick = () => {
      menu.hidden = !menu.hidden;
      btn.setAttribute('aria-expanded', String(!menu.hidden));
    };
    document.addEventListener('click', e => {
      if (!menu.hidden && !(e.target.closest ? e.target.closest('.langbar') : null)) {
        menu.hidden = true;
        btn.setAttribute('aria-expanded', 'false');
      }
    });
    document.addEventListener('keydown', e => {
      if (!menu.hidden && e.key === 'Escape') {
        menu.hidden = true;
        btn.setAttribute('aria-expanded', 'false');
      }
    });
  }

  return {
    t, detect, apply, setLang, bind,
    get lang() { return lang; },
    get auto() { return autoMode; }
  };
}
