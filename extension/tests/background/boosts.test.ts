/**
 * Boosts (E4) in the service worker: what reaches the browser when a Boost is
 * made, changed, paused, imported or deleted.
 */
import { describe, expect, it, vi } from 'vitest';
import type { BoostsDevice, CompiledBoost } from '../../src/background/boosts';
import { exportBoostFile } from '../../src/core/boosts';
import type { Boost } from '../../src/core/model';
import { boostKey, KEYS } from '../../src/storage/keys';
import { siteOf } from '../../src/core/url';
import { fromTab } from '../helpers/messages';
import { boot } from '../helpers/worker';

type Worker = Awaited<ReturnType<typeof boot>>;

async function setUp(options: Parameters<typeof boot>[0] = {}) {
  const worker = await boot({ windows: [['https://news.example.com/story', 'https://other.example.org/']], ...options });
  const windowId = [...worker.fake.windows.keys()][0] as number;
  const [news, other] = worker.fake.tabsIn(windowId).map((tab) => tab.id) as [number, number];
  return { worker, windowId, news, other };
}

/** What the page script of a tab of that site is given when it asks the worker (or, with no such tab open, what it would be given). */
const compiled = async (worker: Worker, site: string): Promise<CompiledBoost | undefined> => {
  const tab = [...worker.fake.tabs.values()].find((candidate) => siteOf(candidate.url) === site);
  const answer = tab ? await fromTab(worker.fake, tab.id, 'boosts.compiled', {}) : await (await import('../../src/background/boosts')).compiledBoostFor(site);
  return answer ?? undefined;
};
const device = async (worker: Worker): Promise<BoostsDevice> => (await worker.fake.local.get(KEYS.boosts))[KEYS.boosts] as BoostsDevice;
/** What the sidebar does in the click that creates a site's first Boost. */
const allow = (worker: Worker, site: string): void => worker.fake.userGrants('scripting', `*://${site}/*`, `*://www.${site}/*`);

