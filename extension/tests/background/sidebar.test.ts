/** Favorites, pinned items and open tabs (F4), driven through the bus exactly as the sidebar does. */
import { describe, expect, it } from 'vitest';
import { boot, spaceIds } from '../helpers/worker';

async function setUp(urls = ['https://start.example.com/', 'https://news.example.com/story']) {
  const worker = await boot({ windows: [urls] });
  const spaceId = spaceIds(await worker.doc())['Personal'] as string;
  const windowId = [...worker.fake.windows.keys()][0] as number;
  return { worker, spaceId, windowId };
}

const tabsAt = (worker: Awaited<ReturnType<typeof boot>>, url: string) => [...worker.fake.tabs.values()].filter((tab) => tab.url === url);

describe('opening an item', () => {
  it('opens a closed pinned item in one tab, and a second click jumps to that same tab (F4 acceptance 1)', async () => {
    const { worker, spaceId, windowId } = await setUp();
    const mail = await worker.ask('item.create', { kind: 'pin', spaceId, title: 'Mail', url: 'https://mail.example.com/inbox' });
    expect(tabsAt(worker, 'https://mail.example.com/inbox')).toHaveLength(0);

    await worker.ask('item.open', { id: mail.id, windowId });
    const [tab] = tabsAt(worker, 'https://mail.example.com/inbox');
    expect(tab).toBeDefined();
    expect(tab!.active).toBe(true);
    expect((await worker.live()).tabs[tab!.id]).toMatchObject({ itemId: mail.id, spaceId });

    // From another tab.
    worker.fake.userActivates(worker.fake.tabsIn(windowId)[0]!.id);
    await worker.settle();
    expect(worker.fake.activeTab(windowId)!.id).not.toBe(tab!.id);
    await worker.ask('item.open', { id: mail.id, windowId });
    expect(tabsAt(worker, 'https://mail.example.com/inbox')).toHaveLength(1);
    expect(worker.fake.activeTab(windowId)!.id).toBe(tab!.id);
  });

  it('never gives an item two tabs, even when asked twice at once', async () => {
    const { worker, spaceId, windowId } = await setUp();
    const mail = await worker.ask('item.create', { kind: 'pin', spaceId, title: 'Mail', url: 'https://mail.example.com/' });
    await worker.ask('item.open', { id: mail.id, windowId });
    await Promise.all([worker.ask('item.open', { id: mail.id, windowId }), worker.ask('item.open', { id: mail.id, windowId })]);
    expect(tabsAt(worker, 'https://mail.example.com/')).toHaveLength(1);
  });

  it('opens a pinned item of another Space in that Space, and enters it', async () => {
    const { worker, windowId } = await setUp();
    const work = await worker.ask('space.create', { name: 'Work' });
    const wiki = await worker.ask('item.create', { kind: 'pin', spaceId: work.id, title: 'Wiki', url: 'https://wiki.example.com/' });
    await worker.ask('item.open', { id: wiki.id, windowId });
    const live = await worker.live();
    const [tab] = tabsAt(worker, 'https://wiki.example.com/');
    expect(live.tabs[tab!.id]!.spaceId).toBe(work.id);
    expect(live.windows[windowId]!.activeSpaceId).toBe(work.id);
  });

  it('opens a favorite in the Space being shown', async () => {
    const { worker, windowId } = await setUp();
    const work = await worker.ask('space.create', { name: 'Work', activate: true, windowId });
    const fav = await worker.ask('item.create', { kind: 'favorite', spaceId: null, title: 'Chat', url: 'https://chat.example.com/' });
    await worker.ask('item.open', { id: fav.id, windowId });
    const [tab] = tabsAt(worker, 'https://chat.example.com/');
    expect((await worker.live()).tabs[tab!.id]).toMatchObject({ spaceId: work.id, itemId: fav.id });
  });

  it('a click on a folder collapses and expands it', async () => {
    const { worker, spaceId } = await setUp();
    const folder = await worker.ask('item.create', { kind: 'folder', spaceId, title: 'Reading' });
    await worker.ask('item.open', { id: folder.id });
    expect((await worker.doc()).items.find((i) => i.id === folder.id)!.collapsed).toBe(true);
    await worker.ask('item.open', { id: folder.id });
    expect((await worker.doc()).items.find((i) => i.id === folder.id)!.collapsed).toBe(false);
  });

  it('closing a pinned item\'s tab keeps the item, shown as closed, and does not archive it (F4 requirement 4)', async () => {
    const { worker, spaceId, windowId } = await setUp();
    const mail = await worker.ask('item.create', { kind: 'pin', spaceId, title: 'Mail', url: 'https://mail.example.com/' });
    await worker.ask('item.open', { id: mail.id, windowId });
    const [tab] = tabsAt(worker, 'https://mail.example.com/');
    worker.fake.userClosesTab(tab!.id);
    await worker.settle();
    expect((await worker.doc()).items.some((i) => i.id === mail.id)).toBe(true);
    expect(Object.values((await worker.live()).tabs).some((t) => t.itemId === mail.id)).toBe(false);
    expect(await worker.archive()).toHaveLength(0);
  });
});

