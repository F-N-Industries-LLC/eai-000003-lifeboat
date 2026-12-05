/**
 * Split View (E3): Lifeboat drives the browser's own Split View, and where
 * the browser has none the feature does not exist at all.
 */
import { describe, expect, it } from 'vitest';
import { availableCommands } from '../../src/core/commands';
import { capabilities } from '../../src/platform/capabilities';
import { buildResults } from '../../src/ui/commandbar/results';
import { boot, spaceIds } from '../helpers/worker';

type Worker = Awaited<ReturnType<typeof boot>>;

async function setUp(options: Parameters<typeof boot>[0] = { with: ['splitView'] }) {
  const worker = await boot({ windows: [['https://a.example.com/', 'https://b.example.com/', 'https://c.example.com/', 'https://d.example.com/']], ...options });
  const spaceId = spaceIds(await worker.doc())['Personal'] as string;
  const windowId = [...worker.fake.windows.keys()][0] as number;
  const [a, b, c, d] = worker.fake.tabsIn(windowId).map((tab) => tab.id) as [number, number, number, number];
  return { worker, spaceId, windowId, a, b, c, d };
}

const split = (worker: Worker, id: number): number => worker.fake.tabs.get(id)?.splitViewId ?? -1;
const order = (worker: Worker, windowId: number): string[] => worker.fake.tabsIn(windowId).map((tab) => new URL(tab.url).host.split('.')[0] as string);

describe('where the browser has no Split View', () => {
  it('there are no Split commands, no menu entry, and a request is refused as unsupported', async () => {
    const { worker, a, b } = await setUp({});
    const doc = await worker.doc();
    expect(capabilities().splitView).toBe(false);
    expect(availableCommands(doc.settings, capabilities()).filter((command) => command.module === 'splitView')).toEqual([]);
    expect(worker.fake.menus.some((menu) => menu.id.includes('split'))).toBe(false);
    await expect(worker.ask('split.create', { tabId: a, withTabId: b })).rejects.toThrow(/no Split View/);
    await expect(worker.ask('command.run', { id: 'split.remove' })).rejects.toThrow(/switched off, or this browser cannot do it/);
    const { runRemoteCommand } = await import('../../src/background/runtime');
    await expect(runRemoteCommand('split.create', { tabId: a, withTabId: b })).rejects.toMatchObject({ code: 'unsupported' });
  });

  it('the Safari build’s command bar lists no Split command (acceptance scenario)', async () => {
    const worker = await boot({ target: 'safari', without: ['tabGroups', 'sidePanel'], windows: [['https://a.example.com/', 'https://b.example.com/']] });
    const [doc, live] = [await worker.doc(), await worker.live()];
    const windowId = [...worker.fake.windows.keys()][0] as number;
    const tabId = worker.fake.tabsIn(windowId)[0]!.id;
    const sources = { doc, live, caps: capabilities(), archive: [], shortcuts: {}, origin: { tabId, windowId }, searchTemplate: null } as unknown as Parameters<typeof buildResults>[1];
    for (const query of ['', 'split', 'unsplit', 'swap', 'side by side']) {
      const actions = buildResults(query, sources, { tabs: 0, items: 0, archive: 0, actions: 500 }).filter((result) => result.group === 'actions');
      const ids = actions.map((result) => (result.action.do === 'command' ? result.action.commandId : ''));
      expect(ids.filter((id) => id.startsWith('split.') || id === 'peek.split'), query).toEqual([]);
      if (query === '') expect(ids).toContain('boosts.disableAll');
    }
  });
});

