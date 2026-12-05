/**
 * Routing applied to newly opened tabs (E1 requirement 7), the mini window
 * (E1 requirement 6, F5), the command bar's two surfaces (E1 requirement 5)
 * and the quick keys (F7 requirement 8).
 */
import { describe, expect, it, vi } from 'vitest';
import { boot, spaceIds } from '../helpers/worker';

async function setUp(urls = ['https://start.example.com/']) {
  const worker = await boot({ windows: [urls] });
  const personal = spaceIds(await worker.doc())['Personal'] as string;
  const windowId = [...worker.fake.windows.keys()][0] as number;
  const work = await worker.ask('space.create', { name: 'Work' });
  return { worker, personal, work, windowId };
}

describe('routing newly opened tabs', () => {
  it('moves a new tab to the Space its rule names (F6 acceptance 1, by address)', async () => {
    const { worker, work, windowId } = await setUp();
    await worker.ask('rule.create', { matchType: 'hostIs', matchValue: 'zoom.example.com', destinationKind: 'space', destinationValue: work.id });
    const tab = worker.fake.userOpensTab(windowId, 'https://zoom.example.com/j/123', { active: false });
    await worker.settle();
    const live = await worker.live();
    expect(live.tabs[tab.id]!.spaceId).toBe(work.id);
    expect(live.groups[tab.groupId]).toBe(work.id);
  });

  it('the first matching rule wins (F6 acceptance 2)', async () => {
    const { worker, personal, work, windowId } = await setUp();
    await worker.ask('rule.create', { matchType: 'contains', matchValue: 'github.example.com/acme', destinationKind: 'space', destinationValue: work.id });
    await worker.ask('rule.create', { matchType: 'hostIs', matchValue: 'github.example.com', destinationKind: 'space', destinationValue: personal });
    await worker.ask('space.activate', { id: work.id, windowId });
    const acme = worker.fake.userOpensTab(windowId, 'https://github.example.com/acme/app', { active: false });
    const other = worker.fake.userOpensTab(windowId, 'https://github.example.com/someone/else', { active: false });
    await worker.settle();
    const live = await worker.live();
    expect(live.tabs[acme.id]!.spaceId).toBe(work.id);
    expect(live.tabs[other.id]!.spaceId).toBe(personal);
  });

  it('applies once the address is known, for a tab that opens blank and then loads', async () => {
    const { worker, work, windowId } = await setUp();
    await worker.ask('rule.create', { matchType: 'hostEndsWith', matchValue: 'corp.example.com', destinationKind: 'space', destinationValue: work.id });
    const tab = worker.fake.userOpensTab(windowId, '', { active: false });
    await worker.settle();
    worker.fake.userNavigates(tab.id, 'https://wiki.corp.example.com/home');
    await worker.settle();
    expect((await worker.live()).tabs[tab.id]!.spaceId).toBe(work.id);
    // Later navigation in the same tab is not a newly opened tab: it stays where the user put it.
    await worker.ask('tab.moveToSpace', { tabId: tab.id, spaceId: spaceIds(await worker.doc())['Personal'] as string });
    worker.fake.userNavigates(tab.id, 'https://wiki.corp.example.com/other');
    await worker.settle();
    expect((await worker.live()).tabs[tab.id]!.spaceId).not.toBe(work.id);
  });

  it('never moves a tab Lifeboat opened itself', async () => {
    const { worker, personal, work, windowId } = await setUp();
    await worker.ask('rule.create', { matchType: 'hostIs', matchValue: 'mail.example.com', destinationKind: 'space', destinationValue: work.id });
    const pin = await worker.ask('item.create', { kind: 'pin', spaceId: personal, title: 'Mail', url: 'https://mail.example.com/' });
    await worker.ask('item.open', { id: pin.id, windowId });
    const tab = [...worker.fake.tabs.values()].find((t) => t.url === 'https://mail.example.com/')!;
    expect((await worker.live()).tabs[tab.id]!.spaceId).toBe(personal);
  });

  it('sends a tab to a mini window when the rule says so', async () => {
    const { worker, windowId } = await setUp();
    await worker.ask('rule.create', { matchType: 'hostIs', matchValue: 'video.example.net', destinationKind: 'miniWindow' });
    const tab = worker.fake.userOpensTab(windowId, 'https://video.example.net/watch', { active: false });
    await worker.settle();
    const live = await worker.live();
    const mini = live.windows[worker.fake.tabs.get(tab.id)!.windowId]!;
    expect(mini.kind).toBe('mini');
    expect(worker.fake.windows.get(mini.id)!.type).toBe('popup');
    expect(live.tabs[tab.id]!.spaceId).toBeNull();
  });

  it('leaves the tab where it is for source-app rules and browser or profile destinations, and for no match', async () => {
    const { worker, personal, work, windowId } = await setUp();
    await worker.ask('rule.create', { matchType: 'contains', matchValue: '', sourceApp: 'com.example.chat', destinationKind: 'space', destinationValue: work.id });
    await worker.ask('rule.create', { matchType: 'hostIs', matchValue: 'a.example.com', destinationKind: 'browser', destinationValue: 'safari' });
    await worker.ask('rule.create', { matchType: 'hostIs', matchValue: 'b.example.com', destinationKind: 'profile', destinationValue: 'Company' });
    const tabs = ['https://a.example.com/', 'https://b.example.com/', 'https://c.example.com/'].map((url) => worker.fake.userOpensTab(windowId, url, { active: false }));
    await worker.settle();
    const live = await worker.live();
    for (const tab of tabs) {
      expect(live.tabs[tab.id]!.spaceId).toBe(personal);
      expect(worker.fake.tabs.get(tab.id)!.windowId).toBe(windowId);
    }
    // The fallback is for links from other apps; no mini window appeared.
    expect(Object.values(live.windows).some((w) => w.kind === 'mini')).toBe(false);
  });

  it('does nothing while routing is switched off', async () => {
    const { worker, personal, work, windowId } = await setUp();
    await worker.ask('rule.create', { matchType: 'hostIs', matchValue: 'zoom.example.com', destinationKind: 'space', destinationValue: work.id });
    await worker.ask('settings.setModule', { id: 'routing', on: false });
    const tab = worker.fake.userOpensTab(windowId, 'https://zoom.example.com/j/1', { active: false });
    await worker.settle();
    expect((await worker.live()).tabs[tab.id]!.spaceId).toBe(personal);
  });

  it('the test field names the rule an address would trigger, or the fallback (F6 acceptance 4)', async () => {
    const { worker, work } = await setUp();
    const rule = await worker.ask('rule.create', { matchType: 'hostIs', matchValue: 'zoom.example.com', destinationKind: 'space', destinationValue: work.id });
    expect(await worker.ask('routing.test', { url: 'https://zoom.example.com/j/1' })).toEqual({ ruleId: rule.id, kind: 'space', value: work.id });
    expect(await worker.ask('routing.test', { url: 'https://nothing.example.org/' })).toEqual({ ruleId: null, kind: 'miniWindow', value: null });
    await worker.ask('routing.setFallback', { kind: 'activeSpace' });
    expect(await worker.ask('routing.test', { url: 'https://nothing.example.org/' })).toMatchObject({ ruleId: null, kind: 'activeSpace' });
  });

  it('rules can be switched off, reordered and deleted with Undo', async () => {
    const { worker, personal, work } = await setUp();
    const a = await worker.ask('rule.create', { matchType: 'hostIs', matchValue: 'x.example.com', destinationKind: 'space', destinationValue: work.id });
    const b = await worker.ask('rule.create', { matchType: 'hostIs', matchValue: 'x.example.com', destinationKind: 'space', destinationValue: personal });
    expect((await worker.ask('routing.test', { url: 'https://x.example.com/' })).ruleId).toBe(a.id);
    await worker.ask('rule.reorder', { id: b.id, index: 0 });
    expect((await worker.ask('routing.test', { url: 'https://x.example.com/' })).ruleId).toBe(b.id);
    await worker.ask('rule.update', { id: b.id, patch: { enabled: false } });
    expect((await worker.ask('routing.test', { url: 'https://x.example.com/' })).ruleId).toBe(a.id);
    const undo = await worker.ask('rule.delete', { id: a.id });
    expect((await worker.ask('routing.test', { url: 'https://x.example.com/' })).ruleId).toBeNull();
    await worker.ask('undo.run', { id: undo.id });
    expect((await worker.ask('routing.test', { url: 'https://x.example.com/' })).ruleId).toBe(a.id);
  });
});

