/**
 * Spaces in the extension (F3 as adapted by E1 requirement 3): a Space is a
 * set of tab groups in the current window; entering one collapses the others'
 * groups and expands its own.
 */
import { describe, expect, it } from 'vitest';
import { boot, spaceIds } from '../helpers/worker';

async function twoSpaces() {
  const worker = await boot({ windows: [['https://mail.example.com/', 'https://news.example.com/']] });
  const work = await worker.ask('space.create', { name: 'Work', color: '#1A73E8', icon: '💼' });
  const personal = spaceIds(await worker.doc())['Personal'] as string;
  const [win] = [...worker.fake.windows.values()];
  return { worker, work, personal, windowId: (win as { id: number }).id };
}

describe('first run', () => {
  it('creates one Space and groups the tabs that are already open under it', async () => {
    const worker = await boot({ windows: [['https://a.example.com/', 'https://b.example.com/']] });
    const doc = await worker.doc();
    expect(doc.spaces.map((s) => s.name)).toEqual(['Personal']);
    const [win] = [...worker.fake.windows.values()];
    const groups = worker.fake.groupsIn(win!.id);
    expect(groups).toHaveLength(1);
    expect(groups[0]!.title).toBe('Personal');
    expect(worker.fake.tabsInGroup(groups[0]!.id)).toHaveLength(2);
    const live = await worker.live();
    expect(Object.values(live.tabs).every((tab) => tab.spaceId === doc.spaces[0]!.id)).toBe(true);
  });

  it('starts the minute alarm and lets the toolbar button open the side panel', async () => {
    const worker = await boot();
    expect(worker.fake.alarms.get('lifeboat.tick')?.periodInMinutes).toBe(1);
    expect(worker.fake.panelBehavior).toEqual({ openPanelOnActionClick: true });
  });

  it('never tracks a private window', async () => {
    const worker = await boot({ install: false });
    worker.fake.seedWindow(['https://secret.example.com/'], { incognito: true });
    worker.fake.events.installed.fire({ reason: 'install' });
    await worker.settle();
    const live = await worker.live();
    expect(Object.values(live.tabs).some((tab) => tab.url.includes('secret'))).toBe(false);
    expect(JSON.stringify(worker.fake.local.data)).not.toContain('secret.example.com');
  });
});