describe('creating and editing a Boost', () => {
  it('is not held up by a tab of the site that the browser froze in the background (Edge 158’s sleeping tabs), and the next edit goes through too', async () => {
    const { worker, news } = await setUp();
    allow(worker, 'news.example.com');
    worker.fake.frozen.add(news);
    const first = await worker.ask('boosts.save', { site: 'news.example.com', patch: { tint: '#112233' } });
    expect(first.tint).toBe('#112233');
    const second = await worker.ask('boosts.save', { site: 'news.example.com', patch: { tint: '#445566' } });
    expect(second.tint).toBe('#445566');
    expect(worker.fake.registered.get('lifeboat.boost')?.matches).toEqual(['*://news.example.com/*', '*://www.news.example.com/*']);
  }, 15_000);

  it('compiles the Boost for the page and registers the page script for that site only, at document start (requirements 2 and 7)', async () => {
    const { worker } = await setUp();
    allow(worker, 'news.example.com');
    const boost = await worker.ask('boosts.save', { site: 'https://www.News.Example.com/story', patch: { tint: '#3b82f6', css: 'h1 { color: teal }' } });
    expect(boost).toMatchObject({ site: 'news.example.com', enabled: true, tint: '#3B82F6' });

    const page = await compiled(worker, 'news.example.com');
    expect(page?.css).toContain('background: #3B82F6');
    expect(page?.css.trim().endsWith('h1 { color: teal }')).toBe(true);
    expect(worker.fake.registered.get('lifeboat.boost')).toMatchObject({
      js: ['content/boost.js'],
      runAt: 'document_start',
      matches: ['*://news.example.com/*', '*://www.news.example.com/*'],
    });
    // No access was taken to any other site.
    expect([...worker.fake.granted].filter((p) => p.includes('://')).sort()).toEqual(['*://news.example.com/*', '*://www.news.example.com/*']);
  });

  it('a Boost for a site Lifeboat has no access to is saved, and its script is not registered until access is given', async () => {
    const { worker } = await setUp();
    await worker.ask('boosts.save', { site: 'news.example.com', patch: { textSize: 130 } });
    expect((await worker.doc()).boosts).toHaveLength(1);
    expect(worker.fake.registered.has('lifeboat.boost')).toBe(false);
    allow(worker, 'news.example.com');
    await worker.settle();
    expect(worker.fake.registered.get('lifeboat.boost')).toMatchObject({ matches: ['*://news.example.com/*', '*://www.news.example.com/*'] });
  });

  it('an edit reaches the page at once, and switching the Boost off takes everything away (requirement 1)', async () => {
    const { worker } = await setUp();
    allow(worker, 'news.example.com');
    await worker.ask('boosts.save', { site: 'news.example.com', patch: { font: 'serif' } });
    expect((await compiled(worker, 'news.example.com'))?.css).toContain('Georgia');
    await worker.ask('boosts.save', { site: 'news.example.com', patch: { font: 'mono', colorScheme: 'dark' } });
    const page = await compiled(worker, 'news.example.com');
    expect(page).toMatchObject({ scheme: 'dark', invert: false });
    expect(page?.css).toContain('ui-monospace');

    await worker.ask('boosts.save', { site: 'news.example.com', patch: { enabled: false } });
    expect(await compiled(worker, 'news.example.com')).toBeUndefined();
    expect(worker.fake.registered.has('lifeboat.boost')).toBe(false);
    expect((await worker.doc()).boosts[0]).toMatchObject({ enabled: false, font: 'mono' });
    await worker.ask('boosts.save', { site: 'news.example.com', patch: { enabled: true } });
    expect((await compiled(worker, 'news.example.com'))?.css).toContain('ui-monospace');
  });

  it('two sites have two Boosts, and deleting one leaves the other', async () => {
    const { worker } = await setUp();
    allow(worker, 'news.example.com');
    allow(worker, 'other.example.org');
    const first = await worker.ask('boosts.save', { site: 'news.example.com', patch: { tint: '#112233' } });
    await worker.ask('boosts.save', { site: 'other.example.org', patch: { tint: '#445566' } });
    expect((worker.fake.registered.get('lifeboat.boost')?.matches as string[]).sort()).toEqual(['*://news.example.com/*', '*://other.example.org/*', '*://www.news.example.com/*', '*://www.other.example.org/*']);
    await worker.ask('boosts.delete', { id: first.id });
    expect(await compiled(worker, 'news.example.com')).toBeUndefined();
    expect((await compiled(worker, 'other.example.org'))?.css).toContain('#445566');
    expect(worker.fake.registered.get('lifeboat.boost')?.matches).toEqual(['*://other.example.org/*', '*://www.other.example.org/*']);
    expect((await worker.doc()).tombstones.map((t) => t.id)).toContain(first.id);
  });

  it('a tab of the site that was open before its Boost existed gets the page script at once, and only that tab', async () => {
    const { worker, news, other } = await setUp();
    allow(worker, 'news.example.com');
    await worker.ask('boosts.save', { site: 'news.example.com', patch: { tint: '#112233' } });
    // Peek puts its own script into the same tabs when access arrives; this is about the Boost's.
    const injections = (): [number, string[] | undefined][] => worker.fake.injected.filter((entry) => entry.files?.includes('content/boost.js')).map((entry) => [entry.tabId, entry.files]);
    expect(injections()).toEqual([[news, ['content/boost.js']]]);
    // A later edit changes what the script reads from storage; nothing is injected again.
    await worker.ask('boosts.save', { site: 'news.example.com', patch: { tint: '#445566' } });
    expect(injections()).toHaveLength(1);
    // Access given after the Boost was saved: its open tab gets the script then.
    await worker.ask('boosts.save', { site: 'other.example.org', patch: { textSize: 120 } });
    expect(injections()).toHaveLength(1);
    allow(worker, 'other.example.org');
    await worker.settle();
    expect(injections()).toEqual([
      [news, ['content/boost.js']],
      [other, ['content/boost.js']],
    ]);
  });

  it('deleting a Boost can be undone for 10 seconds (constitution 8)', async () => {
    const { worker } = await setUp();
    allow(worker, 'news.example.com');
    const boost = await worker.ask('boosts.save', { site: 'news.example.com', patch: { tint: '#112233', hiddenElements: ['#ad'], css: 'h1 { color: teal }' } });
    const undo = await worker.ask('boosts.delete', { id: boost.id });
    expect(undo?.label).toBe('Deleted the Boost for news.example.com');
    expect((await worker.doc()).boosts).toEqual([]);
    expect(await compiled(worker, 'news.example.com')).toBeUndefined();

    expect(await worker.ask('undo.run', { id: undo!.id })).toBe(true);
    const doc = await worker.doc();
    expect(doc.boosts).toHaveLength(1);
    expect(doc.boosts[0]).toMatchObject({ id: boost.id, site: 'news.example.com', tint: '#112233', hiddenElements: ['#ad'], css: 'h1 { color: teal }' });
    expect(doc.tombstones.map((t) => t.id)).not.toContain(boost.id);
    expect((await compiled(worker, 'news.example.com'))?.css).toContain('#ad { display: none !important; }');
    // A second Undo of the same thing does nothing.
    expect(await worker.ask('undo.run', { id: undo!.id })).toBe(false);
    expect(await worker.ask('boosts.delete', { id: 'no-such-boost' })).toBeNull();
  });

  it('remembers that a page has to be inverted, so the next visit starts in the right colours', async () => {
    const { worker, news } = await setUp();
    allow(worker, 'news.example.com');
    await worker.ask('boosts.save', { site: 'news.example.com', patch: { colorScheme: 'dark' } });
    expect(await compiled(worker, 'news.example.com')).toMatchObject({ invert: false });
    await fromTab(worker.fake, news, 'boosts.measured', { invert: true });
    await worker.settle();
    const page = await compiled(worker, 'news.example.com');
    expect(page?.invert).toBe(true);
    expect(page?.css).toContain('invert(1)');
    expect((await device(worker)).invert).toEqual({ 'news.example.com': true });
    await fromTab(worker.fake, news, 'boosts.measured', { invert: false });
    await worker.settle();
    expect((await compiled(worker, 'news.example.com'))?.invert).toBe(false);
  });
});

