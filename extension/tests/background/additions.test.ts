/**
 * The section X additions in the real service worker, against the fake
 * browser: selecting several tabs (X9.3), Clear (X9.4), hand-off tabs (X9.5),
 * moving within a Space and the pin toggle (X9.6), the guide (X9.7), the
 * diagnostics log (X9.8), the recent-tab picker (X9.1), bookmarks and history
 * for a paired app (X9.2), and the sidebar details of X5 that live here.
 */
import { afterEach, describe, expect, it, vi } from 'vitest';
import { CLEAR_CONFIRM_ABOVE, HANDOFF_CLOSE_MS } from '../../src/core/model';
import { WALK_MS } from '../../src/core/recent';
import type { RecentWalk } from '../../src/core/recent';
import { fromTab } from '../helpers/messages';
import type { Worker } from '../helpers/worker';
import { boot, spaceIds } from '../helpers/worker';

afterEach(() => {
  vi.restoreAllMocks();
});

const site = (name: string): string => `https://${name}.example.com/`;

async function setUp(names: string[] = ['a', 'b', 'c', 'd', 'e'], options: Parameters<typeof boot>[0] = {}) {
  let now = Date.UTC(2026, 11, 1, 9, 0, 0);
  vi.spyOn(Date, 'now').mockImplementation(() => now);
  const worker = await boot({ windows: [names.map(site)], now: () => now, ...options });
  const spaceId = spaceIds(await worker.doc())['Personal'] as string;
  const windowId = [...worker.fake.windows.keys()][0] as number;
  const ids = Object.fromEntries(worker.fake.tabsIn(windowId).map((tab) => [new URL(tab.url).host.split('.')[0], tab.id])) as Record<string, number>;
  const order = (): string[] => worker.fake.tabsIn(windowId).map((tab) => new URL(tab.url).host.split('.')[0] as string);
  const undo = async (): Promise<boolean> => {
    const { pendingUndo } = await import('../../src/background/undo');
    const latest = (await pendingUndo()).pop();
    return latest ? worker.ask('undo.run', { id: latest.id }) : false;
  };
  return { worker, spaceId, windowId, ids, order, undo, advance: (ms: number) => (now += ms), time: () => now };
}

const pending = async (): Promise<{ id: string; label: string }[]> => (await import('../../src/background/undo')).pendingUndo();

