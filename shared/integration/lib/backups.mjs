// Backup round trip across the three products (build document F9, shared/schema/backup.schema.json).
//
//   node backups.mjs <work folder> <report.json>
//
// 1. Each product makes a rich backup with its own editing API and exports it, archive included.
// 2. Each product imports each of the three files with Replace into a fresh device and exports again.
//    Every export is compared record by record with the file it came from (lib/compare-backups.mjs).
// 3. Each file then travels through the other two products and back to the one that made it
//    (mac -> extension -> windows -> mac, and so on); the file that comes home is compared with the
//    original, so a difference that only shows after several hops is caught too.
// Every file any product writes is also checked against backup.schema.json.
//
// Adapters (set by run.sh): LIFEBOAT_MAC_ADAPTER, LIFEBOAT_WIN_ADAPTER (+ DOTNET), and the extension's
// vitest adapter (shared/integration/ext), which runs from the extension folder.
import { spawnSync } from 'node:child_process';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { compareBackups } from './compare-backups.mjs';

const ROOT = fileURLToPath(new URL('../../../', import.meta.url));
const EXT = join(ROOT, 'extension');
const PRODUCTS = ['mac', 'extension', 'windows'];
const KNOWN = JSON.parse(readFileSync(fileURLToPath(new URL('../known-findings.json', import.meta.url)), 'utf8'));

const [work, reportPath] = process.argv.slice(2);
if (!work || !reportPath) {
  console.error('usage: node backups.mjs <work folder> <report.json>');
  process.exit(64);
}
mkdirSync(work, { recursive: true });
const file = (name) => join(work, `${name}.lifeboat.json`);

function exec(command, args, options = {}) {
  const result = spawnSync(command, args, { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, ...options });
  if (result.status !== 0) throw new Error(`${command} ${args.join(' ')} failed (${result.status}):\n${result.stdout}\n${result.stderr}`);
  return result.stdout;
}

const mac = (...args) => exec(process.env.LIFEBOAT_MAC_ADAPTER, args);
const win = (...args) => exec(process.env.DOTNET ?? 'dotnet', [process.env.LIFEBOAT_WIN_ADAPTER, ...args], { env: { ...process.env, DOTNET_CLI_TELEMETRY_OPTOUT: '1' } });
/** The extension's adapter takes a batch of tasks per run (one vitest start). */
function ext(tasks) {
  if (tasks.length === 0) return;
  const list = join(work, `ext-tasks-${Date.now()}.json`);
  writeFileSync(list, JSON.stringify(tasks));
  exec('npx', ['vitest', 'run', '--config', '../shared/integration/ext/vitest.config.mjs'], { cwd: EXT, env: { ...process.env, LIFEBOAT_EXT_TASKS: list } });
}

function runAll(steps) {
  // steps: [{product, cmd, in?, out}]
  const extTasks = [];
  for (const step of steps) {
    if (step.product === 'extension') extTasks.push({ cmd: step.cmd, in: step.in, out: step.out });
    else if (step.product === 'mac') mac(step.cmd, ...(step.in ? [step.in] : []), step.out);
    else win(step.cmd, ...(step.in ? [step.in] : []), step.out);
  }
  ext(extTasks);
}

// ── schema check, with the extension's own copy of ajv ──
const require = createRequire(join(EXT, 'package.json'));
const Ajv = require('ajv/dist/2020').default;
const addFormats = require('ajv-formats');
const ajv = new Ajv({ allErrors: true, strict: false });
addFormats(ajv);
const validate = ajv.compile(JSON.parse(readFileSync(join(ROOT, 'shared/schema/backup.schema.json'), 'utf8')));

/** A finding already reported and accepted for now (known-findings.json), for any of the importing products. */
function known(importers, difference) {
  const list = importers.split(',');
  return KNOWN.backup.find((k) => k.products.some((p) => list.includes(p)) && new RegExp(k.path).test(difference.path) && (!k.what || k.what === difference.what));
}

const report = { files: {}, schema: [], comparisons: [], totals: { findings: 0, known: 0, allowed: 0 } };

function compare(label, expectedName, actualName, importer) {
  const expected = JSON.parse(readFileSync(file(expectedName), 'utf8'));
  const actual = JSON.parse(readFileSync(file(actualName), 'utf8'));
  const differences = compareBackups(expected, actual).map((d) => {
    if (d.kind !== 'finding') return d;
    const k = known(importer, d);
    return k ? { ...d, kind: 'known', known: k.id } : d;
  });
  const count = (kind) => differences.filter((d) => d.kind === kind).length;
  report.totals.findings += count('finding');
  report.totals.known += count('known');
  report.totals.allowed += count('allowed');
  report.comparisons.push({ label, expected: expectedName, actual: actualName, findings: differences.filter((d) => d.kind === 'finding'), known: differences.filter((d) => d.kind === 'known'), allowed: count('allowed') });
  console.log(`  ${label.padEnd(48)} ${count('finding')} findings, ${count('known')} known, ${count('allowed')} allowed`);
}

// 1. builds
runAll(PRODUCTS.map((p) => ({ product: p, cmd: 'backup-build', out: file(`${p}`) })));
// 2. every file into every product
runAll(PRODUCTS.flatMap((origin) => PRODUCTS.map((p) => ({ product: p, cmd: 'backup-roundtrip', in: file(origin), out: file(`${origin}.${p}`) }))));
// 3. around the ring and home
const ring = { mac: ['extension', 'windows', 'mac'], extension: ['windows', 'mac', 'extension'], windows: ['mac', 'extension', 'windows'] };
for (const hop of [1, 2]) {
  runAll(PRODUCTS.map((origin) => {
    const path = ring[origin].slice(0, hop + 1);
    return { product: path[hop], cmd: 'backup-roundtrip', in: file([origin, ...path.slice(0, hop)].join('.')), out: file([origin, ...path].join('.')) };
  }));
}

const written = [...PRODUCTS, ...PRODUCTS.flatMap((o) => PRODUCTS.map((p) => `${o}.${p}`)), ...PRODUCTS.flatMap((o) => [ring[o].slice(0, 2), ring[o]].map((path) => [o, ...path].join('.')))];
for (const name of written) {
  const json = JSON.parse(readFileSync(file(name), 'utf8'));
  const ok = validate(json);
  report.files[name] = { product: json.app?.product, spaces: json.spaces.length, items: json.items.length, rules: json.rules.length, boosts: json.boosts?.length ?? 0, archive: json.archive?.length ?? 0, tombstones: json.tombstones?.length ?? 0 };
  if (!ok) report.schema.push({ file: name, errors: validate.errors });
}
console.log(`  schema: ${written.length} files checked against backup.schema.json, ${report.schema.length} invalid`);
for (const origin of PRODUCTS) for (const p of PRODUCTS) compare(`${origin} file, imported and exported by ${p}`, origin, `${origin}.${p}`, p);
for (const origin of PRODUCTS) {
  const path = ring[origin];
  compare(`${origin} file, through ${path.join(' -> ')}`, origin, [origin, ...path].join('.'), path.slice(0, 3).join(','));
}
writeFileSync(reportPath, JSON.stringify(report, null, 2));
console.log(`backups: ${report.comparisons.length} comparisons, ${report.totals.findings} findings, ${report.totals.known} known (listed in known-findings.json), ${report.totals.allowed} differences the schema allows; ${report.schema.length} files off the schema`);
process.exitCode = report.totals.findings + report.schema.length > 0 ? 1 : 0;