describe('the pinned address', () => {
  it('returns a tab that has wandered off to the pinned address (F4 acceptance 4)', async () => {
    const { worker, spaceId, windowId } = await setUp();
    const mail = await worker.ask('item.create', { kind: 'pin', spaceId, title: 'Mail', url: 'https://mail.example.com/inbox' });
    await worker.ask('item.open', { id: mail.id, windowId });
    const [tab] = tabsAt(worker, 'https://mail.example.com/inbox');
    worker.fake.userNavigates(tab!.id, 'https://elsewhere.example.org/page', 'Elsewhere');
    await worker.settle();
    // The item still remembers its own address and name.
    const item = (await worker.doc()).items.find((i) => i.id === mail.id)!;
    expect(item.url).toBe('https://mail.example.com/inbox');
    expect(item.title).toBe('Mail');
    expect((await worker.live()).tabs[tab!.id]!.itemId).toBe(mail.id);

    await worker.ask('item.returnToPinned', { id: mail.id });
    expect(worker.fake.tabs.get(tab!.id)!.url).toBe('https://mail.example.com/inbox');
  });

  it('keeps the page title of a pinned item fresh, but never over a custom name (F4 requirement 7)', async () => {
    const { worker, spaceId, windowId } = await setUp();
    const mail = await worker.ask('item.create', { kind: 'pin', spaceId, title: 'Mail', url: 'https://mail.example.com/' });
    await worker.ask('item.open', { id: mail.id, windowId });
    const [tab] = tabsAt(worker, 'https://mail.example.com/');
    worker.fake.userNavigates(tab!.id, 'https://mail.example.com/', 'Inbox (3)');
    await worker.settle();
    expect((await worker.doc()).items.find((i) => i.id === mail.id)!.title).toBe('Inbox (3)');

    await worker.ask('item.rename', { id: mail.id, name: 'My mail' });
    worker.fake.userNavigates(tab!.id, 'https://mail.example.com/', 'Inbox (4)');
    await worker.settle();
    const item = (await worker.doc()).items.find((i) => i.id === mail.id)!;
    expect(item.customTitle).toBe('My mail');
    expect(item.title).toBe('Inbox (4)');
  });

  it('does not take the address the browser shows for a loading or unreachable page as the item\'s title', async () => {
    const { worker, spaceId, windowId } = await setUp();
    const board = await worker.ask('item.create', { kind: 'pin', spaceId, title: 'Issue tracker', url: 'https://tracker.example.com/board' });
    await worker.ask('item.open', { id: board.id, windowId });
    const [tab] = tabsAt(worker, 'https://tracker.example.com/board');
    for (const shown of ['tracker.example.com/board', 'tracker.example.com', 'https://tracker.example.com/board']) {
      worker.fake.userNavigates(tab!.id, 'https://tracker.example.com/board', shown);
      await worker.settle();
      expect((await worker.doc()).items.find((i) => i.id === board.id)!.title).toBe('Issue tracker');
    }
    worker.fake.userNavigates(tab!.id, 'https://tracker.example.com/board', 'Board · Tracker');
    await worker.settle();
    expect((await worker.doc()).items.find((i) => i.id === board.id)!.title).toBe('Board · Tracker');
  });
});