describe('acting on several tabs at once (X9.3)', () => {
  it('closes them, archives each, and one Undo reopens every one where it stood', async () => {
    const { worker, ids, order, undo } = await setUp();
    const info = await worker.ask('tabs.close', { tabIds: [ids.b!, ids.d!] });
    expect(info?.label).toBe('Closed 2 tabs');
    expect(order()).toEqual(['a', 'c', 'e']);
    expect((await worker.archive()).map((entry) => entry.url).sort()).toEqual([site('b'), site('d')]);
    expect(await pending()).toHaveLength(1);

    expect(await undo()).toBe(true);
    expect(order()).toEqual(['a', 'b', 'c', 'd', 'e']);
    expect(await worker.archive()).toEqual([]);
  });

  it('one Undo reopens each where it stood where the browser places new tabs itself and moves a regrouped tab (Vivaldi)', async () => {
    const { worker, ids, order, undo } = await setUp();
    Object.assign(worker.fake, { newTabsBesideActive: true, ignoresCreateIndex: true, regroupMovesToEnd: true });
    await worker.ask('tabs.close', { tabIds: [ids.b!, ids.d!] });
    expect(order()).toEqual(['a', 'c', 'e']);
    expect(await undo()).toBe(true);
    expect(order()).toEqual(['a', 'b', 'c', 'd', 'e']);
  });

  it('pins them in the order given, and one Undo unpins exactly those', async () => {
    const { worker, ids, spaceId, undo } = await setUp();
    const existing = await worker.ask('tab.pin', { tabId: ids.a! });
    const info = await worker.ask('tabs.pin', { tabIds: [ids.d!, ids.b!, ids.a!] });
    expect(info?.label).toBe('Pinned 2 tabs');
    const pins = (await worker.doc()).items.filter((item) => item.kind === 'pin' && item.spaceId === spaceId).sort((x, y) => x.order - y.order);
    expect(pins.map((item) => item.url)).toEqual([site('a'), site('d'), site('b')]);
    const live = await worker.live();
    expect(live.tabs[ids.d!]?.itemId).toBe(pins[1]!.id);

    expect(await undo()).toBe(true);
    const after = await worker.doc();
    expect(after.items.filter((item) => item.kind === 'pin').map((item) => item.id)).toEqual([existing.id]);
    expect((await worker.live()).tabs[ids.d!]?.itemId).toBeNull();
    expect((await worker.live()).tabs[ids.a!]?.itemId).toBe(existing.id);
    // The tabs themselves were never closed.
    expect(worker.fake.tabs.has(ids.b!) && worker.fake.tabs.has(ids.d!)).toBe(true);
  });

  it('pins into a folder at a position, in order', async () => {
    const { worker, ids, spaceId } = await setUp();
    const folder = await worker.ask('item.create', { kind: 'folder', spaceId, title: 'Reading' });
    await worker.ask('item.create', { kind: 'pin', spaceId, parentId: folder.id, title: 'Old', url: 'https://old.example.com/' });
    await worker.ask('tabs.pin', { tabIds: [ids.c!, ids.e!], spaceId, parentId: folder.id, index: 0 });
    const inside = (await worker.doc()).items.filter((item) => item.parentId === folder.id).sort((x, y) => x.order - y.order);
    expect(inside.map((item) => item.url)).toEqual([site('c'), site('e'), 'https://old.example.com/']);
  });

  it('moves them to another Space, and one Undo brings each back', async () => {
    const { worker, ids, spaceId, undo } = await setUp();
    const work = await worker.ask('space.create', { name: 'Work' });
    const info = await worker.ask('tabs.moveToSpace', { tabIds: [ids.b!, ids.c!], spaceId: work.id });
    expect(info?.label).toBe('Moved 2 tabs to “Work”');
    let live = await worker.live();
    expect([live.tabs[ids.b!]?.spaceId, live.tabs[ids.c!]?.spaceId, live.tabs[ids.a!]?.spaceId]).toEqual([work.id, work.id, spaceId]);

    expect(await undo()).toBe(true);
    live = await worker.live();
    expect([live.tabs[ids.b!]?.spaceId, live.tabs[ids.c!]?.spaceId]).toEqual([spaceId, spaceId]);
    // Moving to the Space they are already in is nothing to undo.
    expect(await worker.ask('tabs.moveToSpace', { tabIds: [ids.a!], spaceId })).toBeNull();
    await expect(worker.ask('tabs.moveToSpace', { tabIds: [ids.a!], spaceId: 'no-such-space' })).rejects.toThrow(/no longer exists/);
  });

  it('drags them together to a new place in the tab strip, and one Undo puts each back', async () => {
    const { worker, ids, order, undo } = await setUp();
    const info = await worker.ask('tabs.reorder', { tabIds: [ids.a!, ids.c!], beforeTabId: ids.e! });
    expect(info?.label).toBe('Moved 2 tabs');
    expect(order()).toEqual(['b', 'd', 'a', 'c', 'e']);
    expect(await undo()).toBe(true);
    expect(order()).toEqual(['a', 'b', 'c', 'd', 'e']);

    await worker.ask('tabs.reorder', { tabIds: [ids.d!, ids.b!], beforeTabId: null });
    expect(order()).toEqual(['a', 'c', 'e', 'd', 'b']);
    expect(await undo()).toBe(true);
    expect(order()).toEqual(['a', 'b', 'c', 'd', 'e']);
    // Dropping them where they already are changes nothing and offers no Undo.
    expect(await worker.ask('tabs.reorder', { tabIds: [ids.d!, ids.e!], beforeTabId: null })).toBeNull();
  });

  it('is refused while the feature is switched off, like its command', async () => {
    const { worker, windowId } = await setUp();
    await worker.ask('settings.setModule', { id: 'multiSelect', on: false });
    await expect(worker.ask('command.run', { id: 'sidebar.selectAll', windowId })).rejects.toThrow(/switched off/);
  });
});

describe('Clear (X9.4)', () => {
  it('says how many tabs it would archive, and its Undo reopens every one in place', async () => {
    const { worker, spaceId, ids, order, undo } = await setUp(['a', 'b', 'c', 'd', 'e', 'f', 'g']);
    await worker.ask('tab.pin', { tabId: ids.c! });
    worker.fake.userActivates(ids.e!);
    await worker.settle();
    // Seven tabs: one is pinned, one is on screen.
    expect(await worker.ask('sidebar.clearCount', { spaceId })).toBe(5);

    const info = await worker.ask('sidebar.clear', { spaceId });
    expect(info?.label).toBe('Cleared 5 tabs');
    expect(order()).toEqual(['c', 'e']);
    expect(await worker.ask('sidebar.clearCount', { spaceId })).toBe(0);

    expect(await undo()).toBe(true);
    expect(order()).toEqual(['a', 'b', 'c', 'd', 'e', 'f', 'g']);
    expect(await worker.archive()).toEqual([]);
    // The tab that was on screen still is.
    expect(worker.fake.activeTab([...worker.fake.windows.keys()][0] as number)?.url).toBe(site('e'));
  });

  it('its Undo puts the last tabs back at the end where the browser opens new tabs beside the active one (Vivaldi)', async () => {
    const { worker, spaceId, ids, order, undo } = await setUp(['a', 'b', 'c', 'd', 'e']);
    worker.fake.newTabsBesideActive = true;
    worker.fake.ignoresCreateIndex = true;
    worker.fake.regroupMovesToEnd = true;
    worker.fake.userActivates(ids.a!);
    await worker.settle();
    await worker.ask('sidebar.clear', { spaceId });
    expect(order()).toEqual(['a']);
    expect(await undo()).toBe(true);
    expect(order()).toEqual(['a', 'b', 'c', 'd', 'e']);
  });

  it('from its shortcut, asks in the sidebar first when there are more than a handful', async () => {
    const names = ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h'];
    const { worker, windowId, order } = await setUp(names);
    const { readHandoff } = await import('../../src/background/panel');
    expect(names.length - 1).toBeGreaterThan(CLEAR_CONFIRM_ABOVE);
    worker.fake.pressCommand('sidebar.clear');
    await worker.settle();
    // Nothing closed yet: the sidebar was opened and told to ask.
    expect(order()).toEqual(names);
    expect((await readHandoff()).panel).toMatchObject({ view: 'sidebar', action: 'clear' });
    expect(worker.fake.sidePanelOpened).toContain(windowId);
  });

  it('from its shortcut, a handful is cleared at once', async () => {
    const { worker, order } = await setUp(['a', 'b', 'c', 'd']);
    worker.fake.pressCommand('sidebar.clear');
    await worker.settle();
    expect(order()).toEqual(['a']);
    expect((await pending())[0]?.label).toBe('Cleared 3 tabs');
  });
});