describe('Zap', () => {
  it('hides the clicked element now and on later visits, and can be undone (requirement 3)', async () => {
    const { worker, news } = await setUp();
    allow(worker, 'news.example.com');
    await worker.ask('boosts.save', { site: 'news.example.com', patch: {} });
    await worker.ask('boosts.startZap', { tabId: news });
    // The Boost's own page script goes in too, for a tab that was open before the Boost existed.
    expect(worker.fake.injected.at(-1)).toMatchObject({ tabId: news, files: ['content/boost.js', 'content/zap.js'] });

    await fromTab(worker.fake, news, 'boosts.zap', { selector: 'aside[data-testid="cookie-banner"]' });
    await fromTab(worker.fake, news, 'boosts.zap', { selector: '#newsletter' });
    await worker.settle();
    expect((await worker.doc()).boosts[0]?.hiddenElements).toEqual(['aside[data-testid="cookie-banner"]', '#newsletter']);
    expect((await compiled(worker, 'news.example.com'))?.css).toContain('aside[data-testid="cookie-banner"] { display: none !important; }');

    // A later visit, after the worker has been stopped: the compiled Boost is still there for the page to read.
    await worker.restartWorker();
    expect((await compiled(worker, 'news.example.com'))?.css).toContain('#newsletter { display: none !important; }');

    await fromTab(worker.fake, news, 'boosts.unzap', { selector: '#newsletter' });
    await worker.settle();
    expect((await worker.doc()).boosts[0]?.hiddenElements).toEqual(['aside[data-testid="cookie-banner"]']);
    expect((await compiled(worker, 'news.example.com'))?.css).not.toContain('#newsletter');
  });

  it('“Restore zapped elements” shows everything hidden on the current tab’s site again, and Undo hides it again', async () => {
    const { worker, news, other } = await setUp();
    allow(worker, 'news.example.com');
    await worker.ask('boosts.save', { site: 'news.example.com', patch: { tint: '#112233', hiddenElements: ['#ad', '.promo'] } });
    await worker.ask('command.run', { id: 'boosts.restore', tabId: news });
    expect((await worker.doc()).boosts[0]).toMatchObject({ hiddenElements: [], tint: '#112233' });
    expect((await compiled(worker, 'news.example.com'))?.css).not.toContain('#ad');

    const [undo] = (await worker.fake.local.get(KEYS.undo))[KEYS.undo] as { id: string; label: string }[];
    expect(undo?.label).toBe('Showing 2 hidden elements on news.example.com again');
    await worker.ask('command.run', { id: 'edit.undo' });
    expect((await worker.doc()).boosts[0]?.hiddenElements).toEqual(['#ad', '.promo']);
    expect((await compiled(worker, 'news.example.com'))?.css).toContain('.promo { display: none !important; }');

    // The editor's "Show all again" does the same, by site; a site with nothing hidden is left alone.
    expect((await worker.ask('boosts.restoreZaps', { site: 'news.example.com' }))?.label).toContain('2 hidden elements');
    expect(await worker.ask('boosts.restoreZaps', { site: 'news.example.com' })).toBeNull();
    await worker.ask('command.run', { id: 'boosts.restore', tabId: other });
    expect((await worker.doc()).boosts).toHaveLength(1);
  });

  it('refuses a selector that could break out of its rule, and a site without access', async () => {
    const { worker, news, other } = await setUp();
    allow(worker, 'news.example.com');
    await expect(fromTab(worker.fake, news, 'boosts.zap', { selector: 'a } html { display: none' })).rejects.toThrow(/badSelector/);
    expect((await worker.doc()).boosts).toEqual([]);
    await expect(worker.ask('boosts.startZap', { tabId: other })).rejects.toThrow(/needs access to this site/);
  });
});

