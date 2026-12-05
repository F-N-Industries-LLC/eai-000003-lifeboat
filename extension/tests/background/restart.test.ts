/**
 * The service worker keeps nothing in memory (build document section 8), and
 * Spaces survive a browser restart even though every tab, group and window id
 * changes (F3 requirement 7).
 */
import { describe, expect, it } from 'vitest';
import { boot, spaceIds } from '../helpers/worker';

async function setUp() {
  const worker = await boot({ windows: [['https://mail.example.com/', 'https://news.example.com/', 'https://docs.example.com/spec']] });
  const personal = spaceIds(await worker.doc())['Personal'] as string;
  const windowId = [...worker.fake.windows.keys()][0] as number;
  const work = await worker.ask('space.create', { name: 'Work', icon: '💼' });
  const docs = worker.fake.tabsIn(windowId)[2]!;
  await worker.ask('tab.moveToSpace', { tabId: docs.id, spaceId: work.id });
  const pin = await worker.ask('tab.pin', { tabId: worker.fake.tabsIn(windowId)[0]!.id });
  return { worker, personal, work, windowId, pin };
}

describe('a service worker restart', () => {
  it('loses nothing: every answer comes from storage', async () => {
    const { worker, work, windowId, pin } = await setUp();
    const before = await worker.live();
    await worker.restartWorker();
    expect(await worker.live()).toEqual(before);

    // The freshly started worker handles the very next event correctly.
    await worker.ask('space.activate', { id: work.id, windowId });
    const live = await worker.live();
    expect(live.windows[windowId]!.activeSpaceId).toBe(work.id);
    expect(worker.fake.groupsIn(windowId).filter((g) => live.groups[g.id] === work.id)).toHaveLength(1);
    expect(Object.values(live.tabs).find((t) => t.itemId === pin.id)).toBeDefined();
  });

  it('handles an event that arrives as the worker wakes, before any start-up event', async () => {
    const { worker, work, windowId } = await setUp();
    await worker.ask('space.activate', { id: work.id, windowId });
    await worker.restartWorker();
    const tab = worker.fake.userOpensTab(windowId, 'https://fresh.example.com/');
    await worker.settle();
    const live = await worker.live();
    expect(live.tabs[tab.id]!.spaceId).toBe(work.id);
    // Still exactly one group for Work: the restart did not make a second.
    expect(worker.fake.groupsIn(windowId).filter((g) => live.groups[g.id] === work.id)).toHaveLength(1);
  });

  it('running start-up twice changes nothing (idempotent handlers)', async () => {
    const { worker } = await setUp();
    // "Last viewed" of the tab on screen moves with the clock; everything else must stand still.
    const snapshot = async () => {
      const live = await worker.live();
      for (const tab of Object.values(live.tabs)) tab.lastViewed = 0;
      return JSON.stringify([live, await worker.doc(), [...worker.fake.groups.values()], worker.fake.menus, [...worker.fake.tabs.values()].map((t) => [t.id, t.index, t.groupId])]);
    };
    worker.fake.events.installed.fire({ reason: 'update' });
    await worker.settle();
    const once = await snapshot();
    worker.fake.events.installed.fire({ reason: 'update' });
    worker.fake.events.installed.fire({ reason: 'update' });
    await worker.settle();
    expect(await snapshot()).toBe(once);
    await worker.tick();
    await worker.tick();
    expect(await snapshot()).toBe(once);
  });

  it('holds no module-level data in the worker', async () => {
    // The only module-level variables allowed are constants, queues of work in
    // flight and listener registries. This guards the rule at the source level.
    const { readdirSync, readFileSync } = await import('node:fs');
    const dir = new URL('../../src/background/', import.meta.url);
    const offenders: string[] = [];
    const walk = (url: URL): void => {
      for (const entry of readdirSync(url, { withFileTypes: true })) {
        const child = new URL(entry.name + (entry.isDirectory() ? '/' : ''), url);
        if (entry.isDirectory()) walk(child);
        else if (entry.name.endsWith('.ts')) {
          for (const line of readFileSync(child, 'utf8').split('\n')) {
            if (/^(export )?let /.test(line)) offenders.push(`${entry.name}: ${line.trim()}`);
          }
        }
      }
    };
    walk(dir);
    expect(offenders.sort()).toEqual([
      'core-events.ts: let queue: Promise<void> = Promise.resolve();',
      'guard.ts: let running = 0;',
      'guard.ts: let waiters: (() => void)[] = [];',
      // The connection to the paired app itself: a port cannot be put in storage. It is rebuilt when the worker starts (E6).
      'pairing.ts: let link: Link | null = null;',
      // Wiring set synchronously at every start: which function carries out an app command, and the list of modules.
      "pairing.ts: let runRemote: RemoteRunner = () => Promise.reject(new Error('not wired'));",
      'runtime.ts: let installed: readonly FeatureModule[] = [];',
    ]);
  });
});