describe('leftover hand-off tabs (X9.5)', () => {
  const ZOOM = 'https://us02web.zoom.us/j/1234567890?pwd=abc';

  it('is off until turned on', async () => {
    const { worker, windowId, advance } = await setUp(['a']);
    const tab = worker.fake.userOpensTab(windowId, ZOOM);
    await worker.settle();
    advance(HANDOFF_CLOSE_MS + 1000);
    worker.fake.fireAlarm('lifeboat.handoff');
    await worker.tick();
    expect(worker.fake.tabs.has(tab.id)).toBe(true);
    expect(worker.fake.alarms.has('lifeboat.handoff')).toBe(false);
  });

  it('archives and closes a Zoom join tab a minute after it opens, on an alarm', async () => {
    const { worker, windowId, advance, time } = await setUp(['a']);
    await worker.ask('settings.set', { patch: { closeHandoffTabs: true } });
    const opened = time();
    const tab = worker.fake.userOpensTab(windowId, ZOOM);
    await worker.settle();
    expect(worker.fake.alarms.get('lifeboat.handoff')).toMatchObject({ when: opened + HANDOFF_CLOSE_MS });

    advance(HANDOFF_CLOSE_MS - 1000);
    worker.fake.fireAlarm('lifeboat.handoff');
    await worker.settle();
    expect(worker.fake.tabs.has(tab.id)).toBe(true);

    advance(1000);
    worker.fake.fireAlarm('lifeboat.handoff');
    await worker.settle();
    expect(worker.fake.tabs.has(tab.id)).toBe(false);
    expect((await worker.archive())[0]).toMatchObject({ url: ZOOM, reason: 'auto' });
    expect(worker.fake.alarms.has('lifeboat.handoff')).toBe(false);
  });

  it('follows the user’s own patterns, saved clean, and leaves other tabs alone', async () => {
    const { worker, windowId, advance } = await setUp(['a']);
    await worker.ask('settings.set', { patch: { closeHandoffTabs: true, handoffPatterns: ['https://www.Meet.example.net/launch/*', 'nonsense', 'meet.example.net/launch/*'] } });
    expect((await worker.doc()).settings.handoffPatterns).toEqual(['meet.example.net/launch/*']);
    const launch = worker.fake.userOpensTab(windowId, 'https://meet.example.net/launch/77');
    const calendar = worker.fake.userOpensTab(windowId, 'https://meet.example.net/calendar');
    await worker.settle();
    advance(HANDOFF_CLOSE_MS);
    await worker.tick(); // The minute tick stands in for an alarm the browser dropped.
    expect(worker.fake.tabs.has(launch.id)).toBe(false);
    expect(worker.fake.tabs.has(calendar.id)).toBe(true);
  });

  it('leaves the tab open when it has moved on, is pinned, or is the only tab of its window', async () => {
    const { worker, windowId, advance } = await setUp(['a']);
    await worker.ask('settings.set', { patch: { closeHandoffTabs: true } });
    const moved = worker.fake.userOpensTab(windowId, ZOOM);
    const pinned = worker.fake.userOpensTab(windowId, 'https://zoom.us/j/222');
    await worker.settle();
    await worker.ask('tab.pin', { tabId: pinned.id });
    worker.fake.userNavigates(moved.id, 'https://zoom.us/meeting/summary');
    await worker.settle();
    advance(HANDOFF_CLOSE_MS + 1000);
    worker.fake.fireAlarm('lifeboat.handoff');
    await worker.settle();
    expect([moved.id, pinned.id].map((id) => worker.fake.tabs.has(id))).toEqual([true, true]);

    const lone = worker.fake.seedWindow(['https://zoom.us/j/333']);
    await worker.ask('state.sync', {});
    const loneTab = worker.fake.tabsIn(lone.id)[0]!;
    worker.fake.userNavigates(loneTab.id, 'https://zoom.us/j/3334');
    await worker.settle();
    advance(HANDOFF_CLOSE_MS + 1000);
    worker.fake.fireAlarm('lifeboat.handoff');
    await worker.settle();
    expect(worker.fake.tabs.has(loneTab.id)).toBe(true);
  });

  it('stops when switched off again, with nothing left waiting', async () => {
    const { worker, windowId, advance } = await setUp(['a']);
    await worker.ask('settings.set', { patch: { closeHandoffTabs: true } });
    const tab = worker.fake.userOpensTab(windowId, ZOOM);
    await worker.settle();
    await worker.ask('settings.set', { patch: { closeHandoffTabs: false } });
    advance(HANDOFF_CLOSE_MS + 1000);
    worker.fake.fireAlarm('lifeboat.handoff');
    await worker.tick();
    expect(worker.fake.tabs.has(tab.id)).toBe(true);
    expect(worker.fake.alarms.has('lifeboat.handoff')).toBe(false);
  });
});

