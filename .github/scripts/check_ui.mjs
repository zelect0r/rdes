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
if (detailsCount !== 12 || secbtnCount !== 12) {
  fail(`expected 12 sections with secbtn summaries, got details=${detailsCount} summaries=${secbtnCount}`);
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

console.log(`UI OK: ${scripts.length} script block(s), 12 closed secbtn sections, ${tracked.length} text files checked`);