describe('entering a Space', () => {
  it('collapses the other Space\'s groups and expands its own (E1 acceptance)', async () => {
    const { worker, work, personal, windowId } = await twoSpaces();
    await worker.ask('space.activate', { id: work.id, windowId });

    const groups = worker.fake.groupsIn(windowId);
    const live = await worker.live();
    const ofWork = groups.filter((g) => live.groups[g.id] === work.id);
    const ofPersonal = groups.filter((g) => live.groups[g.id] === personal);
    expect(ofWork).toHaveLength(1);
    expect(ofWork[0]!.title).toBe('💼 Work');
    expect(ofWork[0]!.color).toBe('blue');
    expect(ofWork[0]!.collapsed).toBe(false);
    expect(ofPersonal.every((g) => g.collapsed)).toBe(true);
    expect(live.windows[windowId]!.activeSpaceId).toBe(work.id);
    // The empty Space was given a tab to show, and that tab is the active one.
    const active = worker.fake.activeTab(windowId)!;
    expect(live.tabs[active.id]!.spaceId).toBe(work.id);

    await worker.ask('space.activate', { id: personal, windowId });
    const after = worker.fake.groupsIn(windowId);
    const liveAfter = await worker.live();
    expect(after.find((g) => liveAfter.groups[g.id] === personal)!.collapsed).toBe(false);
    expect(after.find((g) => liveAfter.groups[g.id] === work.id)!.collapsed).toBe(true);
    expect(liveAfter.tabs[worker.fake.activeTab(windowId)!.id]!.spaceId).toBe(personal);
  });

  it('switches back to the tab that was last used in that Space', async () => {
    const { worker, work, personal, windowId } = await twoSpaces();
    const second = worker.fake.tabsIn(windowId)[1]!;
    worker.fake.userActivates(second.id);
    await worker.settle();
    await worker.ask('space.activate', { id: work.id, windowId });
    await worker.ask('space.activate', { id: personal, windowId });
    expect(worker.fake.activeTab(windowId)!.id).toBe(second.id);
  });

  it('is idempotent: entering the Space already shown changes nothing', async () => {
    const { worker, work, windowId } = await twoSpaces();
    await worker.ask('space.activate', { id: work.id, windowId });
    const before = JSON.stringify([[...worker.fake.tabs.values()], [...worker.fake.groups.values()]]);
    await worker.ask('space.activate', { id: work.id, windowId });
    await worker.ask('space.activate', { id: work.id, windowId });
    expect(JSON.stringify([[...worker.fake.tabs.values()], [...worker.fake.groups.values()]])).toBe(before);
  });

  it('follows the active tab: clicking a tab in another Space\'s group enters that Space', async () => {
    const { worker, work, personal, windowId } = await twoSpaces();
    await worker.ask('space.activate', { id: work.id, windowId });
    const personalTab = worker.fake.tabsIn(windowId).find((tab) => tab.url.includes('mail'))!;
    worker.fake.userActivates(personalTab.id);
    await worker.settle();
    const live = await worker.live();
    expect(live.windows[windowId]!.activeSpaceId).toBe(personal);
    expect(worker.fake.groupsIn(windowId).find((g) => live.groups[g.id] === work.id)!.collapsed).toBe(true);
  });

  it('next, previous and number shortcuts walk the Spaces in order and wrap round', async () => {
    const { worker, work, personal, windowId } = await twoSpaces();
    const third = await worker.ask('space.create', { name: 'Reading' });
    const shown = async () => (await worker.live()).windows[windowId]!.activeSpaceId;
    expect(await shown()).toBe(personal);
    await worker.ask('command.run', { id: 'space.next', windowId });
    expect(await shown()).toBe(work.id);
    await worker.ask('command.run', { id: 'space.next', windowId });
    expect(await shown()).toBe(third.id);
    await worker.ask('command.run', { id: 'space.next', windowId });
    expect(await shown()).toBe(personal);
    await worker.ask('command.run', { id: 'space.previous', windowId });
    expect(await shown()).toBe(third.id);
    await worker.ask('command.run', { id: 'space.switch2', windowId });
    expect(await shown()).toBe(work.id);
    await worker.ask('command.run', { id: 'space.switch9', windowId }); // No ninth Space: nothing happens.
    expect(await shown()).toBe(work.id);
  });
});

describe('tabs and Spaces', () => {
  it('a tab opened while a Space is active joins that Space', async () => {
    const { worker, work, windowId } = await twoSpaces();
    await worker.ask('space.activate', { id: work.id, windowId });
    const tab = worker.fake.userOpensTab(windowId, 'https://docs.example.com/spec');
    await worker.settle();
    const live = await worker.live();
    expect(live.tabs[tab.id]!.spaceId).toBe(work.id);
    expect(live.groups[tab.groupId]).toBe(work.id);
  });

  it('moves a tab to another Space, into that Space\'s group', async () => {
    const { worker, work, windowId } = await twoSpaces();
    const news = worker.fake.tabsIn(windowId).find((tab) => tab.url.includes('news'))!;
    await worker.ask('tab.moveToSpace', { tabId: news.id, spaceId: work.id });
    const live = await worker.live();
    expect(live.tabs[news.id]!.spaceId).toBe(work.id);
    expect(live.groups[news.groupId]).toBe(work.id);
    // The window still shows Personal, so the moved tab's group is tucked away.
    expect(worker.fake.groups.get(news.groupId)!.collapsed).toBe(true);
  });

  it('dragging a tab into another Space\'s group in the tab strip moves it to that Space', async () => {
    const { worker, work, windowId } = await twoSpaces();
    const news = worker.fake.tabsIn(windowId).find((tab) => tab.url.includes('news'))!;
    await worker.ask('tab.moveToSpace', { tabId: news.id, spaceId: work.id });
    const mail = worker.fake.tabsIn(windowId).find((tab) => tab.url.includes('mail'))!;
    await worker.fake.chrome.tabs.group({ tabIds: [mail.id], groupId: news.groupId });
    await worker.settle();
    expect((await worker.live()).tabs[mail.id]!.spaceId).toBe(work.id);
  });

  it('waits out a tab drag instead of failing', async () => {
    const { worker, work, windowId } = await twoSpaces();
    worker.fake.dragging = true;
    setTimeout(() => {
      worker.fake.dragging = false;
    }, 150);
    const news = worker.fake.tabsIn(windowId).find((tab) => tab.url.includes('news'))!;
    await worker.ask('tab.moveToSpace', { tabId: news.id, spaceId: work.id });
    expect((await worker.live()).groups[news.groupId]).toBe(work.id);
  });
});