describe('moving within a Space, and the pin toggle (X9.6)', () => {
  it('goes to the next and previous tab of the Space on screen, coming round at the ends', async () => {
    const { worker, ids, windowId } = await setUp(['a', 'b', 'c', 'd']);
    const work = await worker.ask('space.create', { name: 'Work' });
    await worker.ask('tab.moveToSpace', { tabId: ids.c!, spaceId: work.id });
    worker.fake.userActivates(ids.a!);
    await worker.settle();
    const active = (): string => new URL(worker.fake.activeTab(windowId)!.url).host.split('.')[0] as string;
    const seen: string[] = [];
    for (let i = 0; i < 4; i++) {
      worker.fake.pressCommand('tab.nextInSpace');
      await worker.settle();
      seen.push(active());
    }
    // "c" belongs to another Space and is skipped.
    expect(seen).toEqual(['b', 'd', 'a', 'b']);
    worker.fake.pressCommand('tab.previousInSpace');
    await worker.settle();
    worker.fake.pressCommand('tab.previousInSpace');
    await worker.settle();
    expect(active()).toBe('d');
  });

  it('one command pins an ordinary tab and unpins a pinned one', async () => {
    const { worker, ids, windowId } = await setUp(['a', 'b']);
    worker.fake.userActivates(ids.b!);
    await worker.settle();
    await worker.ask('command.run', { id: 'tab.togglePin', tabId: ids.b!, windowId });
    expect((await worker.doc()).items.filter((item) => item.kind === 'pin').map((item) => item.url)).toEqual([site('b')]);
    await worker.ask('command.run', { id: 'tab.togglePin', tabId: ids.b!, windowId });
    expect((await worker.doc()).items.filter((item) => item.kind === 'pin')).toEqual([]);
    expect(worker.fake.tabs.has(ids.b!)).toBe(true);
    expect((await pending()).at(-1)?.label).toMatch(/^Unpinned/);
  });
});