describe('all Boosts off', () => {
  it('one command switches every Boost off and another brings them back, with nothing deleted (requirement 5)', async () => {
    const { worker } = await setUp();
    allow(worker, 'news.example.com');
    allow(worker, 'other.example.org');
    await worker.ask('boosts.save', { site: 'news.example.com', patch: { tint: '#112233' } });
    await worker.ask('boosts.save', { site: 'other.example.org', patch: { tint: '#445566' } });

    await worker.ask('command.run', { id: 'boosts.disableAll' });
    expect((await device(worker)).paused).toBe(true);
    expect(await compiled(worker, 'news.example.com')).toBeUndefined();
    expect(await compiled(worker, 'other.example.org')).toBeUndefined();
    expect(worker.fake.registered.has('lifeboat.boost')).toBe(false);
    expect((await worker.doc()).boosts.map((b) => b.enabled)).toEqual([true, true]);
    expect((await worker.ask('boosts.status', {})).paused).toBe(true);

    await worker.ask('command.run', { id: 'boosts.enableAll' });
    expect((await compiled(worker, 'news.example.com'))?.css).toContain('#112233');
    expect(worker.fake.registered.has('lifeboat.boost')).toBe(true);
  });

  it('switching the Boosts module off does the same, and leaves the other features alone', async () => {
    const { worker } = await setUp();
    allow(worker, 'news.example.com');
    await worker.ask('boosts.save', { site: 'news.example.com', patch: { tint: '#112233' } });
    await worker.ask('settings.setModule', { id: 'boosts', on: false });
    expect(await compiled(worker, 'news.example.com')).toBeUndefined();
    expect(worker.fake.registered.has('lifeboat.boost')).toBe(false);
    await expect(worker.ask('command.run', { id: 'boosts.disableAll' })).rejects.toThrow(/switched off/);
    await worker.ask('command.run', { id: 'tab.pin' });
    expect((await worker.doc()).items).toHaveLength(1);
    await worker.ask('settings.setModule', { id: 'boosts', on: true });
    expect((await compiled(worker, 'news.example.com'))?.css).toContain('#112233');
  });
});

