/**
 * The acceptance scenarios of Peek (E2), Split View (E3), Boosts (E4) and
 * media controls (E5), for real: the built extension in Chrome for Testing,
 * with real pages on two local sites, real windows, the browser's own Split
 * View, registered content scripts, user scripts and sound.
 */
import type { Page } from 'puppeteer';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import type { Harness } from './harness';
import { ask, launch, storedDocument, waitFor } from './harness';

interface TabInfo {
  id: number;
  url: string;
  windowId: number;
  index: number;
  active: boolean;
  groupId: number;
  split: number;
  audible: boolean;
  muted: boolean;
}
interface WindowInfo {
  id: number;
  type: string;
  urls: string[];
}
interface BoostShape {
  id: string;
  site: string;
  enabled: boolean;
  hiddenElements?: string[];
  javascript?: string;
  javascriptEnabled?: boolean;
  css?: string;
}
interface LiveShape {
  tabs: Record<string, { id: number; spaceId: string | null; itemId: string | null; half?: number; splitId?: number }>;
  windows: Record<string, { kind: string }>;
}
interface Sample {
  when: string;
  rootShown: boolean;
  bannerShown: boolean;
  background: string | null;
  boosted: boolean;
}

describe('Peek, Split View, Boosts and media controls in Chrome for Testing', () => {
  /** Whether this browser has a Split View an extension can drive, as the capability module asks. */
  let split = true;
  let harness: Harness;
  let panel: Page;
  let windowId: number;
  let spaceId: string;

  const tabs = async (): Promise<TabInfo[]> =>
    (await harness.worker()).evaluate(async () =>
      (await chrome.tabs.query({})).map((tab) => ({
        id: tab.id as number,
        url: tab.url ?? tab.pendingUrl ?? '',
        windowId: tab.windowId,
        index: tab.index,
        active: tab.active,
        groupId: tab.groupId,
        split: (tab as { splitViewId?: number }).splitViewId ?? -1,
        audible: tab.audible === true,
        muted: tab.mutedInfo?.muted === true,
      })),
    );
  const tabAt = async (url: string): Promise<TabInfo> => {
    let found: TabInfo | undefined;
    await waitFor(async () => Boolean((found = (await tabs()).find((tab) => tab.url === url))), `a tab at ${url}`);
    return found as TabInfo;
  };
  const windows = async (): Promise<WindowInfo[]> =>
    (await harness.worker()).evaluate(async () => (await chrome.windows.getAll({ populate: true })).map((win) => ({ id: win.id as number, type: win.type as string, urls: (win.tabs ?? []).map((tab) => tab.url ?? tab.pendingUrl ?? '') })));
  const popups = async (): Promise<WindowInfo[]> => (await windows()).filter((win) => win.type === 'popup');
  const live = async (): Promise<LiveShape> => (await harness.worker()).evaluate(async () => (await chrome.storage.local.get('lifeboat.live'))['lifeboat.live'] as LiveShape);
  const boosts = async (): Promise<BoostShape[]> => ((await storedDocument(harness)) as unknown as { boosts: BoostShape[] }).boosts;
  const archivedUrls = async (): Promise<string[]> =>
    (await harness.worker()).evaluate(
      () =>
        new Promise<string[]>((resolve, reject) => {
          const opening = indexedDB.open('lifeboat-archive');
          opening.onerror = () => reject(new Error('The archive could not be opened.'));
          opening.onsuccess = () => {
            const db = opening.result;
            if (!db.objectStoreNames.contains('entries')) return resolve([]);
            const all = db.transaction('entries').objectStore('entries').getAll();
            all.onsuccess = () => resolve((all.result as { url: string }[]).map((entry) => entry.url));
            all.onerror = () => reject(new Error('The archive could not be read.'));
          };
        }),
    );
  const registeredScripts = async (): Promise<string[]> => (await harness.worker()).evaluate(async () => (await chrome.scripting.getRegisteredContentScripts()).map((script) => script.id));
  /** Opens a tab in the main window the way Lifeboat's own "new tab" does, and returns its page. */
  const openTab = async (url: string): Promise<{ page: Page; tab: TabInfo }> => {
    await (await harness.worker()).evaluate((address, win) => chrome.tabs.create({ url: address, windowId: win, active: true }), url, windowId);
    const page = await harness.pageAt(url);
    await page.bringToFront();
    return { page, tab: await tabAt(url) };
  };
  const closeTabs = async (urls: string[]): Promise<void> => {
    const ids = (await tabs()).filter((tab) => urls.some((url) => tab.url.startsWith(url))).map((tab) => tab.id);
    if (ids.length > 0) await (await harness.worker()).evaluate((list) => chrome.tabs.remove(list), ids);
  };
  /** Makes a pinned item for an address and opens its tab. */
  const pin = async (title: string, url: string): Promise<{ itemId: string; page: Page; tab: TabInfo }> => {
    const item = (await ask(panel, 'item.create', { kind: 'pin', spaceId, title, url })) as { id: string };
    await ask(panel, 'item.open', { id: item.id, windowId });
    const page = await harness.pageAt(url);
    await page.bringToFront();
    return { itemId: item.id, page, tab: await tabAt(url) };
  };
  const clickInPanel = async (selector: string): Promise<void> => {
    await panel.waitForSelector(selector);
    await panel.click(selector);
  };

  beforeAll(async () => {
    harness = await launch({ build: 'e2e', sound: true });
    panel = await harness.sidePanel();
    await panel.waitForSelector('.app');
    windowId = (await tabAt(harness.site('/start-page'))).windowId;
    spaceId = (await storedDocument(harness)).spaces[0]?.id as string;
    split = await (await harness.worker()).evaluate(() => typeof (chrome.tabs as unknown as { createSplit?: unknown }).createSplit === 'function');
  });

  afterAll(async () => {
    await harness?.close();
  });

  it('this browser has what the features need: Split View, user scripts and the e2e build’s permissions', async () => {
    const worker = await harness.worker();
    const found = await worker.evaluate(async () => ({
      createSplit: typeof (chrome.tabs as unknown as { createSplit?: unknown }).createSplit,
      permissions: await chrome.permissions.getAll(),
      registered: (await chrome.scripting.getRegisteredContentScripts()).map((script) => [script.id, script.runAt]),
    }));
    // Chrome for Testing has Split View. Another browser may not (Opera 141): then the Split View
    // scenarios are skipped, and what is checked instead is that the extension offers none of it.
    if (!process.env.LIFEBOAT_E2E_BROWSER) expect(found.createSplit).toBe('function');
    expect(found.createSplit).toBe(split ? 'function' : 'undefined');
    expect(found.permissions.origins).toContain('*://*/*');
    // Peek's page script is registered to run before anything on the page does.
    expect(found.registered).toContainEqual(['lifeboat.peek', 'document_start']);
  });

  // ───────────────────────────── E2 Peek ─────────────────────────────

  describe('Peek (E2)', () => {
    let pinned: { itemId: string; page: Page; tab: TabInfo };

    beforeAll(async () => {
      // Signed in on the other site in an ordinary tab, before any preview is opened.
      const { page } = await openTab(harness.other('/login'));
      await page.close();
      pinned = await pin('Pinned app', harness.site('/pinned-app'));
    });

    it('a link to another site, clicked in a pinned tab, opens in a preview over the page and the pinned tab stays put (scenario 1)', async () => {
      const before = (await tabs()).filter((tab) => tab.windowId === windowId).map((tab) => tab.id);
      await pinned.page.click('#other');
      await waitFor(async () => (await popups()).length === 1, 'the preview window');
      const [preview] = await popups();
      expect(preview?.urls).toEqual([harness.other('/article')]);
      const peekPage = await harness.pageAt(harness.other('/article'));
      expect(await peekPage.title()).toBe('Article');

      // The pinned tab did not navigate, and no tab was added to the window.
      expect(pinned.page.url()).toBe(harness.site('/pinned-app'));
      expect((await tabs()).filter((tab) => tab.windowId === windowId).map((tab) => tab.id)).toEqual(before);
      // The preview's tab is not one of the user's tabs.
      const state = await live();
      expect(state.windows[String(preview?.id)]?.kind).toBe('peek');
      const peekTab = await tabAt(harness.other('/article'));
      expect(state.tabs[String(peekTab.id)]).toBeUndefined();
      await panel.waitForSelector('.peek-bar');
      expect(await panel.$eval('.peek-bar-text', (el) => el.textContent)).toBe('Peek: localhost');
      await harness.shot(panel, 'peek-bar');
    });

    it('Escape closes the preview and leaves no tab and no archive entry behind (scenario 2)', async () => {
      const count = (await tabs()).length;
      const peekPage = await harness.pageAt(harness.other('/article'));
      await peekPage.bringToFront();
      await peekPage.keyboard.press('Escape');
      await waitFor(async () => (await popups()).length === 0, 'the preview to close');
      expect((await tabs()).length).toBe(count - 1);
      expect((await tabs()).some((tab) => tab.url === harness.other('/article'))).toBe(false);
      expect(await archivedUrls()).not.toContain(harness.other('/article'));
      await panel.waitForSelector('.peek-bar', { hidden: true });
    });

    it('a click outside the preview, on the dimmed page, closes it too (requirement 4)', async () => {
      await pinned.page.bringToFront();
      await pinned.page.click('#other');
      await waitFor(async () => (await popups()).length === 1, 'the preview window');
      // The page behind is dimmed by Lifeboat's own element, which the page cannot see into.
      await pinned.page.waitForSelector('lifeboat-peek');
      await pinned.page.mouse.click(40, 500);
      await waitFor(async () => (await popups()).length === 0, 'the preview to close');
      expect(await pinned.page.$('lifeboat-peek')).toBeNull();
      expect(await archivedUrls()).not.toContain(harness.other('/article'));
    });

    it('the page in the preview is signed in like any other tab, and its security headers are untouched (requirement 5)', async () => {
      await pinned.page.bringToFront();
      await pinned.page.click('#who');
      const peekPage = await harness.pageAt(harness.other('/whoami'));
      await peekPage.waitForSelector('#who');
      expect(await peekPage.$eval('#who', (el) => el.textContent)).toBe('Signed in as lifeboat-user');
      // The site forbids being shown in a frame, and still does: nothing was stripped to show it.
      const headers = await peekPage.evaluate(async () => {
        const response = await fetch(location.href, { credentials: 'include' });
        return { frame: response.headers.get('x-frame-options'), policy: response.headers.get('content-security-policy') };
      });
      expect(headers).toEqual({ frame: 'DENY', policy: "frame-ancestors 'none'" });
      expect((await (await harness.worker()).evaluate(() => chrome.runtime.getManifest().permissions ?? [])).some((permission) => /webRequest|declarativeNetRequest/.test(permission))).toBe(false);
      await ask(panel, 'peek.close', {});
      await waitFor(async () => (await popups()).length === 0, 'the preview to close');
    });

    it('same-site links behave normally (requirement 6)', async () => {
      await pinned.page.bringToFront();
      await Promise.all([pinned.page.waitForNavigation(), pinned.page.click('#same')]);
      expect(pinned.page.url()).toBe(harness.site('/same-site-page'));
      expect(await popups()).toHaveLength(0);
      await Promise.all([pinned.page.waitForNavigation(), pinned.page.goBack()]);
      expect(pinned.page.url()).toBe(harness.site('/pinned-app'));
    });

    it('a link that opens a new tab from a pinned tab becomes the preview instead', async () => {
      const before = (await tabs()).filter((tab) => tab.windowId === windowId).length;
      await pinned.page.bringToFront();
      await pinned.page.click('#blank');
      await waitFor(async () => (await popups()).some((win) => win.urls.includes(harness.other('/article-in-new-tab'))), 'the new tab to become the preview');
      expect((await tabs()).filter((tab) => tab.windowId === windowId)).toHaveLength(before);
      await ask(panel, 'peek.close', {});
      await waitFor(async () => (await popups()).length === 0, 'the preview to close');
    });

    it('Shift+click on a link in any tab opens it in a preview (requirement 2)', async () => {
      const { page } = await openTab(harness.site('/pinned-app?ordinary'));
      // An ordinary tab: a plain click on the same link navigates as it always has.
      await page.keyboard.down('Shift');
      await page.click('#other');
      await page.keyboard.up('Shift');
      await waitFor(async () => (await popups()).length === 1, 'the preview window');
      expect((await popups())[0]?.urls).toEqual([harness.other('/article')]);
      expect(page.url()).toBe(harness.site('/pinned-app?ordinary'));
      await ask(panel, 'peek.close', {});
      await waitFor(async () => (await popups()).length === 0, 'the preview to close');
      await Promise.all([page.waitForNavigation(), page.click('#other')]);
      expect(page.url()).toBe(harness.other('/article'));
      expect(await popups()).toHaveLength(0);
      await page.close();
    });

    it('"Open as a tab" turns the preview into a tab of the current Space, next to the tab it came from (requirement 3)', async () => {
      await pinned.page.bringToFront();
      await pinned.page.click('#other');
      await waitFor(async () => (await popups()).length === 1, 'the preview window');
      const peekTab = await tabAt(harness.other('/article'));
      await clickInPanel('.peek-bar [aria-label="Open the preview as a tab"]');
      await waitFor(async () => (await popups()).length === 0, 'the preview window to go');
      const moved = (await tabs()).find((tab) => tab.id === peekTab.id) as TabInfo;
      const origin = (await tabs()).find((tab) => tab.id === pinned.tab.id) as TabInfo;
      expect(moved.windowId).toBe(windowId);
      expect(moved.index).toBe(origin.index + 1);
      expect(moved.groupId).toBe(origin.groupId);
      expect((await live()).tabs[String(moved.id)]).toMatchObject({ spaceId, itemId: null });
      await panel.waitForFunction(() => [...document.querySelectorAll('.row.tab')].some((row) => row.textContent?.includes('Article')));
      await closeTabs([harness.other('/article')]);
    });

    it('"Open beside" puts the preview next to the pinned tab in the browser’s Split View (requirement 3)', async () => {
      await pinned.page.bringToFront();
      await pinned.page.click('#other');
      await waitFor(async () => (await popups()).length === 1, 'the preview window');
      if (!split) {
        // No Split View in this browser: the preview offers no "Open beside", and closes as usual.
        await panel.waitForSelector('.peek-bar');
        expect(await panel.$('.peek-bar [aria-label="Open the preview beside this page"]')).toBeNull();
        const peekPage = await harness.pageAt(harness.other('/article'));
        await peekPage.bringToFront();
        await peekPage.keyboard.press('Escape');
        await waitFor(async () => (await popups()).length === 0, 'the preview window to go');
        await panel.waitForSelector('.peek-bar', { hidden: true });
        return;
      }
      await clickInPanel('.peek-bar [aria-label="Open the preview beside this page"]');
      await waitFor(async () => (await popups()).length === 0, 'the preview window to go');
      await waitFor(async () => ((await tabs()).find((tab) => tab.id === pinned.tab.id)?.split ?? -1) !== -1, 'the split');
      const now = await tabs();
      const origin = now.find((tab) => tab.id === pinned.tab.id) as TabInfo;
      const beside = now.find((tab) => tab.url === harness.other('/article')) as TabInfo;
      expect(beside.split).toBe(origin.split);
      expect(beside.windowId).toBe(windowId);
      await ask(panel, 'split.remove', { tabId: origin.id });
      await closeTabs([harness.other('/article')]);
    });

    it('Peek can be turned off for one pinned item, and then its links are ordinary links (requirement 7)', async () => {
      await ask(panel, 'item.update', { id: pinned.itemId, patch: { peekDisabled: true } });
      await pinned.page.bringToFront();
      await Promise.all([pinned.page.waitForNavigation(), pinned.page.click('#other')]);
      expect(pinned.page.url()).toBe(harness.other('/article'));
      expect(await popups()).toHaveLength(0);
      await ask(panel, 'item.update', { id: pinned.itemId, patch: { peekDisabled: false } });
      await closeTabs([harness.other('/article'), harness.site('/pinned-app')]);
    });

    it('with Peek switched off in Features, nothing is caught and the rest of Lifeboat is unaffected', async () => {
      await ask(panel, 'settings.setModule', { id: 'peek', on: false });
      // The worker hears of the switch through the change to the stored document, a moment later.
      await waitFor(async () => !(await registeredScripts()).includes('lifeboat.peek'), 'Peek’s script to be taken away');
      const { page } = await openTab(harness.site('/pinned-app?peek-off'));
      await page.keyboard.down('Shift');
      await page.click('#same');
      await page.keyboard.up('Shift');
      await new Promise((resolve) => setTimeout(resolve, 500));
      expect(Object.values((await live()).windows).some((win) => win.kind === 'peek')).toBe(false);
      // Shift+click did what the browser does with it (a new window); tidy that up.
      const extra = (await windows()).filter((win) => win.id !== windowId);
      for (const win of extra) await (await harness.worker()).evaluate((id) => chrome.windows.remove(id), win.id);
      await page.close();
      await ask(panel, 'settings.setModule', { id: 'peek', on: true });
      await waitFor(async () => (await registeredScripts()).includes('lifeboat.peek'), 'Peek’s script to be registered again');
    });
  });

  // ───────────────────────────── E3 Split View ─────────────────────────────

  describe('Split View (E3)', () => {
    let a: TabInfo;
    let b: TabInfo;
    let c: TabInfo;
    const fresh = async (tab: TabInfo): Promise<TabInfo> => (await tabs()).find((candidate) => candidate.id === tab.id) as TabInfo;

    beforeAll(async () => {
      a = (await openTab(harness.site('/split-left'))).tab;
      b = (await openTab(harness.site('/split-middle'))).tab;
      c = (await openTab(harness.other('/split-right'))).tab;
    });

    it('"Split with" a chosen tab that is not next to it first moves the tab beside it, then pairs them (requirements 1 and 5)', async (context) => {
      if (!split) context.skip('this browser has no Split View an extension can drive (tabs.createSplit)');
      expect((await fresh(c)).index).toBe((await fresh(a)).index + 2);
      await ask(panel, 'command.run', { id: 'split.with', tabId: a.id, windowId, targetTabId: c.id });
      await waitFor(async () => (await fresh(a)).split !== -1, 'the split');
      const [left, right, middle] = [await fresh(a), await fresh(c), await fresh(b)];
      expect(right.split).toBe(left.split);
      expect(right.index).toBe(left.index + 1);
      expect(middle.split).toBe(-1);
      expect(middle.index).toBe(right.index + 1);
    });

    it('the side panel shows the pair as one row with two halves (requirement 2)', async (context) => {
      if (!split) context.skip('this browser has no Split View an extension can drive (tabs.createSplit)');
      await panel.waitForSelector('.row.tab [data-split] .half[data-half="right"]');
      const halves = await panel.$$eval('.row.tab [data-split] .half', (els) => els.map((el) => [el.getAttribute('data-half'), el.textContent]));
      expect(halves).toEqual([
        ['left', 'Split left'],
        ['right', 'Split right'],
      ]);
      const rows = await panel.$$eval('.row.tab', (els) => els.map((el) => el.textContent ?? ''));
      expect(rows.filter((text) => text.includes('Split left') || text.includes('Split right'))).toHaveLength(1);
      await panel.click('.row.tab [data-split] .half[data-half="right"]');
      await waitFor(async () => (await fresh(c)).active, 'the right half to be shown');
      await harness.shot(panel, 'split-row');
    });

    it('"Swap sides" puts the right page on the left and keeps the pair (requirement 1)', async (context) => {
      if (!split) context.skip('this browser has no Split View an extension can drive (tabs.createSplit)');
      const before = [await fresh(a), await fresh(c)];
      await ask(panel, 'command.run', { id: 'split.swap', tabId: a.id, windowId });
      await waitFor(async () => (await fresh(c)).index < (await fresh(a)).index, 'the sides to swap');
      const [left, right] = [await fresh(c), await fresh(a)];
      expect(right.index).toBe(left.index + 1);
      expect(left.split).not.toBe(-1);
      expect(right.split).toBe(left.split);
      expect(left.index).toBe(before[0]?.index);
      await panel.waitForFunction(() => document.querySelector('.row.tab [data-split] .half[data-half="left"]')?.textContent === 'Split right');
    });

    it('a split pair is pinned as one item, and reopening it restores both pages side by side (scenario and requirement 3)', async (context) => {
      if (!split) context.skip('this browser has no Split View an extension can drive (tabs.createSplit)');
      const item = (await ask(panel, 'split.pin', { tabId: a.id })) as { id: string; kind: string; url: string; secondUrl: string };
      expect(item).toMatchObject({ kind: 'splitPair', url: harness.other('/split-right'), secondUrl: harness.site('/split-left') });
      await panel.waitForSelector('.row.item [data-split] .half[data-half="right"]');

      await ask(panel, 'tab.close', { tabId: a.id });
      await ask(panel, 'tab.close', { tabId: c.id });
      await waitFor(async () => !(await tabs()).some((tab) => tab.id === a.id || tab.id === c.id), 'both halves to close');
      expect((await storedDocument(harness)).items.some((entry) => entry.id === item.id)).toBe(true);

      await ask(panel, 'item.open', { id: item.id, windowId });
      const left = await tabAt(harness.other('/split-right'));
      const right = await tabAt(harness.site('/split-left'));
      await waitFor(async () => ((await tabs()).find((tab) => tab.id === left.id)?.split ?? -1) !== -1, 'the pair to be split again');
      const now = await tabs();
      const [first, second] = [now.find((tab) => tab.id === left.id) as TabInfo, now.find((tab) => tab.id === right.id) as TabInfo];
      expect(second.split).toBe(first.split);
      expect(second.index).toBe(first.index + 1);
      const state = await live();
      expect(state.tabs[String(first.id)]).toMatchObject({ itemId: item.id, half: 1 });
      expect(state.tabs[String(second.id)]).toMatchObject({ itemId: item.id, half: 2 });
      a = second;
      c = first;
    });

    it('"Unsplit" separates the pair (requirement 1)', async (context) => {
      if (!split) context.skip('this browser has no Split View an extension can drive (tabs.createSplit)');
      await ask(panel, 'command.run', { id: 'split.remove', tabId: a.id, windowId });
      await waitFor(async () => (await fresh(a)).split === -1 && (await fresh(c)).split === -1, 'the pair to separate');
    });

    it('"Open link in Split View" opens the link beside the page it was on (requirement 1)', async (context) => {
      if (!split) context.skip('this browser has no Split View an extension can drive (tabs.createSplit)');
      await ask(panel, 'split.openLink', { tabId: b.id, url: harness.other('/opened-beside') });
      const opened = await tabAt(harness.other('/opened-beside'));
      await waitFor(async () => (await fresh(b)).split !== -1, 'the split');
      const anchor = await fresh(b);
      expect((await fresh(opened)).split).toBe(anchor.split);
      expect((await fresh(opened)).index).toBe(anchor.index + 1);
      const menus = await (await harness.worker()).evaluate(() => chrome.runtime.getManifest().permissions?.includes('contextMenus'));
      expect(menus).toBe(true);
      await ask(panel, 'split.remove', { tabId: b.id });
    });

    it('switched off in Features, the Split commands are refused and nothing else changes', async () => {
      await ask(panel, 'settings.setModule', { id: 'splitView', on: false });
      await expect(ask(panel, 'command.run', { id: 'split.withPrevious', tabId: b.id, windowId })).rejects.toThrow(/switched off/);
      expect((await fresh(b)).split).toBe(-1);
      await ask(panel, 'settings.setModule', { id: 'splitView', on: true });
      const item = (await storedDocument(harness)).items.find((entry) => entry.kind === 'splitPair');
      await closeTabs([harness.site('/split-'), harness.other('/split-'), harness.other('/opened-beside')]);
      if (item) await ask(panel, 'item.delete', { id: item.id });
    });
  });

  // ───────────────────────────── E4 Boosts ─────────────────────────────

  describe('Boosts (E4)', () => {
    let page: Page;
    let tab: TabInfo;
    const samples = (): Promise<Sample[]> => page.evaluate(() => (window as unknown as { __samples: Sample[] }).__samples);
    const reload = async (): Promise<void> => {
      await page.reload({ waitUntil: 'load' });
      await page.waitForFunction(() => (window as unknown as { __samples: unknown[] }).__samples.length >= 20);
    };
    const save = (patch: Record<string, unknown>): Promise<unknown> => ask(panel, 'boosts.save', { site: '127.0.0.1', patch });
    const computed = (selector: string, property: string): Promise<string> => page.evaluate((s, p) => getComputedStyle(document.querySelector(s) as Element).getPropertyValue(p), selector, property);

    beforeAll(async () => {
      ({ page, tab } = await openTab(harness.site('/boostable')));
    });

    it('a Boost is made for the site of the current tab from the side panel, and its edits show at once (requirements 1 and 2)', async () => {
      await ask(panel, 'tab.focus', { tabId: tab.id });
      await ask(panel, 'command.run', { id: 'boosts.open', tabId: tab.id, windowId });
      await clickInPanel('.boost-new .btn.primary');
      await panel.waitForSelector('[data-boost-site="127.0.0.1"]');
      expect((await boosts()).map((boost) => [boost.site, boost.enabled])).toEqual([['127.0.0.1', true]]);
      // The Boost's page script is registered for this site, to run before the page paints.
      const registered = await (await harness.worker()).evaluate(async () => (await chrome.scripting.getRegisteredContentScripts({ ids: ['lifeboat.boost'] })).map((script) => ({ matches: script.matches, runAt: script.runAt })));
      expect(registered).toEqual([{ matches: ['*://127.0.0.1/*'], runAt: 'document_start' }]);

      await save({ css: 'body { background: rgb(1, 2, 3) !important; }' });
      await page.waitForFunction(() => getComputedStyle(document.body).backgroundColor === 'rgb(1, 2, 3)');
      await save({ font: 'serif', textSize: 130, tint: '#ff8800', colorScheme: 'dark' });
      await page.waitForFunction(() => getComputedStyle(document.body).fontFamily.includes('Georgia'));
      expect(await computed('#text', 'font-family')).toContain('Georgia');
      expect(await computed('html', 'zoom')).toBe('1.3');
      expect(await computed('html', 'color-scheme')).toBe('dark');
      expect(await page.evaluate(() => getComputedStyle(document.documentElement, '::after').backgroundColor)).toBe('rgb(255, 136, 0)');
      expect(await computed('html', 'accent-color')).toBe('rgb(255, 136, 0)');
      await harness.shot(page, 'boosted-page');
      await harness.shot(panel, 'boost-editor');
      await save({ font: null, textSize: null, tint: null, colorScheme: null });
      await page.waitForFunction(() => !getComputedStyle(document.body).fontFamily.includes('Georgia'));
    });

    it('the Boost’s CSS is in place before the page first paints: there is no flash of the unboosted page (scenario)', async () => {
      await reload();
      const seen = await samples();
      expect(seen.length).toBeGreaterThanOrEqual(20);
      // At every frame from the first, either nothing was visible yet or the Boost's background was already there.
      const flashes = seen.filter((sample) => sample.when !== 'head' && sample.rootShown && sample.background !== 'rgb(1, 2, 3)');
      expect(flashes).toEqual([]);
      // The first time anything showed, it was the boosted page, and that was within the first few frames:
      // the page is held back only for as long as it takes to read the Boost from storage.
      const frames = seen.filter((sample) => sample.when.startsWith('frame'));
      const firstShown = frames.findIndex((sample) => sample.rootShown);
      expect(firstShown).toBeGreaterThanOrEqual(0);
      expect(firstShown).toBeLessThan(10);
      expect(frames[firstShown]).toMatchObject({ rootShown: true, boosted: true, background: 'rgb(1, 2, 3)' });
      const paint = await page.evaluate(() => performance.getEntriesByType('paint').map((entry) => [entry.name, Math.round(entry.startTime)]));
      expect(paint.length).toBeGreaterThan(0);
    });

    it('Zap hides the clicked element now and on every later visit, with no flash, and can be undone (scenario and requirement 3)', async () => {
      await page.bringToFront();
      await ask(panel, 'boosts.startZap', { tabId: tab.id });
      await page.waitForSelector('lifeboat-zap');
      await page.click('#banner');
      await waitFor(async () => ((await boosts())[0]?.hiddenElements ?? []).length === 1, 'the Zap to be saved');
      expect((await boosts())[0]?.hiddenElements).toEqual(['#banner']);
      expect(await computed('#banner', 'display')).toBe('none');
      // The page did not act on the click: the banner's own button was not pressed, the page did not navigate.
      expect(page.url()).toBe(harness.site('/boostable'));

      // A second element, then Undo with the keyboard.
      await page.click('#promo');
      await waitFor(async () => ((await boosts())[0]?.hiddenElements ?? []).length === 2, 'the second Zap');
      expect(await computed('#promo', 'display')).toBe('none');
      await page.keyboard.down('Control');
      await page.keyboard.press('z');
      await page.keyboard.up('Control');
      await waitFor(async () => ((await boosts())[0]?.hiddenElements ?? []).length === 1, 'the Undo');
      await page.waitForFunction(() => getComputedStyle(document.getElementById('promo') as Element).display !== 'none');
      await page.keyboard.press('Escape');
      await page.waitForSelector('lifeboat-zap', { hidden: true });
      expect(await computed('#banner', 'display')).toBe('none');

      // A later visit: the banner is never seen, from the first frame on.
      await reload();
      const seen = await samples();
      expect(seen.filter((sample) => sample.bannerShown)).toEqual([]);
      expect(await computed('#banner', 'display')).toBe('none');
      expect(await computed('#promo', 'display')).not.toBe('none');

      // "Show again" in the editor undoes it later.
      await ask(panel, 'boosts.unzap', { selector: '#banner', site: '127.0.0.1' });
      await page.waitForFunction(() => getComputedStyle(document.getElementById('banner') as Element).display !== 'none');
    });

    it('the boosted tab is marked in the side panel, and one command switches all Boosts off (requirements 4 and 5)', async () => {
      // A tab on another site, to tell a boosted tab from one that is not.
      const elsewhere = await openTab(harness.other('/not-boosted'));
      await page.bringToFront();
      await clickInPanel('[aria-label="Back to the sidebar"]');
      await panel.waitForSelector('.row.tab .boost-mark');
      await panel.waitForFunction(() => [...document.querySelectorAll('.row.tab')].some((row) => row.textContent?.includes('Not boosted')));
      const rows = await panel.$$eval('.row.tab', (els) => els.map((row) => ({ text: row.textContent ?? '', marked: Boolean(row.querySelector('.boost-mark')) })));
      // The Boost belongs to the site: every tab on it is marked, and no other.
      expect(rows.find((row) => row.text.includes('Boostable page'))?.marked).toBe(true);
      expect(rows.find((row) => row.text.includes('Start page'))?.marked).toBe(true);
      expect(rows.find((row) => row.text.includes('Not boosted'))?.marked).toBe(false);
      await harness.shot(panel, 'boost-mark');
      await elsewhere.page.close();

      await ask(panel, 'command.run', { id: 'boosts.disableAll', windowId });
      await page.waitForFunction(() => getComputedStyle(document.body).backgroundColor === 'rgb(255, 255, 255)');
      await panel.waitForSelector('.row.tab .boost-mark', { hidden: true });
      await reload();
      expect((await samples()).some((sample) => sample.boosted)).toBe(false);
      expect((await boosts())[0]?.enabled).toBe(true);
      await ask(panel, 'command.run', { id: 'boosts.enableAll', windowId });
      await page.waitForFunction(() => getComputedStyle(document.body).backgroundColor === 'rgb(1, 2, 3)');
    });

    it('the JavaScript editor is disabled, with the risk explained, until the browser’s own user-scripts switch is on (requirement 3)', async () => {
      const status = ((await ask(panel, 'boosts.status', {})) as { userScripts: string }).userScripts;
      await ask(panel, 'command.run', { id: 'boosts.open', tabId: tab.id, windowId });
      await panel.waitForSelector('[data-boost-section="javascript"] textarea');
      if (process.env.LIFEBOAT_E2E_BROWSER && status === 'ready') {
        // Vivaldi 8.3 runs user scripts without any switch of its own: the extension's check finds
        // them usable at once, so the editor is open and the code runs, with the risk still shown.
        await panel.bringToFront();
        await panel.evaluate(() => window.dispatchEvent(new Event('focus')));
        await panel.waitForFunction(() => (document.querySelector('[data-boost-section="javascript"] textarea') as HTMLTextAreaElement | null)?.disabled === false);
        expect(await panel.$eval('[data-testid="js-risk"]', (el) => el.textContent)).toContain('it can read what you type there');
        await save({ javascript: 'document.documentElement.dataset.boostJs = "ran";', javascriptEnabled: true });
        await ask(panel, 'boosts.sync', {});
        await reload();
        await page.waitForFunction(() => document.documentElement.dataset.boostJs === 'ran');
        return;
      }
      expect(status).toBe('needsToggle');
      expect(await panel.$eval('[data-boost-section="javascript"] textarea', (el) => (el as HTMLTextAreaElement).disabled)).toBe(true);
      expect(await panel.$eval('[data-testid="js-risk"]', (el) => el.textContent)).toContain('it can read what you type there');
      expect(await panel.$eval('[data-boost-section="javascript"] .boost-steps', (el) => el.textContent)).toContain('Allow User Scripts');
      await harness.shot(panel, 'boost-javascript-off');
      // Code saved while the switch is off does not run.
      await save({ javascript: 'document.documentElement.dataset.boostJs = "ran";', javascriptEnabled: true });
      await reload();
      expect(await page.evaluate(() => document.documentElement.dataset.boostJs ?? null)).toBeNull();

      await harness.allowUserScripts();
      await waitFor(async () => ((await ask(panel, 'boosts.status', {})) as { userScripts: string }).userScripts === 'ready', 'user scripts to be allowed');
      await panel.bringToFront();
      await panel.evaluate(() => window.dispatchEvent(new Event('focus')));
      await panel.waitForFunction(() => (document.querySelector('[data-boost-section="javascript"] textarea') as HTMLTextAreaElement | null)?.disabled === false);
      await ask(panel, 'boosts.sync', {});
      await reload();
      await page.waitForFunction(() => document.documentElement.dataset.boostJs === 'ran');
      await harness.shot(panel, 'boost-javascript-on');
    });

    it('a Boost exports to a file and imports again with its JavaScript switched off; Boosts are in the backup file (requirements 6 and 8)', async () => {
      const [boost] = await boosts();
      const file = (await ask(panel, 'boosts.export', { id: boost?.id })) as { name: string; text: string };
      expect(file.name).toBe('127.0.0.1.lifeboat-boost.json');
      expect(JSON.parse(file.text)).toMatchObject({ format: 'lifeboat-boost', version: 1, boost: { site: '127.0.0.1', javascriptEnabled: true } });
      const backup = (await ask(panel, 'backup.export', { includeArchive: false })) as { text: string };
      expect((JSON.parse(backup.text) as { boosts: BoostShape[] }).boosts.map((entry) => entry.site)).toEqual(['127.0.0.1']);

      await ask(panel, 'boosts.delete', { id: boost?.id });
      await page.waitForFunction(() => getComputedStyle(document.body).backgroundColor === 'rgb(255, 255, 255)');
      const result = (await ask(panel, 'boosts.import', { text: file.text })) as { javascriptOff: boolean; boost: BoostShape };
      expect(result.javascriptOff).toBe(true);
      expect(result.boost).toMatchObject({ site: '127.0.0.1', javascriptEnabled: false, css: 'body { background: rgb(1, 2, 3) !important; }' });
      await reload();
      expect(await computed('body', 'background-color')).toBe('rgb(1, 2, 3)');
      expect(await page.evaluate(() => document.documentElement.dataset.boostJs ?? null)).toBeNull();
    });

    it('switched off in Features, pages go back to how the site made them', async () => {
      await ask(panel, 'settings.setModule', { id: 'boosts', on: false });
      await page.waitForFunction(() => getComputedStyle(document.body).backgroundColor === 'rgb(255, 255, 255)');
      const registered = await (await harness.worker()).evaluate(async () => (await chrome.scripting.getRegisteredContentScripts()).map((script) => script.id));
      expect(registered).not.toContain('lifeboat.boost');
      expect(registered).toContain('lifeboat.peek');
      await ask(panel, 'settings.setModule', { id: 'boosts', on: true });
      await page.waitForFunction(() => getComputedStyle(document.body).backgroundColor === 'rgb(1, 2, 3)');
      const [boost] = await boosts();
      await ask(panel, 'boosts.delete', { id: boost?.id });
      await page.close();
      await clickInPanel('[aria-label="Back to the sidebar"]');
    });
  });

  // ───────────────────────────── E5 media controls ─────────────────────────────

  describe('media controls (E5)', () => {
    let first: { page: Page; tab: TabInfo };
    let second: { page: Page; tab: TabInfo };
    const row = (tab: TabInfo): string => `[data-player-tab="${tab.id}"]`;
    const paused = (page: Page): Promise<boolean> => page.evaluate(() => (document.getElementById('audio') as HTMLAudioElement).paused);

    it('a tab that plays gets a row with its title, play/pause, mute and "go to tab" (scenario and requirements 1 and 2)', async () => {
      first = await openTab(harness.site('/player'));
      await waitFor(async () => ((await tabs()).find((tab) => tab.id === first.tab.id) as TabInfo).audible, 'the browser to call the tab audible', 20_000);
      await panel.waitForSelector(row(first.tab));
      expect(await panel.$eval(`${row(first.tab)} .player-name`, (el) => el.textContent)).toBe('Player page');
      await panel.waitForSelector(`${row(first.tab)} [aria-label="Pause Player page"]`);
      // This page offers no "next" or "previous", so the row has none.
      expect(await panel.$(`${row(first.tab)} [aria-label="Next track"]`)).toBeNull();
      await harness.shot(panel, 'media-row');

      await panel.click(`${row(first.tab)} [data-action="toggle"]`);
      await waitFor(() => paused(first.page), 'the page to pause');
      await panel.waitForSelector(`${row(first.tab)} [aria-label="Play Player page"]`);
      await panel.click(`${row(first.tab)} [data-action="toggle"]`);
      await waitFor(async () => !(await paused(first.page)), 'the page to play again');

      await panel.click(`${row(first.tab)} [data-action="mute"]`);
      await waitFor(async () => ((await tabs()).find((tab) => tab.id === first.tab.id) as TabInfo).muted, 'the tab to be muted');
      await panel.waitForSelector(`${row(first.tab)} [data-action="mute"][aria-pressed="true"]`);
      await panel.click(`${row(first.tab)} [data-action="mute"]`);
      await waitFor(async () => !((await tabs()).find((tab) => tab.id === first.tab.id) as TabInfo).muted, 'the tab to be unmuted');
    });

    it('several playing tabs each get a row, and "go to tab" brings the right one forward (requirement 5)', async () => {
      second = await openTab(harness.other('/player?session=1'));
      await waitFor(async () => ((await tabs()).find((tab) => tab.id === second.tab.id) as TabInfo).audible, 'the second tab to be audible', 20_000);
      await panel.waitForSelector(row(second.tab));
      expect(await panel.$$eval('.players .player', (rows) => rows.length)).toBe(2);
      expect(((await tabs()).find((tab) => tab.id === second.tab.id) as TabInfo).active).toBe(true);
      await panel.click(`${row(first.tab)} .player-title`);
      await waitFor(async () => ((await tabs()).find((tab) => tab.id === first.tab.id) as TabInfo).active, 'the first player’s tab to come forward');
    });

    it('next and previous appear when the page offers them through Media Session, and they work (requirement 3)', async () => {
      // The first time on a site the page's handlers were registered before Lifeboat was looking: a reload shows them.
      await second.page.reload({ waitUntil: 'load' });
      await panel.waitForSelector(`${row(second.tab)} [aria-label="Next track"]`, { timeout: 20_000 });
      expect(await panel.$(`${row(second.tab)} [aria-label="Previous track"]`)).not.toBeNull();
      await panel.waitForFunction((selector) => document.querySelector(`${selector} .player-name`)?.textContent === 'Track 1', {}, row(second.tab));
      expect(await panel.$eval(`${row(second.tab)} .player-artist`, (el) => el.textContent)).toBe('The Test Band');
      await panel.click(`${row(second.tab)} [aria-label="Next track"]`);
      await second.page.waitForFunction(() => (window as unknown as { __track: number }).__track === 2);
      await panel.waitForFunction((selector) => document.querySelector(`${selector} .player-name`)?.textContent === 'Track 2', {}, row(second.tab));
      await panel.click(`${row(second.tab)} [aria-label="Previous track"]`);
      await second.page.waitForFunction(() => (window as unknown as { __track: number }).__track === 1);
      // The other page still offers neither.
      expect(await panel.$(`${row(first.tab)} [aria-label="Next track"]`)).toBeNull();
      await harness.shot(panel, 'media-rows');
    });

    it('picture-in-picture works for a playing video, from the row’s button (requirement 4)', async () => {
      await second.page.bringToFront();
      await panel.waitForSelector(`${row(second.tab)} [data-action="pip"]`);
      await panel.click(`${row(second.tab)} [data-action="pip"]`);
      await second.page.waitForFunction(() => document.pictureInPictureElement?.id === 'video', { timeout: 10_000 });
      await panel.waitForSelector(`${row(second.tab)} [data-action="pip"][aria-pressed="true"]`);
      await panel.click(`${row(second.tab)} [data-action="pip"]`);
      await second.page.waitForFunction(() => document.pictureInPictureElement === null);
      await panel.waitForSelector(`${row(second.tab)} [data-action="pip"][aria-pressed="false"]`);
    });

    it('a row goes when its tab closes, and the module can be switched off without touching the tabs', async () => {
      await second.page.close();
      await panel.waitForSelector(row(second.tab), { hidden: true });
      expect(await panel.$$eval('.players .player', (rows) => rows.length)).toBe(1);
      await ask(panel, 'settings.setModule', { id: 'media', on: false });
      await panel.waitForSelector('.players', { hidden: true });
      expect((await tabs()).some((tab) => tab.id === first.tab.id)).toBe(true);
      expect(await paused(first.page)).toBe(false);
      await ask(panel, 'settings.setModule', { id: 'media', on: true });
      await first.page.close();
    });
  });
});