describe('sidebar details kept by the worker (X5)', () => {
  it('the compact command flips the setting and stamps it', async () => {
    const { worker, windowId } = await setUp(['a']);
    await worker.ask('command.run', { id: 'sidebar.toggleCompact', windowId });
    let settings = (await worker.doc()).settings;
    expect(settings.compactSidebar).toBe(true);
    expect(settings.settingsUpdatedAt?.compactSidebar).toMatch(/^2026-12-01T09:00:00Z$/);
    await worker.ask('command.run', { id: 'sidebar.toggleCompact', windowId });
    settings = (await worker.doc()).settings;
    expect(settings.compactSidebar).toBe(false);
  });

  it('every new setting is stamped when it changes, for merging with a paired app', async () => {
    const { worker } = await setUp(['a']);
    const patch = { sidebarTextSize: 'large', folderHoverPreview: false, spaceWrapAround: false, commandBarTypos: false, bookmarksInCommandBar: true, historyInCommandBar: true, closeHandoffTabs: true, handoffPatterns: ['example.com/x'] } as const;
    await worker.ask('settings.set', { patch: { ...patch, handoffPatterns: [...patch.handoffPatterns] } });
    const settings = (await worker.doc()).settings;
    for (const key of Object.keys(patch)) expect(settings.settingsUpdatedAt?.[key], key).toBe('2026-12-01T09:00:00Z');
    await worker.ask('settings.setModule', { id: 'recentTabs', on: false });
    expect((await worker.doc()).settings.settingsUpdatedAt?.['modules.recentTabs']).toBe('2026-12-01T09:00:00Z');
  });

  it('switching Spaces stops at the ends when wrap-around is off, and comes round when it is on', async () => {
    const { worker, windowId } = await setUp(['a']);
    await worker.ask('space.create', { name: 'Work' });
    await worker.ask('space.create', { name: 'Play' });
    const showing = async (): Promise<string | undefined> => {
      const [doc, live] = [await worker.doc(), await worker.live()];
      return doc.spaces.find((space) => space.id === live.windows[windowId]?.activeSpaceId)?.name;
    };
    expect(await showing()).toBe('Personal');
    await worker.ask('space.step', { direction: -1, windowId });
    expect(await showing()).toBe('Play');
    await worker.ask('space.step', { direction: 1, windowId });
    expect(await showing()).toBe('Personal');

    await worker.ask('settings.set', { patch: { spaceWrapAround: false } });
    await worker.ask('space.step', { direction: -1, windowId });
    expect(await showing()).toBe('Personal');
    await worker.ask('space.step', { direction: 1, windowId });
    await worker.ask('space.step', { direction: 1, windowId });
    await worker.ask('space.step', { direction: 1, windowId });
    expect(await showing()).toBe('Play');
  });

  it('deleting a folder keeps its items in its place by default in the sidebar, or takes them with it, and either is one Undo', async () => {
    const { worker, spaceId, undo } = await setUp(['a']);
    const pin = (title: string, parentId?: string) => worker.ask('item.create', { kind: 'pin', spaceId, ...(parentId ? { parentId } : {}), title, url: `https://${title.toLowerCase()}.example.org/` });
    await pin('First');
    const folder = await worker.ask('item.create', { kind: 'folder', spaceId, title: 'Reading' });
    await pin('Inside1', folder.id);
    const inner = await worker.ask('item.create', { kind: 'folder', spaceId, parentId: folder.id, title: 'Deeper' });
    await pin('Nested', inner.id);
    await pin('Inside2', folder.id);
    await pin('Last');
    const top = async (): Promise<string[]> => (await worker.doc()).items.filter((item) => item.spaceId === spaceId && !item.parentId).sort((x, y) => x.order - y.order).map((item) => item.title);
    expect(await top()).toEqual(['First', 'Reading', 'Last']);

    const kept = await worker.ask('item.delete', { id: folder.id, contents: 'keep' });
    expect(kept.label).toBe('Deleted folder “Reading”, kept its 4 items');
    expect(await top()).toEqual(['First', 'Inside1', 'Deeper', 'Inside2', 'Last']);
    // The folder that was inside is still a folder, with its own item.
    expect((await worker.doc()).items.find((item) => item.title === 'Nested')?.parentId).toBe(inner.id);
    expect(await undo()).toBe(true);
    expect(await top()).toEqual(['First', 'Reading', 'Last']);
    const restored = (await worker.doc()).items.filter((item) => item.parentId === folder.id).sort((x, y) => x.order - y.order).map((item) => item.title);
    expect(restored).toEqual(['Inside1', 'Deeper', 'Inside2']);

    const all = await worker.ask('item.delete', { id: folder.id, contents: 'delete' });
    expect(all.label).toBe('Deleted folder “Reading” and its 4 items');
    expect(await top()).toEqual(['First', 'Last']);
    expect((await worker.doc()).items.map((item) => item.title).sort()).toEqual(['First', 'Last']);
    expect(await undo()).toBe(true);
    expect((await worker.doc()).items).toHaveLength(7);
    expect(await top()).toEqual(['First', 'Reading', 'Last']);
  });
});

describe('the getting-started guide (X9.7)', () => {
  it('ticks each step the first time the user really does it', async () => {
    const { worker, ids, windowId } = await setUp(['a', 'b']);
    expect(await worker.ask('guide.get', {})).toEqual({ done: {}, dismissed: false });
    await worker.ask('space.create', { name: 'Work' });
    expect((await worker.ask('guide.get', {})).done).toEqual({ space: true });
    await worker.ask('tab.pin', { tabId: ids.b! });
    expect((await worker.ask('guide.get', {})).done).toEqual({ space: true, pin: true });
    worker.fake.pressCommand('commandBar.open');
    await worker.settle();
    expect((await worker.ask('guide.get', {})).done).toEqual({ space: true, pin: true, commandBar: true });
    void windowId;
  });

  it('can be dismissed, and comes back from its command', async () => {
    const { worker, windowId } = await setUp(['a']);
    await worker.ask('guide.dismiss', {});
    expect((await worker.ask('guide.get', {})).dismissed).toBe(true);
    worker.fake.pressCommand('help.guide');
    await worker.settle();
    expect((await worker.ask('guide.get', {})).dismissed).toBe(false);
    expect(worker.fake.sidePanelOpened).toContain(windowId);
    const { readHandoff } = await import('../../src/background/panel');
    expect((await readHandoff()).panel).toMatchObject({ view: 'sidebar', action: 'guide' });
  });
});

