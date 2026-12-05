// Compares two backup files (shared/schema/backup.schema.json) record by record.
//
// Every difference is classified:
//   finding  the schema does not allow it (a record or property lost, added or changed)
//   allowed  the schema says the two mean the same, so it is listed but does not fail the run:
//            exportedAt and app; null versus absent for an optional property; a setting or flag
//            written out at its documented default versus left out; a time written with another
//            precision or form for the same instant; sort keys renumbered with the same order.
//
// Usage as a program: node compare-backups.mjs <expected.json> <actual.json>

import { readFileSync } from 'node:fs';

const COLLECTIONS = ['spaces', 'items', 'rules', 'boosts', 'archive', 'tombstones'];
const IGNORED_TOP = new Set(['exportedAt', 'app']);
const TIME_KEYS = new Set(['updatedAt', 'closedAt', 'deletedAt', 'lastViewed']);

/** Defaults from the schema's descriptions: absent and this value mean the same. */
const SETTING_DEFAULTS = {
  appearance: 'system',
  sidebarMode: 'floating',
  compactSidebar: false,
  connectedBrowsers: [],
  miniWindowEnabled: true,
  miniWindowBrowser: null,
  miniWindowIdleHours: 6,
  archiveRetentionDays: 30,
  commandBarReplacesNewTab: false,
  spacePerWindow: false,
  checkForUpdates: true,
  searchEngine: 'https://www.google.com/search?q=%s',
  shortcuts: {},
  modules: {},
};

/** Record properties whose absence the schema treats as this value. */
const RECORD_DEFAULTS = {
  items: { collapsed: false, peekDisabled: false, customTitle: null, icon: null, secondUrl: null, secondTitle: null, parentId: null },
  spaces: { icon: null, profile: null, profileName: null },
  rules: { sourceApp: null },
  boosts: { tint: null, colorScheme: null, font: null, textSize: null, hiddenElements: [], css: '', javascript: '', javascriptEnabled: false },
  archive: { spaceId: null, spaceName: null, browser: null },
  tombstones: {},
};

const isObject = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
const isTimeText = (v) => typeof v === 'string' && /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$/.test(v);

function deepEqual(a, b) {
  if (a === b) return true;
  if (typeof a === 'number' && typeof b === 'number') return a === b;
  if (Array.isArray(a) && Array.isArray(b)) return a.length === b.length && a.every((x, i) => deepEqual(x, b[i]));
  if (isObject(a) && isObject(b)) {
    const keys = new Set([...Object.keys(a), ...Object.keys(b)]);
    for (const k of keys) if (!deepEqual(a[k], b[k])) return false;
    return true;
  }
  return false;
}

function compareTimes(a, b) {
  const x = Date.parse(a);
  const y = Date.parse(b);
  if (Number.isNaN(x) || Number.isNaN(y)) return a === b ? 'same' : 'different';
  if (x === y) return a === b ? 'same' : 'sameInstant';
  if (Math.floor(x / 1000) === Math.floor(y / 1000)) return 'samePrecision';
  return 'different';
}

/** Rank of each record among its siblings, so renumbered sort keys with the same order compare equal. */
function ranks(collection, records) {
  const groups = new Map();
  for (const r of records) {
    let key = 'all';
    if (collection === 'items') key = `${r.kind === 'favorite' ? 'favorites' : r.spaceId}|${r.parentId ?? ''}`;
    if (!groups.has(key)) groups.set(key, []);
    groups.get(key).push(r);
  }
  const out = new Map();
  for (const list of groups.values()) {
    const sorted = [...list].sort((p, q) => (p.order ?? 0) - (q.order ?? 0));
    sorted.forEach((r, i) => out.set(r.id, i));
  }
  return out;
}

function compareValue(path, key, expected, actual, defaults, push) {
  const hasE = expected !== undefined;
  const hasA = actual !== undefined;
  if (hasE && hasA && deepEqual(expected, actual)) return;
  const def = defaults && Object.prototype.hasOwnProperty.call(defaults, key) ? defaults[key] : undefined;
  const norm = (v) => (v === undefined ? (def === undefined ? null : def) : v === null && def !== undefined ? def : v);
  // null and absent, or absent and the documented default.
  if ((expected ?? null) === null && (actual ?? null) === null) {
    push('allowed', path, 'null versus absent', expected, actual);
    return;
  }
  if (def !== undefined && deepEqual(norm(expected), norm(actual))) {
    push('allowed', path, 'absent versus the documented default', expected, actual);
    return;
  }
  if (isTimeText(expected) && isTimeText(actual)) {
    const how = compareTimes(expected, actual);
    if (how === 'sameInstant') return push('allowed', path, 'same instant written differently', expected, actual);
    if (how === 'samePrecision') return push('allowed', path, 'same second, different precision', expected, actual);
  }
  if (!hasE) return push('finding', path, 'property added', expected, actual);
  if (!hasA) return push('finding', path, 'property lost', expected, actual);
  if (isObject(expected) && isObject(actual)) {
    for (const k of new Set([...Object.keys(expected), ...Object.keys(actual)])) compareValue(`${path}.${k}`, k, expected[k], actual[k], undefined, push);
    return;
  }
  push('finding', path, 'value changed', expected, actual);
}

