// Routing parity (build document F6, shared/schema/README.md "Routing rules").
//
//   node routing.mjs generate <out.json> [seed]   writes the suites every adapter routes
//   node routing.mjs compare <in.json> <mac.json> <extension.json> <windows.json> <report.json>
//
// Suites:
//   table   every case of shared/fixtures/routing/routing-table.json (and its fallback cases), with
//           the expected answer: each product must give it.
//   random  200 generated cases over generated rule sets, within the contract (the regular
//           expressions use only the syntax ECMAScript, NSRegularExpression and .NET share). The
//           three products must agree.
//   probes  patterns outside the shared syntax and rules with equal `order`, where the contract
//           does not fix an answer. Disagreements are reported for information, not as failures.
import { readFileSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const TABLE = fileURLToPath(new URL('../../fixtures/routing/routing-table.json', import.meta.url));

/** A small seeded generator (mulberry32), so a failing run can be repeated exactly. */
export function random(seed) {
  let a = seed >>> 0;
  const next = () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
  const pick = (list) => list[Math.floor(next() * list.length)];
  return { next, pick, chance: (p) => next() < p, int: (lo, hi) => lo + Math.floor(next() * (hi - lo + 1)) };
}

const SPACES = ['11111111-1111-4111-8111-111111111111', '22222222-2222-4222-8222-222222222222'];
const DELETED_SPACE = '99999999-9999-4999-8999-999999999999';

const SCHEMES = ['https://', 'http://', 'HTTPS://', 'https://', 'https://', 'ftp://', 'chrome-extension://'];
const HOSTS = [
  'example.com', 'www.example.com', 'WWW.Example.COM', 'sub.example.com', 'deep.sub.example.com', 'notexample.com',
  'example.com.evil.org', 'example.org', 'www.example.org', 'docs.example.com', 'acme.atlassian.net', 'atlassian.net',
  'zoom.us', 'www.zoom.us', 'acme.zoom.us', 'github.com', 'localhost', '127.0.0.1', '[::1]', 'example.com:8080',
  'user:secret@example.com', 'www.example.com.', 'xn--caf-dma.example', 'café.example', 'EXAMPLE.org:443', 'wwwexample.com',
];
const PATHS = ['', '/', '/path', '/Path/To?q=1#frag', '/tickets/123', '/tickets/abc', '/acme/repo', '/spreadsheets/d/1', '/a%20b',
  '/über', '/?next=https://example.org/', '/j/123456', '#only-fragment', '/www.example.com/'];
const ODD_ADDRESSES = ['mailto:someone@example.com', 'about:blank', 'example.com/no-scheme', 'file:///Users/someone/example.com.html',
  'not a url at all', '', 'https://', 'https:///path-only', 'javascript:alert(1)', 'data:text/html,example.com'];

/** Regular expressions inside the syntax all three engines share. */
const SHARED_PATTERNS = [
  String.raw`^https://([a-z0-9-]+\.)?example\.(com|org)/tickets/\d+`, String.raw`example\.com`, String.raw`/tickets/[0-9]+$`,
  String.raw`^http:`, String.raw`zoom\.us/j/\d{3,}`, String.raw`(acme|globex)`, String.raw`[?&]q=`, String.raw`^https?://[^/]*atlassian\.net`,
  String.raw`EXAMPLE`, String.raw`\bsub\b`, String.raw`a|b`, String.raw`.*`, String.raw`^$`, String.raw`(unclosed`, String.raw`[z-a]`, String.raw`*bad`,
];
/** Outside the shared syntax: the contract fixes no answer. */
const PROBE_PATTERNS = [String.raw`(?i)example`, String.raw`\p{L}+\.example`, String.raw`[[:alpha:]]+\.com`, String.raw`(?<=/)tickets`,
  String.raw`(?<name>example)\.com`, String.raw`\Aexample`, String.raw`example\z`, String.raw`(?#comment)example`, String.raw`\x{41}`, String.raw`[\w-]+\.example`];

const SOURCE_RULES = [null, null, null, null, 'com.tinyspeck.slackmacgap', 'Slack', 'slack.exe', 'MAIL'];
const SOURCES = [null, null, { identifier: 'com.tinyspeck.slackmacgap', displayName: 'Slack' }, { identifier: 'COM.TINYSPECK.SLACKMACGAP', displayName: null },
  { identifier: null, displayName: 'slack' }, { identifier: 'slack.exe', displayName: 'Slack' }, { identifier: 'com.apple.mail', displayName: 'Mail' }];

function address(r) {
  if (r.chance(0.08)) return r.pick(ODD_ADDRESSES);
  return `${r.pick(SCHEMES)}${r.pick(HOSTS)}${r.pick(PATHS)}`;
}

function matchValue(r, matchType, probe) {
  const host = r.pick(HOSTS).replace(/^user:secret@/, '');
  switch (matchType) {
    case 'contains':
      return r.pick(['', host, `${host}/path`, 'TICKETS', '/acme', 'example', '?q=', 'https://www.', ':8080']);
    case 'startsWith':
      return r.pick(['', host, `www.${host}`, `https://${host}`, `HTTP://${host}/`, `${host}/tickets`, 'docs.example.com/spreadsheets', 'mailto:', 'example.com/no']);
    case 'hostIs':
    case 'hostEndsWith':
      return r.pick(['', host, `www.${host}`, `.${host}`, 'example.com', 'EXAMPLE.COM', 'com', '127.0.0.1', 'localhost', 'café.example', 'xn--caf-dma.example', 'example.com:8080']);
    default:
      return probe ? r.pick(PROBE_PATTERNS) : r.pick(SHARED_PATTERNS);
  }
}

function destination(r) {
  const kind = r.pick(['space', 'space', 'space', 'browser', 'profile', 'miniWindow']);
  if (kind === 'space') return { destinationKind: kind, destinationValue: r.chance(0.15) ? DELETED_SPACE : r.pick(SPACES) };
  if (kind === 'browser') return { destinationKind: kind, destinationValue: r.pick(['chrome', 'brave', 'safari', 'edge']) };
  if (kind === 'profile') return { destinationKind: kind, destinationValue: r.pick(['chrome:Profile 1', 'brave:Default', 'edge:Profile 2']) };
  return { destinationKind: kind, destinationValue: null };
}

let ruleNumber = 0;
function rule(r, order, probe) {
  ruleNumber += 1;
  const matchType = r.pick(['contains', 'startsWith', 'hostIs', 'hostEndsWith', 'regex']);
  return {
    id: `bbbbbbbb-0000-4000-8000-${String(ruleNumber).padStart(12, '0')}`,
    order,
    enabled: r.chance(0.85),
    matchType,
    matchValue: matchValue(r, matchType, probe),
    sourceApp: r.pick(SOURCE_RULES),
    ...destination(r),
  };
}

function ruleSet(r, size, { probe = false, ties = false } = {}) {
  const orders = Array.from({ length: size }, (_, i) => (ties ? Math.floor(i / 2) : i * 10 + r.int(0, 5)));
  // Listed out of order, as the fixture does: products must sort by `order`.
  const rules = orders.map((order) => rule(r, order, probe));
  return rules.sort(() => r.next() - 0.5);
}

export function generate(seed = 20261205) {
  const r = random(seed);
  const table = JSON.parse(readFileSync(TABLE, 'utf8'));
  const sourceOf = (s) => (s == null ? null : { identifier: s, displayName: s });
  const suites = [
    {
      name: 'table',
      spaceIds: table.spaces.map((s) => s.id),
      fallback: table.fallback.kind,
      rules: table.rules,
      cases: table.cases.map((c) => ({ name: c.name, url: c.url, source: sourceOf(c.sourceApp), expect: c.expect })),
    },
    ...table.fallbackCases.map((c) => ({
      name: 'table',
      spaceIds: table.spaces.map((s) => s.id),
      fallback: c.fallback.kind,
      rules: table.rules,
      cases: [{ name: c.name, url: c.url, source: sourceOf(c.sourceApp), expect: c.expect }],
    })),
  ];
  // 200 random cases: 20 rule sets of 3 to 12 rules, 10 addresses each.
  for (let set = 0; set < 20; set++) {
    suites.push({
      name: 'random',
      spaceIds: SPACES,
      fallback: r.chance(0.5) ? 'miniWindow' : 'activeSpace',
      rules: ruleSet(r, r.int(3, 12)),
      cases: Array.from({ length: 10 }, (_, i) => ({ name: `random ${set}.${i}`, url: address(r), source: r.pick(SOURCES) })),
    });
  }
  // Probes: outside the contract.
  for (let set = 0; set < 4; set++) {
    suites.push({
      name: 'probes',
      spaceIds: SPACES,
      fallback: 'miniWindow',
      rules: set < 3 ? ruleSet(r, 8, { probe: true }) : ruleSet(r, 6, { ties: true }),
      cases: Array.from({ length: 10 }, (_, i) => ({ name: `probe ${set}.${i}`, url: address(r), source: r.pick(SOURCES) })),
    });
  }
  return { seed, suites };
}

/**
 * known-findings.json "host-form-idn-ipv6": Windows compares the ASCII (punycode) form of a host and an
 * IPv6 host without brackets, the Mac app and the extension the host as written. A disagreement is
 * put down to it only when Windows alone differs and the address or a host rule involves such a host.
 */
function hostFormCase(c, suite, got) {
  const odd = (text) => /[^\x00-\x7f]|xn--|\[/.test(text ?? '');
  const involved = odd(c.url) || suite.rules.some((r) => (r.matchType === 'hostIs' || r.matchType === 'hostEndsWith') && odd(r.matchValue));
  return involved && same(got.mac, got.extension) && !same(got.windows, got.mac);
}

const same = (a, b) => a && b && a.ruleId === b.ruleId && a.kind === b.kind && (a.value ?? null) === (b.value ?? null);

export function compare(input, outputs) {
  const report = { table: { cases: 0, wrong: [] }, random: { cases: 0, disagreements: [], known: [] }, probes: { cases: 0, disagreements: [] } };
  input.suites.forEach((suite, s) => {
    suite.cases.forEach((c, i) => {
      const got = Object.fromEntries(Object.entries(outputs).map(([product, out]) => [product, out.suites[s]?.results[i]]));
      const bucket = report[suite.name];
      bucket.cases += 1;
      const detail = () => ({ case: c.name, url: c.url, source: c.source, rules: suite.rules, fallback: suite.fallback, results: got });
      if (suite.name === 'table') {
        for (const [product, result] of Object.entries(got)) {
          if (!same(result, c.expect)) bucket.wrong.push({ product, case: c.name, url: c.url, expect: c.expect, got: result });
        }
      } else {
        const values = Object.values(got);
        if (values.every((v) => same(v, values[0]))) return;
        if (suite.name === 'random' && hostFormCase(c, suite, got)) bucket.known.push({ ...detail(), known: 'host-form-idn-ipv6' });
        else bucket.disagreements.push(detail());
      }
    });
  });
  return report;
}

if (process.argv[1] && import.meta.url === new URL(`file://${process.argv[1]}`).href) {
  const [command, ...rest] = process.argv.slice(2);
  if (command === 'generate') {
    writeFileSync(rest[0], JSON.stringify(generate(rest[1] ? Number(rest[1]) : undefined), null, 2));
  } else if (command === 'compare') {
    const [input, mac, ext, win, out] = rest;
    const read = (p) => JSON.parse(readFileSync(p, 'utf8'));
    const report = compare(read(input), { mac: read(mac), extension: read(ext), windows: read(win) });
    writeFileSync(out, JSON.stringify(report, null, 2));
    console.log(`routing: table ${report.table.cases} cases x 3 products, ${report.table.wrong.length} wrong; random ${report.random.cases} cases, ${report.random.disagreements.length} disagreements (${report.random.known.length} more known: host-form-idn-ipv6); probes ${report.probes.cases} cases, ${report.probes.disagreements.length} disagreements (information only)`);
    process.exitCode = report.table.wrong.length + report.random.disagreements.length > 0 ? 1 : 0;
  } else {
    console.error('usage: routing.mjs generate <out> [seed] | compare <in> <mac> <ext> <win> <report>');
    process.exitCode = 64;
  }
}