describe('the diagnostics log (X9.8)', () => {
  it('records what happened without a single address or title, and can be cleared', async () => {
    const titles = ['My secret plans', 'Quarterly numbers'];
    const { worker, windowId, ids, advance } = await setUp(['bank', 'mail', 'docs', 'old']);
    for (const [index, tab] of worker.fake.tabsIn(windowId).entries()) worker.fake.userNavigates(tab.id, tab.url, titles[index % 2]);
    await worker.settle();
    // A day of use: features switched, a failure, tabs archived.
    await worker.ask('settings.setModule', { id: 'peek', on: false });
    await worker.ask('settings.setModule', { id: 'peek', on: true });
    const { quietly } = await import('../../src/background/guard');
    vi.spyOn(console, 'error').mockImplementation(() => undefined);
    await quietly('peek', async () => {
      throw new Error('Could not load https://bank.example.com/ (My secret plans)');
    });
    await worker.ask('tab.focus', { tabId: 999_999 }).catch(() => undefined);
    worker.fake.userActivates(ids.bank!);
    await worker.settle();
    advance(13 * 3_600_000);
    await worker.tick();

    const log = await worker.ask('log.read', {});
    expect(log.map((entry) => entry.event)).toEqual(expect.arrayContaining(['worker.installed', 'module.off', 'module.on', 'error.caught', 'archive.auto']));
    expect(log.find((entry) => entry.event === 'error.caught')).toMatchObject({ kind: 'error', code: 'Error', module: 'peek' });
    expect(log.find((entry) => entry.event === 'archive.auto')).toMatchObject({ count: 3, module: 'autoArchive' });
    const text = JSON.stringify([log, worker.fake.local.data['lifeboat.log']]);
    for (const secret of ['example.com', 'https:', 'bank', 'mail', 'docs', 'secret', 'Quarterly']) expect(text, secret).not.toContain(secret);
    // Only the fields an entry may have.
    for (const entry of log) expect(Object.keys(entry).every((key) => ['at', 'kind', 'event', 'module', 'code', 'count'].includes(key))).toBe(true);

    await worker.ask('log.clear', {});
    expect((await worker.ask('log.read', {})).map((entry) => entry.event)).toEqual(['log.cleared']);
  });

  it('writes nothing while the feature is switched off', async () => {
    const { worker } = await setUp(['a']);
    await worker.ask('settings.setModule', { id: 'diagnostics', on: false });
    const before = JSON.stringify(worker.fake.local.data['lifeboat.log']);
    await worker.ask('settings.setModule', { id: 'peek', on: false });
    expect(JSON.stringify(worker.fake.local.data['lifeboat.log'])).toBe(before);
  });
});

