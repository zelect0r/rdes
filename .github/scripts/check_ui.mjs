import { readFileSync, existsSync } from 'node:fs';
import { execFileSync } from 'node:child_process';

const htmlPath = existsSync('rdes/webroot/index.html')
  ? 'rdes/webroot/index.html'
  : 'webroot/index.html';
const html = readFileSync(htmlPath, 'utf8');

function fail(message) {
  console.error(`UI check failed: ${message}`);
  process.exit(1);
}

// Syntax of every inline script and the shared i18n helper.
const scripts = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script\s*>/gi)]
  .map(m => m[1])
  .filter(code => code.trim());
if (!scripts.length) fail(`${htmlPath} has no inline script`);
scripts.forEach((code, i) => {
  try { new Function(code); }
  catch (e) { fail(`${htmlPath} inline script ${i + 1}: ${e.message}`); }
});
const helperPath = htmlPath.replace(/index\.html$/, 'i18n.js');
try { new Function(readFileSync(helperPath, 'utf8')); }
catch (e) { fail(`${helperPath}: ${e.message}`); }

// All details must start closed, and every section must use a secbtn summary.
const openDetails = [...html.matchAll(/<details\b[^>]*\bopen\b[^>]*>/gi)];
if (openDetails.length) fail(`${openDetails.length} <details> element(s) are open by default`);
const detailsCount = (html.match(/<details\b/gi) || []).length;
const secbtnCount = (html.match(/<summary\s+class="secbtn\b/gi) || []).length;
if (detailsCount !== 26 || secbtnCount !== 26) {
  fail(`expected 26 sections with secbtn summaries, got details=${detailsCount} summaries=${secbtnCount}`);
}

// Theme matrix: 3 display modes and 8 accents with complete token sets.
const modes = html.match(/const MODES = \[([\s\S]*?)\];/);
const accents = html.match(/const ACCENTS = \[([\s\S]*?)\];/);
if (!modes || !accents) fail('theme matrix definitions missing');
const modeCodes = [...modes[1].matchAll(/\['([a-z]+)'/g)].map(m => m[1]);
const accentCodes = [...accents[1].matchAll(/\['([a-z]+)'/g)].map(m => m[1]);
if (modeCodes.join(',') !== 'dark,light,amoled') {
  fail(`expected 3 display modes, got ${modeCodes.join(',')}`);
}
if (accentCodes.length !== 16) fail(`expected 16 accents, got ${accentCodes.length}`);
for (const code of accentCodes) {
  const rule = html.match(new RegExp(`body\\[data-accent="${code}"\\]\\{([^}]*)\\}`));
  const tokens = ['--seed:', '--accent:', '--accent-soft:', '--accent-border:', '--accent-ink:'];
  if (!rule || !tokens.every(token => rule[1].includes(token))) {
    fail(`accent ${code} is missing a color token`);
  }
}
if (!html.includes('--md-primary-container:') || !html.includes('body[data-theme="light"]{')) {
  fail('Material 3 color roles missing');
}

// Repo-wide text checks: no HTML entity typo and no typographic dashes.
const binaryExt = new Set([
  '.png', '.jpg', '.jpeg', '.webp', '.gif', '.zip', '.bin', '.img',
  '.elf', '.o', '.a', '.so', '.ttf', '.woff', '.woff2',
]);
let tracked;
try {
  tracked = execFileSync('git', ['ls-files', '-z'], { encoding: 'utf8' })
    .split('\0').filter(Boolean);
} catch (e) {
  fail(`git ls-files failed: ${e.message}`);
}
const badEntity = '&amp' + '.';
const problems = [];
for (const file of tracked) {
  const ext = file.slice(file.lastIndexOf('.')).toLowerCase();
  if (binaryExt.has(ext)) continue;
  const buf = readFileSync(file);
  if (buf.includes(0)) continue;
  const lines = buf.toString('utf8').split('\n');
  lines.forEach((line, i) => {
    if (line.includes(badEntity)) {
      problems.push(`${file}:${i + 1}: found ampersand entity typo`);
    }
    if (/[\u2013\u2014]/.test(line)) {
      problems.push(`${file}:${i + 1}: found typographic dash`);
    }
  });
}
if (problems.length) fail(`text checks:\n  ${problems.join('\n  ')}`);

console.log(`UI OK: ${scripts.length} script block(s), 26 closed secbtn sections, 3 modes x 16 accents, ${tracked.length} text files checked`);