describe('a browser restart', () => {
  it('re-keys tabs, groups and windows that came back with new ids', async () => {
    const { worker, personal, work, pin } = await setUp();
    const oldIds = new Set([...worker.fake.tabs.keys()]);
    await worker.restartBrowser();

    const live = await worker.live();
    const tabs = [...worker.fake.tabs.values()];
    expect(tabs.every((t) => !oldIds.has(t.id))).toBe(true);
    const spaceOf = (url: string) => live.tabs[tabs.find((t) => t.url === url)!.id]!.spaceId;
    expect(spaceOf('https://mail.example.com/')).toBe(personal);
    expect(spaceOf('https://news.example.com/')).toBe(personal);
    expect(spaceOf('https://docs.example.com/spec')).toBe(work.id);
    // The pinned item still has its one tab.
    const mail = tabs.find((t) => t.url === 'https://mail.example.com/')!;
    expect(live.tabs[mail.id]!.itemId).toBe(pin.id);
    // No stale ids are left behind, and nothing was archived or orphaned.
    expect(Object.keys(live.tabs).map(Number).sort()).toEqual(tabs.map((t) => t.id).sort());
    expect(Object.keys(live.groups).map(Number).every((id) => worker.fake.groups.has(id))).toBe(true);
    expect(live.orphans).toHaveLength(0);
    expect(await worker.archive()).toHaveLength(0);
    // And no second group was made for either Space.
    const windowId = [...worker.fake.windows.keys()][0] as number;
    expect(worker.fake.groupsIn(windowId)).toHaveLength(2);
  });

  it('switching Space still works afterwards, with the restored groups', async () => {
    const { worker, personal, work } = await setUp();
    await worker.restartBrowser();
    const windowId = [...worker.fake.windows.keys()][0] as number;
    await worker.ask('space.activate', { id: work.id, windowId });
    const live = await worker.live();
    const groups = worker.fake.groupsIn(windowId);
    expect(groups.find((g) => live.groups[g.id] === work.id)!.collapsed).toBe(false);
    expect(groups.find((g) => live.groups[g.id] === personal)!.collapsed).toBe(true);
  });

  it('archives, after a grace period, the tabs the browser did not bring back', async () => {
    const { worker, personal } = await setUp();
    await worker.restartBrowser({ restore: false });
    let live = await worker.live();
    expect(live.orphans.map((o) => o.url).sort()).toEqual(['https://docs.example.com/spec', 'https://mail.example.com/', 'https://news.example.com/']);
    expect(await worker.archive()).toHaveLength(0);

    const { flushOrphans } = await import('../../src/background/archive');
    await flushOrphans(Date.now() + 61_000);
    live = await worker.live();
    expect(live.orphans).toHaveLength(0);
    // The pinned item's tab is not archived: the item itself is its record.
    expect((await worker.archive()).map((e) => e.url).sort()).toEqual(['https://docs.example.com/spec', 'https://news.example.com/']);
    // The new window is showing a Space.
    const windowId = [...worker.fake.windows.keys()][0] as number;
    expect(live.windows[windowId]!.activeSpaceId).toBe(personal);
  });

  it('does not trust old ids that happen to be reused by different tabs', async () => {
    const { worker, work } = await setUp();
    await worker.settle();
    // Same ids as before the restart, but different pages behind them.
    const live = await worker.live();
    const { updateLive } = await import('../../src/background/state');
    const windowId = [...worker.fake.windows.keys()][0] as number;
    const news = worker.fake.tabsIn(windowId)[1]!;
    worker.fake.dropListeners();
    worker.fake.session.data = {}; // A new browser session.
    news.url = 'https://unrelated.example.net/';
    void live;
    await updateLive((state) => {
      state.tabs[news.id]!.spaceId = work.id;
      state.tabs[news.id]!.url = 'https://news.example.com/';
    });
    await worker.restartWorker();
    worker.fake.events.startup.fire();
    await worker.settle();
    const after = await worker.live();
    // The page behind that id is a different one now; it does not inherit the old record.
    expect(after.tabs[news.id]!.url).toBe('https://unrelated.example.net/');
    expect(after.orphans.map((o) => o.url)).toContain('https://news.example.com/');
  });

  it('works without session storage, by clearing its stamp at browser start', async () => {
    const worker = await boot({ without: ['storage.session', 'tabGroups'], target: 'safari', windows: [['https://a.example.com/']] });
    const work = await worker.ask('space.create', { name: 'Work' });
    await worker.ask('space.activate', { id: work.id });
    await worker.restartBrowser();
    const live = await worker.live();
    expect(Object.keys(live.tabs).map(Number).sort()).toEqual([...worker.fake.tabs.keys()].sort());
    expect(Object.values(live.windows).filter((w) => w.kind === 'normal').map((w) => w.activeSpaceId).sort()).toEqual([work.id, spaceIds(await worker.doc())['Personal']].sort());
  });
});
