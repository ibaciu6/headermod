// Parity + sanity checker for the three store builds.
// chrome/ and edge/ must be byte-identical; firefox/ may differ only in
// manifest.json (background.scripts + gecko settings). Versions and
// permissions must match across all three.
import {readFileSync, readdirSync, statSync} from 'node:fs';
import {join, relative} from 'node:path';
import vm from 'node:vm';

const root = new URL('..', import.meta.url).pathname;
const builds = ['chrome', 'edge', 'firefox'];
let failures = 0;
const fail = (msg) => { console.error('FAIL', msg); failures++; };

function files(dir, base = dir) {
  return readdirSync(dir).flatMap((name) => {
    const p = join(dir, name);
    return statSync(p).isDirectory() ? files(p, base) : [relative(base, p)];
  }).sort();
}

const manifests = {};
for (const b of builds) {
  try {
    manifests[b] = JSON.parse(readFileSync(join(root, b, 'manifest.json'), 'utf8'));
  } catch (e) { fail(`${b}/manifest.json: ${e.message}`); }
}
const versions = new Set(builds.map((b) => manifests[b]?.version));
if (versions.size !== 1) fail(`version mismatch: ${[...versions].join(', ')}`);
for (const key of ['permissions', 'optional_host_permissions']) {
  const vals = builds.map((b) => JSON.stringify(manifests[b]?.[key] ?? []));
  if (new Set(vals).size !== 1) fail(`${key} mismatch across builds`);
}
for (const b of builds) {
  const m = manifests[b];
  if (m?.manifest_version !== 3) fail(`${b}: manifest_version must be 3`);
  for (const icon of Object.values(m?.icons ?? {})) {
    try { statSync(join(root, b, icon)); } catch { fail(`${b}: missing icon ${icon}`); }
  }
}

const lists = Object.fromEntries(builds.map((b) => [b, files(join(root, b))]));
if (JSON.stringify(lists.chrome) !== JSON.stringify(lists.edge)) fail('chrome/edge file lists differ');
if (JSON.stringify(lists.chrome) !== JSON.stringify(lists.firefox)) fail('chrome/firefox file lists differ');
for (const f of lists.chrome) {
  const chrome = readFileSync(join(root, 'chrome', f));
  if (!chrome.equals(readFileSync(join(root, 'edge', f)))) fail(`chrome/${f} != edge/${f}`);
  if (f !== 'manifest.json' && !chrome.equals(readFileSync(join(root, 'firefox', f)))) {
    fail(`chrome/${f} != firefox/${f} (only manifest.json may differ)`);
  }
  if (f.endsWith('.js') && !f.includes('.min.js')) {
    try { new vm.Script(chrome.toString(), {filename: f}); }
    catch (e) { fail(`syntax ${f}: ${e.message}`); }
  }
}

if (failures) { console.error(`${failures} check(s) failed`); process.exit(1); }
console.log(`OK: ${builds.join('/')} parity, version ${[...versions][0]}, ${lists.chrome.length} files per build`);
