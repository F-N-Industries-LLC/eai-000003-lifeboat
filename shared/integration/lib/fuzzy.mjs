// Fuzzy-search parity (build document F7 and X6, shared/schema/README.md "Fuzzy matching").
//
//   node fuzzy.mjs generate <out.json> [seed]
//   node fuzzy.mjs compare <in.json> <mac.json> <extension.json> <windows.json> <report.json>
//
// Products need not rank identically. What every product must do, checked here against a reference
// written from the README alone:
//   1. which candidates match exactly: every word of the query is a case-insensitive subsequence of
//      the title or of the address;
//   2. which match only by a forgiven typing mistake: a word of four or more letters that is not a
//      subsequence becomes, by one edit (a letter wrong, missing, extra, or two neighbours swapped),
//      a substring of the title or address at a word start; such a match ranks below every exact one;
//   3. the ordering rules, on pairs written for them: an in-order match above scattered letters, an
//      exact substring above a scattered subsequence, a word start above mid-word.
// A "word start" in the reference is the first character or one after a character that is not a
// letter or digit; the data avoids camelCase and letter-digit joins, where the README leaves room.
import { readFileSync, writeFileSync } from 'node:fs';
import { random } from './routing.mjs';

export const TARGETS = [
  { title: 'Q3 budget', url: 'https://docs.example.com/spreadsheets/q3' },
  { title: 'Quarterly budget review 3', url: 'https://docs.example.com/d/quarterly' },
  { title: 'Budget Q3 plan', url: 'https://plans.example.org/' },
  { title: 'Inbox', url: 'https://mail.example.com/inbox' },
  { title: 'Mail inbox – Example', url: 'https://mail.example.org/' },
  { title: 'Sprint board', url: 'https://tracker.example.com/board' },
  { title: 'Keyboard shortcuts', url: 'https://example.com/keys' },
  { title: 'Billboard top 100', url: 'https://charts.example.net/' },
  { title: 'Bo ar d game', url: 'https://games.example.net/' },
  { title: 'Recipes', url: 'https://recipes.example.net/' },
  { title: 'Release notes', url: 'https://example.org/releases' },
  { title: 'Calendar', url: 'https://calendar.example.com/week' },
  { title: 'Contract – Acme', url: 'https://acme.example.com/contract' },
  { title: 'Github pull requests', url: 'https://github.com/pulls' },
  { title: 'Documentation', url: 'https://docs.example.com/' },
  { title: 'Settings', url: 'https://example.com/settings' },
  { title: 'Rebudgeting notes', url: 'https://notes.example.com/' },
  { title: 'Inbx tool', url: 'https://example.com/tool' },
  { title: 'Café ☕ menu', url: 'https://www.example.net/caf%C3%A9' },
  { title: 'Straße und Weg', url: 'https://karte.example.de/' },
  { title: 'Weekly sync notes', url: 'https://notes.example.com/weekly-sync' },
  { title: 'Travel plans 2026', url: 'https://travel.example.org/2026' },
  { title: '', url: 'https://untitled.example.com/blank' },
  { title: 'Very long title about the quarterly planning meeting with the whole product and design team', url: 'https://wiki.example.com/meetings/q3-planning' },
];

export const QUERIES = [
  'q3 bud', 'board', 'inbox', 'budget', 'BUDGET', 'calnedar', 'recipse', 'contrcat', 'settigns', 'documantation', 'relese',
  'xyzzy', 'gthub', 'githbu', 'inbx', 'inbxo', 'ibnox', 'SPRINT Board', 'sprint baord', 'tracker', 'bxo', 'q3', 'notes',
  'weekly sync', 'sync weekly', 'café', 'cafe', 'straße', 'untitled', 'example', 'docs q3', 'plan', 'travle', 'travel 2026',
  'meetng', 'quarterly planning', 'acme contract', 'contract acme', 'b', 'zz',
];

/** Pairs written for the ordering rules: `better` must outrank `worse` for `query` in every product. */
export const ORDERINGS = [
  { query: 'q3 bud', better: 0, worse: 1, rule: 'in order above scattered letters' },
  { query: 'q3 bud', better: 0, worse: 2, rule: 'in order above words out of order' },
  { query: 'board', better: 5, worse: 6, rule: 'word start above mid-word' },
  { query: 'board', better: 5, worse: 7, rule: 'word start above mid-word' },
  { query: 'board', better: 6, worse: 8, rule: 'exact substring above scattered subsequence' },
  { query: 'board', better: 5, worse: 8, rule: 'exact substring above scattered subsequence' },
  { query: 'budget', better: 0, worse: 16, rule: 'word start above mid-word' },
  { query: 'inbox', better: 3, worse: 17, rule: 'an exact match above a forgiven mistake' },
  { query: 'inbox', better: 4, worse: 17, rule: 'an exact match above a forgiven mistake' },
  { query: 'weekly sync', better: 20, worse: 23, rule: 'in order above scattered letters' },
];

// ── reference ──────────────────────────────────────────────────────────

const isWordChar = (c) => /[\p{L}\p{N}]/u.test(c);
const lower = (s) => (s ?? '').toLowerCase();

function isSubsequence(word, text) {
  let from = 0;
  for (const ch of word) {
    const at = text.indexOf(ch, from);
    if (at < 0) return false;
    from = at + ch.length;
  }
  return true;
}

function wordStarts(text) {
  const out = [];
  const chars = [...text];
  for (let i = 0; i < chars.length; i++) if (isWordChar(chars[i]) && (i === 0 || !isWordChar(chars[i - 1]))) out.push(i);
  return { chars, starts: out };
}

