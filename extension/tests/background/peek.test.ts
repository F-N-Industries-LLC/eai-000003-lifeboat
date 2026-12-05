/**
 * Peek (E2) in the service worker: the preview is a popup window of the
 * browser's own, registered as Lifeboat's, so it is signed in like any tab
 * and leaves nothing behind when it closes.
 */
import { describe, expect, it } from 'vitest';
import type { PeekState } from '../../src/background/peek';
import { KEYS } from '../../src/storage/keys';
import { fromTab } from '../helpers/messages';
import { boot, spaceIds } from '../helpers/worker';

type Worker = Awaited<ReturnType<typeof boot>>;

async function setUp(options: Parameters<typeof boot>[0] = {}) {
  const worker = await boot({ windows: [['https://start.example.com/', 'https://news.example.com/story']], ...options });
  const spaceId = spaceIds(await worker.doc())['Personal'] as string;
  const windowId = [...worker.fake.windows.keys()][0] as number;
  const mail = await worker.ask('item.create', { kind: 'pin', spaceId, title: 'Mail', url: 'https://mail.example.com/inbox' });
  await worker.ask('item.open', { id: mail.id, windowId });
  const pinned = [...worker.fake.tabs.values()].find((tab) => tab.url === 'https://mail.example.com/inbox')!;
  const ordinary = worker.fake.tabsIn(windowId)[1]!;
  return { worker, spaceId, windowId, mail, pinned, ordinary };
}

const peekState = async (worker: Worker): Promise<PeekState> => ((await worker.fake.local.get(KEYS.peek))[KEYS.peek] as PeekState | undefined) ?? { open: null };
const popups = (worker: Worker) => [...worker.fake.windows.values()].filter((win) => win.type === 'popup');
/** Makes the preview old enough that a change of focus is the user's, not the window opening. */
async function age(worker: Worker): Promise<void> {
  const state = await peekState(worker);
  await worker.fake.local.set({ [KEYS.peek]: { ...state, open: state.open ? { ...state.open, openedAt: Date.now() - 5000 } : null } });
}

describe('what the page script is told', () => {
  it('a favorite or pinned tab peeks on a plain click; an ordinary tab only on Shift+click', async () => {
    const { worker, pinned, ordinary } = await setUp();
    expect(await fromTab(worker.fake, pinned.id, 'peek.context', {})).toEqual({ enabled: true, pinned: true, inPeek: false });
    expect(await fromTab(worker.fake, ordinary.id, 'peek.context', {})).toEqual({ enabled: true, pinned: false, inPeek: false });
  });

  it('Peek can be turned off for one pinned item (requirement 7)', async () => {
    const { worker, pinned, mail } = await setUp();
    await worker.ask('item.update', { id: mail.id, patch: { peekDisabled: true } });
    expect((await fromTab(worker.fake, pinned.id, 'peek.context', {})).pinned).toBe(false);
    await worker.ask('item.update', { id: mail.id, patch: { peekDisabled: false } });
    expect((await fromTab(worker.fake, pinned.id, 'peek.context', {})).pinned).toBe(true);
  });

  it('says Peek is off while the module is switched off', async () => {
    const { worker, pinned } = await setUp();
    await worker.ask('settings.setModule', { id: 'peek', on: false });
    expect(await fromTab(worker.fake, pinned.id, 'peek.context', {})).toEqual({ enabled: false, pinned: false, inPeek: false });
    await expect(fromTab(worker.fake, pinned.id, 'peek.open', { url: 'https://other.example.org/' })).rejects.toThrow(/moduleOff/);
    expect(popups(worker)).toHaveLength(0);
  });
});