describe('a Boost’s JavaScript', () => {
  it('is registered only once the permission is held and the browser’s own switch is on', async () => {
    const { worker } = await setUp();
    allow(worker, 'news.example.com');
    expect((await worker.ask('boosts.status', {})).userScripts).toBe('needsPermission');
    const boost = await worker.ask('boosts.save', { site: 'news.example.com', patch: { javascript: 'document.title = "boosted"', javascriptEnabled: true } });
    expect(worker.fake.userScripts.size).toBe(0);

    worker.fake.userGrants('userScripts');
    await worker.settle();
    expect((await worker.ask('boosts.status', {})).userScripts).toBe('needsToggle');
    expect(worker.fake.userScripts.size).toBe(0);

    worker.fake.userScriptsAllowed = true;
    expect((await worker.ask('boosts.status', {})).userScripts).toBe('ready');
    await worker.ask('boosts.sync', {});
    expect([...worker.fake.userScripts.values()]).toEqual([
      { id: `lifeboat-boost-${boost.id}`, matches: ['*://news.example.com/*', '*://www.news.example.com/*'], js: [{ code: 'document.title = "boosted"' }], runAt: 'document_idle', world: 'USER_SCRIPT' },
    ]);

    // Edited code replaces the registered code; switching it off, or all Boosts off, removes it.
    await worker.ask('boosts.save', { site: 'news.example.com', patch: { javascript: 'document.title = "again"' } });
    expect([...worker.fake.userScripts.values()][0]).toMatchObject({ js: [{ code: 'document.title = "again"' }] });
    await worker.ask('boosts.setPaused', { paused: true });
    expect(worker.fake.userScripts.size).toBe(0);
    await worker.ask('boosts.setPaused', { paused: false });
    expect(worker.fake.userScripts.size).toBe(1);
    await worker.ask('boosts.save', { site: 'news.example.com', patch: { javascriptEnabled: false } });
    expect(worker.fake.userScripts.size).toBe(0);
  });

  it('waits for the browser’s own switch where the browser lets its scripts be read with the switch off (Vivaldi 8.3)', async () => {
    const { worker } = await setUp();
    allow(worker, 'news.example.com');
    worker.fake.userScriptsReadableWhenOff = true;
    worker.fake.userGrants('userScripts');
    await worker.settle();
    expect((await worker.ask('boosts.status', {})).userScripts).toBe('needsToggle');
    // Saving still works; the code waits, unregistered.
    const boost = await worker.ask('boosts.save', { site: 'news.example.com', patch: { tint: '#112233', javascript: 'document.title = "boosted"', javascriptEnabled: true } });
    expect(boost.tint).toBe('#112233');
    expect(worker.fake.userScripts.size).toBe(0);

    worker.fake.userScriptsAllowed = true;
    expect((await worker.ask('boosts.status', {})).userScripts).toBe('ready');
  });

  it('never runs in a browser without user scripts, and says so', async () => {
    const worker = await boot({ target: 'safari', without: ['tabGroups', 'sidePanel'], windows: [['https://news.example.com/story']] });
    worker.fake.userGrants('scripting', '*://news.example.com/*', '*://www.news.example.com/*');
    await worker.ask('boosts.save', { site: 'news.example.com', patch: { tint: '#112233', javascript: 'x()', javascriptEnabled: true } });
    expect((await worker.ask('boosts.status', {})).userScripts).toBe('unsupported');
    expect(worker.fake.userScripts.size).toBe(0);
    // Colours still work there.
    expect((await compiled(worker, 'news.example.com'))?.css).toContain('#112233');
    expect(worker.fake.registered.has('lifeboat.boost')).toBe(true);
  });
});