/** Optimal string alignment distance, capped: true when a and b are at most one edit apart. */
function oneEdit(a, b) {
  if (Math.abs(a.length - b.length) > 1) return false;
  const d = Array.from({ length: a.length + 1 }, (_, i) => Array.from({ length: b.length + 1 }, (_, j) => (i === 0 ? j : j === 0 ? i : 0)));
  for (let i = 1; i <= a.length; i++) {
    for (let j = 1; j <= b.length; j++) {
      const cost = a[i - 1] === b[j - 1] ? 0 : 1;
      d[i][j] = Math.min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost);
      if (i > 1 && j > 1 && a[i - 1] === b[j - 2] && a[i - 2] === b[j - 1]) d[i][j] = Math.min(d[i][j], d[i - 2][j - 2] + 1);
    }
  }
  return d[a.length][b.length] <= 1;
}

function nearAtWordStart(word, text) {
  const w = [...word];
  const { chars, starts } = wordStarts(text);
  for (const s of starts) {
    for (const len of [w.length - 1, w.length, w.length + 1]) {
      if (len < 1 || s + len > chars.length) continue;
      if (oneEdit(w, chars.slice(s, s + len))) return true;
    }
  }
  return false;
}

/** 'exact', 'near' or null, by the README alone. */
export function reference(query, target) {
  const words = lower(query).split(/\s+/).filter(Boolean);
  if (words.length === 0) return 'exact';
  const title = lower(target.title);
  const url = lower(target.url);
  let near = false;
  for (const word of words) {
    if (isSubsequence(word, title) || isSubsequence(word, url)) continue;
    if ([...word].length >= 4 && (nearAtWordStart(word, title) || nearAtWordStart(word, url))) {
      near = true;
      continue;
    }
    return null;
  }
  return near ? 'near' : 'exact';
}

// ── generated queries ──────────────────────────────────────────────────

function mutate(r, word) {
  const chars = [...word];
  const i = r.int(0, Math.max(0, chars.length - 1));
  switch (r.int(0, 4)) {
    case 0: // a letter wrong
      chars[i] = r.pick([...'abcdefghijklmnopqrstuvwxyz']);
      break;
    case 1: // a letter missing
      chars.splice(i, 1);
      break;
    case 2: // a letter extra
      chars.splice(i, 0, r.pick([...'abcdefghijklmnopqrstuvwxyz']));
      break;
    case 3: // two neighbours swapped
      if (i + 1 < chars.length) [chars[i], chars[i + 1]] = [chars[i + 1], chars[i]];
      break;
    default: // scattered letters of the word
      return chars.filter(() => r.chance(0.6)).join('') || chars[0];
  }
  return chars.join('');
}

export function generate(seed = 20261205) {
  const r = random(seed);
  const queries = [...QUERIES];
  for (let n = 0; n < 100; n++) {
    const target = r.pick(TARGETS.filter((t) => t.title));
    const words = target.title.split(/\s+/).filter((w) => w.length >= 2);
    const count = r.int(1, Math.min(2, words.length));
    const picked = Array.from({ length: count }, () => r.pick(words));
    queries.push(picked.map((w) => (r.chance(0.7) ? mutate(r, w) : w)).map((w) => (r.chance(0.2) ? w.toUpperCase() : w)).join(' '));
  }
  return { seed, queries, targets: TARGETS, orderings: ORDERINGS };
}

export function compare(input, outputs) {
  const report = { queries: input.queries.length, targets: input.targets.length, matchSet: [], nearSet: [], ordering: [], disagreements: [] };
  input.queries.forEach((query, q) => {
    input.targets.forEach((target, t) => {
      const want = reference(query, target);
      const got = {};
      for (const [product, out] of Object.entries(outputs)) {
        const score = out.results[q]?.scores[t] ?? null;
        got[product] = score === null ? null : score.near ? 'near' : 'exact';
      }
      for (const [product, verdict] of Object.entries(got)) {
        if (verdict === want) continue;
        const entry = { product, query, title: target.title, url: target.url, reference: want, got: verdict };
        if (want === 'exact' || verdict === 'exact') report.matchSet.push(entry);
        else report.nearSet.push(entry);
      }
      const verdicts = Object.values(got);
      if (!verdicts.every((v) => v === verdicts[0])) report.disagreements.push({ query, title: target.title, url: target.url, reference: want, got });
    });
  });
  for (const pair of input.orderings) {
    const q = input.queries.indexOf(pair.query);
    for (const [product, out] of Object.entries(outputs)) {
      const better = out.results[q]?.scores[pair.better];
      const worse = out.results[q]?.scores[pair.worse];
      const rank = (s) => (s ? (s.near ? 0 : 1) : -1);
      const ok = better && (!worse || rank(better) > rank(worse) || (rank(better) === rank(worse) && better.score > worse.score));
      if (!ok) report.ordering.push({ product, query: pair.query, better: input.targets[pair.better].title, worse: input.targets[pair.worse].title, rule: pair.rule, scores: { better, worse } });
    }
  }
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
    console.log(`fuzzy: ${report.queries} queries x ${report.targets} candidates x 3 products: ${report.matchSet.length} exact-match verdicts off the README, ${report.nearSet.length} typo verdicts off the README, ${report.ordering.length} ordering rules broken, ${report.disagreements.length} candidate verdicts where products disagree`);
    process.exitCode = report.matchSet.length + report.nearSet.length + report.ordering.length > 0 ? 1 : 0;
  } else {
    console.error('usage: fuzzy.mjs generate <out> [seed] | compare <in> <mac> <ext> <win> <report>');
    process.exitCode = 64;
  }
}