describe('where the browser places new tabs itself and makes no group of one tab (Vivaldi 8.3, Opera 141)', () => {
  async function vivaldi(urls: string[]) {
    const worker = await boot({ install: false, windows: [urls] });
    worker.fake.newTabsBesideActive = true;
    worker.fake.ignoresCreateIndex = true;
    worker.fake.noSingleTabGroups = true;
    worker.fake.regroupMovesToEnd = true;
    worker.fake.events.installed.fire({ reason: 'install' });
    await worker.settle();
    const [win] = [...worker.fake.windows.values()];
    const personal = spaceIds(await worker.doc())['Personal'] as string;
    return { worker, personal, windowId: (win as { id: number }).id };
  }
  const strip = (worker: Awaited<ReturnType<typeof boot>>, windowId: number): string[] => worker.fake.tabsIn(windowId).map((tab) => new URL(tab.url).hostname.split('.')[0] as string);

  it('a tab Lifeboat opens goes to the end of its Space, not beside the active tab', async () => {
    const { worker, personal, windowId } = await vivaldi(['https://a.example.com/', 'https://b.example.com/', 'https://c.example.com/']);
    worker.fake.userActivates(worker.fake.tabsIn(windowId)[0]!.id);
    await worker.settle();
    await worker.ask('tab.new', { url: 'https://d.example.com/', spaceId: personal, windowId });
    expect(strip(worker, windowId)).toEqual(['a', 'b', 'c', 'd']);
    const added = worker.fake.tabsIn(windowId)[3]!;
    expect((await worker.live()).groups[added.groupId]).toBe(personal);
  });

  it('a Space with one tab has no group, says so, and gets its group with its second tab', async () => {
    const { worker, personal, windowId } = await vivaldi(['https://a.example.com/']);
    const [only] = worker.fake.tabsIn(windowId);
    expect(only!.groupId).toBe(-1);
    expect(worker.fake.groups.size).toBe(0);
    let live = await worker.live();
    expect(live.tabs[only!.id]!.spaceId).toBe(personal);
    expect(live.noSingleTabGroups).toBe(true);

    const second = worker.fake.userOpensTab(windowId, 'https://b.example.com/');
    await worker.settle();
    live = await worker.live();
    const group = worker.fake.tabs.get(second.id)!.groupId;
    expect(group).not.toBe(-1);
    expect(live.groups[group]).toBe(personal);
    expect(worker.fake.tabsInGroup(group).map((tab) => tab.id)).toEqual([only!.id, second.id]);
  });

  it('a group the browser silently gave a new id and no name is still the Space’s: its next tab joins it, and it gets its name back', async () => {
    const { worker, personal, windowId } = await vivaldi(['https://a.example.com/', 'https://b.example.com/']);
    const [first] = worker.fake.tabsIn(windowId);
    const renamed = worker.fake.rekeyGroupSilently(first!.groupId);
    await worker.ask('tab.new', { url: 'https://c.example.com/', spaceId: personal, windowId });
    expect(worker.fake.groupsIn(windowId).map((group) => group.id)).toEqual([renamed]);
    expect(worker.fake.tabsInGroup(renamed)).toHaveLength(3);
    expect(worker.fake.groups.get(renamed)!.title).toBe('Personal');
    expect((await worker.live()).groups[renamed]).toBe(personal);
  });

  it('a tab moved to a Space with no tab here leaves its old Space’s group, and stays in the new Space', async () => {
    const { worker, personal, windowId } = await vivaldi(['https://a.example.com/', 'https://b.example.com/', 'https://c.example.com/']);
    const other = await worker.ask('space.create', { name: 'Other' });
    const c = worker.fake.tabsIn(windowId)[2]!;
    await worker.ask('tab.moveToSpace', { tabId: c.id, spaceId: other.id });
    expect(worker.fake.tabs.get(c.id)!.groupId).toBe(-1);
    await worker.tick();
    const live = await worker.live();
    expect(live.tabs[c.id]!.spaceId).toBe(other.id);
    expect(worker.fake.tabsIn(windowId).filter((tab) => live.tabs[tab.id]?.spaceId === personal)).toHaveLength(2);
  });

  it('a tab sent to the Space it is already in stays where it is in the strip', async () => {
    const { worker, personal, windowId } = await vivaldi(['https://a.example.com/', 'https://b.example.com/', 'https://c.example.com/']);
    await worker.ask('tab.moveToSpace', { tabId: worker.fake.tabsIn(windowId)[0]!.id, spaceId: personal });
    expect(strip(worker, windowId)).toEqual(['a', 'b', 'c']);
  });

  it('a "not pinned" report for a tab that never was pinned moves nothing, and a real unpin puts the tab back in its Space’s group', async () => {
    const { worker, personal, windowId } = await vivaldi(['https://a.example.com/', 'https://b.example.com/', 'https://c.example.com/']);
    const b = worker.fake.tabsIn(windowId)[1]!;
    // b is out of the group for a moment, and the browser reports it again, saying it is not pinned.
    worker.fake.tabs.get(b.id)!.groupId = -1;
    worker.fake.events.tabUpdated.fire(b.id, { pinned: false }, await worker.fake.chrome.tabs.get(b.id));
    await worker.settle();
    expect(strip(worker, windowId)).toEqual(['a', 'b', 'c']);
    expect(worker.fake.tabs.get(b.id)!.groupId).toBe(-1);

    const c = worker.fake.tabsIn(windowId)[2]!;
    await worker.fake.chrome.tabs.update(c.id, { pinned: true });
    await worker.settle();
    await worker.fake.chrome.tabs.update(c.id, { pinned: false });
    await worker.settle();
    expect((await worker.live()).groups[worker.fake.tabs.get(c.id)!.groupId]).toBe(personal);
  });

  it('a report that a tab joined a group it has already left again does not move the tab to another Space (Opera 141)', async () => {
    const { worker, personal, windowId } = await vivaldi(['https://a.example.com/', 'https://b.example.com/']);
    const work = await worker.ask('space.create', { name: 'Work' });
    await worker.ask('space.activate', { id: work.id, windowId });
    const a = worker.fake.tabsIn(windowId).find((tab) => tab.url.includes('a.example'))!;
    const ghost = { ...(await worker.fake.chrome.tabs.get(a.id)), groupId: 424242 } as chrome.tabs.Tab;
    worker.fake.events.tabUpdated.fire(a.id, { groupId: 424242 }, ghost);
    await worker.settle();
    expect((await worker.live()).tabs[a.id]!.spaceId).toBe(personal);
  });

  it('the side panel’s own page, which the browser reports as a tab the window does not list, is not one of the Space’s tabs', async () => {
    const { worker, windowId } = await vivaldi(['https://a.example.com/', 'https://b.example.com/']);
    const panelTab = { id: 9999, windowId, index: 2, url: 'chrome-extension://lifeboat/sidepanel.html', title: 'Lifeboat', active: false, pinned: false, highlighted: false, incognito: false, groupId: -1 } as unknown as chrome.tabs.Tab;
    worker.fake.events.tabCreated.fire(panelTab);
    worker.fake.events.tabUpdated.fire(9999, { title: 'Lifeboat · Personal' }, panelTab);
    await worker.settle();
    expect((await worker.live()).tabs[9999]).toBeUndefined();
  });

  it('"Open in Space" from a mini window puts the page in the Space’s group, made with the Space’s loose tab', async () => {
    const { worker, personal, windowId } = await vivaldi(['https://a.example.com/']);
    await worker.ask('miniWindow.open', { url: 'https://article.example.org/read' });
    const mini = Object.values((await worker.live()).windows).find((w) => w.kind === 'mini')!;
    const tab = worker.fake.tabsIn(mini.id)[0]!;
    await worker.ask('miniWindow.openInSpace', { windowId: mini.id, spaceId: personal });
    const moved = worker.fake.tabs.get(tab.id)!;
    expect(moved.windowId).toBe(windowId);
    expect(moved.groupId).not.toBe(-1);
    expect((await worker.live()).groups[moved.groupId]).toBe(personal);
  });
});