describe('export and import', () => {
  it('exports a Boost as a file, and an imported Boost’s JavaScript arrives switched off (requirement 6)', async () => {
    const { worker } = await setUp();
    allow(worker, 'news.example.com');
    worker.fake.userGrants('userScripts');
    worker.fake.userScriptsAllowed = true;
    const boost = await worker.ask('boosts.save', { site: 'news.example.com', patch: { tint: '#112233', javascript: 'run()', javascriptEnabled: true } });
    const file = await worker.ask('boosts.export', { id: boost.id });
    expect(file.name).toBe('news.example.com.lifeboat-boost.json');
    expect(JSON.parse(file.text).boost).toMatchObject({ site: 'news.example.com', javascript: 'run()', javascriptEnabled: true });

    await worker.ask('boosts.delete', { id: boost.id });
    const result = await worker.ask('boosts.import', { text: file.text });
    expect(result).toMatchObject({ replaced: false, javascriptOff: true });
    expect(result.boost).toMatchObject({ site: 'news.example.com', tint: '#112233', javascript: 'run()', javascriptEnabled: false });
    expect(worker.fake.userScripts.size).toBe(0);
    expect((await compiled(worker, 'news.example.com'))?.css).toContain('#112233');
  });

  it('refuses a file that is not a Boost and changes nothing', async () => {
    const { worker } = await setUp();
    await expect(worker.ask('boosts.import', { text: '{"format":"something-else"}' })).rejects.toThrow('This file is not a Lifeboat Boost.');
    expect((await worker.doc()).boosts).toEqual([]);
  });

  it('a Boost from someone else, for a site with no access yet, waits for access', async () => {
    const { worker } = await setUp();
    const foreign: Boost = { id: 'x', site: 'shop.example.net', enabled: true, css: 'body { background: beige }' };
    await worker.ask('boosts.import', { text: exportBoostFile(foreign, Date.now()) });
    expect((await worker.doc()).boosts.map((b) => b.site)).toEqual(['shop.example.net']);
    expect(worker.fake.registered.has('lifeboat.boost')).toBe(false);
    expect([...worker.fake.granted]).toEqual([]);
  });

  it('Boosts are in the backup file and come back from it with JavaScript off (requirement 8)', async () => {
    const { worker } = await setUp();
    await worker.ask('boosts.save', { site: 'news.example.com', patch: { tint: '#112233', hiddenElements: ['#ad'], javascript: 'run()', javascriptEnabled: true } });
    const backup = await worker.ask('backup.export', { includeArchive: false });
    const parsed = JSON.parse(backup.text);
    expect(parsed.boosts).toHaveLength(1);
    expect(parsed.boosts[0]).toMatchObject({ site: 'news.example.com', tint: '#112233', hiddenElements: ['#ad'], javascriptEnabled: true });
    await worker.ask('boosts.delete', { id: parsed.boosts[0].id });
    await worker.ask('backup.apply', { text: backup.text, mode: 'replace' });
    expect((await worker.doc()).boosts[0]).toMatchObject({ site: 'news.example.com', tint: '#112233', javascriptEnabled: false });
  });
});

describe('the app’s Boost commands', () => {
  it('switch one Boost, or all of them, over the pairing link', async () => {
    const { worker } = await setUp();
    allow(worker, 'news.example.com');
    const boost = await worker.ask('boosts.save', { site: 'news.example.com', patch: { tint: '#112233' } });
    const { runRemoteCommand } = await import('../../src/background/runtime');
    await runRemoteCommand('boosts.setEnabled', { id: boost.id, enabled: false });
    expect((await worker.doc()).boosts[0]?.enabled).toBe(false);
    expect(await compiled(worker, 'news.example.com')).toBeUndefined();
    await runRemoteCommand('boosts.setEnabled', { id: boost.id, enabled: true });
    await runRemoteCommand('boosts.setAllEnabled', { enabled: false });
    expect((await device(worker)).paused).toBe(true);
    await runRemoteCommand('boosts.setAllEnabled', { enabled: true });
    expect((await compiled(worker, 'news.example.com'))?.css).toContain('#112233');
    await expect(runRemoteCommand('boosts.setEnabled', { id: 'nope', enabled: true })).rejects.toThrow('That Boost no longer exists.');
  });
});

