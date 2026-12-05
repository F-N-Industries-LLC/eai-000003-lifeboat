/**
 * The extension side of the cross-product integration run (shared/integration/run.sh).
 *
 * Routing and fuzzy matching go through the extension's pure core (src/core/routing.ts and
 * src/core/fuzzy.ts). Backups go through the real service worker running on the extension's own fake
 * browser and fake IndexedDB (tests/helpers/worker.ts): the same `backup.apply` and `backup.export`
 * requests the side panel sends, and a rich document made with the same requests a user's clicks
 * send. Nothing here decides anything the extension decides.
 *
 * Tasks come from the file named by LIFEBOAT_EXT_TASKS: [{"cmd": "route"|"fuzzy"|"backup-build"|
 * "backup-roundtrip", "in"?: path, "out": path}].
 */
import { readFileSync, writeFileSync } from 'node:fs';
import { expect, it } from 'vitest';
import { fuzzyMatch } from '../../../extension/src/core/fuzzy';
import type { Rule } from '../../../extension/src/core/model';
import { route } from '../../../extension/src/core/routing';
import { boot } from '../../../extension/tests/helpers/worker';

interface Task {
  cmd: 'route' | 'fuzzy' | 'backup-build' | 'backup-roundtrip';
  in?: string;
  out: string;
}

const readJson = <T>(path: string): T => JSON.parse(readFileSync(path, 'utf8')) as T;
const writeJson = (path: string, value: unknown): void => writeFileSync(path, `${JSON.stringify(value, null, 2)}\n`);

interface RouteSuite {
  spaceIds: string[];
  fallback: 'miniWindow' | 'activeSpace';
  rules: Rule[];
  cases: { url: string; source: { identifier?: string | null; displayName?: string | null } | null }[];
}

function runRoute(task: Task): void {
  const { suites } = readJson<{ suites: RouteSuite[] }>(task.in as string);
  const out = suites.map((suite) => ({
    results: suite.cases.map((c) => {
      const result = route({
        url: c.url,
        sourceApp: c.source ? { identifier: c.source.identifier ?? null, name: c.source.displayName ?? null } : null,
        rules: suite.rules,
        spaceIds: suite.spaceIds,
        fallback: { kind: suite.fallback },
      });
      return { ruleId: result.ruleId, kind: result.kind, value: result.value };
    }),
  }));
  writeJson(task.out, { product: 'extension', suites: out });
}

function runFuzzy(task: Task): void {
  const { queries, targets } = readJson<{ queries: string[]; targets: { title: string; url: string }[] }>(task.in as string);
  const results = queries.map((query) => ({
    query,
    scores: targets.map((target) => {
      const match = fuzzyMatch(query, { title: target.title, url: target.url }, true);
      return match ? { score: match.score, near: match.near } : null;
    }),
  }));
  writeJson(task.out, { product: 'extension', results });
}