describe('keeping the page script up to date', () => {
  const refreshes = (worker: Worker, tabId: number): unknown[] => {
    const heard: unknown[] = [];
    worker.fake.tabScripts.set(tabId, (message) => {
      if ((message as { type?: string }).type === 'peek.refresh') heard.push(message);
      return undefined;
    });
    return heard;
  };

  it('a tab is told to ask again the moment it becomes, or stops being, a pinned item’s tab', async () => {
    const { worker, ordinary, mail, pinned } = await setUp();
    const heardOrdinary = refreshes(worker, ordinary.id);
    const heardPinned = refreshes(worker, pinned.id);
    await worker.ask('tab.pin', { tabId: ordinary.id });
    expect(heardOrdinary).toHaveLength(1);
    expect((await fromTab(worker.fake, ordinary.id, 'peek.context', {})).pinned).toBe(true);
    // Nothing changed for the other pinned tab, so it was not disturbed.
    expect(heardPinned).toHaveLength(0);
    await worker.ask('item.unpin', { id: mail.id });
    expect(heardPinned).toHaveLength(1);
    expect((await fromTab(worker.fake, pinned.id, 'peek.context', {})).pinned).toBe(false);
  });

  it('turning Peek off for an item, or switching Peek off, tells the pinned tabs; an ordinary edit does not', async () => {
    const { worker, mail, pinned, spaceId } = await setUp();
    const heard = refreshes(worker, pinned.id);
    await worker.ask('item.update', { id: mail.id, patch: { peekDisabled: true } });
    expect(heard).toHaveLength(1);
    await worker.ask('item.rename', { id: mail.id, name: 'Post' });
    await worker.ask('space.update', { id: spaceId, patch: { name: 'Work' } });
    expect(heard).toHaveLength(1);
    await worker.ask('settings.setModule', { id: 'peek', on: false });
    expect(heard).toHaveLength(2);
  });

  it('the preview’s own page is told once the preview is on record, so Escape closes it', async () => {
    const { worker, pinned } = await setUp();
    const created: number[] = [];
    worker.fake.events.tabCreated.addListener((tab) => {
      if (tab.id !== undefined) created.push(tab.id);
    });
    await fromTab(worker.fake, pinned.id, 'peek.open', { url: 'https://other.example.org/article' });
    await worker.settle();
    const peekTab = worker.fake.tabsIn(popups(worker)[0]!.id)[0]!;
    expect(created).toContain(peekTab.id);
    const heard = refreshes(worker, peekTab.id);
    // Closing tells it again (it may live on as an ordinary tab after "expand").
    await fromTab(worker.fake, peekTab.id, 'peek.expand', {});
    await worker.settle();
    expect(heard).toHaveLength(1);
    expect((await fromTab(worker.fake, peekTab.id, 'peek.context', {})).inPeek).toBe(false);
  });
});