describe('the recent-tab picker (X9.1)', () => {
  const walkOf = async (worker: Worker): Promise<RecentWalk | undefined> => worker.fake.session.data['lifeboat.recent'] as RecentWalk | undefined;
  const popups = (worker: Worker) => [...worker.fake.windows.values()].filter((win) => win.type === 'popup');
  const activeName = (worker: Worker, windowId: number): string => new URL(worker.fake.activeTab(windowId)!.url).host.split('.')[0] as string;

  async function visited(options: Parameters<typeof boot>[0] = {}) {
    const made = await setUp(['a', 'b', 'c', 'd'], options);
    // Looked at in this order, a moment apart: d is the most recent, then c, b, a.
    for (const name of ['a', 'b', 'c', 'd']) {
      made.worker.fake.userActivates(made.ids[name]!);
      await made.worker.settle();
      made.advance(5000);
    }
    return made;
  }

  it('a tap goes to the previously used tab at once, and a second tap later goes back', async () => {
    const { worker, windowId, advance } = await visited();
    worker.fake.pressCommand('tab.showRecent');
    await worker.settle();
    expect(activeName(worker, windowId)).toBe('c');
    expect(popups(worker)).toHaveLength(0);
    advance(WALK_MS + 500);
    worker.fake.pressCommand('tab.showRecent');
    await worker.settle();
    expect(activeName(worker, windowId)).toBe('d');
    expect(popups(worker)).toHaveLength(0);
  });

  it('pressing again while holding opens the picker one tab further back; more presses walk on; letting go switches', async () => {
    const { worker, windowId, ids, advance } = await visited();
    worker.fake.pressCommand('tab.showRecent');
    await worker.settle();
    advance(200);
    worker.fake.pressCommand('tab.showRecent');
    await worker.settle();
    // No overlay access was given, so the picker is a small window of Lifeboat's own.
    expect(popups(worker)).toHaveLength(1);
    expect(worker.fake.tabsIn(popups(worker)[0]!.id)[0]?.url).toContain('/recent.html?surface=window');
    // Only the window the worker opened can show the picker: its one-time ticket works once, a guess never.
    const ticket = new URL(worker.fake.tabsIn(popups(worker)[0]!.id)[0]!.url).searchParams.get('ticket');
    const { claimWindowTicket } = await import('../../src/ui/commandbar/ticket');
    expect(await claimWindowTicket('recentWindow', 'guess', Date.now())).toBeNull();
    expect(await claimWindowTicket('recentWindow', ticket, Date.now())).toMatchObject({ windowId });
    expect(await claimWindowTicket('recentWindow', ticket, Date.now())).toBeNull();
    expect(await walkOf(worker)).toMatchObject({ tabIds: [ids.d, ids.c, ids.b, ids.a], index: 2, surface: 'window', byKey: true, originTabId: ids.d });
    // The picker's own tab is not one of the user's tabs.
    expect(Object.values((await worker.live()).tabs).some((tab) => tab.url.includes('recent.html'))).toBe(false);

    advance(300);
    worker.fake.pressCommand('tab.showRecent');
    await worker.settle();
    expect((await walkOf(worker))?.index).toBe(3);

    // The picker's page saw the modifier go up.
    await worker.ask('recent.commit', {});
    expect(activeName(worker, windowId)).toBe('a');
    expect(popups(worker)).toHaveLength(0);
    expect(await walkOf(worker)).toBeUndefined();
  });

  it('the picker’s arrow keys step both ways, a click picks any row, and Escape goes back to where the walk began', async () => {
    const { worker, windowId, ids, advance } = await visited();
    worker.fake.pressCommand('tab.showRecent');
    await worker.settle();
    advance(100);
    worker.fake.pressCommand('tab.showRecent');
    await worker.settle();
    await worker.ask('recent.step', { direction: -1 });
    expect((await walkOf(worker))?.index).toBe(1);
    await worker.ask('recent.step', { direction: -1 });
    await worker.ask('recent.step', { direction: -1 });
    expect((await walkOf(worker))?.index).toBe(3);

    await worker.ask('recent.cancel', { restore: true });
    expect(activeName(worker, windowId)).toBe('d');
    expect(popups(worker)).toHaveLength(0);

    // Again, and this time a row is clicked.
    advance(60_000);
    worker.fake.pressCommand('tab.showRecent');
    await worker.settle();
    advance(100);
    worker.fake.pressCommand('tab.showRecent');
    await worker.settle();
    await worker.ask('recent.commit', { tabId: ids.b! });
    expect(activeName(worker, windowId)).toBe('b');
  });

  it('lists tabs from every Space and window, and switching shows the tab’s Space', async () => {
    const { worker, windowId, ids, advance } = await visited();
    const work = await worker.ask('space.create', { name: 'Work' });
    await worker.ask('tab.moveToSpace', { tabId: ids.a!, spaceId: work.id });
    const second = worker.fake.seedWindow(['https://other.example.org/']);
    await worker.ask('state.sync', {});
    const otherTab = worker.fake.tabsIn(second.id)[0]!.id;
    worker.fake.userFocusesWindow(windowId);
    await worker.settle();
    // From the command bar there is no key held: the picker opens at once and waits.
    await worker.ask('command.run', { id: 'tab.showRecent', tabId: ids.d!, windowId });
    const walk = await walkOf(worker);
    expect(walk).toMatchObject({ byKey: false, index: 1, surface: 'window' });
    expect(walk?.tabIds).toEqual(expect.arrayContaining([ids.a, ids.b, ids.c, ids.d, otherTab]));
    expect(activeName(worker, windowId)).toBe('d');

    await worker.ask('recent.commit', { tabId: ids.a! });
    expect(activeName(worker, windowId)).toBe('a');
    expect((await worker.live()).windows[windowId]?.activeSpaceId).toBe(work.id);
    void advance;
  });

  it('is drawn over the page where the user has allowed it, and the page’s script can only end the walk of its own tab', async () => {
    const { worker, windowId, ids, advance } = await visited();
    worker.fake.userGrants('activeTab', 'scripting');
    worker.fake.pressCommand('tab.showRecent');
    await worker.settle();
    advance(150);
    worker.fake.pressCommand('tab.showRecent');
    await worker.settle();
    expect(popups(worker)).toHaveLength(0);
    // Drawn in the tab the first press went to, which is the tab on screen now.
    expect(worker.fake.injected.at(-1)).toEqual({ tabId: ids.c, files: ['content/recent-overlay.js'] });
    expect(await walkOf(worker)).toMatchObject({ surface: 'overlay', surfaceTabId: ids.c, index: 2 });
    const { readHandoff } = await import('../../src/background/panel');
    expect((await readHandoff()).recentOverlay).toMatchObject({ tabId: ids.c });

    // Another tab's script says "released": nothing happens.
    await fromTab(worker.fake, ids.a!, 'recent.release', {});
    expect(await walkOf(worker)).toBeDefined();
    expect(activeName(worker, windowId)).toBe('c');
    // The overlay's own tab says it: the walk ends on the chosen tab, the overlay is told to go, the ticket is spent.
    await fromTab(worker.fake, ids.c!, 'recent.release', {});
    expect(activeName(worker, windowId)).toBe('b');
    expect(await walkOf(worker)).toBeUndefined();
    expect(worker.fake.messages).toContainEqual({ tabId: ids.c, message: { lifeboat: 1, kind: 'event', type: 'recent.dismiss', payload: { tabId: ids.c } } });
    expect((await readHandoff()).recentOverlay).toBeUndefined();
  });

  it('falls back to the window where the page cannot be drawn on', async () => {
    const { worker, advance } = await visited();
    worker.fake.userGrants('activeTab', 'scripting');
    worker.fake.refuseInjection = true;
    worker.fake.pressCommand('tab.showRecent');
    await worker.settle();
    advance(150);
    worker.fake.pressCommand('tab.showRecent');
    await worker.settle();
    expect(popups(worker)).toHaveLength(1);
    expect((await walkOf(worker))?.surface).toBe('window');
  });

  it('closing the picker’s window by hand ends the walk; with one tab there is nothing to walk', async () => {
    const { worker, advance } = await visited();
    worker.fake.pressCommand('tab.showRecent');
    await worker.settle();
    advance(150);
    worker.fake.pressCommand('tab.showRecent');
    await worker.settle();
    worker.fake.userClosesWindow(popups(worker)[0]!.id);
    await worker.settle();
    expect(await walkOf(worker)).toBeUndefined();

    const lone = await setUp(['a']);
    lone.worker.fake.pressCommand('tab.showRecent');
    await lone.worker.settle();
    expect(await walkOf(lone.worker)).toBeUndefined();
    expect(popups(lone.worker)).toHaveLength(0);
  });

  it('is gone, command and all, while the feature is switched off', async () => {
    const { worker, windowId } = await visited();
    await worker.ask('settings.setModule', { id: 'recentTabs', on: false });
    worker.fake.pressCommand('tab.showRecent');
    await worker.settle();
    expect(activeName(worker, windowId)).toBe('d');
    expect(await walkOf(worker)).toBeUndefined();
  });
});