describe('what a page’s script cannot do (X9.9)', () => {
  async function ready() {
    const made = await setUp();
    allow(made.worker, 'news.example.com');
    made.worker.fake.userGrants('userScripts');
    made.worker.fake.userScriptsAllowed = true;
    await made.worker.settle();
    return made;
  }
  /** What a taken-over page could do in Chromium if storage.local were open to it: rewrite the document directly. */
  async function writeStorageDirectly(worker: Worker, mutate: (boost: Boost) => void): Promise<void> {
    const doc = await worker.doc();
    mutate(doc.boosts[0]!);
    await worker.fake.local.set({ [KEYS.doc]: doc });
    await worker.settle();
  }

  it('JavaScript switched on by a write to storage, not by the user in Lifeboat’s page, registers nothing', async () => {
    const { worker } = await ready();
    const boost = await worker.ask('boosts.save', { site: 'news.example.com', patch: { css: 'h1 { color: teal }' } });
    await writeStorageDirectly(worker, (b) => {
      b.javascript = 'steal()';
      b.javascriptEnabled = true;
    });
    expect((await worker.doc()).boosts[0]).toMatchObject({ javascript: 'steal()', javascriptEnabled: true });
    expect(worker.fake.userScripts.size).toBe(0);
    expect((await worker.ask('boosts.status', {})).awaitingApproval).toEqual([boost.id]);
  });

  it('approving in Lifeboat’s page registers it; code changed afterwards stops until the user approves it again', async () => {
    const { worker } = await ready();
    const boost = await worker.ask('boosts.save', { site: 'news.example.com', patch: { javascript: 'first()', javascriptEnabled: true } });
    expect([...worker.fake.userScripts.values()]).toMatchObject([{ js: [{ code: 'first()' }] }]);
    expect((await worker.ask('boosts.status', {})).awaitingApproval).toEqual([]);

    await writeStorageDirectly(worker, (b) => {
      b.javascript = 'second()';
    });
    expect(worker.fake.userScripts.size).toBe(0);
    expect((await worker.ask('boosts.status', {})).awaitingApproval).toEqual([boost.id]);
    // Editing code that waits for approval does not approve it.
    await worker.ask('boosts.save', { site: 'news.example.com', patch: { javascript: 'second(); third()' } });
    expect(worker.fake.userScripts.size).toBe(0);

    await worker.ask('boosts.save', { site: 'news.example.com', patch: { javascriptEnabled: true } });
    expect([...worker.fake.userScripts.values()]).toMatchObject([{ js: [{ code: 'second(); third()' }] }]);

    // Switching it off forgets the approval: switching it on by a write to storage then does nothing.
    await worker.ask('boosts.save', { site: 'news.example.com', patch: { javascriptEnabled: false } });
    await writeStorageDirectly(worker, (b) => {
      b.javascriptEnabled = true;
    });
    expect(worker.fake.userScripts.size).toBe(0);
  });

  it('JavaScript that arrives switched on from the paired app or a backup stays off here until approved', async () => {
    const { worker } = await ready();
    const exported = JSON.parse((await worker.ask('backup.export', { includeArchive: false })).text);
    exported.boosts = [{ id: 'aaaaaaaa-0000-4000-8000-0000000000b1', site: 'news.example.com', enabled: true, colorScheme: null, tint: null, font: null, textSize: 100, hiddenElements: [], css: '', javascript: 'fromElsewhere()', javascriptEnabled: true, updatedAt: '2099-01-01T00:00:00Z' }];
    await worker.edit((doc) => {
      doc.boosts = exported.boosts;
    });
    expect(worker.fake.userScripts.size).toBe(0);
    expect((await worker.ask('boosts.status', {})).awaitingApproval).toEqual(['aaaaaaaa-0000-4000-8000-0000000000b1']);
  });

  it('the approval is kept where content scripts cannot reach it: not in storage.local', async () => {
    const { worker } = await ready();
    await worker.ask('boosts.save', { site: 'news.example.com', patch: { javascript: 'first()', javascriptEnabled: true } });
    const { codeHash } = await import('../../src/storage/trusted-db');
    expect(JSON.stringify(worker.fake.local.data)).not.toContain(await codeHash('first()'));
    expect(JSON.stringify(worker.fake.session.data)).not.toContain(await codeHash('first()'));
  });

  it('the page script gets its own site’s Boost from the worker, never another site’s, and later changes are pushed to it', async () => {
    const { worker, news, other } = await ready();
    await worker.ask('boosts.save', { site: 'news.example.com', patch: { tint: '#112233' } });
    expect((await fromTab(worker.fake, news, 'boosts.compiled', {}))?.css).toContain('#112233');
    // The other site's tab gets nothing, whatever it asks.
    expect(await fromTab(worker.fake, other, 'boosts.compiled', { site: 'news.example.com' } as never)).toBeNull();

    worker.fake.messages.length = 0;
    await worker.ask('boosts.save', { site: 'news.example.com', patch: { tint: '#445566' } });
    type Sent = { tabId: number; message?: { type?: string; payload?: unknown } };
    const pushed = (worker.fake.messages as Sent[]).filter((m) => (m.message as { type?: string } | undefined)?.type === 'boost.updated');
    expect([...new Set(pushed.map((m) => m.tabId))]).toEqual([news]);
    expect((pushed.at(-1)!.message as { payload: { compiled: CompiledBoost } }).payload.compiled.css).toContain('#445566');

    worker.fake.messages.length = 0;
    await worker.ask('boosts.setPaused', { paused: true });
    const off = (worker.fake.messages as Sent[]).filter((m) => (m.message as { type?: string } | undefined)?.type === 'boost.updated');
    expect([...new Set(off.map((m) => m.tabId))]).toEqual([news]);
    expect(off.at(-1)).toMatchObject({ tabId: news, message: { payload: { site: 'news.example.com', compiled: null } } });
  });

  it('no compiled Boost is left in storage.local, and what an earlier version left there is removed', async () => {
    const { worker } = await ready();
    await worker.fake.local.set({ [boostKey('news.example.com')]: { css: 'old', scheme: null, invert: false } });
    await worker.ask('boosts.save', { site: 'news.example.com', patch: { tint: '#112233' } });
    expect(Object.keys(worker.fake.local.data).filter((key) => key.startsWith('lifeboat.boost:'))).toEqual([]);
  });
});

describe('asking the browser to keep storage from content scripts', () => {
  it('asks for trusted contexts only where the browser offers it, and never depends on it', async () => {
    await boot();
    const { restrictStorageAccess } = await import('../../src/background/runtime');
    const local = (globalThis as unknown as { chrome: { storage: { local: Record<string, unknown> } } }).chrome.storage.local;
    expect(await restrictStorageAccess()).toBe(false); // The fake, like Safari, has no setAccessLevel.
    const accepted = vi.fn(async () => undefined);
    local.setAccessLevel = accepted;
    expect(await restrictStorageAccess()).toBe(true);
    expect(accepted).toHaveBeenCalledWith({ accessLevel: 'TRUSTED_CONTEXTS' });
    local.setAccessLevel = vi.fn(async () => {
      throw new Error('Only session storage supports access levels.');
    });
    expect(await restrictStorageAccess()).toBe(false);
    delete local.setAccessLevel;
  });
});