describe('opening and closing a preview', () => {
  it('opens the link in a popup over the page; the pinned tab does not move and no tab is added (acceptance 1)', async () => {
    const { worker, windowId, pinned } = await setUp();
    const before = worker.fake.tabsIn(windowId).map((tab) => [tab.id, tab.url]);
    worker.fake.zoom.set(pinned.id, 1.25);
    await fromTab(worker.fake, pinned.id, 'peek.open', { url: 'https://other.example.org/article', place: { screenX: 500, screenY: 400, clientX: 240, clientY: 160, innerWidth: 800, innerHeight: 480 } });
    await worker.settle();

    const [popup] = popups(worker);
    expect(popup).toBeDefined();
    expect(worker.fake.tabsIn(popup!.id).map((tab) => tab.url)).toEqual(['https://other.example.org/article']);
    // Placed inside the page it covers: the page starts at 500-240×1.25 = 200 across and is 1000 wide.
    expect(popup!.left).toBeGreaterThanOrEqual(200);
    expect(popup!.left + popup!.width).toBeLessThanOrEqual(1200);
    expect(popup!.top).toBeGreaterThanOrEqual(200);
    expect(popup!.width).toBeGreaterThan(800);

    expect(worker.fake.tabsIn(windowId).map((tab) => [tab.id, tab.url])).toEqual(before);
    const live = await worker.live();
    expect(live.windows[popup!.id]).toMatchObject({ kind: 'peek', origin: { tabId: pinned.id, windowId } });
    const peekTab = worker.fake.tabsIn(popup!.id)[0]!;
    // The preview's tab is not one of the user's tabs: never listed, never archived.
    expect(live.tabs[peekTab.id]).toBeUndefined();
    expect((await peekState(worker)).open).toMatchObject({ windowId: popup!.id, tabId: peekTab.id, originTabId: pinned.id, url: 'https://other.example.org/article', backdrop: false });
    // The page in the preview is told so: links inside it behave normally, and Escape closes it.
    expect(await fromTab(worker.fake, peekTab.id, 'peek.context', {})).toMatchObject({ inPeek: true });
  });

  it('a place the browser refuses, mostly off the screen, is not the end: the preview opens where it can', async () => {
    const { worker, pinned } = await setUp();
    worker.fake.screen = { width: 800, height: 600 };
    // The page says it sits far to the right of this screen (a display that has since been unplugged).
    await fromTab(worker.fake, pinned.id, 'peek.open', { url: 'https://other.example.org/article', place: { screenX: 5000, screenY: 400, clientX: 240, clientY: 160, innerWidth: 1000, innerHeight: 700 } });
    await worker.settle();
    const [popup] = popups(worker);
    expect(popup).toBeDefined();
    expect(worker.fake.tabsIn(popup!.id).map((tab) => tab.url)).toEqual(['https://other.example.org/article']);
    expect(popup!.width).toBeLessThanOrEqual(1000);
    expect((await peekState(worker)).open).toMatchObject({ windowId: popup!.id, originTabId: pinned.id });
  });

  it('Escape closes it and leaves no tab and no archive entry behind (acceptance 2)', async () => {
    const { worker, windowId, pinned } = await setUp();
    const before = worker.fake.tabs.size;
    await fromTab(worker.fake, pinned.id, 'peek.open', { url: 'https://other.example.org/article' });
    const peekTab = worker.fake.tabsIn(popups(worker)[0]!.id)[0]!;
    // What the page script sends when Escape is pressed in the preview.
    await fromTab(worker.fake, peekTab.id, 'peek.close', {});
    await worker.settle();
    expect(popups(worker)).toHaveLength(0);
    expect(worker.fake.tabs.size).toBe(before);
    expect(await worker.archive()).toEqual([]);
    expect((await peekState(worker)).open).toBeNull();
    const live = await worker.live();
    expect(Object.values(live.windows).filter((win) => win.kind === 'peek')).toEqual([]);
    expect(worker.fake.windows.get(windowId)?.focused).toBe(true);
    // Nothing lingers to be archived a minute later either.
    await worker.tick();
    expect(await worker.archive()).toEqual([]);
  });

  it('a click outside, which moves focus to another window, closes it (requirement 4)', async () => {
    const { worker, windowId, pinned } = await setUp();
    await fromTab(worker.fake, pinned.id, 'peek.open', { url: 'https://other.example.org/article' });
    // Focus settling as the window opens is not a click outside.
    worker.fake.userFocusesWindow(windowId);
    await worker.settle();
    expect(popups(worker)).toHaveLength(1);
    await age(worker);
    worker.fake.userFocusesWindow(popups(worker)[0]!.id);
    worker.fake.userFocusesWindow(windowId);
    await worker.settle();
    expect(popups(worker)).toHaveLength(0);
    expect(await worker.archive()).toEqual([]);
  });

  it('a press on Lifeboat’s own Peek controls is not a click outside', async () => {
    const { worker, windowId, pinned } = await setUp();
    await fromTab(worker.fake, pinned.id, 'peek.open', { url: 'https://other.example.org/article' });
    await age(worker);
    worker.fake.userFocusesWindow(windowId);
    await worker.ask('peek.hold', {});
    expect(popups(worker)).toHaveLength(1);
  });

  it('where the page behind is dimmed by its script, a click on it is decided there, and another app coming forward closes nothing', async () => {
    const { worker, windowId, pinned } = await setUp();
    const heard: unknown[] = [];
    worker.fake.tabScripts.set(pinned.id, (message) => {
      heard.push(message);
      return true;
    });
    await fromTab(worker.fake, pinned.id, 'peek.open', { url: 'https://other.example.org/article' });
    await worker.settle();
    expect(heard).toContainEqual({ lifeboat: 1, kind: 'event', type: 'peek.backdrop', payload: { open: true, canSplit: false } });
    expect((await peekState(worker)).open?.backdrop).toBe(true);
    await age(worker);
    worker.fake.userFocusesWindow(windowId);
    worker.fake.events.windowFocused.fire(-1);
    await worker.settle();
    expect(popups(worker)).toHaveLength(1);
    // The dimmed page's click.
    await fromTab(worker.fake, pinned.id, 'peek.close', {});
    await worker.settle();
    expect(popups(worker)).toHaveLength(0);
    expect(heard).toContainEqual({ lifeboat: 1, kind: 'event', type: 'peek.backdrop', payload: { open: false } });
  });

  it('closing the preview with its own window button forgets it', async () => {
    const { worker, pinned } = await setUp();
    await fromTab(worker.fake, pinned.id, 'peek.open', { url: 'https://other.example.org/article' });
    worker.fake.userClosesWindow(popups(worker)[0]!.id);
    await worker.settle();
    expect((await peekState(worker)).open).toBeNull();
    expect(await worker.archive()).toEqual([]);
  });

  it('a second preview replaces the first: there is only ever one', async () => {
    const { worker, pinned } = await setUp();
    await fromTab(worker.fake, pinned.id, 'peek.open', { url: 'https://one.example.org/' });
    await fromTab(worker.fake, pinned.id, 'peek.open', { url: 'https://two.example.org/' });
    await worker.settle();
    expect(popups(worker).map((win) => worker.fake.tabsIn(win.id)[0]?.url)).toEqual(['https://two.example.org/']);
  });

  it('only web addresses can be previewed', async () => {
    const { worker, pinned } = await setUp();
    await expect(fromTab(worker.fake, pinned.id, 'peek.open', { url: 'javascript:alert(1)' })).rejects.toThrow(/noAddress/);
    expect(popups(worker)).toHaveLength(0);
  });
});

