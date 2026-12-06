import { readFileSync, existsSync, readdirSync } from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';

const htmlPath = existsSync('rdes/webroot/index.html')
  ? 'rdes/webroot/index.html'
  : 'webroot/index.html';
const helperPath = htmlPath.replace(/index\.html$/, 'i18n.js');
const webrootDir = path.dirname(htmlPath);

const html = readFileSync(htmlPath, 'utf8');
const helper = readFileSync(helperPath, 'utf8');
const moduleJs = readdirSync(webrootDir)
  .filter(f => /^(ui-[^.]+|i18n-rdes)\.js$/.test(f))
  .sort()
  .map(f => path.join(webrootDir, f));
const allJs = moduleJs.map(f => readFileSync(f, 'utf8')).join('\n');
const dictPath = path.join(webrootDir, 'i18n-rdes.js');
if (!existsSync(dictPath)) fail('i18n-rdes.js missing');

function fail(message) {
  console.error(`i18n check failed: ${message}`);
  process.exit(1);
}

if (!/function\s+makeI18n\s*\(/.test(helper)) fail(`${helperPath} has no makeI18n()`);
if (!/const\s+LANGS\s*=/.test(helper)) fail(`${helperPath} has no LANGS list`);

function extractBalanced(src, label, marker) {
  const markerPos = src.indexOf(marker);
  if (markerPos < 0) fail(`${label} has no ${marker.trim()}`);
  const start = src.indexOf('{', markerPos);
  if (start < 0) fail(`could not find object after ${marker.trim()}`);
  let depth = 0;
  let quote = null;
  let escaped = false;
  for (let i = start; i < src.length; i++) {
    const ch = src[i];
    if (escaped) { escaped = false; continue; }
    if (ch === '\\') { escaped = true; continue; }
    if (quote) { if (ch === quote) quote = null; continue; }
    if (ch === '"' || ch === "'" || ch === '`') { quote = ch; continue; }
    if (ch === '{') depth++;
    else if (ch === '}') {
      depth--;
      if (depth === 0) return src.slice(start, i + 1);
    }
  }
  fail(`unbalanced object after ${marker.trim()}`);
}

const langsLiteral = helper.match(/const\s+LANGS\s*=\s*(\[[\s\S]*?\]);/);
if (!langsLiteral) fail('could not read LANGS');
const LANGS = vm.runInNewContext(langsLiteral[1]);
const expectedLangs = LANGS.map(([code]) => code);

const dictSrc = readFileSync(dictPath, 'utf8');
const dictLiteral = extractBalanced(dictSrc, dictPath, 'const I18N =');
const I18N = vm.runInNewContext(`(${dictLiteral})`);
const actualLangs = Object.keys(I18N);
if (actualLangs.length !== expectedLangs.length ||
    actualLangs.some(code => !expectedLangs.includes(code))) {
  fail(`languages ${actualLangs.join(',')} do not match ${expectedLangs.join(',')}`);
}

const englishKeys = Object.keys(I18N.en).sort();
const parityErrors = [];
for (const [lang, dict] of Object.entries(I18N)) {
  const missing = englishKeys.filter(key => !(key in dict));
  const extra = Object.keys(dict).filter(key => !englishKeys.includes(key));
  if (missing.length || extra.length) {
    parityErrors.push(`${lang}: missing=${missing.join(',') || '-'} extra=${extra.join(',') || '-'}`);
  }
}
if (parityErrors.length) fail(`key parity:\n  ${parityErrors.join('\n  ')}`);

const usedKeys = new Set();
for (const m of html.matchAll(/data-i18n="([^"]+)"/g)) usedKeys.add(m[1]);
for (const src of [html, allJs]) {
  for (const m of src.matchAll(/\bt\(['"]([A-Za-z0-9_]+)['"]/g)) usedKeys.add(m[1]);
}
const unknown = [...usedKeys].filter(key => !englishKeys.includes(key)).sort();
if (unknown.length) fail(`undefined keys used by HTML/JS: ${unknown.join(',')}`);

console.log(`i18n OK: ${actualLangs.length} languages, ${englishKeys.length} keys, ${usedKeys.size} used keys, ${moduleJs.length} js modules`);