describe('bookmarks and history for a paired app (X9.2)', () => {
  async function withSources() {
    const made = await setUp(['a']);
    made.worker.fake.bookmarkNodes = [
      { id: '1', title: 'Lifeboat drills', url: 'https://drills.example.org/lifeboat' },
      { id: '2', title: 'Lifeboat folder' },
      { id: '3', title: 'Lifeboat settings', url: 'chrome://settings/' },
      { id: '4', title: 'Unrelated', url: 'https://example.com/' },
    ];
    made.worker.fake.historyItems = [
      { id: '1', title: 'Lifeboat history', url: 'https://history.example.org/lifeboat', lastVisitTime: Date.UTC(2026, 10, 1, 8, 0, 0) },
      { id: '2', title: 'Lifeboat news', url: 'https://news.example.org/lifeboat', lastVisitTime: Date.UTC(2026, 10, 20, 8, 0, 0) },
      { id: '3', title: 'Elsewhere', url: 'https://example.com/', lastVisitTime: Date.UTC(2026, 10, 21, 8, 0, 0) },
    ];
    const { runRemoteCommand } = await import('../../src/background/runtime');
    return { ...made, run: runRemoteCommand };
  }

  it('answers "unsupported" until the user has turned each source on and the browser has granted it', async () => {
    const { worker, run } = await withSources();
    await expect(run('bookmarks.search', { query: 'lifeboat', limit: 20 })).rejects.toMatchObject({ code: 'unsupported' });
    await expect(run('history.search', { query: 'lifeboat', limit: 20 })).rejects.toMatchObject({ code: 'unsupported' });
    // The setting alone is not enough: the browser's permission is the other half.
    await worker.ask('settings.set', { patch: { bookmarksInCommandBar: true, historyInCommandBar: true } });
    await expect(run('bookmarks.search', { query: 'lifeboat', limit: 20 })).rejects.toMatchObject({ code: 'unsupported' });
    // And the permission alone is not enough either.
    await worker.ask('settings.set', { patch: { bookmarksInCommandBar: false, historyInCommandBar: false } });
    worker.fake.userGrants('bookmarks', 'history');
    await expect(run('history.search', { query: 'lifeboat', limit: 20 })).rejects.toMatchObject({ code: 'unsupported' });
  });

  it('answers with what the browser finds once both are on, and keeps none of it', async () => {
    const { worker, run } = await withSources();
    worker.fake.userGrants('bookmarks', 'history');
    await worker.ask('settings.set', { patch: { bookmarksInCommandBar: true, historyInCommandBar: true } });
    const stored = JSON.stringify(worker.fake.local.data);
    expect(await run('bookmarks.search', { query: 'lifeboat', limit: 20 })).toEqual({ items: [{ title: 'Lifeboat drills', url: 'https://drills.example.org/lifeboat' }] });
    expect(await run('history.search', { query: 'lifeboat', limit: 20 })).toEqual({
      items: [
        { title: 'Lifeboat news', url: 'https://news.example.org/lifeboat', lastVisited: '2026-11-20T08:00:00Z' },
        { title: 'Lifeboat history', url: 'https://history.example.org/lifeboat', lastVisited: '2026-11-01T08:00:00Z' },
      ],
    });
    expect(await run('history.search', { query: 'lifeboat', limit: 1 })).toMatchObject({ items: [{ title: 'Lifeboat news' }] });
    await expect(run('bookmarks.search', { limit: 5 })).rejects.toMatchObject({ code: 'badArguments' });
    expect(JSON.stringify(worker.fake.local.data)).toBe(stored);

    // One source can be on without the other.
    await worker.ask('settings.set', { patch: { historyInCommandBar: false } });
    await expect(run('history.search', { query: 'lifeboat', limit: 20 })).rejects.toMatchObject({ code: 'unsupported' });
    expect(await run('bookmarks.search', { query: 'unrelated' })).toEqual({ items: [{ title: 'Unrelated', url: 'https://example.com/' }] });
  });
});