describe('pinning and unpinning', () => {
  it('pinning an open tab makes it the item\'s tab, and Clear no longer removes it (F4 acceptance 2)', async () => {
    const { worker, spaceId, windowId } = await setUp(['https://start.example.com/', 'https://news.example.com/story', 'https://other.example.com/']);
    const news = worker.fake.tabsIn(windowId)[1]!;
    const item = await worker.ask('tab.pin', { tabId: news.id });
    expect(item).toMatchObject({ kind: 'pin', spaceId, url: 'https://news.example.com/story' });
    expect((await worker.live()).tabs[news.id]!.itemId).toBe(item.id);

    const undo = await worker.ask('sidebar.clear', { spaceId });
    expect(undo!.label).toBe('Cleared 1 tab');
    expect(worker.fake.tabs.has(news.id)).toBe(true); // Pinned: stays.
    expect(worker.fake.activeTab(windowId)!.url).toBe('https://start.example.com/'); // Active: stays.
    expect(tabsAt(worker, 'https://other.example.com/')).toHaveLength(0);
    expect((await worker.archive()).map((e) => [e.url, e.reason])).toEqual([['https://other.example.com/', 'clear']]);
  });

  it('pinning the same address twice in a Space gives one item', async () => {
    const { worker, windowId } = await setUp(['https://a.example.com/', 'https://a.example.com/#top']);
    const [first, second] = worker.fake.tabsIn(windowId);
    const one = await worker.ask('tab.pin', { tabId: first!.id });
    const two = await worker.ask('tab.pin', { tabId: second!.id });
    expect(two.id).toBe(one.id);
    const live = await worker.live();
    expect(Object.values(live.tabs).filter((t) => t.itemId === one.id)).toHaveLength(1);
  });

  it('pins into a folder at a given place, which is how a drag onto a folder is carried out', async () => {
    const { worker, spaceId, windowId } = await setUp();
    const folder = await worker.ask('item.create', { kind: 'folder', spaceId, title: 'Reading' });
    const news = worker.fake.tabsIn(windowId)[1]!;
    const item = await worker.ask('tab.pin', { tabId: news.id, parentId: folder.id, index: 0 });
    expect(item.parentId).toBe(folder.id);
  });

  it('adds a tab to Favorites, and refuses a thirteenth', async () => {
    const { worker, windowId } = await setUp();
    for (let i = 0; i < 12; i++) await worker.ask('item.create', { kind: 'favorite', spaceId: null, title: `F${i}`, url: `https://f${i}.example.com/` });
    await expect(worker.ask('tab.pin', { tabId: worker.fake.tabsIn(windowId)[1]!.id, kind: 'favorite' })).rejects.toMatchObject({ code: 'favoritesFull' });
    expect((await worker.doc()).items.filter((i) => i.kind === 'favorite')).toHaveLength(12);
  });

  it('unpinning keeps the tab open as an ordinary tab, and Undo pins it again', async () => {
    const { worker, windowId } = await setUp();
    const news = worker.fake.tabsIn(windowId)[1]!;
    const item = await worker.ask('tab.pin', { tabId: news.id });
    const undo = await worker.ask('item.unpin', { id: item.id });
    expect(worker.fake.tabs.has(news.id)).toBe(true);
    expect((await worker.live()).tabs[news.id]!.itemId).toBeNull();
    expect((await worker.doc()).items).toHaveLength(0);
    expect((await worker.doc()).tombstones.map((t) => t.id)).toContain(item.id);

    expect(await worker.ask('undo.run', { id: undo!.id })).toBe(true);
    expect((await worker.doc()).items.map((i) => i.id)).toEqual([item.id]);
    expect((await worker.live()).tabs[news.id]!.itemId).toBe(item.id);
  });

  it('deleting a folder removes what is inside it, and Undo brings all of it back', async () => {
    const { worker, spaceId } = await setUp();
    const folder = await worker.ask('item.create', { kind: 'folder', spaceId, title: 'Reading' });
    const inner = await worker.ask('item.create', { kind: 'folder', spaceId, parentId: folder.id, title: 'Later' });
    await worker.ask('item.create', { kind: 'pin', spaceId, parentId: inner.id, title: 'Essay', url: 'https://essay.example.com/' });
    const undo = await worker.ask('item.delete', { id: folder.id });
    expect((await worker.doc()).items).toHaveLength(0);
    await worker.ask('undo.run', { id: undo.id });
    expect((await worker.doc()).items.map((i) => i.title).sort()).toEqual(['Essay', 'Later', 'Reading']);
  });
});