describe('editing Spaces', () => {
  it('renaming, recolouring and changing the icon update the Space\'s group', async () => {
    const { worker, work, windowId } = await twoSpaces();
    await worker.ask('space.activate', { id: work.id, windowId });
    await worker.ask('space.update', { id: work.id, patch: { name: 'Office', color: '#D93025', icon: '🏢' } });
    const live = await worker.live();
    const group = worker.fake.groupsIn(windowId).find((g) => live.groups[g.id] === work.id)!;
    expect(group.title).toBe('🏢 Office');
    expect(group.color).toBe('red');
    const doc = await worker.doc();
    expect(doc.spaces.find((s) => s.id === work.id)).toMatchObject({ name: 'Office', color: '#D93025', icon: '🏢' });
  });

  it('reorders Spaces', async () => {
    const { worker, work } = await twoSpaces();
    await worker.ask('space.reorder', { id: work.id, index: 0 });
    const doc = await worker.doc();
    expect([...doc.spaces].sort((a, b) => a.order - b.order).map((s) => s.name)).toEqual(['Work', 'Personal']);
  });

  it('refuses to delete the only Space', async () => {
    const worker = await boot();
    const [only] = (await worker.doc()).spaces;
    await expect(worker.ask('space.delete', { id: only!.id })).rejects.toMatchObject({ code: 'lastSpace' });
    expect((await worker.doc()).spaces).toHaveLength(1);
  });

  it('deleting a Space archives its open tabs first, and Undo within 10 seconds restores everything (F3 acceptance 3)', async () => {
    const { worker, work, personal, windowId } = await twoSpaces();
    await worker.ask('space.activate', { id: work.id, windowId });
    const urls = ['https://one.example.com/', 'https://two.example.com/', 'https://three.example.com/', 'https://four.example.com/'];
    for (const url of urls) worker.fake.userOpensTab(windowId, url);
    await worker.settle();
    const pin = await worker.ask('item.create', { kind: 'pin', spaceId: work.id, title: 'Wiki', url: 'https://wiki.example.com/' });

    const undo = await worker.ask('space.delete', { id: work.id });
    expect(undo.label).toContain('Work');
    expect(undo.expiresAt - Date.now()).toBeGreaterThan(9000);
    expect(undo.expiresAt - Date.now()).toBeLessThanOrEqual(10000);

    let doc = await worker.doc();
    expect(doc.spaces.map((s) => s.id)).toEqual([personal]);
    expect(doc.items.find((i) => i.id === pin.id)).toBeUndefined();
    expect(doc.tombstones.map((t) => t.id)).toEqual(expect.arrayContaining([work.id, pin.id]));
    const archived = await worker.archive();
    expect(archived.map((e) => e.url).sort()).toEqual([...urls].sort());
    expect(archived.every((e) => e.reason === 'spaceDeleted' && e.spaceName === 'Work')).toBe(true);
    for (const url of urls) expect([...worker.fake.tabs.values()].some((tab) => tab.url === url)).toBe(false);
    // The window is still there, showing the Space that is left.
    expect(worker.fake.windows.has(windowId)).toBe(true);
    expect((await worker.live()).windows[windowId]!.activeSpaceId).toBe(personal);

    expect(await worker.ask('undo.run', { id: undo.id })).toBe(true);
    doc = await worker.doc();
    expect(doc.spaces.find((s) => s.id === work.id)?.name).toBe('Work');
    expect(doc.items.find((i) => i.id === pin.id)?.title).toBe('Wiki');
    expect(doc.tombstones.some((t) => t.id === work.id || t.id === pin.id)).toBe(false);
    const live = await worker.live();
    for (const url of urls) {
      const tab = [...worker.fake.tabs.values()].find((t) => t.url === url);
      expect(tab, url).toBeDefined();
      expect(live.tabs[tab!.id]!.spaceId).toBe(work.id);
    }
    expect(await worker.archive()).toHaveLength(0);
    // A second Undo of the same action does nothing.
    expect(await worker.ask('undo.run', { id: undo.id })).toBe(false);
    expect([...worker.fake.tabs.values()].filter((t) => t.url === urls[0])).toHaveLength(1);
  });

  it('Undo is refused once its 10 seconds have passed', async () => {
    const { worker, work } = await twoSpaces();
    const undo = await worker.ask('space.delete', { id: work.id });
    const { runUndo } = await import('../../src/background/undo');
    expect(await runUndo(undo.id, undo.expiresAt + 1)).toBe(false);
    expect((await worker.doc()).spaces).toHaveLength(1);
  });

  it('Undo still works after the service worker restarts', async () => {
    const { worker, work } = await twoSpaces();
    const undo = await worker.ask('space.delete', { id: work.id });
    await worker.restartWorker();
    expect(await worker.ask('undo.run', { id: undo.id })).toBe(true);
    expect((await worker.doc()).spaces.map((s) => s.name).sort()).toEqual(['Personal', 'Work']);
  });
});

