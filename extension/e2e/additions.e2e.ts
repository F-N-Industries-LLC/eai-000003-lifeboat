/**
 * The section X additions for real: the built extension in Chrome for
 * Testing, with real tabs, the real side panel, real key and pointer events,
 * a real content script, a real alarm, and a browser that is really quit and
 * started again.
 *
 * A browser-level shortcut cannot be pressed through the DevTools protocol,
 * so a test delivers the command to `chrome.commands.onCommand`, which is the
 * browser's own next step after the key press. Everything after that is real,
 * including the modifier key being let go in the recent-tab picker.
 */
import type { Page } from 'puppeteer';
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it } from 'vitest';
import type { Harness } from './harness';
import { ask, focusPanel, launch, SHARED, storedDocument, waitFor } from './harness';

interface TabInfo {
  id: number;
  url: string;
  windowId: number;
  index: number;
  active: boolean;
}
interface LiveShape {
  tabs: Record<string, { id: number; url: string; title: string; spaceId: string | null; itemId: string | null; lastViewed: number }>;
  windows: Record<string, { kind: string; activeSpaceId: string | null }>;
}
interface DocShape {
  spaces: { id: string; name: string; order: number }[];
  items: { id: string; kind: string; title: string; url?: string; parentId?: string | null; order: number }[];
  settings: Record<string, unknown>;
}

/** The selection modifier: Command on a Mac, where Control and a click is the context menu; Control elsewhere. */
const MOD = process.platform === 'darwin' ? 'Meta' : 'Control';
const pause = (ms: number): Promise<void> => new Promise((resolve) => setTimeout(resolve, ms));

function helpers(harness: () => Harness) {
  const tabs = async (): Promise<TabInfo[]> =>
    (await harness().worker()).evaluate(async () => (await chrome.tabs.query({})).map((tab) => ({ id: tab.id as number, url: tab.url ?? tab.pendingUrl ?? '', windowId: tab.windowId, index: tab.index, active: tab.active })));
  const tabAt = async (url: string): Promise<TabInfo> => {
    let found: TabInfo | undefined;
    await waitFor(async () => Boolean((found = (await tabs()).find((tab) => tab.url === url))), `a tab at ${url}`);
    return found as TabInfo;
  };
  const live = async (): Promise<LiveShape> => (await harness().worker()).evaluate(async () => (await chrome.storage.local.get('lifeboat.live'))['lifeboat.live'] as LiveShape);
  const doc = async (): Promise<DocShape> => (await storedDocument(harness())) as unknown as DocShape;
  const archivedUrls = async (): Promise<string[]> =>
    (await harness().worker()).evaluate(
      () =>
        new Promise<string[]>((resolve, reject) => {
          // Read only, as an outside page would: never create the database, and close it after, or the
          // extension's own opening (a newer version) waits on this connection (in Vivaldi 8.3 for half a minute).
          const opening = indexedDB.open('lifeboat-archive');
          let created = false;
          opening.onupgradeneeded = () => {
            created = true;
            opening.transaction?.abort();
          };
          opening.onerror = () => (created ? resolve([]) : reject(new Error('The archive could not be opened.')));
          opening.onsuccess = () => {
            const db = opening.result;
            if (!db.objectStoreNames.contains('entries')) {
              db.close();
              return resolve([]);
            }
            const all = db.transaction('entries').objectStore('entries').getAll();
            all.onsuccess = () => {
              db.close();
              resolve((all.result as { url: string }[]).map((entry) => entry.url));
            };
            all.onerror = () => {
              db.close();
              reject(new Error('The archive could not be read.'));
            };
          };
        }),
    );
  /** Delivers a command as the browser does when its shortcut is pressed on a tab. */
  const pressShortcut = async (command: string, tabId: number): Promise<void> => {
    const delivered = await (await harness().worker()).evaluate(
      async (name, id) => {
        const event = chrome.commands.onCommand as unknown as { dispatch?: (name: string, tab: chrome.tabs.Tab) => void };
        if (typeof event.dispatch !== 'function') return false;
        event.dispatch(name, await chrome.tabs.get(id));
        return true;
      },
      command,
      tabId,
    );
    if (!delivered) throw new Error('This browser build does not let a test deliver a command.');
  };
  return { tabs, tabAt, live, doc, archivedUrls, pressShortcut };
}