describe('folders and order', () => {
  it('nests folders three deep and refuses a fourth level (F4 requirement 6)', async () => {
    const { worker, spaceId } = await setUp();
    const a = await worker.ask('item.create', { kind: 'folder', spaceId, title: 'A' });
    const b = await worker.ask('item.create', { kind: 'folder', spaceId, parentId: a.id, title: 'B' });
    const c = await worker.ask('item.create', { kind: 'folder', spaceId, parentId: b.id, title: 'C' });
    await expect(worker.ask('item.create', { kind: 'folder', spaceId, parentId: c.id, title: 'D' })).rejects.toMatchObject({ code: 'tooDeep' });
    // A tab can still go inside the third level.
    const pin = await worker.ask('item.create', { kind: 'pin', spaceId, parentId: c.id, title: 'Deep', url: 'https://deep.example.com/' });
    expect(pin.parentId).toBe(c.id);
    // A folder cannot be moved inside itself.
    await expect(worker.ask('item.move', { id: a.id, target: { parentId: c.id } })).rejects.toMatchObject({ code: 'cycle' });
  });

  it('reorders pinned items and files them into folders', async () => {
    const { worker, spaceId } = await setUp();
    const one = await worker.ask('item.create', { kind: 'pin', spaceId, title: 'One', url: 'https://one.example.com/' });
    const two = await worker.ask('item.create', { kind: 'pin', spaceId, title: 'Two', url: 'https://two.example.com/' });
    const folder = await worker.ask('item.create', { kind: 'folder', spaceId, title: 'Folder' });
    await worker.ask('item.move', { id: two.id, target: { index: 0 } });
    const { pinnedTree } = await import('../../src/core/document');
    expect(pinnedTree(await worker.doc(), spaceId).map((row) => row.item.title)).toEqual(['Two', 'One', 'Folder']);
    await worker.ask('item.move', { id: one.id, target: { parentId: folder.id, index: 0 } });
    expect(pinnedTree(await worker.doc(), spaceId).map((row) => [row.item.title, row.level])).toEqual([
      ['Two', 1],
      ['Folder', 1],
      ['One', 2],
    ]);
    // A favorite can be made from a pinned item by moving it to the Favorites zone.
    await worker.ask('item.move', { id: two.id, target: { kind: 'favorite', spaceId: null, parentId: null } });
    expect((await worker.doc()).items.find((i) => i.id === two.id)).toMatchObject({ kind: 'favorite', spaceId: null });
  });

  it('reorders open tabs in the browser\'s own tab strip', async () => {
    const { worker, windowId } = await setUp(['https://a.example.com/', 'https://b.example.com/', 'https://c.example.com/']);
    const [a, , c] = worker.fake.tabsIn(windowId);
    await worker.ask('tab.reorder', { tabId: c!.id, beforeTabId: a!.id });
    expect(worker.fake.tabsIn(windowId).map((t) => t.url)).toEqual(['https://c.example.com/', 'https://a.example.com/', 'https://b.example.com/']);
    await worker.ask('tab.reorder', { tabId: c!.id, beforeTabId: null });
    expect(worker.fake.tabsIn(windowId).map((t) => t.url)).toEqual(['https://a.example.com/', 'https://b.example.com/', 'https://c.example.com/']);
  });
});

describe('open tabs', () => {
  it('Clear archives every open tab of the Space except the active one, and Undo reopens them (F4 requirement 8)', async () => {
    const { worker, spaceId, windowId } = await setUp(['https://a.example.com/', 'https://b.example.com/', 'https://c.example.com/']);
    const other = await worker.ask('space.create', { name: 'Work' });
    await worker.ask('tab.moveToSpace', { tabId: worker.fake.tabsIn(windowId)[2]!.id, spaceId: other.id });

    const undo = await worker.ask('sidebar.clear', { spaceId });
    expect(worker.fake.tabsIn(windowId).map((t) => t.url).sort()).toEqual(['https://a.example.com/', 'https://c.example.com/']);
    expect((await worker.archive()).map((e) => e.url)).toEqual(['https://b.example.com/']);

    await worker.ask('undo.run', { id: undo!.id });
    expect(tabsAt(worker, 'https://b.example.com/')).toHaveLength(1);
    expect(await worker.archive()).toHaveLength(0);
    // Nothing to clear: no undo is offered.
    await worker.ask('sidebar.clear', { spaceId });
    expect(await worker.ask('sidebar.clear', { spaceId })).toBeNull();
  });

  it('closing a tab from the sidebar archives it first', async () => {
    const { worker, windowId } = await setUp();
    const news = worker.fake.tabsIn(windowId)[1]!;
    await worker.ask('tab.close', { tabId: news.id });
    expect(worker.fake.tabs.has(news.id)).toBe(false);
    expect((await worker.archive()).map((e) => [e.url, e.reason, e.spaceName])).toEqual([['https://news.example.com/story', 'manual', 'Personal']]);
  });

  it('focuses a tab, and says so when the tab has gone', async () => {
    const { worker, windowId } = await setUp();
    const news = worker.fake.tabsIn(windowId)[1]!;
    await worker.ask('tab.focus', { tabId: news.id });
    expect(worker.fake.activeTab(windowId)!.id).toBe(news.id);
    await expect(worker.ask('tab.focus', { tabId: 99999 })).rejects.toMatchObject({ code: 'noTab' });
  });

  it('opens a new tab in the Space being shown', async () => {
    const { worker, spaceId, windowId } = await setUp();
    await worker.ask('tab.new', { url: 'https://fresh.example.com/', windowId });
    const [tab] = tabsAt(worker, 'https://fresh.example.com/');
    expect((await worker.live()).tabs[tab!.id]).toMatchObject({ spaceId, itemId: null });
  });
});

describe('switching the sidebar module off', () => {
  it('leaves the other modules working', async () => {
    const { worker, windowId } = await setUp();
    await worker.ask('settings.setModule', { id: 'sidebar', on: false });
    await expect(worker.ask('command.run', { id: 'tab.pin', windowId })).rejects.toMatchObject({ code: 'commandOff' });
    const work = await worker.ask('space.create', { name: 'Work' });
    await worker.ask('space.activate', { id: work.id, windowId });
    expect((await worker.live()).windows[windowId]!.activeSpaceId).toBe(work.id);
  });
});