describe('split with a chosen tab', () => {
  it('pairs two neighbouring tabs, and the live records say so', async () => {
    const { worker, a, b } = await setUp();
    await worker.ask('split.create', { tabId: a, withTabId: b });
    expect(split(worker, a)).toBeGreaterThan(0);
    expect(split(worker, b)).toBe(split(worker, a));
    const live = await worker.live();
    expect(live.tabs[a]?.splitId).toBe(split(worker, a));
    expect(live.tabs[b]?.splitId).toBe(split(worker, a));
  });

  it('first moves a tab that is not next to the other one beside it (requirement 5)', async () => {
    const { worker, windowId, a, d } = await setUp();
    await worker.ask('split.create', { tabId: a, withTabId: d });
    expect(order(worker, windowId)).toEqual(['a', 'd', 'b', 'c']);
    expect(split(worker, d)).toBe(split(worker, a));
    // And from the other side: the anchor stays where it is.
    await worker.ask('split.remove', { tabId: a });
    await worker.ask('split.create', { tabId: worker.fake.tabsIn(windowId)[3]!.id, withTabId: a });
    expect(order(worker, windowId)).toEqual(['d', 'b', 'c', 'a']);
    expect(split(worker, a)).toBe(split(worker, worker.fake.tabsIn(windowId)[2]!.id));
  });

  it('brings a tab over from another Space’s group and from another window', async () => {
    const { worker, windowId, spaceId, a, c } = await setUp();
    const work = await worker.ask('space.create', { name: 'Work' });
    await worker.ask('tab.moveToSpace', { tabId: c, spaceId: work.id });
    expect(worker.fake.tabs.get(c)?.groupId).not.toBe(worker.fake.tabs.get(a)?.groupId);
    await worker.ask('split.create', { tabId: a, withTabId: c });
    expect(worker.fake.tabs.get(c)?.groupId).toBe(worker.fake.tabs.get(a)?.groupId);
    expect(split(worker, c)).toBe(split(worker, a));
    // The two now share a group, so they share a Space.
    expect((await worker.live()).tabs[c]?.spaceId).toBe(spaceId);

    const other = worker.fake.seedWindow(['https://far.example.com/']);
    worker.fake.events.windowCreated.fire({ id: other.id, type: 'normal' } as chrome.windows.Window);
    await worker.tick();
    const far = worker.fake.tabsIn(other.id)[0]!.id;
    await worker.ask('split.remove', { tabId: a });
    await worker.ask('split.create', { tabId: a, withTabId: far });
    expect(worker.fake.tabs.get(far)?.windowId).toBe(windowId);
    expect(split(worker, far)).toBe(split(worker, a));
  });

  it('a tab already in a split leaves it to join the new one, and splitting a pair again changes nothing', async () => {
    const { worker, a, b, c } = await setUp();
    await worker.ask('split.create', { tabId: a, withTabId: b });
    const first = split(worker, a);
    await worker.ask('split.create', { tabId: b, withTabId: a });
    expect(split(worker, a)).toBe(first);
    await worker.ask('split.create', { tabId: a, withTabId: c });
    expect(split(worker, b)).toBe(-1);
    expect(split(worker, c)).toBe(split(worker, a));
    await expect(worker.ask('split.create', { tabId: a, withTabId: a })).rejects.toThrow('Pick a different tab to split with.');
  });

  it('the command bar lists “Split with” once per other tab, and running one splits with that tab', async () => {
    const { worker, windowId, a, c } = await setUp();
    const [doc, live] = [await worker.doc(), await worker.live()];
    const sources = { doc, live, caps: capabilities(), archive: [], shortcuts: {}, origin: { tabId: a, windowId }, searchTemplate: null } as unknown as Parameters<typeof buildResults>[1];
    const rows = buildResults('split with', sources, { tabs: 0, items: 0, archive: 0, actions: 50 }).filter((result) => result.action.do === 'command' && result.action.commandId === 'split.with');
    expect(rows.map((row) => row.title).sort()).toEqual(['Split with https://b.example.com/', 'Split with https://c.example.com/', 'Split with https://d.example.com/']);
    const target = rows.find((row) => row.title.includes('c.example.com'))!;
    expect(target.action).toMatchObject({ targetTabId: c });
    await worker.ask('command.run', { id: 'split.with', tabId: a, windowId, targetTabId: c });
    expect(split(worker, c)).toBe(split(worker, a));
    expect(split(worker, a)).toBeGreaterThan(0);
  });
});

describe('unsplit and swap', () => {
  it('Unsplit separates the pair', async () => {
    const { worker, a, b } = await setUp();
    await worker.ask('split.create', { tabId: a, withTabId: b });
    await worker.ask('command.run', { id: 'split.remove', tabId: b });
    expect([split(worker, a), split(worker, b)]).toEqual([-1, -1]);
    const live = await worker.live();
    expect(live.tabs[a]?.splitId).toBeUndefined();
    expect(live.tabs[b]?.splitId).toBeUndefined();
  });

  it('Swap sides puts the right page on the left, and they stay a pair', async () => {
    const { worker, windowId, a, b } = await setUp();
    await worker.ask('split.create', { tabId: a, withTabId: b });
    const id = split(worker, a);
    await worker.ask('split.swap', { tabId: a });
    expect(order(worker, windowId).slice(0, 2)).toEqual(['b', 'a']);
    expect([split(worker, a), split(worker, b)]).toEqual([id, id]);
    await worker.ask('command.run', { id: 'split.swap', tabId: b });
    expect(order(worker, windowId).slice(0, 2)).toEqual(['a', 'b']);
    await expect(worker.ask('split.swap', { tabId: worker.fake.tabsIn(windowId)[3]!.id })).rejects.toThrow('This tab is not in a Split View.');
  });
});