describe('the section X additions in Chrome for Testing', () => {
  let harness: Harness;
  let panel: Page;
  let windowId: number;
  let spaceId: string;
  const { tabs, tabAt, live, doc, archivedUrls, pressShortcut } = helpers(() => harness);

  const openTab = async (url: string, active = true): Promise<{ page: Page; tab: TabInfo }> => {
    // Where the browser puts a tab the user opens is the browser's own choice (Chrome: at the end;
    // Vivaldi 8.3: beside the active tab). The scenes read the strip rather than assume it.
    await (await harness.worker()).evaluate((address, win, front) => chrome.tabs.create({ url: address, windowId: win, active: front }), url, windowId, active);
    const page = await harness.pageAt(url);
    if (active) await page.bringToFront();
    return { page, tab: await tabAt(url) };
  };
  const closeAllBut = async (keep: string[]): Promise<void> => {
    const ids = (await tabs()).filter((tab) => tab.windowId === windowId && !keep.includes(tab.url) && !tab.url.startsWith('chrome-extension://')).map((tab) => tab.id);
    if (ids.length > 0) await (await harness.worker()).evaluate((list) => chrome.tabs.remove(list), ids);
    await waitFor(async () => (await tabs()).every((tab) => !ids.includes(tab.id)), 'the tabs to close');
  };
  /** The addresses of the main window's web tabs, left to right, as paths. */
  const strip = async (): Promise<string[]> =>
    (await tabs())
      .filter((tab) => tab.windowId === windowId && tab.url.startsWith(harness.site('/')))
      .sort((a, b) => a.index - b.index)
      .map((tab) => new URL(tab.url).pathname);
  /**
   * Waits until the window's tabs stop moving. Vivaldi 8.3 rearranges its tab groups by itself for
   * a moment after tabs are opened or grouped; a person does not act inside that moment either.
   */
  const steady = async (): Promise<void> => {
    const look = async (): Promise<string> => JSON.stringify(await (await harness.worker()).evaluate(async (win) => (await chrome.tabs.query({ windowId: win })).map((tab) => [tab.id, tab.index, tab.groupId]), windowId));
    let last = await look();
    await waitFor(async () => {
      await pause(500);
      const now = await look();
      const same = now === last;
      last = now;
      return same;
    }, 'the tabs to stop moving');
  };
  const row = (tab: TabInfo): string => `.tree .row[data-key="t:${tab.id}"]`;
  const dismissToasts = async (): Promise<void> => {
    await panel.evaluate(() => document.querySelectorAll<HTMLElement>('.toast [aria-label="Dismiss"]').forEach((button) => button.click()));
  };
  const setSettings = (patch: Record<string, unknown>): Promise<unknown> => ask(panel, 'settings.set', { patch });

  beforeAll(async () => {
    harness = await launch({ build: 'e2e' });
    panel = await harness.sidePanel();
    await panel.waitForSelector('.app');
    windowId = (await tabAt(harness.site('/start-page'))).windowId;
    // The blank tab the browser starts with is not part of any scene here.
    const blank = (await tabs()).filter((tab) => tab.url === 'about:blank').map((tab) => tab.id);
    if (blank.length > 0) await (await harness.worker()).evaluate((ids) => chrome.tabs.remove(ids), blank);
    await panel.waitForFunction(() => document.querySelectorAll('.tree .row.tab').length === 1);
    await pause(300);
    spaceId = (await doc()).spaces[0]?.id as string;
  });

  afterAll(async () => {
    await harness?.close();
  });

  /**
   * Puts the browser and Lifeboat back as they were after the first run, so
   * that each test stands alone and a failure does not spill into the next.
   */
  afterEach(async () => {
    if (!harness) return;
    for (const target of harness.browser.targets()) {
      if (/\/(commandbar|recent)\.html/.test(target.url())) await (await target.asPage().catch(() => null))?.close().catch(() => undefined);
    }
    if (!panel.isClosed()) {
      for (let i = 0; i < 3; i++) await panel.keyboard.press('Escape').catch(() => undefined);
      await dismissToasts().catch(() => undefined);
      const back = await panel.$('[aria-label="Back to the sidebar"]');
      if (back) await back.click().catch(() => undefined);
    }
    const worker = await harness.worker();
    await worker.evaluate(async (keep) => {
      const all = await chrome.tabs.query({});
      const extra = all.filter((tab) => tab.url !== keep && !(tab.url ?? '').startsWith('chrome-extension://')).map((tab) => tab.id as number);
      if (extra.length > 0) await chrome.tabs.remove(extra);
    }, harness.site('/start-page'));
    const start = (await tabs()).find((tab) => tab.url === harness.site('/start-page'));
    if (start) await ask(panel, 'tab.focus', { tabId: start.id }).catch(() => undefined);
    const current = await doc();
    await ask(panel, 'space.activate', { id: spaceId, windowId }).catch(() => undefined);
    for (const space of current.spaces.filter((entry) => entry.id !== spaceId)) await ask(panel, 'space.delete', { id: space.id }).catch(() => undefined);
    for (const item of (await doc()).items.filter((entry) => !entry.parentId)) await ask(panel, 'item.delete', { id: item.id, contents: 'delete' }).catch(() => undefined);
    await setSettings({ compactSidebar: false, sidebarTextSize: 'medium', spaceWrapAround: true, commandBarTypos: true, bookmarksInCommandBar: false, historyInCommandBar: false, closeHandoffTabs: false, handoffPatterns: [] }).catch(() => undefined);
    await pause(300);
    if (!panel.isClosed()) await dismissToasts().catch(() => undefined);
  });

  // ───────────────────────────── X9.9 who may ask ─────────────────────────────

  it('X9.9: a script running in a web page is refused every privileged request, and the short allow-list still works', async () => {
    const { tab } = await openTab(harness.site('/an-ordinary-page'));
    const before = JSON.stringify(await doc());
    // A real content script, in the page's isolated world, sending what Lifeboat's own pages send.
    const answers = await (await harness.worker()).evaluate(async (tabId) => {
      const [result] = await chrome.scripting.executeScript({
        target: { tabId },
        func: async () => {
          const send = (type: string, payload: unknown): Promise<{ ok: boolean; error?: { code: string } }> => chrome.runtime.sendMessage({ lifeboat: 1, kind: 'request', type, payload });
          return {
            settings: await send('settings.set', { patch: { appearance: 'dark' } }),
            clear: await send('sidebar.clear', { spaceId: 'anything' }),
            run: await send('command.run', { id: 'archive.clear' }),
            closeTabs: await send('tabs.close', { tabIds: [1, 2, 3] }),
            log: await send('log.read', {}),
            // On the allow-list: closing the command bar drawn over this very tab.
            closeBar: await send('commandBar.close', {}),
          };
        },
      });
      return result?.result;
    }, tab.id);
    for (const key of ['settings', 'clear', 'run', 'closeTabs', 'log'] as const) expect(answers?.[key], key).toMatchObject({ ok: false, error: { code: 'forbidden' } });
    expect(answers?.closeBar.ok).toBe(true);
    expect(JSON.stringify(await doc())).toBe(before);
    // The refusal is in the log, without the page's address.
    const log = (await ask(panel, 'log.read', {})) as { event: string }[];
    expect(log.some((entry) => entry.event === 'message.refused')).toBe(true);
    expect(JSON.stringify(log)).not.toContain('127.0.0.1');
    await closeAllBut([harness.site('/start-page')]);
  });

  // ───────────────────────────── X9.7 the guide ─────────────────────────────

  it('X9.7: the guide is in the sidebar on first run, ticks a step when the user does it, and closes', async () => {
    await panel.waitForSelector('.guide');
    expect(await panel.$$eval('.guide-step .guide-title', (els) => els.map((el) => el.textContent))).toEqual(['Make a Space', 'Pin a tab', 'Open the command bar', 'Import from Arc']);
    await harness.shot(panel, 'x-guide');
    const start = await tabAt(harness.site('/start-page'));
    await panel.click(row(start));
    await panel.keyboard.press('p');
    await panel.waitForFunction(() => document.querySelector('.guide-step[data-step="pin"]')?.classList.contains('done'));
    // Focus follows the tab to its new place among the pinned, so the same key undoes it.
    await panel.waitForFunction(() => (document.activeElement?.getAttribute('data-key') ?? '').startsWith('i:'));
    await panel.keyboard.press('p'); // Unpin again: the step stays ticked.
    await waitFor(async () => (await doc()).items.length === 0, 'the tab to be unpinned');
    expect(await panel.$eval('.guide-step[data-step="pin"]', (el) => el.classList.contains('done'))).toBe(true);
    await panel.click('.guide [aria-label="Close the guide"]');
    await panel.waitForFunction(() => !document.querySelector('.guide'));
    await dismissToasts();
  });

  // ───────────────────────────── X5 sidebar comforts ─────────────────────────────

  it('X5.1 and X5.2: the command switches the sidebar to icons only, a grid with the names kept; text size changes the rows', async () => {
    for (const name of ['one', 'two', 'three', 'four']) await openTab(harness.site(`/grid-${name}`), false);
    await panel.waitForFunction(() => document.querySelectorAll('.tree .row.tab').length === 5);
    const start = await tabAt(harness.site('/start-page'));
    await pressShortcut('sidebar.toggleCompact', start.id);
    await panel.waitForSelector('.app.compact .row.tile');
    const tiles = await panel.$$eval('.tree .row.tile', (els) => els.map((el) => ({ box: el.getBoundingClientRect().toJSON() as { x: number; y: number; width: number; height: number }, label: el.getAttribute('aria-label') ?? '', title: el.getAttribute('title') ?? '', text: (el.querySelector('.title') as HTMLElement | null)?.offsetWidth ?? 0 })));
    expect(tiles).toHaveLength(5);
    // Squares, side by side on one line, each still named for hover and for assistive technology.
    expect(tiles.every((tile) => Math.abs(tile.box.width - tile.box.height) < 1 && tile.text === 0)).toBe(true);
    expect(new Set(tiles.map((tile) => Math.round(tile.box.y))).size).toBe(1);
    expect(tiles[1]!.box.x).toBeGreaterThan(tiles[0]!.box.x);
    expect(tiles.map((tile) => tile.label).join('|')).toContain('Grid two');
    const order = await strip();
    expect(tiles[1]!.title).toContain(order[1]);
    await harness.shot(panel, 'x-icons-only');
    // Left and Right move along the line, Return goes to the tab.
    await panel.click('.tree .row.tile');
    await panel.keyboard.press('ArrowRight');
    await panel.keyboard.press('ArrowRight');
    await panel.keyboard.press('Enter');
    await waitFor(async () => (await tabAt(harness.site(order[2] as string))).active, 'the third icon’s tab to come forward');
    await pressShortcut('sidebar.toggleCompact', start.id);
    await panel.waitForFunction(() => !document.querySelector('.row.tile'));

    const height = (): Promise<number> => panel.$eval('.tree .row.tab', (el) => el.getBoundingClientRect().height);
    const font = (): Promise<string> => panel.$eval('.tree .row.tab .title', (el) => getComputedStyle(el).fontSize);
    expect([await height(), await font()]).toEqual([32, '13px']);
    await setSettings({ sidebarTextSize: 'larger' });
    await panel.waitForSelector('.app.text-larger');
    expect([await height(), await font()]).toEqual([42, '17px']);
    await setSettings({ sidebarTextSize: 'medium' });
    await panel.waitForSelector('.app.text-medium');
    await closeAllBut([harness.site('/start-page')]);
  });

  it('X5.3, X5.9 and X5.10: a closed folder previews on hover and by key, still shows the tab on screen, and is deleted without its items', async () => {
    const folder = (await ask(panel, 'item.create', { kind: 'folder', spaceId, title: 'Reading' })) as { id: string };
    const made: { id: string }[] = [];
    for (const name of ['alpha', 'beta', 'gamma']) made.push((await ask(panel, 'item.create', { kind: 'pin', spaceId, parentId: folder.id, title: `Read ${name}`, url: harness.site(`/read-${name}`) })) as { id: string });
    // Open two of them, beta last, then go back to the start page and close the folder.
    await ask(panel, 'item.open', { id: made[0]!.id, windowId });
    await tabAt(harness.site('/read-alpha'));
    await pause(300);
    await ask(panel, 'item.open', { id: made[1]!.id, windowId });
    const beta = await tabAt(harness.site('/read-beta'));
    await pause(300);
    await ask(panel, 'tab.focus', { tabId: (await tabAt(harness.site('/start-page'))).id });
    await ask(panel, 'item.update', { id: folder.id, patch: { collapsed: true } });
    const folderRow = `.tree .row[data-key="i:${folder.id}"]`;
    await panel.waitForSelector(`${folderRow}[aria-expanded="false"]`);
    expect(await panel.$$eval('.tree .row.item', (els) => els.length)).toBe(1);

    // The pointer rests on it: the preview lists what is inside, most recently viewed first.
    await panel.hover(folderRow);
    await panel.waitForSelector('.folder-preview');
    expect(await panel.$$eval('.folder-preview .preview-item .title', (els) => els.map((el) => el.textContent))).toEqual(['Read beta', 'Read alpha', 'Read gamma']);
    await harness.shot(panel, 'x-folder-preview');
    // A click on an entry goes to its tab, and the closed folder now shows that one item.
    await panel.click('.folder-preview .preview-item:nth-of-type(1)');
    await waitFor(async () => (await tabs()).find((tab) => tab.id === beta.id)?.active === true, 'the previewed tab to come forward');
    await panel.waitForSelector('.tree .row.item.peeking');
    expect(await panel.$$eval('.tree .row.item', (els) => els.map((el) => el.getAttribute('aria-label')))).toEqual(['Reading, 3 inside', 'Read beta, current tab, inside a closed folder']);
    await harness.shot(panel, 'x-folder-active-item');

    // From the keyboard: V opens it with focus inside, the arrows move, Escape hands the folder the keyboard back.
    await panel.mouse.move(5, 5);
    await panel.waitForFunction(() => !document.querySelector('.folder-preview'));
    // The tab that came forward has the keyboard; a person clicks back into the sidebar first.
    await focusPanel(panel);
    await panel.focus(folderRow);
    await panel.keyboard.press('v');
    await panel.waitForSelector('.folder-preview');
    expect(await panel.evaluate(() => document.activeElement?.querySelector('.title')?.textContent)).toBe('Read beta');
    await panel.keyboard.press('ArrowDown');
    expect(await panel.evaluate(() => document.activeElement?.querySelector('.title')?.textContent)).toBe('Read alpha');
    await panel.keyboard.press('Escape');
    await panel.waitForFunction(() => !document.querySelector('.folder-preview'));
    await panel.waitForFunction(() => (document.activeElement?.getAttribute('aria-label') ?? '').startsWith('Reading'));

    // Delete: the folder goes, its three items move up into its place, and one Undo puts it back.
    await panel.keyboard.press('Delete');
    await waitFor(async () => !(await doc()).items.some((item) => item.id === folder.id), 'the folder to be deleted');
    expect((await doc()).items.filter((item) => item.kind === 'pin').map((item) => [item.title, item.parentId ?? null])).toEqual([
      ['Read alpha', null],
      ['Read beta', null],
      ['Read gamma', null],
    ]);
    await panel.click('.toast .toast-action, .toast button');
    await waitFor(async () => (await doc()).items.filter((item) => item.parentId === folder.id).length === 3, 'Undo to put the folder back with its items');

    // "Delete folder and its items" is one action.
    await panel.focus(folderRow);
    await panel.keyboard.press('m');
    await panel.waitForSelector('[role="menu"]');
    await panel.evaluate(() => [...document.querySelectorAll<HTMLElement>('[role="menuitem"]')].find((el) => el.textContent?.startsWith('Delete folder and its items'))?.click());
    await waitFor(async () => (await doc()).items.length === 0, 'the folder and its items to be deleted');
    await dismissToasts();
    await closeAllBut([harness.site('/start-page')]);
  });

  it('X5.5 and X5.6: the Space drawer switches, reorders from the keyboard and adds; switching stops at the ends when wrap-around is off', async () => {
    await ask(panel, 'space.create', { name: 'Work' });
    await ask(panel, 'space.create', { name: 'Play' });
    const names = async (): Promise<string[]> => (await doc()).spaces.sort((a, b) => a.order - b.order).map((space) => space.name);
    const showing = async (): Promise<string | undefined> => {
      const [document_, state] = [await doc(), await live()];
      return document_.spaces.find((space) => space.id === state.windows[windowId]?.activeSpaceId)?.name;
    };
    await panel.click('.space-button');
    await panel.waitForSelector('.dialog.drawer [role="option"]');
    expect(await panel.$$eval('.dialog.drawer [role="option"] .drawer-name', (els) => els.map((el) => el.textContent))).toEqual(await names());
    await harness.shot(panel, 'x-space-drawer');
    // Focus is on the Space on show. Alt+Down moves it one place down.
    const first = (await names())[0] as string;
    await panel.waitForFunction(() => document.activeElement?.getAttribute('aria-selected') === 'true');
    await panel.keyboard.down('Alt');
    await panel.keyboard.press('ArrowDown');
    await panel.keyboard.up('Alt');
    await waitFor(async () => (await names())[1] === first, 'the Space to move down');
    // Arrow to "Play" and press Return: the drawer closes and the Space is entered.
    await panel.keyboard.press('End');
    await panel.keyboard.press('Enter');
    await waitFor(async () => (await showing()) === 'Play', 'Play to be entered');
    await panel.waitForFunction(() => !document.querySelector('.dialog.drawer'));
    expect(await panel.$eval('.space-title', (el) => el.textContent)).toBe('Play');
    // "New Space…" opens the Space dialog.
    await panel.click('.space-button');
    await panel.waitForSelector('.drawer-add');
    await panel.click('.drawer-add');
    await panel.waitForFunction(() => /New Space/.test(document.querySelector('[role="dialog"]')?.getAttribute('aria-label') ?? ''));
    await panel.keyboard.press('Escape');
    await panel.waitForFunction(() => !document.querySelector('[role="dialog"]'));

    // Play is last. With wrap-around on, "next" comes round to the first; off, it stays.
    await ask(panel, 'space.step', { direction: 1, windowId });
    await waitFor(async () => (await showing()) === (await names())[0], 'next to wrap round to the first Space');
    await setSettings({ spaceWrapAround: false });
    await ask(panel, 'space.step', { direction: -1, windowId });
    await pause(400);
    expect(await showing()).toBe((await names())[0]);
    await setSettings({ spaceWrapAround: true });
    // Back to the first Space made, with the others removed.
    await ask(panel, 'space.activate', { id: spaceId, windowId });
    for (const space of (await doc()).spaces.filter((entry) => entry.id !== spaceId)) await ask(panel, 'space.delete', { id: space.id });
    await waitFor(async () => (await doc()).spaces.length === 1, 'the extra Spaces to go');
    await dismissToasts();
  });

  // ───────────────────────────── X9.3 several tabs ─────────────────────────────

  it('X9.3: Ctrl-click (Command-click on a Mac) and Shift-click select tabs; Close closes them all, and one Undo reopens each where it was', async () => {
    const opened: TabInfo[] = [];
    for (const name of ['a', 'b', 'c', 'd', 'e']) opened.push((await openTab(harness.site(`/multi-${name}`), false)).tab);
    const [a, b, c, d, e] = opened as [TabInfo, TabInfo, TabInfo, TabInfo, TabInfo];
    await panel.waitForSelector(row(e));
    await steady();
    const before = await strip();
    expect([...before].sort()).toEqual(['/multi-a', '/multi-b', '/multi-c', '/multi-d', '/multi-e', '/start-page']);

    await focusPanel(panel);
    await panel.keyboard.down(MOD);
    await panel.click(row(b));
    await panel.click(row(d));
    await panel.keyboard.up(MOD);
    await panel.waitForSelector('.selection-bar');
    expect(await panel.$$eval('.tree [aria-selected="true"]', (els) => els.map((el) => el.getAttribute('data-key')))).toEqual([`t:${b.id}`, `t:${d.id}`]);
    expect(await panel.$eval('.selection-bar', (el) => el.getAttribute('aria-label'))).toBe('2 tabs selected');
    // A Ctrl-click did not go to the tab.
    expect((await tabs()).find((tab) => tab.id === b.id)?.active).toBe(false);
    await harness.shot(panel, 'x-multi-select');

    await panel.evaluate(() => [...document.querySelectorAll<HTMLElement>('.selection-bar button')].find((button) => button.textContent?.trim() === 'Close')?.click());
    await waitFor(async () => (await strip()).length === 4, 'the two selected tabs to close');
    expect(await strip()).toEqual(before.filter((path) => path !== '/multi-b' && path !== '/multi-d'));
    expect((await archivedUrls()).filter((url) => url.includes('/multi-')).sort()).toEqual([harness.site('/multi-b'), harness.site('/multi-d')]);
    expect(await panel.$eval('.toast', (el) => el.textContent)).toContain('Closed 2 tabs');
    // One Undo, by its own shortcut.
    await panel.click('.tree');
    await panel.keyboard.down(MOD);
    await panel.keyboard.press('z');
    await panel.keyboard.up(MOD);
    await waitFor(async () => (await strip()).length === 6, 'Undo to reopen both tabs');
    // Each is put back in its place just after it opens: wait for the last one to get there.
    await waitFor(async () => JSON.stringify(await strip()) === JSON.stringify(before), 'Undo to put both tabs back where they were', 5000).catch(() => undefined);
    expect(await strip()).toEqual(before);
    expect((await archivedUrls()).filter((url) => url.includes('/multi-'))).toEqual([]);

    // Shift-click takes the run between; P pins them all, in order, and one Undo unpins them.
    await panel.click(row(a));
    await panel.keyboard.down(MOD);
    await panel.click(row(a));
    await panel.keyboard.up(MOD);
    await panel.keyboard.down('Shift');
    await panel.click(row(c));
    await panel.keyboard.up('Shift');
    await panel.waitForFunction(() => document.querySelectorAll('.tree [aria-selected="true"]').length === 3);
    await panel.keyboard.press('p');
    await waitFor(async () => (await doc()).items.filter((item) => item.kind === 'pin').length === 3, 'the three tabs to be pinned');
    expect((await doc()).items.sort((x, y) => x.order - y.order).map((item) => item.url)).toEqual(before.filter((path) => ['/multi-a', '/multi-b', '/multi-c'].includes(path)).map((path) => harness.site(path)));
    expect(await panel.$eval('.toast', (el) => el.textContent)).toContain('Pinned 3 tabs');
    await panel.keyboard.down(MOD);
    await panel.keyboard.press('z');
    await panel.keyboard.up(MOD);
    await waitFor(async () => (await doc()).items.length === 0, 'Undo to unpin all three');
    expect((await tabs()).filter((tab) => tab.url.includes('/multi-'))).toHaveLength(5);
    await dismissToasts();
    void c;
    await closeAllBut([harness.site('/start-page')]);
  });

  // ───────────────────────────── X9.4 Clear ─────────────────────────────

  it('X9.4: Clear says how many tabs it will archive and waits; its Undo reopens every one in place', async () => {
    const names = ['a', 'b', 'c', 'd', 'e', 'f', 'g'];
    for (const name of names) await openTab(harness.site(`/clear-${name}`), false);
    await panel.waitForFunction(() => document.querySelectorAll('.tree .row.tab').length === 8);
    await steady();
    const before = await strip();
    const clear = '.row.section.open .link-btn';
    expect(await panel.$eval(clear, (el) => el.getAttribute('title'))).toBe('Archive 7 open tabs in this Space. The tab you are on stays.');
    await pause(500); // Let the seven new rows finish arriving.
    await panel.click(clear);
    await panel.waitForSelector('[role="dialog"]');
    expect(await panel.$eval('[role="dialog"]', (el) => el.getAttribute('aria-label'))).toBe('Clear 7 tabs?');
    expect(await panel.$eval('[role="dialog"]', (el) => el.textContent)).toContain('7 open tabs in');
    await harness.shot(panel, 'x-clear-question');
    // Nothing has been closed while the question stands. Escape answers no.
    expect(await strip()).toEqual(before);
    await panel.keyboard.press('Escape');
    await panel.waitForFunction(() => !document.querySelector('[role="dialog"]'));
    expect(await strip()).toEqual(before);

    await panel.click(clear);
    await panel.waitForSelector('[role="dialog"] .btn.primary');
    await panel.click('[role="dialog"] .btn.primary');
    await waitFor(async () => (await strip()).length === 1, 'the seven tabs to be archived');
    expect((await archivedUrls()).filter((url) => url.includes('/clear-'))).toHaveLength(7);
    await panel.evaluate(() => [...document.querySelectorAll<HTMLElement>('.toast button')].find((button) => button.textContent?.trim() === 'Undo')?.click());
    await waitFor(async () => (await strip()).length === 8, 'Undo to reopen all seven');
    await waitFor(async () => JSON.stringify(await strip()) === JSON.stringify(before), 'Undo to put all seven back where they were', 5000).catch(() => undefined);
    expect(await strip()).toEqual(before);
    expect((await archivedUrls()).filter((url) => url.includes('/clear-'))).toEqual([]);
    await dismissToasts();
    await closeAllBut([harness.site('/start-page')]);
  });

  // ───────────────────────────── X9.6 moving within a Space ─────────────────────────────

  it('X9.6: next and previous tab stay inside the Space on show, and one command pins and unpins', async () => {
    const one = (await openTab(harness.site('/walk-one'), false)).tab;
    const two = (await openTab(harness.site('/walk-two'), false)).tab;
    const elsewhere = (await openTab(harness.site('/walk-elsewhere'), false)).tab;
    await steady();
    const other = (await ask(panel, 'space.create', { name: 'Other' })) as { id: string };
    await ask(panel, 'tab.moveToSpace', { tabId: elsewhere.id, spaceId: other.id });
    const start = await tabAt(harness.site('/start-page'));
    await ask(panel, 'tab.focus', { tabId: start.id });
    // The Space's tabs in strip order, from the start page round: the tab in the other Space is not among them.
    const mine = (await strip()).filter((path) => path !== '/walk-elsewhere');
    const startAt = mine.indexOf('/start-page');
    const round = (step: number): string => mine[(startAt + step + mine.length) % mine.length] as string;
    const active = async (): Promise<string> => new URL((await tabs()).find((tab) => tab.windowId === windowId && tab.active)?.url ?? 'http://x/none').pathname;
    const seen: string[] = [];
    for (let i = 0; i < 3; i++) {
      const from = (await tabs()).find((tab) => tab.windowId === windowId && tab.active) as TabInfo;
      await pressShortcut('tab.nextInSpace', from.id);
      await waitFor(async () => (await active()) !== new URL(from.url).pathname, 'the next tab to come forward');
      seen.push(await active());
    }
    // The tab in the other Space is skipped, and the end comes round to the start.
    expect(seen).toEqual([round(1), round(2), round(3)]);
    expect(seen.includes('/walk-elsewhere')).toBe(false);
    await pressShortcut('tab.previousInSpace', start.id);
    await waitFor(async () => (await active()) === round(-1), 'the previous tab to come forward');

    await pressShortcut('tab.togglePin', two.id);
    await waitFor(async () => (await doc()).items.some((item) => item.url === harness.site('/walk-two')), 'the tab to be pinned');
    await pressShortcut('tab.togglePin', two.id);
    await waitFor(async () => (await doc()).items.length === 0, 'the tab to be unpinned');
    expect((await tabs()).some((tab) => tab.id === two.id)).toBe(true);
    void one;
    await ask(panel, 'space.delete', { id: other.id });
    await dismissToasts();
    await closeAllBut([harness.site('/start-page')]);
  });

  // ───────────────────────────── X6 and X9.2 the command bar ─────────────────────────────

  describe('the command bar', () => {
    const openBar = async (): Promise<Page> => {
      const internal = await harness.browser.newPage();
      await internal.goto('chrome://version');
      await internal.bringToFront();
      const tab = (await tabs()).find((entry) => entry.url === internal.url()) as TabInfo; // Edge shows it as edge://version
      await pressShortcut('commandBar.open', tab.id);
      const target = await harness.browser.waitForTarget((candidate) => candidate.url().includes('/commandbar.html'), { timeout: 15_000 });
      const bar = (await target.asPage()) as Page;
      await bar.waitForSelector('[role="combobox"]');
      return bar;
    };
    const closeBar = async (bar: Page): Promise<void> => {
      // Escape clears what was typed, and a second Escape closes the bar.
      for (let i = 0; i < 2 && !bar.isClosed(); i++) await bar.keyboard.press('Escape').catch(() => undefined);
      await waitFor(async () => !harness.browser.targets().some((target) => target.url().includes('/commandbar.html')), 'the command bar to close');
      await closeAllBut([harness.site('/start-page')]);
    };
    const options = (bar: Page): Promise<{ group: string; title: string; selected: boolean }[]> =>
      bar.$$eval('[role="option"]', (els) =>
        els.map((el) => ({ group: el.closest('[role="group"]')?.querySelector('.group-title')?.textContent ?? '', title: el.querySelector('.result-title')?.textContent ?? '', selected: el.getAttribute('aria-selected') === 'true' })),
      );
    const typed = async (bar: Page, text: string): Promise<{ group: string; title: string; selected: boolean }[]> => {
      await bar.$eval('[role="combobox"]', (el) => ((el as HTMLInputElement).value = ''));
      await bar.type('[role="combobox"]', text);
      await pause(350);
      return options(bar);
    };

    it('X6: a small typing mistake still finds the tab, after exact matches; a command runs on Return only when the whole phrase names it', async () => {
      await openTab(harness.site('/quarterly-budget'), false);
      await openTab(harness.site('/budgie-care'), false);
      // A tab opened in the background may load a moment later (Vivaldi 8.3): the bar searches titles.
      await waitFor(async () => Object.values((await live()).tabs).filter((tab) => ['Quarterly budget', 'Budgie care'].includes(tab.title)).length === 2, 'both pages to have their titles');
      const bar = await openBar();
      // "budgte" has two letters swapped.
      const mistaken = await typed(bar, 'budgte');
      expect(mistaken.filter((option) => option.group === 'Open tabs').map((option) => option.title)).toContain('Quarterly budget');
      // An exact match comes before a near one.
      const mixed = (await typed(bar, 'budgie')).filter((option) => option.group === 'Open tabs').map((option) => option.title);
      expect(mixed[0]).toBe('Budgie care');
      await harness.shot(bar, 'x-command-bar-typo');
      // With typing mistakes switched off, the mistake finds nothing among the tabs.
      await setSettings({ commandBarTypos: false });
      await pause(300);
      expect((await typed(bar, 'budgte')).filter((option) => option.group === 'Open tabs')).toEqual([]);
      await setSettings({ commandBarTypos: true });

      // Part of a command's name: it is offered, but Return does not run it. The selection sits on something that destroys nothing.
      const part = await typed(bar, 'clear the arch');
      const offered = part.find((option) => option.title === 'Clear the archive');
      expect(offered).toBeDefined();
      expect(offered?.selected).toBe(false);
      // The whole phrase: now it is what Return runs.
      const whole = await typed(bar, 'open settings');
      expect(whole.find((option) => option.selected)?.title).toBe('Open Lifeboat settings');
      await bar.keyboard.press('Enter');
      await panel.waitForFunction(() => document.querySelector('.view-title')?.textContent === 'Settings');
      await panel.click('[aria-label="Back to the sidebar"]');
      await closeBar(bar);
    });

    it('X9.2: bookmarks and history are off until turned on, then appear as their own groups after the archive, and nothing is stored', async () => {
      const worker = await harness.worker();
      await worker.evaluate(async (url) => {
        await chrome.bookmarks.create({ title: 'Lighthouse keeping manual', url });
      }, harness.site('/lighthouse-manual'));
      // A page the user visited and then left for another one in the same tab: it is in the browser's history and nowhere else
      // (a page whose tab is closed goes to Lifeboat's archive, and the bar lists a page once, in the archive).
      const visited = await harness.browser.newPage();
      await visited.goto(harness.site('/lighthouse-history-tour'));
      await visited.goto(harness.site('/somewhere-after'));
      await visited.close();
      await pause(500);

      let bar = await openBar();
      expect((await typed(bar, 'lighthouse')).filter((option) => ['Bookmarks', 'History'].includes(option.group))).toEqual([]);
      await closeBar(bar);

      await setSettings({ bookmarksInCommandBar: true, historyInCommandBar: true });
      bar = await openBar();
      const found = await typed(bar, 'lighthouse');
      expect(found.filter((option) => option.group === 'Bookmarks').map((option) => option.title)).toEqual(['Lighthouse keeping manual']);
      expect(found.filter((option) => option.group === 'History').map((option) => option.title)).toContain('Lighthouse history tour');
      const groups = [...new Set(found.map((option) => option.group))];
      expect(groups.indexOf('Bookmarks')).toBeLessThan(groups.indexOf('History'));
      expect(groups.indexOf('History')).toBeLessThan(groups.indexOf('Web'));
      await harness.shot(bar, 'x-command-bar-sources');
      // Return on the bookmark opens it in a tab.
      const at = found.findIndex((option) => option.group === 'Bookmarks');
      for (let i = 0; i < at; i++) await bar.keyboard.press('ArrowDown');
      await bar.keyboard.press('Enter');
      await tabAt(harness.site('/lighthouse-manual'));
      // Nothing of it is in Lifeboat's own storage.
      const stored = await worker.evaluate(async () => JSON.stringify(await chrome.storage.local.get(['lifeboat.doc', 'lifeboat.log'])));
      expect(stored).not.toContain('lighthouse-history-tour');
      expect(stored).not.toContain('Lighthouse keeping manual');
      await setSettings({ bookmarksInCommandBar: false, historyInCommandBar: false });
      await closeBar(bar);
    });
  });

  // ───────────────────────────── X9.1 the recent-tab picker ─────────────────────────────

  describe('the recent-tab picker', () => {
    const picker = async (): Promise<{ page: Page | null; url: string }> => {
      const target = await harness.browser.waitForTarget((candidate) => candidate.url().includes('/recent.html'), { timeout: 15_000 });
      return { page: await target.asPage().catch(() => null), url: target.url() };
    };
    const noPicker = (): Promise<void> => waitFor(() => !harness.browser.targets().some((target) => target.url().includes('/recent.html')), 'the picker to go away');
    const activePath = async (): Promise<string> => new URL((await tabs()).find((tab) => tab.windowId === windowId && tab.active)?.url ?? 'http://x/none').pathname;
    let pages: Page[] = [];

    beforeEach(async () => {
      // Looked at in this order, so "recent-c" is the tab on screen, then b, then a.
      pages = [];
      for (const name of ['a', 'b', 'c']) {
        pages.push((await openTab(harness.site(`/recent-${name}`))).page);
        await pause(250);
      }
    });

    it('a tap goes straight back to the previous tab, with no picker', async () => {
      const c = await tabAt(harness.site('/recent-c'));
      await pressShortcut('tab.showRecent', c.id);
      await waitFor(async () => (await activePath()) === '/recent-b', 'the previous tab to come forward');
      await pause(900);
      expect(harness.browser.targets().some((target) => target.url().includes('/recent.html'))).toBe(false);
      // And a second tap, later, goes back again.
      await pressShortcut('tab.showRecent', (await tabAt(harness.site('/recent-b'))).id);
      await waitFor(async () => (await activePath()) === '/recent-c', 'the tap to go back');
      await pause(900);
    });

    it('held and repeated, it opens the picker over the page; another press walks on; letting go of the modifier switches', async () => {
      const c = await tabAt(harness.site('/recent-c'));
      const page = pages[2] as Page;
      await page.bringToFront();
      // The user holds Alt, and presses the key twice within the walk time.
      await page.keyboard.down('Alt');
      await pressShortcut('tab.showRecent', c.id);
      await pause(150);
      const b = await tabAt(harness.site('/recent-b'));
      await pressShortcut('tab.showRecent', b.id);
      const shown = await picker();
      expect(new URL(shown.url).searchParams.get('surface')).toBe('overlay');
      // It is drawn over the page the first press went to, inside a closed shadow root.
      const host = pages[1] as Page;
      await host.waitForSelector('lifeboat-recent-tabs');
      expect(await host.evaluate(() => document.querySelector('lifeboat-recent-tabs')?.shadowRoot ?? null)).toBeNull();
      const frame = await waitForFrame(host);
      await frame.waitForSelector('[role="option"][aria-selected="true"]');
      const rows = (): Promise<{ title: string; selected: boolean }[]> => frame.$$eval('[role="option"]', (els) => els.map((el) => ({ title: el.querySelector('.picker-name')?.textContent ?? '', selected: el.getAttribute('aria-selected') === 'true' })));
      const first = await rows();
      // Most recent first, as they stood when the walk began on "recent c"; the first press went one back, the second one further.
      expect(first.slice(0, 3).map((entry) => entry.title)).toEqual(['Recent c', 'Recent b', 'Recent a']);
      expect(first.find((entry) => entry.selected)?.title).toBe('Recent a');
      await harness.shot(host, 'x-recent-picker');
      // A third press walks on to the next tab down the list.
      await pressShortcut('tab.showRecent', b.id);
      await waitFor(async () => (await rows()).findIndex((entry) => entry.selected) === 3, 'the choice to move on');
      const chosen = (await rows())[3]?.title;
      expect(chosen).toBe('Start page');
      // Alt goes up: this is the release the browser never reports to the extension.
      await host.keyboard.up('Alt');
      await waitFor(async () => (await activePath()) === '/start-page', 'letting go to switch to the chosen tab');
      await noPicker();
      expect(await host.evaluate(() => document.querySelector('lifeboat-recent-tabs'))).toBeNull();
    });

    it('on a page of the browser itself the picker is a small window, and Escape goes back to where the walk began', async () => {
      const internal = await harness.browser.newPage();
      await internal.goto('chrome://version');
      await internal.bringToFront();
      const tab = (await tabs()).find((entry) => entry.url === internal.url()) as TabInfo; // Edge shows it as edge://version
      // From the command bar or the sidebar there is no key held: the picker opens at once and waits.
      await ask(panel, 'command.run', { id: 'tab.showRecent', tabId: tab.id, windowId });
      const shown = await picker();
      expect(new URL(shown.url).searchParams.get('surface')).toBe('window');
      const windowType = await (await harness.worker()).evaluate(async () => (await chrome.windows.getAll({ populate: true })).find((win) => win.tabs?.some((entry) => (entry.url ?? '').includes('/recent.html')))?.type);
      expect(windowType).toBe('popup');
      const page = shown.page as Page;
      await page.waitForSelector('[role="option"][aria-selected="true"]');
      await harness.shot(page, 'x-recent-picker-window');
      await page.keyboard.press('ArrowDown');
      await page.keyboard.press('Escape');
      await noPicker();
      expect((await tabs()).find((entry) => entry.id === tab.id)?.active).toBe(true);
      // The picker's own tab never became one of the user's tabs.
      expect(Object.values((await live()).tabs).some((entry) => entry.url.includes('recent.html'))).toBe(false);
      await internal.close();
    });
  });

  // ───────────────────────────── X9.8 the log ─────────────────────────────

  it('X9.8: the log is shown and cleared in settings, and after all of the above holds no address and no title', async () => {
    await ask(panel, 'panel.show', { view: 'settings', action: 'diagnostics', windowId });
    await panel.waitForFunction(() => document.querySelector('.view-title')?.textContent === 'Settings');
    await panel.evaluate(() => [...document.querySelectorAll<HTMLElement>('#settings-diagnostics ~ .setting-links button')].find((button) => button.textContent?.startsWith('Show the log'))?.click());
    await panel.waitForSelector('.log .log-line');
    const text = await panel.$eval('.log', (el) => el.textContent ?? '');
    expect(text).toContain('Lifeboat was installed');
    await harness.shot(panel, 'x-diagnostics-log');
    const raw = await (await harness.worker()).evaluate(async () => JSON.stringify((await chrome.storage.local.get('lifeboat.log'))['lifeboat.log']));
    for (const secret of ['127.0.0.1', 'localhost', 'http', 'Recent', 'Lighthouse', 'budget', 'start-page', 'Start page']) expect(raw, secret).not.toContain(secret);
    await panel.evaluate(() => [...document.querySelectorAll<HTMLElement>('#settings-diagnostics ~ .setting-links button')].find((button) => button.textContent?.trim() === 'Clear')?.click());
    await panel.waitForFunction(() => document.querySelectorAll('.log .log-line').length === 1 && document.querySelector('.log .log-line span')?.textContent === 'The log was cleared');
    expect(await panel.$eval('.log .log-line span', (el) => el.textContent)).toBe('The log was cleared');
    // What the browser decides instead of Lifeboat is stated here too.
    expect(await panel.$eval('#sidebar-browser-decides', (el) => el.textContent)).toContain('decides where the sidebar sits and how wide it is');
    await panel.click('[aria-label="Back to the sidebar"]');
  });

  // ───────────────────────────── X1 and X2 the ways in ─────────────────────────────

  const showView = async (view: string): Promise<void> => {
    await ask(panel, 'panel.show', { view, windowId });
  };
  const upload = async (selector: string, path: string): Promise<void> => {
    const input = await panel.waitForSelector(selector);
    await (input as unknown as { uploadFile(...paths: string[]): Promise<void> }).uploadFile(path);
  };
  const statusText = (): Promise<string> => panel.$eval('.preview-line', (el) => el.textContent ?? '');

  it('X1: an imperfect Arc file is imported, not refused; the preview names what comes in empty; a second file adds only the new pins, matched by Arc id', async () => {
    await showView('arcImport');
    // Arc may be running: the user is asked to quit it, and may import anyway (X1 item 10).
    expect(await (await panel.waitForSelector('#arc-quit-note'))?.evaluate((el) => el.textContent)).toContain('import anyway');
    await upload('input[aria-label="Arc sidebar file"]', `${SHARED}fixtures/arc/lenient-space-without-sections.json`);
    await panel.waitForSelector('.preview-line');
    expect(await statusText()).toBe('4 Spaces, 1 pinned tab');
    const ticks = await panel.$$eval('.tick', (els) => els.map((el) => el.textContent ?? ''));
    expect(ticks.filter((text) => text.includes('Comes in empty'))).toHaveLength(2);
    await harness.shot(panel, 'x-arc-lenient-preview');
    await panel.click('button[aria-label="Choose another file"], .dialog-actions .btn:not(.primary)');

    // The acceptance pair: 3 Spaces and 40 pins, then the same sidebar with 2 more pins.
    await upload('input[aria-label="Arc sidebar file"]', `${SHARED}fixtures/arc/acceptance-3-spaces-40-pins.json`);
    await panel.waitForFunction(() => document.querySelector('.preview-line')?.textContent?.startsWith('3 Spaces, 40 pinned tabs'));
    await panel.click('.dialog-actions .btn.primary');
    await panel.waitForFunction(() => document.querySelector('.card[role="status"] h2')?.textContent?.includes('Import finished'));
    const after = await doc();
    expect(after.items.filter((item) => item.kind === 'pin')).toHaveLength(40);
    expect((after.items as { arcId?: string }[]).every((item) => typeof item.arcId === 'string')).toBe(true);
    // A pin renamed in Lifeboat keeps its Arc id, so the second import does not bring the old name back.
    const renamed = after.items.find((item) => item.kind === 'pin') as { id: string };
    await ask(panel, 'item.rename', { id: renamed.id, name: 'Renamed in Lifeboat' });
    await panel.click('.card[role="status"] .btn.primary'); // "Show my sidebar"
    await panel.waitForSelector('.tree');
    await showView('arcImport');
    await upload('input[aria-label="Arc sidebar file"]', `${SHARED}fixtures/arc/acceptance-3-spaces-40-pins-plus-2.json`);
    await panel.waitForSelector('.preview-line');
    await panel.click('.dialog-actions .btn.primary');
    await panel.waitForFunction(() => /Added 2 pinned tabs\./.test(document.querySelector('.card[role="status"]')?.textContent ?? ''));
    expect((await doc()).items.filter((item) => item.kind === 'pin')).toHaveLength(42);
    await panel.click('.card[role="status"] .btn.primary');
  });

  it('X2: a bookmarks file goes into the Space the user picks, through a preview, and a second import adds nothing', async () => {
    const target = (await ask(panel, 'space.create', { name: 'Bookmarks' })) as { id: string };
    await showView('otherImports');
    await upload('input[aria-label="Bookmarks file"]', `${SHARED}fixtures/bookmarks-html/chrome.html`);
    await panel.waitForSelector('#bookmarks-ready');
    await panel.select('[aria-labelledby="bookmarks-ready"] select', target.id);
    await panel.waitForFunction(() => document.querySelector('[aria-labelledby="bookmarks-ready"] .preview-line')?.textContent === '12 pinned tabs, 3 folders');
    await harness.shot(panel, 'x-bookmarks-preview');
    const before = (await doc()).items.length;
    expect(before).toBe(0);
    await panel.click('[aria-labelledby="bookmarks-ready"] .btn.primary');
    await panel.waitForFunction(() => document.querySelector('.card[role="status"]')?.textContent?.includes('Added 12 pinned tabs, 3 folders to Bookmarks'));
    const items = (await doc()).items;
    expect(items).toHaveLength(15);
    expect(items.every((item) => (item as { spaceId?: string }).spaceId === target.id)).toBe(true);
    // The same file again: the preview says there is nothing new, and Import is not offered.
    await panel.evaluate(() => [...document.querySelectorAll<HTMLElement>('.card[role="status"] .btn')].find((button) => button.textContent?.includes('Import another file'))?.click());
    await upload('input[aria-label="Bookmarks file"]', `${SHARED}fixtures/bookmarks-html/chrome.html`);
    await panel.waitForSelector('#bookmarks-ready');
    await panel.select('[aria-labelledby="bookmarks-ready"] select', target.id);
    await panel.waitForFunction(() => (document.querySelector('[aria-labelledby="bookmarks-ready"] .preview-line')?.textContent ?? '').startsWith('Nothing new'));
    expect(await panel.$eval('[aria-labelledby="bookmarks-ready"] .btn.primary', (el) => (el as HTMLButtonElement).disabled)).toBe(true);
    // A file that is not a bookmarks file is refused in the page and changes nothing.
    await panel.click('[aria-labelledby="bookmarks-ready"] .btn:not(.primary)');
    await upload('input[aria-label="Bookmarks file"]', `${SHARED}fixtures/bookmarks-html/damaged-chrome-json.html`);
    await panel.waitForSelector('#import-bookmarks .callout.error');
    expect((await doc()).items).toHaveLength(15);
  });

  it('X2: a Search spaces file brings its Spaces, pins and favorites', async () => {
    await showView('otherImports');
    await upload('input[aria-label="Search spaces file"]', `${SHARED}fixtures/search-spaces/simple.json`);
    await panel.waitForSelector('#search-ready');
    expect(await panel.$eval('[aria-labelledby="search-ready"] .preview-line', (el) => el.textContent)).toBe('1 Space, 5 pinned tabs, 1 folder, 2 favorites');
    await panel.click('[aria-labelledby="search-ready"] .btn.primary');
    await panel.waitForFunction(() => document.querySelector('.card[role="status"]')?.textContent?.includes('Added 1 Space, 5 pinned tabs, 1 folder, 2 favorites'));
    const after = await doc();
    expect(after.spaces.map((space) => space.name)).toContain('Home');
    expect(after.items.filter((item) => item.kind === 'favorite')).toHaveLength(2);
    // The command bar's command reaches the same view.
    await panel.click('.card[role="status"] .btn.primary');
    await ask(panel, 'command.run', { id: 'import.bookmarks', windowId });
    await panel.waitForSelector('#import-bookmarks');
  });

  // ───────────────────────────── X9.5 hand-off tabs ─────────────────────────────

  it('X9.5: a tab matching a hand-off pattern is archived and closed a minute after it opens, on the browser’s alarm; other tabs stay', { timeout: 150_000 }, async () => {
    // Off by default: nothing is scheduled for such a tab.
    const early = (await openTab(harness.site('/launch/early'), false)).tab;
    await pause(500);
    const alarm = async (): Promise<number | null> => (await harness.worker()).evaluate(async () => (await chrome.alarms.get('lifeboat.handoff'))?.scheduledTime ?? null);
    expect(await alarm()).toBeNull();

    await setSettings({ closeHandoffTabs: true, handoffPatterns: ['http://127.0.0.1/launch/*'] });
    expect((await doc()).settings.handoffPatterns).toEqual(['127.0.0.1/launch/*']);
    const opened = Date.now();
    const launchTab = (await openTab(harness.site('/launch/meeting-42'), false)).tab;
    const plain = (await openTab(harness.site('/launched-earlier-notes'), false)).tab;
    await waitFor(async () => (await alarm()) !== null, 'the alarm to be set');
    const due = (await alarm()) as number;
    expect(due - opened).toBeGreaterThan(55_000);
    expect(due - opened).toBeLessThan(66_000);

    // Half a minute in, it is still there.
    await pause(30_000);
    expect((await tabs()).some((tab) => tab.id === launchTab.id)).toBe(true);
    await waitFor(async () => !(await tabs()).some((tab) => tab.id === launchTab.id), 'the hand-off tab to be closed by the alarm', 60_000);
    expect(Date.now() - opened).toBeGreaterThanOrEqual(59_000);
    expect(await archivedUrls()).toContain(harness.site('/launch/meeting-42'));
    // The ordinary tab, and the one opened before the feature was on, are untouched.
    expect((await tabs()).some((tab) => tab.id === plain.id)).toBe(true);
    expect((await tabs()).some((tab) => tab.id === early.id)).toBe(true);
    expect(await alarm()).toBeNull();
    await setSettings({ closeHandoffTabs: false, handoffPatterns: [] });
    await closeAllBut([harness.site('/start-page')]);
  });
});