describe('the mini window', () => {
  it('opens from its shortcut as a popup window with a search page, tracked as a mini window', async () => {
    const { worker } = await setUp();
    worker.fake.pressCommand('miniWindow.new');
    await worker.settle();
    const live = await worker.live();
    const mini = Object.values(live.windows).find((w) => w.kind === 'mini')!;
    expect(worker.fake.windows.get(mini.id)!.type).toBe('popup');
    expect(worker.fake.tabsIn(mini.id)[0]!.url).toBe('chrome-extension://lifeboat-test-extension-id/mini.html');
    // No Space gained a tab.
    expect(Object.values(live.tabs).filter((t) => t.windowId === mini.id).every((t) => t.spaceId === null)).toBe(true);
  });

  it('"Open link in mini window" in the right-click menu opens the link in one', async () => {
    const { worker, windowId } = await setUp();
    expect(worker.fake.menus.map((m) => m.title)).toContain('Open link in mini window');
    worker.fake.clickMenu('lifeboat.mini.openLink', { linkUrl: 'https://article.example.org/read' }, worker.fake.activeTab(windowId)!.id);
    await worker.settle();
    const live = await worker.live();
    const mini = Object.values(live.windows).find((w) => w.kind === 'mini')!;
    expect(worker.fake.tabsIn(mini.id).map((t) => t.url)).toEqual(['https://article.example.org/read']);
    expect(worker.fake.groupsIn(mini.id)).toHaveLength(0);
    expect(worker.fake.tabsIn(windowId)).toHaveLength(1);
  });

  it('"Open in Space" moves the page to that Space and closes the mini window (F5 acceptance 2)', async () => {
    const { worker, work, windowId } = await setUp();
    await worker.ask('miniWindow.open', { url: 'https://article.example.org/read' });
    const mini = Object.values((await worker.live()).windows).find((w) => w.kind === 'mini')!;
    const tab = worker.fake.tabsIn(mini.id)[0]!;
    await worker.ask('miniWindow.openInSpace', { windowId: mini.id, spaceId: work.id });

    expect(worker.fake.windows.has(mini.id)).toBe(false);
    const live = await worker.live();
    expect(worker.fake.tabs.get(tab.id)!.windowId).toBe(windowId);
    expect(live.tabs[tab.id]!.spaceId).toBe(work.id);
    expect(live.windows[mini.id]).toBeUndefined();
    expect(await worker.archive()).toHaveLength(0);
  });

  it('the right-click menu lists every Space, and choosing one from a mini window sends the page there', async () => {
    const { worker, work } = await setUp();
    expect(worker.fake.menus.filter((m) => m.parentId === 'lifeboat.openInSpace').map((m) => m.title)).toEqual(['Personal', 'Work']);
    await worker.ask('miniWindow.open', { url: 'https://article.example.org/read' });
    const mini = Object.values((await worker.live()).windows).find((w) => w.kind === 'mini')!;
    const tab = worker.fake.tabsIn(mini.id)[0]!;
    worker.fake.clickMenu(`lifeboat.openInSpace.${work.id}`, {}, tab.id);
    await worker.settle();
    expect((await worker.live()).tabs[tab.id]!.spaceId).toBe(work.id);
    expect(worker.fake.windows.has(mini.id)).toBe(false);
  });

  it('an idle mini window is archived and closed after the chosen number of hours (F5 acceptance 3)', async () => {
    let now = Date.UTC(2026, 11, 1, 9, 0, 0);
    vi.spyOn(Date, 'now').mockImplementation(() => now);
    const { worker } = await setUp();
    await worker.ask('miniWindow.open', { url: 'https://article.example.org/read' });
    const mini = Object.values((await worker.live()).windows).find((w) => w.kind === 'mini')!;
    now += 6 * 3_600_000 - 60_000;
    await worker.tick();
    expect(worker.fake.windows.has(mini.id)).toBe(true);
    now += 60_000;
    await worker.tick();
    expect(worker.fake.windows.has(mini.id)).toBe(false);
    expect((await worker.archive()).map((e) => [e.url, e.reason, e.spaceId])).toEqual([['https://article.example.org/read', 'miniWindow', null]]);
  });

  it('the idle period can be changed', async () => {
    let now = Date.UTC(2026, 11, 1, 9, 0, 0);
    vi.spyOn(Date, 'now').mockImplementation(() => now);
    const { worker } = await setUp();
    await worker.ask('settings.set', { patch: { miniWindowIdleHours: 1 } });
    await worker.ask('miniWindow.open', { url: 'https://article.example.org/read' });
    now += 3_600_000;
    await worker.tick();
    expect(await worker.archive()).toHaveLength(1);
  });

  it('turning mini windows off removes the menu entry and the command', async () => {
    const { worker, windowId } = await setUp();
    await worker.ask('settings.set', { patch: { miniWindowEnabled: false } });
    expect(worker.fake.menus.map((m) => m.title)).not.toContain('Open link in mini window');
    await expect(worker.ask('command.run', { id: 'miniWindow.new', windowId })).rejects.toMatchObject({ code: 'commandOff' });
  });
});