export function compareBackups(expected, actual) {
  const out = [];
  const push = (kind, path, what, e, a) => out.push({ kind, path, what, expected: e, actual: a });

  if (actual.format !== 'lifeboat-backup') push('finding', 'format', 'not a Lifeboat backup', expected.format, actual.format);
  if (actual.version !== expected.version) push('finding', 'version', 'value changed', expected.version, actual.version);

  for (const collection of COLLECTIONS) {
    const e = Array.isArray(expected[collection]) ? expected[collection] : [];
    const a = Array.isArray(actual[collection]) ? actual[collection] : [];
    if (expected[collection] === undefined && a.length === 0) {
      if (actual[collection] !== undefined) push('allowed', collection, 'empty list versus absent', undefined, actual[collection]);
      continue;
    }
    const byId = new Map(a.map((r) => [r.id, r]));
    const rankE = collection === 'archive' || collection === 'tombstones' ? null : ranks(collection, e);
    const rankA = rankE ? ranks(collection, a) : null;
    for (const record of e) {
      const other = byId.get(record.id);
      const label = `${collection}[${record.id}]`;
      if (!other) {
        push('finding', label, 'record lost', record, undefined);
        continue;
      }
      byId.delete(record.id);
      for (const key of new Set([...Object.keys(record), ...Object.keys(other)])) {
        const path = `${label}.${key}`;
        if (key === 'order') {
          if (record.order === other.order) continue;
          if (rankE.get(record.id) === rankA.get(record.id)) push('allowed', path, 'sort key renumbered, same order', record.order, other.order);
          else push('finding', path, 'order changed', record.order, other.order);
          continue;
        }
        if (TIME_KEYS.has(key) && isTimeText(record[key]) && isTimeText(other[key])) {
          const how = compareTimes(record[key], other[key]);
          if (how === 'same') continue;
          if (how === 'sameInstant') push('allowed', path, 'same instant written differently', record[key], other[key]);
          else if (how === 'samePrecision') push('allowed', path, 'same second, different precision', record[key], other[key]);
          else push('finding', path, 'time changed', record[key], other[key]);
          continue;
        }
        compareValue(path, key, record[key], other[key], RECORD_DEFAULTS[collection], push);
      }
    }
    for (const extra of byId.values()) push('finding', `${collection}[${extra.id}]`, 'record added', undefined, extra);
  }

  compareValue('routingFallback', 'routingFallback', expected.routingFallback, actual.routingFallback, undefined, push);

  // Settings, key by key, with the documented defaults.
  const se = isObject(expected.settings) ? expected.settings : {};
  const sa = isObject(actual.settings) ? actual.settings : {};
  for (const key of new Set([...Object.keys(se), ...Object.keys(sa)])) {
    const path = `settings.${key}`;
    if (key === 'modules' || key === 'shortcuts') {
      const me = se[key] ?? {};
      const ma = sa[key] ?? {};
      for (const k of new Set([...Object.keys(me), ...Object.keys(ma)])) {
        const d = key === 'modules' ? { [k]: true } : undefined;
        compareValue(`${path}.${k}`, k, me[k], ma[k], d, push);
      }
      if ((se[key] === undefined) !== (sa[key] === undefined) && Object.keys(me).length + Object.keys(ma).length === 0) push('allowed', path, 'empty versus absent', se[key], sa[key]);
      continue;
    }
    if (key === 'settingsUpdatedAt') {
      const me = se[key] ?? {};
      const ma = sa[key] ?? {};
      for (const k of new Set([...Object.keys(me), ...Object.keys(ma)])) compareValue(`${path}.${k}`, k, me[k], ma[k], undefined, push);
      continue;
    }
    compareValue(path, key, se[key], sa[key], SETTING_DEFAULTS, push);
  }

  // Anything else at the top level: properties a later version added, kept on round trip.
  const known = new Set([...COLLECTIONS, 'format', 'version', 'routingFallback', 'settings', ...IGNORED_TOP]);
  for (const key of new Set([...Object.keys(expected), ...Object.keys(actual)])) {
    if (known.has(key)) continue;
    compareValue(key, key, expected[key], actual[key], undefined, push);
  }
  return out;
}

export function summarize(differences) {
  const findings = differences.filter((d) => d.kind === 'finding');
  const allowed = differences.filter((d) => d.kind === 'allowed');
  return { findings, allowed };
}

if (process.argv[1] && import.meta.url === new URL(`file://${process.argv[1]}`).href) {
  const [e, a] = process.argv.slice(2).map((p) => JSON.parse(readFileSync(p, 'utf8')));
  const diffs = compareBackups(e, a);
  for (const d of diffs) console.log(`${d.kind.padEnd(8)} ${d.path}: ${d.what} ${JSON.stringify(d.expected)} -> ${JSON.stringify(d.actual)}`);
  process.exitCode = diffs.some((d) => d.kind === 'finding') ? 1 : 0;
}