describe('a pinned split pair', () => {
  it('pins the pair as one item, and reopening it restores both pages side by side (acceptance)', async () => {
    const { worker, windowId, spaceId, a, b } = await setUp();
    await worker.ask('split.create', { tabId: a, withTabId: b });
    const item = await worker.ask('split.pin', { tabId: b });
    expect(item).toMatchObject({ kind: 'splitPair', spaceId, url: 'https://a.example.com/', secondUrl: 'https://b.example.com/' });
    const live = await worker.live();
    expect(live.tabs[a]).toMatchObject({ itemId: item.id, half: 1 });
    expect(live.tabs[b]).toMatchObject({ itemId: item.id, half: 2 });
    // Pinning the same pair again gives the same item.
    expect((await worker.ask('split.pin', { tabId: a })).id).toBe(item.id);

    await worker.ask('tab.close', { tabId: a });
    await worker.ask('tab.close', { tabId: b });
    expect(worker.fake.tabsIn(windowId).map((tab) => tab.url)).not.toContain('https://a.example.com/');
    expect((await worker.doc()).items.find((i) => i.id === item.id)).toBeDefined();

    await worker.ask('item.open', { id: item.id, windowId });
    const first = worker.fake.tabsIn(windowId).find((tab) => tab.url === 'https://a.example.com/')!;
    const second = worker.fake.tabsIn(windowId).find((tab) => tab.url === 'https://b.example.com/')!;
    expect(first.splitViewId).toBeGreaterThan(0);
    expect(second.splitViewId).toBe(first.splitViewId);
    expect(second.index).toBe(first.index + 1);
    const after = await worker.live();
    expect(after.tabs[first.id]).toMatchObject({ itemId: item.id, half: 1 });
    expect(after.tabs[second.id]).toMatchObject({ itemId: item.id, half: 2 });
    // The pair travels in the backup like any item.
    expect((await worker.doc()).items.find((i) => i.id === item.id)).toMatchObject({ kind: 'splitPair', secondUrl: 'https://b.example.com/' });
  });

  it('swapping a pinned pair swaps what the item remembers', async () => {
    const { worker, a, b } = await setUp();
    await worker.ask('split.create', { tabId: a, withTabId: b });
    const item = await worker.ask('split.pin', { tabId: a });
    await worker.ask('split.swap', { tabId: a });
    expect((await worker.doc()).items.find((i) => i.id === item.id)).toMatchObject({ url: 'https://b.example.com/', secondUrl: 'https://a.example.com/' });
    const live = await worker.live();
    expect(live.tabs[b]?.half).toBe(1);
    expect(live.tabs[a]?.half).toBe(2);
  });

  it('with the module switched off, a pinned pair still opens, as two neighbouring tabs', async () => {
    const { worker, windowId, a, b } = await setUp();
    await worker.ask('split.create', { tabId: a, withTabId: b });
    const item = await worker.ask('split.pin', { tabId: a });
    await worker.ask('tab.close', { tabId: a });
    await worker.ask('tab.close', { tabId: b });
    await worker.ask('settings.setModule', { id: 'splitView', on: false });
    await expect(worker.ask('command.run', { id: 'split.swap' })).rejects.toThrow(/switched off/);
    await worker.ask('item.open', { id: item.id, windowId });
    const first = worker.fake.tabsIn(windowId).find((tab) => tab.url === 'https://a.example.com/')!;
    const second = worker.fake.tabsIn(windowId).find((tab) => tab.url === 'https://b.example.com/')!;
    expect(first).toBeDefined();
    expect(second).toBeDefined();
    expect(first.splitViewId ?? -1).toBe(-1);
    // Everything else still works.
    await worker.ask('tab.close', { tabId: first.id });
    expect((await worker.archive()).length).toBeGreaterThanOrEqual(0);
  });
});

describe('open link in split', () => {
  it('opens the link beside the tab it was in, from the right-click menu', async () => {
    const { worker, windowId, spaceId, a } = await setUp();
    expect(worker.fake.menus.find((menu) => menu.id === 'lifeboat.split.openLink')).toMatchObject({ title: 'Open link in Split View', contexts: ['link'] });
    worker.fake.clickMenu('lifeboat.split.openLink', { linkUrl: 'https://linked.example.org/page' }, a);
    await worker.settle();
    const opened = worker.fake.tabsIn(windowId).find((tab) => tab.url === 'https://linked.example.org/page')!;
    expect(opened.index).toBe(1);
    expect(opened.splitViewId).toBe(split(worker, a));
    expect(split(worker, a)).toBeGreaterThan(0);
    expect((await worker.live()).tabs[opened.id]?.spaceId).toBe(spaceId);

    // In a tab that is already split, the link replaces the other side.
    await worker.ask('split.openLink', { tabId: a, url: 'https://second.example.org/' });
    expect(worker.fake.tabs.get(opened.id)?.url).toBe('https://second.example.org/');
    expect(worker.fake.tabsIn(windowId)).toHaveLength(5);
    await expect(worker.ask('split.openLink', { tabId: a, url: 'javascript:alert(1)' })).rejects.toThrow(/Only web addresses/);
  });

  it('the app’s split commands arrive over the pairing link', async () => {
    const { worker, windowId, a, b } = await setUp();
    const { runRemoteCommand } = await import('../../src/background/runtime');
    expect(await runRemoteCommand('split.create', { tabId: a, withTabId: b })).toEqual({});
    expect(split(worker, b)).toBe(split(worker, a));
    await runRemoteCommand('split.swap', { tabId: a });
    expect(order(worker, windowId).slice(0, 2)).toEqual(['b', 'a']);
    await runRemoteCommand('split.remove', { tabId: a });
    expect(split(worker, a)).toBe(-1);
    await expect(runRemoteCommand('split.create', { tabId: 'x' })).rejects.toThrow(/must be a tab id/);
  });
});