describe('the command bar', () => {
  it('opens in a small window on one of the browser\'s own pages (E1 acceptance 3)', async () => {
    const { worker, windowId } = await setUp(['chrome://extensions/']);
    worker.fake.granted.add('activeTab');
    worker.fake.granted.add('scripting'); // Even with the overlay allowed, such a page cannot take it.
    worker.fake.pressCommand('commandBar.open');
    await worker.settle();
    const live = await worker.live();
    const bar = Object.values(live.windows).find((w) => w.kind === 'commandBar')!;
    const win = worker.fake.windows.get(bar.id)!;
    expect(win.type).toBe('popup');
    expect(win.width).toBeLessThanOrEqual(700);
    const url = new URL(worker.fake.tabsIn(bar.id)[0]!.url);
    expect(url.pathname).toBe('/commandbar.html');
    expect(url.searchParams.get('surface')).toBe('window');
    // The address holds only a one-time ticket; the window it is for waits in session storage.
    expect(url.searchParams.has('window')).toBe(false);
    expect(worker.fake.session.data['lifeboat.handoff']).toMatchObject({ commandBarWindow: { nonce: url.searchParams.get('ticket'), windowId } });
    expect(worker.fake.injected).toHaveLength(0);
    // The bar's own tab is not one of the user's tabs.
    expect(Object.values(live.tabs).some((t) => t.windowId === bar.id)).toBe(false);
  });

  it('opens in a small window on an ordinary page too, until the user allows the overlay', async () => {
    const { worker } = await setUp();
    worker.fake.pressCommand('commandBar.open');
    await worker.settle();
    expect(Object.values((await worker.live()).windows).some((w) => w.kind === 'commandBar')).toBe(true);
    expect(worker.fake.injected).toHaveLength(0);
  });

  it('opens as an overlay on the page once the user has allowed it', async () => {
    const { worker, windowId } = await setUp();
    worker.fake.granted.add('activeTab');
    worker.fake.granted.add('scripting');
    worker.fake.pressCommand('commandBar.open');
    await worker.settle();
    expect(worker.fake.injected).toEqual([{ tabId: worker.fake.activeTab(windowId)!.id, files: ['content/commandbar-overlay.js'] }]);
    expect(Object.values((await worker.live()).windows).some((w) => w.kind === 'commandBar')).toBe(false);
  });

  it('falls back to the window when the page refuses the overlay', async () => {
    const { worker } = await setUp();
    worker.fake.granted.add('activeTab');
    worker.fake.granted.add('scripting');
    worker.fake.refuseInjection = true;
    worker.fake.pressCommand('commandBar.open');
    await worker.settle();
    expect(Object.values((await worker.live()).windows).some((w) => w.kind === 'commandBar')).toBe(true);
  });

  it('pressing the shortcut again closes it, and so does Escape, with nothing else changed (F7 requirement 7)', async () => {
    const { worker, windowId } = await setUp();
    const before = JSON.stringify([...worker.fake.tabs.values()]);
    worker.fake.pressCommand('commandBar.open');
    await worker.settle();
    worker.fake.userFocusesWindow(windowId);
    worker.fake.pressCommand('commandBar.open');
    await worker.settle();
    expect([...worker.fake.windows.values()].filter((w) => w.type === 'popup')).toHaveLength(0);

    worker.fake.pressCommand('commandBar.open');
    await worker.settle();
    await worker.ask('commandBar.close', {});
    expect([...worker.fake.windows.values()].filter((w) => w.type === 'popup')).toHaveLength(0);
    expect(JSON.stringify([...worker.fake.tabs.values()].map((t) => ({ ...t, lastAccessed: 0 })))).toBe(JSON.stringify(JSON.parse(before).map((t: object) => ({ ...t, lastAccessed: 0 }))));
    expect(await worker.archive()).toHaveLength(0);
  });

  it('Return on a tab in another Space enters that Space and focuses the tab (F7 acceptance 1)', async () => {
    const { worker, work, windowId } = await setUp(['https://start.example.com/', 'https://sheets.example.com/q3']);
    const budget = worker.fake.tabsIn(windowId)[1]!;
    worker.fake.userNavigates(budget.id, 'https://sheets.example.com/q3', 'Q3 budget');
    await worker.ask('space.activate', { id: work.id, windowId });
    expect(worker.fake.activeTab(windowId)!.id).not.toBe(budget.id);

    // What the command bar does on Return for an open-tab result.
    await worker.ask('tab.focus', { tabId: budget.id });
    const live = await worker.live();
    expect(worker.fake.activeTab(windowId)!.id).toBe(budget.id);
    expect(live.windows[windowId]!.activeSpaceId).toBe(spaceIds(await worker.doc())['Personal']);
  });
});