describe('a window per Space', () => {
  it('gives each Space its own window when the setting is on', async () => {
    const { worker, work, personal, windowId } = await twoSpaces();
    await worker.ask('tab.moveToSpace', { tabId: worker.fake.tabsIn(windowId)[1]!.id, spaceId: work.id });
    await worker.ask('settings.set', { patch: { spacePerWindow: true } });

    const live = await worker.live();
    const windows = Object.values(live.windows).filter((w) => w.kind === 'normal');
    expect(windows).toHaveLength(2);
    expect(windows.map((w) => w.activeSpaceId).sort()).toEqual([personal, work.id].sort());
    const workWindow = windows.find((w) => w.activeSpaceId === work.id)!;
    expect(worker.fake.tabsIn(workWindow.id).map((t) => t.url)).toEqual(['https://news.example.com/']);

    // Entering a Space brings its window forward.
    await worker.ask('space.activate', { id: work.id });
    expect(worker.fake.windows.get(workWindow.id)!.focused).toBe(true);
    // A tab opened in that window belongs to its Space.
    const tab = worker.fake.userOpensTab(workWindow.id, 'https://new.example.com/');
    await worker.settle();
    expect((await worker.live()).tabs[tab.id]!.spaceId).toBe(work.id);
  });

  it('is the layout wherever the browser has no tab groups, without being asked', async () => {
    const worker = await boot({ without: ['tabGroups'], target: 'safari' });
    const work = await worker.ask('space.create', { name: 'Work' });
    await worker.ask('space.activate', { id: work.id });
    const live = await worker.live();
    const windows = Object.values(live.windows).filter((w) => w.kind === 'normal');
    expect(windows).toHaveLength(2);
    expect(windows.find((w) => w.activeSpaceId === work.id)).toBeDefined();
    expect(worker.fake.groups.size).toBe(0);
  });

  it('reopens a tab in the other Space\'s window where the browser cannot move tabs', async () => {
    const worker = await boot({ without: ['tabGroups', 'tabs.move'], target: 'safari', windows: [['https://a.example.com/', 'https://b.example.com/']] });
    const work = await worker.ask('space.create', { name: 'Work' });
    const [win] = [...worker.fake.windows.values()];
    const b = worker.fake.tabsIn(win!.id)[1]!;
    await worker.ask('tab.moveToSpace', { tabId: b.id, spaceId: work.id });
    const live = await worker.live();
    const moved = Object.values(live.tabs).find((t) => t.url === 'https://b.example.com/')!;
    expect(moved.spaceId).toBe(work.id);
    expect(moved.windowId).not.toBe(win!.id);
    expect([...worker.fake.tabs.values()].filter((t) => t.url === 'https://b.example.com/')).toHaveLength(1);
    // Moving is not closing: nothing went to the archive.
    expect(await worker.archive()).toHaveLength(0);
  });
});