describe('expanding a preview', () => {
  it('becomes an open tab of the current Space, right after the tab it came from (requirement 3)', async () => {
    const { worker, windowId, pinned, spaceId } = await setUp();
    await fromTab(worker.fake, pinned.id, 'peek.open', { url: 'https://other.example.org/article' });
    const peekTab = worker.fake.tabsIn(popups(worker)[0]!.id)[0]!;
    await worker.ask('peek.expand', {});

    expect(popups(worker)).toHaveLength(0);
    const tabs = worker.fake.tabsIn(windowId);
    // The same tab moved: nothing typed or scrolled in the preview is lost.
    const moved = tabs.find((tab) => tab.id === peekTab.id);
    expect(moved?.url).toBe('https://other.example.org/article');
    expect(moved?.index).toBe(worker.fake.tabs.get(pinned.id)!.index + 1);
    expect(moved?.active).toBe(true);
    const live = await worker.live();
    expect(live.tabs[peekTab.id]).toMatchObject({ spaceId, itemId: null, windowId });
    expect((await peekState(worker)).open).toBeNull();
    // It is an ordinary tab now: closing it by hand archives it like any other.
    worker.fake.userClosesTab(peekTab.id);
    await worker.settle();
    await worker.tick();
    expect((await worker.archive()).map((entry) => entry.url)).toContain('https://other.example.org/article');
  });

  it('“open beside” expands and pairs it with the tab it came from, in a browser with Split View', async () => {
    const { worker, pinned } = await setUp({ with: ['splitView'] });
    await fromTab(worker.fake, pinned.id, 'peek.open', { url: 'https://other.example.org/article' });
    const peekTab = worker.fake.tabsIn(popups(worker)[0]!.id)[0]!;
    await worker.ask('peek.split', {});
    const a = worker.fake.tabs.get(pinned.id)!;
    const b = worker.fake.tabs.get(peekTab.id)!;
    expect(a.splitViewId).toBeGreaterThan(0);
    expect(b.splitViewId).toBe(a.splitViewId);
    expect(popups(worker)).toHaveLength(0);
  });

  it('with nothing open, says so', async () => {
    const { worker } = await setUp();
    await expect(worker.ask('peek.expand', {})).rejects.toThrow('There is no Peek preview open.');
  });
});