describe('quick keys', () => {
  it('copies the address through the page when the overlay and copying are both allowed', async () => {
    const { worker, windowId } = await setUp(['https://docs.example.com/page?x=1']);
    for (const permission of ['activeTab', 'scripting', 'clipboardWrite']) worker.fake.granted.add(permission);
    worker.fake.pressCommand('tab.copyUrl');
    await worker.settle();
    expect(worker.fake.injected).toHaveLength(1);
    expect(worker.fake.injected[0]!.tabId).toBe(worker.fake.activeTab(windowId)!.id);
    expect([...worker.fake.windows.values()].filter((w) => w.type === 'popup')).toHaveLength(0);
  });

  it('copies through a small window of its own on any other page, with the text handed over in session storage', async () => {
    const { worker } = await setUp(['chrome://settings/']);
    worker.fake.pressCommand('tab.copyUrl');
    await worker.settle();
    const popup = [...worker.fake.windows.values()].find((w) => w.type === 'popup')!;
    expect(worker.fake.tabsIn(popup.id)[0]!.url).toContain('/copy.html');
    expect(worker.fake.session.data['lifeboat.handoff']).toMatchObject({ copy: { text: 'chrome://settings/', label: 'Copied the address' } });
    expect((await worker.live()).windows[popup.id]!.kind).toBe('tool');
  });

  it('copies as a Markdown link', async () => {
    const { worker, windowId } = await setUp(['https://docs.example.com/a_(b)']);
    worker.fake.userNavigates(worker.fake.activeTab(windowId)!.id, 'https://docs.example.com/a_(b)', 'Notes [draft]');
    await worker.settle();
    await worker.ask('command.run', { id: 'tab.copyMarkdownLink', windowId });
    expect(worker.fake.session.data['lifeboat.handoff']).toMatchObject({ copy: { text: '[Notes \\[draft\\]](https://docs.example.com/a_%28b%29)' } });
  });

  it('switches to the previously used tab, and back again', async () => {
    const { worker, windowId } = await setUp(['https://a.example.com/', 'https://b.example.com/', 'https://c.example.com/']);
    const [a, , c] = worker.fake.tabsIn(windowId);
    worker.fake.userActivates(c!.id);
    await worker.settle();
    await worker.ask('command.run', { id: 'tab.switchToPrevious', windowId });
    expect(worker.fake.activeTab(windowId)!.id).toBe(a!.id);
    await worker.ask('command.run', { id: 'tab.switchToPrevious', windowId });
    expect(worker.fake.activeTab(windowId)!.id).toBe(c!.id);
  });
});