/** The picker's frame inside the overlay on a page. */
async function waitForFrame(page: Page) {
  let found = page.frames().find((frame) => frame.url().includes('/recent.html'));
  await waitFor(() => Boolean((found = page.frames().find((frame) => frame.url().includes('/recent.html')))), 'the picker’s frame');
  return found as NonNullable<typeof found>;
}

describe('X7: the idle clock across a quit', () => {
  let harness: Harness;
  const { tabs, live } = helpers(() => harness);

  beforeAll(async () => {
    harness = await launch({ build: 'e2e' });
  });

  afterAll(async () => {
    await harness?.close();
  });

  it('a tab’s idle time is counted from when it was last looked at, not from when the browser was started again', async () => {
    const urls = ['/idle-one', '/idle-two', '/idle-three'].map((path) => harness.site(path));
    for (const url of urls) {
      const page = await harness.browser.newPage();
      await page.goto(url);
    }
    const tracked = async (): Promise<boolean> => {
      const known = Object.values((await live())?.tabs ?? {});
      return urls.every((url) => known.some((tab) => tab.url === url));
    };
    await waitFor(tracked, 'the tabs to be tracked');
    await pause(1200);
    const quitAt = Date.now();
    const before = Object.fromEntries(Object.values((await live()).tabs).map((tab) => [tab.url, tab.lastViewed]));
    // "idle-one" and "idle-two" were last looked at before the quit; "idle-three" is on screen.
    expect(before[urls[0] as string]).toBeLessThan(quitAt);

    await harness.restart(6000);
    const startedAt = Date.now();
    await waitFor(tracked, 'the restored tabs to be tracked again', 30_000);
    await pause(1500);
    const restored = (await tabs()).filter((tab) => urls.includes(tab.url));
    expect(restored).toHaveLength(3);
    const after = Object.fromEntries(Object.values((await live()).tabs).map((tab) => [tab.url, tab.lastViewed]));
    for (const url of urls.slice(0, 2)) {
      // The clock was not reset by the restart: it still reads the moment before the quit.
      expect(after[url], url).toBeLessThan(quitAt);
      expect(after[url], url).toBe(before[url]);
      // So the time the browser was closed counts as idle time.
      expect(startedAt - (after[url] as number)).toBeGreaterThanOrEqual(6000);
    }
    // The browser's own record agrees, which is what the archive check compares against.
    const accessed = await (await harness.worker()).evaluate(async () => Object.fromEntries((await chrome.tabs.query({})).map((tab) => [tab.url ?? '', tab.lastAccessed ?? 0])));
    for (const url of urls.slice(0, 2)) expect(accessed[url], url).toBeLessThan(quitAt);
    // The archive check itself runs on the restarted browser and finds nothing due after a few seconds.
    const page = await harness.open('sidepanel.html?surface=tab');
    await page.waitForSelector('.app');
    expect(await ask(page, 'archive.runNow', {})).toMatchObject({ archived: 0 });
  });
});