/** The rich document, made with the requests the side panel sends for a user's clicks. */
async function runBuild(task: Task): Promise<void> {
  const worker = await boot();
  const personal = (await worker.doc()).spaces[0];
  const work = await worker.ask('space.create', { name: 'Work', color: '#3B82F6', icon: '💼', archivePeriod: '7d' });
  const home = await worker.ask('space.create', { name: 'Home', color: '#22C55E', icon: 'symbol:house', archivePeriod: 'never' });
  const side = await worker.ask('space.create', { name: 'Side Project · Ünïcode', color: '#F97316', archivePeriod: '24h' });
  await worker.ask('space.update', { id: side.id, patch: { archivePeriod: '30d' } });

  await worker.ask('item.create', { kind: 'favorite', spaceId: null, title: 'Mail', url: 'https://mail.example.com/' });
  const calendar = await worker.ask('item.create', { kind: 'favorite', spaceId: null, title: 'Calendar', url: 'https://calendar.example.com/week' });
  await worker.ask('item.rename', { id: calendar.id, name: 'Cal' });

  const clients = await worker.ask('item.create', { kind: 'folder', spaceId: work.id, title: 'Clients' });
  const acme = await worker.ask('item.create', { kind: 'folder', spaceId: work.id, parentId: clients.id, title: 'Acme' });
  const contracts = await worker.ask('item.create', { kind: 'folder', spaceId: work.id, parentId: acme.id, title: 'Contracts' });
  await worker.ask('item.create', { kind: 'pin', spaceId: work.id, parentId: contracts.id, title: 'Contract', url: 'https://acme.example.com/contract?id=7#signed' });
  await worker.ask('item.create', { kind: 'pin', spaceId: work.id, parentId: acme.id, title: 'Brief', url: 'https://acme.example.com/brief' });
  const budget = await worker.ask('item.create', { kind: 'pin', spaceId: work.id, title: 'Q3 budget', url: 'https://docs.example.com/spreadsheets/q3' });
  await worker.ask('item.update', { id: budget.id, patch: { icon: '📊' } });
  const board = await worker.ask('item.create', { kind: 'pin', spaceId: work.id, title: 'Board', url: 'https://tracker.example.com/board', index: 0 });
  await worker.ask('item.rename', { id: board.id, name: 'Sprint board' });
  await worker.ask('item.update', { id: clients.id, patch: { collapsed: true } });
  await worker.ask('item.create', { kind: 'pin', spaceId: home.id, title: 'Café ☕ – Ünïcode “quotes”', url: 'https://www.example.net/path/?q=caf%C3%A9&b=%20#frag' });
  const doomed = await worker.ask('item.create', { kind: 'pin', spaceId: home.id, title: 'Old page', url: 'https://old.example.org/' });
  await worker.ask('item.delete', { id: doomed.id });
  await worker.ask('item.create', { kind: 'pin', spaceId: side.id, title: 'Side', url: 'https://side.example.org/' });

  await worker.ask('rule.create', { matchType: 'hostIs', matchValue: 'https://www.Zoom.us/j', destinationKind: 'space', destinationValue: work.id });
  await worker.ask('rule.create', { matchType: 'contains', matchValue: 'github.com/acme', destinationKind: 'space', destinationValue: work.id });
  await worker.ask('rule.create', { matchType: 'startsWith', matchValue: 'docs.example.com/spreadsheets', destinationKind: 'space', destinationValue: home.id });
  await worker.ask('rule.create', { matchType: 'hostEndsWith', matchValue: '*.atlassian.net', destinationKind: 'space', destinationValue: side.id });
  await worker.ask('rule.create', { matchType: 'regex', matchValue: String.raw`^https://([a-z0-9-]+\.)?example\.(com|org)/tickets/\d+`, destinationKind: 'miniWindow', destinationValue: null });
  const off = await worker.ask('rule.create', { matchType: 'hostIs', matchValue: 'news.example.com', destinationKind: 'space', destinationValue: home.id });
  await worker.ask('rule.update', { id: off.id, patch: { enabled: false } });
  await worker.ask('routing.setFallback', { kind: 'activeSpace' });

  await worker.ask('settings.set', {
    patch: { appearance: 'dark', sidebarMode: 'dockedLeft', compactSidebar: true, searchEngine: 'https://duckduckgo.com/?q=%s', archiveRetentionDays: null, miniWindowIdleHours: 3, shortcuts: { 'commandBar.open': 'Ctrl+Alt+K' } },
  });
  await worker.ask('settings.setModule', { id: 'boosts', on: false });

  // Boosts, a split pair, archive entries and properties of a later version, written the way an
  // import or another extension page writes them: straight into storage.
  const now = Date.now();
  const iso = (ms: number): string => new Date(ms).toISOString().replace(/\.\d+Z$/, 'Z');
  await worker.edit((doc) => {
    const id = (): string => crypto.randomUUID();
    doc.boosts.push(
      { id: id(), site: 'example.com', enabled: true, tint: '#112233', colorScheme: 'dark', font: 'Georgia', textSize: 110, hiddenElements: ['.cookie-banner', '#promo'], css: 'body { margin: 0 }', javascript: "console.log('boost')", javascriptEnabled: false, updatedAt: iso(now) },
      { id: id(), site: 'news.example.org', enabled: false, updatedAt: iso(now) },
    );
    doc.items.push({ id: id(), spaceId: home.id, parentId: null, kind: 'splitPair', title: 'Left', url: 'https://a.example.org/', secondUrl: 'https://b.example.org/', secondTitle: 'Right', peekDisabled: true, order: 5000, updatedAt: iso(now) });
    (doc as unknown as Record<string, unknown>).xIntegration = { nested: [1, 'two', null], flag: true };
    (doc.spaces.find((s) => s.id === work.id) as unknown as Record<string, unknown>).xColorName = 'ocean';
    (doc.items.find((i) => i.id === budget.id) as unknown as Record<string, unknown>).xNote = 'item extra';
    (doc.rules[0] as unknown as Record<string, unknown>).xNote = 'rule extra';
    (doc.routingFallback as unknown as Record<string, unknown>).xNote = 'fallback extra';
    (doc.settings as unknown as Record<string, unknown>).xFutureSetting = { on: true };
  });
  const { addArchiveEntries } = await import('../../../extension/src/storage/archive-db');
  await addArchiveEntries([
    { id: crypto.randomUUID(), title: 'Auto archived', url: 'https://a.example.com/1', spaceId: work.id, spaceName: 'Work', browser: 'chrome', closedAt: iso(now - 500_000), reason: 'auto' },
    { id: crypto.randomUUID(), title: 'Closed by hand', url: 'https://a.example.com/2', spaceId: home.id, spaceName: 'Home', browser: 'chrome', closedAt: iso(now - 400_000), reason: 'manual' },
    { id: crypto.randomUUID(), title: 'Cleared', url: 'https://a.example.com/3', spaceId: personal?.id ?? null, spaceName: personal?.name ?? null, browser: 'chrome', closedAt: iso(now - 300_000), reason: 'clear' },
    { id: crypto.randomUUID(), title: 'Space went', url: 'https://a.example.com/4', spaceId: null, spaceName: 'Gone', browser: 'chrome', closedAt: iso(now - 200_000), reason: 'spaceDeleted' },
    { id: crypto.randomUUID(), title: 'Mini window', url: 'https://a.example.com/5', spaceId: null, spaceName: null, browser: null, closedAt: iso(now - 100_000), reason: 'miniWindow' },
  ]);
  const { text } = await worker.ask('backup.export', { includeArchive: true });
  writeFileSync(task.out, text);
}

/** A fresh install imports the file with Replace through the side panel's request, then exports it. */
async function runRoundTrip(task: Task): Promise<void> {
  const worker = await boot();
  const text = readFileSync(task.in as string, 'utf8');
  const preview = await worker.ask('backup.preview', { text, mode: 'replace' });
  expect(preview).toBeTruthy();
  await worker.ask('backup.apply', { text, mode: 'replace' });
  const exported = await worker.ask('backup.export', { includeArchive: true });
  writeFileSync(task.out, exported.text);
}

it('runs the integration tasks', async () => {
  const file = process.env.LIFEBOAT_EXT_TASKS;
  if (!file) throw new Error('Set LIFEBOAT_EXT_TASKS to a task list.');
  for (const task of readJson<Task[]>(file)) {
    if (task.cmd === 'route') runRoute(task);
    else if (task.cmd === 'fuzzy') runFuzzy(task);
    else if (task.cmd === 'backup-build') await runBuild(task);
    else if (task.cmd === 'backup-roundtrip') await runRoundTrip(task);
    else throw new Error(`Unknown task ${String((task as Task).cmd)}`);
  }
}, 120_000);