describe('with no access to the pinned site', () => {
  it('a link that opens a new tab from a pinned tab, to another site, becomes the preview; the pinned tab stays', async () => {
    const { worker, windowId, pinned } = await setUp();
    const before = worker.fake.tabsIn(windowId).length;
    const opened = worker.fake.userOpensTab(windowId, 'https://other.example.org/article', { openerTabId: pinned.id });
    await worker.settle();
    const [popup] = popups(worker);
    expect(popup).toBeDefined();
    expect(worker.fake.tabsIn(popup!.id).map((tab) => tab.id)).toEqual([opened.id]);
    expect(worker.fake.tabsIn(windowId)).toHaveLength(before);
    expect(worker.fake.tabs.get(pinned.id)?.url).toBe('https://mail.example.com/inbox');
    expect((await worker.live()).tabs[opened.id]).toBeUndefined();
    await worker.ask('peek.close', {});
    expect(await worker.archive()).toEqual([]);
    expect(worker.fake.tabs.has(opened.id)).toBe(false);
  });

  it('same-site links, links from ordinary tabs, and pinned items with Peek off open as normal tabs', async () => {
    const { worker, windowId, pinned, ordinary, mail } = await setUp();
    worker.fake.userOpensTab(windowId, 'https://mail.example.com/compose', { openerTabId: pinned.id });
    worker.fake.userOpensTab(windowId, 'https://other.example.org/a', { openerTabId: ordinary.id });
    await worker.settle();
    expect(popups(worker)).toHaveLength(0);
    await worker.ask('item.update', { id: mail.id, patch: { peekDisabled: true } });
    worker.fake.userOpensTab(windowId, 'https://other.example.org/b', { openerTabId: pinned.id });
    await worker.settle();
    expect(popups(worker)).toHaveLength(0);
  });

  it('“Open link in Peek” is in every link’s right-click menu, and goes when Peek is switched off', async () => {
    const { worker, ordinary } = await setUp();
    expect(worker.fake.menus.find((menu) => menu.id === 'lifeboat.peek.openLink')).toMatchObject({ title: 'Open link in Peek', contexts: ['link'] });
    worker.fake.clickMenu('lifeboat.peek.openLink', { linkUrl: 'https://other.example.org/from-menu' }, ordinary.id);
    await worker.settle();
    expect(popups(worker).map((win) => worker.fake.tabsIn(win.id)[0]?.url)).toEqual(['https://other.example.org/from-menu']);

    await worker.ask('settings.setModule', { id: 'peek', on: false });
    // Switching Peek off closes the open preview and takes the menu entry away; the rest of the menu stays.
    expect(popups(worker)).toHaveLength(0);
    expect(worker.fake.menus.some((menu) => menu.id === 'lifeboat.peek.openLink')).toBe(false);
    expect(worker.fake.menus.length).toBeGreaterThan(0);
  });
});

describe('the page script', () => {
  it('is registered only for sites Lifeboat has been given, at document start, and removed while Peek is off', async () => {
    const { worker } = await setUp();
    expect(worker.fake.registered.has('lifeboat.peek')).toBe(false);
    // Nothing was asked for at install.
    expect([...worker.fake.granted]).toEqual([]);

    worker.fake.userGrants('scripting', '*://mail.example.com/*');
    await worker.settle();
    expect(worker.fake.registered.get('lifeboat.peek')).toMatchObject({ js: ['content/peek.js'], matches: ['*://mail.example.com/*'], runAt: 'document_start', allFrames: false });
    // Tabs of that site that were already open get it now, with no reload.
    expect(worker.fake.injected.some((injection) => injection.files?.includes('content/peek.js'))).toBe(true);

    await worker.ask('settings.setModule', { id: 'peek', on: false });
    expect(worker.fake.registered.has('lifeboat.peek')).toBe(false);
    await worker.ask('settings.setModule', { id: 'peek', on: true });
    expect(worker.fake.registered.get('lifeboat.peek')).toMatchObject({ matches: ['*://mail.example.com/*'] });

    // Registering twice is harmless: a worker restart finds what is there.
    await worker.restartWorker();
    await worker.ask('peek.sync', {});
    expect(worker.fake.registered.size).toBe(1);
  });

  it('the app can ask for a preview over the pairing link', async () => {
    const { worker, pinned } = await setUp();
    const { runRemoteCommand } = await import('../../src/background/runtime');
    await runRemoteCommand('peek.open', { tabId: pinned.id, url: 'https://other.example.org/from-app' });
    await worker.settle();
    expect(popups(worker).map((win) => worker.fake.tabsIn(win.id)[0]?.url)).toEqual(['https://other.example.org/from-app']);
    await expect(runRemoteCommand('peek.open', { tabId: pinned.id, url: 'file:///etc/passwd' })).rejects.toThrow(/web address/);
  });
});
