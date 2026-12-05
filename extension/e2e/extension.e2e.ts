/**
 * The E1 acceptance scenarios, for real: the built extension in Chrome for
 * Testing, with real tabs, tab groups, windows and storage.
 */
import { readFileSync } from 'node:fs';
import type { Page } from 'puppeteer';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import type { Harness } from './harness';
import { ask, EXTENSION_ID_FILE, launch, SHARED, storedDocument, waitFor } from './harness';

const BACKUP = `${SHARED}fixtures/backup/valid-v1.lifeboat.json`;

interface FixtureItem {
  id: string;
  kind: string;
  spaceId?: string | null;
  parentId?: string | null;
  title: string;
  customTitle?: string | null;
  order: number;
}
interface Fixture {
  app: { product: string };
  spaces: { id: string; name: string; order: number }[];
  items: FixtureItem[];
}

/** The parts of the stored live state and document these tests look at. */
interface LiveShape {
  tabs: Record<string, { id: number; windowId: number; spaceId: string | null; itemId: string | null; [key: string]: unknown }>;
  windows: Record<string, { kind: string; activeSpaceId: string | null }>;
  orphans: { id: number }[];
}
interface DocShape {
  spaces: { id: string; name: string }[];
}

const fixture = JSON.parse(readFileSync(BACKUP, 'utf8')) as Fixture;
const byOrder = <T extends { order: number }>(list: T[]): T[] => [...list].sort((a, b) => a.order - b.order);
const shown = (item: FixtureItem): string => item.customTitle?.trim() || item.title;

/** A Space's pinned zone as the sidebar lists it with every folder open: each folder followed by its contents. */
function pinnedTitles(spaceId: string, parentId: string | null = null): string[] {
  return byOrder(fixture.items.filter((item) => item.kind !== 'favorite' && item.spaceId === spaceId && (item.parentId ?? null) === parentId)).flatMap((item) => [
    shown(item),
    ...(item.kind === 'folder' ? pinnedTitles(spaceId, item.id) : []),
  ]);
}

async function groupsOf(harness: Harness): Promise<{ title: string; collapsed: boolean; tabs: number }[]> {
  const worker = await harness.worker();
  return worker.evaluate(async () => {
    const groups = await chrome.tabGroups.query({});
    return Promise.all(groups.map(async (group) => ({ title: group.title ?? '', collapsed: group.collapsed, tabs: (await chrome.tabs.query({ groupId: group.id })).length })));
  });
}

async function clickSpace(panel: Page, name: string): Promise<void> {
  await panel.evaluate((spaceName) => {
    const tab = [...document.querySelectorAll<HTMLElement>('.space-tab')].find((el) => el.title.startsWith(spaceName));
    if (!tab) throw new Error(`No Space named ${spaceName} in the switcher`);
    tab.click();
  }, name);
  await panel.waitForFunction((spaceName) => document.querySelector('.space-tab.selected .space-name')?.textContent === spaceName, {}, name);
}

/** Opens every folder that is closed, then reads the pinned rows from top to bottom. */
async function readPinned(panel: Page): Promise<string[]> {
  for (let guard = 0; guard < 20; guard++) {
    const opened = await panel.evaluate(() => {
      const closed = document.querySelector<HTMLElement>('.row.folder[aria-expanded="false"]');
      closed?.click();
      return Boolean(closed);
    });
    if (!opened) break;
    await panel.waitForFunction(() => true, { polling: 'raf' });
    await new Promise((resolve) => setTimeout(resolve, 150));
  }
  return panel.evaluate(() => [...document.querySelectorAll('.row.item .title')].map((el) => el.textContent ?? ''));
}

describe('Lifeboat in Chrome for Testing', () => {
  let harness: Harness;
  let panel: Page;

  beforeAll(async () => {
    harness = await launch();
    // The real side panel, opened by the toolbar button.
    panel = await harness.sidePanel();
    await panel.waitForSelector('.app');
  });

  afterAll(async () => {
    await harness?.close();
  });

  it('loads under the id other products are told about, with the install-time permissions and nothing more', async () => {
    const expected = JSON.parse(readFileSync(EXTENSION_ID_FILE, 'utf8')) as { chrome: string };
    expect(harness.id).toBe(expected.chrome);
    const worker = await harness.worker();
    const granted = await worker.evaluate(() => chrome.permissions.getAll());
    expect([...(granted.permissions ?? [])].sort()).toEqual(['alarms', 'contextMenus', 'sidePanel', 'storage', 'tabGroups', 'tabs', 'unlimitedStorage']);
    expect(granted.origins ?? []).toEqual([]);
    const commands = await worker.evaluate(() => chrome.commands.getAll());
    expect(commands.map((command) => command.name)).toEqual(expect.arrayContaining(['_execute_action', 'commandBar.open', 'tab.copyUrl', 'miniWindow.new']));
    expect(commands.filter((command) => command.shortcut).length).toBe(4);
  });

  it('starts with one Space and the open tabs grouped under it', async () => {
    const doc = await storedDocument(harness);
    expect(doc.spaces.map((space) => space.name)).toEqual(['Personal']);
    await panel.waitForSelector('.space-tab.selected');
    expect(await panel.$eval('.space-tab.selected .space-name', (el) => el.textContent)).toBe('Personal');
    expect(await panel.$eval('[role="tree"]', (el) => el.getAttribute('aria-label'))).toBe('Pinned and open tabs in Personal');
    await harness.shot(panel, '01-first-run');
  });

  it('E1 scenario 1: a backup made by the Mac app is imported and the panel shows the same Spaces and pins', async () => {
    expect(fixture.app.product).toBe('mac');

    // More menu → Backup and transfer.
    await panel.click('button[aria-label="More"]');
    await panel.waitForSelector('[role="menu"]');
    await panel.evaluate(() => {
      const entry = [...document.querySelectorAll<HTMLElement>('[role="menuitem"]')].find((el) => el.textContent?.includes('Backup and transfer'));
      entry?.click();
    });
    await panel.waitForSelector('input[aria-label="Lifeboat backup file"]');

    // Choose the file: the preview appears and nothing has changed yet.
    const input = await panel.$('input[aria-label="Lifeboat backup file"]');
    await input?.uploadFile(BACKUP);
    await panel.waitForSelector('.preview-table');
    expect((await storedDocument(harness)).spaces.map((space) => space.name)).toEqual(['Personal']);

    // Replace, so this browser holds exactly what the Mac made.
    await panel.evaluate(() => {
      [...document.querySelectorAll<HTMLElement>('.segmented [role="radio"]')].find((el) => el.textContent === 'Replace')?.click();
    });
    await panel.waitForFunction(() => document.querySelector('.segmented [aria-checked="true"]')?.textContent === 'Replace');
    await panel.waitForFunction(() => [...document.querySelectorAll('.dialog-actions .btn')].some((el) => el.textContent === 'Replace everything'));
    const previewRows = await panel.$$eval('.preview-table tbody tr', (rows) => rows.map((row) => [row.querySelector('th')?.textContent, row.querySelector('td')?.textContent]));
    expect(previewRows).toEqual(expect.arrayContaining([['Spaces', '4'], ['Favorites', '3'], ['Pinned tabs', '13'], ['Folders', '4']]));
    await harness.shot(panel, '02-import-preview');
    await panel.evaluate(() => {
      [...document.querySelectorAll<HTMLElement>('.dialog-actions .btn')].find((el) => el.textContent === 'Replace everything')?.click();
    });
    await panel.waitForSelector('.callout.ok');

    // Back in the sidebar: the same Spaces, in the same order.
    await panel.click('button[aria-label="Back to the sidebar"]');
    await panel.waitForSelector('.space-list');
    const expectedSpaces = byOrder(fixture.spaces);
    await panel.waitForFunction((count) => document.querySelectorAll('.space-tab').length === count, {}, expectedSpaces.length);
    const switcher = await panel.$$eval('.space-tab', (tabs) => tabs.map((tab) => (tab as HTMLElement).title.split(' · ')[0]));
    expect(switcher).toEqual(expectedSpaces.map((space) => space.name));

    // The same favorites.
    const favorites = await panel.$$eval('.favorite', (cells) => cells.map((cell) => cell.getAttribute('aria-label')?.replace(/, (closed|current tab).*$/, '')));
    expect(favorites).toEqual(byOrder(fixture.items.filter((item) => item.kind === 'favorite')).map(shown));

    // The same pinned tabs and folders in every Space, nesting and order included.
    let pins = 0;
    for (const space of expectedSpaces) {
      await clickSpace(panel, space.name);
      const expected = pinnedTitles(space.id);
      expect(await readPinned(panel), `pinned zone of ${space.name}`).toEqual(expected);
      pins += expected.length;
      if (space.name === 'Work') await harness.shot(panel, '03-imported-work');
    }
    expect(pins).toBe(fixture.items.filter((item) => item.kind !== 'favorite').length);

    // Imported items are closed until clicked: importing opened nothing.
    expect(await panel.$$eval('.row.item:not(.folder)', (rows) => rows.every((row) => row.classList.contains('closed')))).toBe(true);
  });

  it('E1 scenario 2: entering a Space expands its tab groups and collapses those of the others', async () => {
    const worker = await harness.worker();
    await clickSpace(panel, 'Work');
    await ask(panel, 'tab.new', { url: harness.site('/quarterly-report') });
    await ask(panel, 'tab.new', { url: harness.site('/design-review') });
    await clickSpace(panel, 'Home');
    await ask(panel, 'tab.new', { url: harness.site('/weekend-plans') });

    await waitFor(async () => {
      const groups = await groupsOf(harness);
      return groups.some((group) => group.title.includes('Work') && group.tabs >= 2) && groups.some((group) => group.title.includes('Home') && group.tabs >= 1);
    }, 'a tab group for each Space');

    // In Home: Home's group is open, Work's is collapsed.
    await waitFor(async () => {
      const groups = await groupsOf(harness);
      const home = groups.find((group) => group.title.includes('Home'));
      const work = groups.find((group) => group.title.includes('Work'));
      return home?.collapsed === false && work?.collapsed === true;
    }, "Work's group to collapse while Home is shown");
    expect(await panel.$$eval('.row.tab .title', (rows) => rows.length)).toBeGreaterThanOrEqual(1);

    // Switch to Work: the other way round, and the sidebar lists Work's tabs.
    await clickSpace(panel, 'Work');
    await waitFor(async () => {
      const groups = await groupsOf(harness);
      const home = groups.find((group) => group.title.includes('Home'));
      const work = groups.find((group) => group.title.includes('Work'));
      return work?.collapsed === false && home?.collapsed === true;
    }, "Home's group to collapse while Work is shown");
    await panel.waitForFunction(() => document.querySelectorAll('.row.tab').length >= 2);
    await harness.shot(panel, '04-work-with-tabs');

    // The tab on screen now belongs to Work.
    const active = await worker.evaluate(async () => {
      const [tab] = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
      const live = (await chrome.storage.local.get('lifeboat.live'))['lifeboat.live'] as LiveShape;
      const doc = (await chrome.storage.local.get('lifeboat.doc'))['lifeboat.doc'] as DocShape;
      const spaceId = live.tabs[String(tab?.id)]?.spaceId;
      return doc.spaces.find((space) => space.id === spaceId)?.name ?? null;
    });
    expect(active).toBe('Work');
  });

  it('a pinned item opens one tab, and clicking it again goes to that tab instead of opening another', async () => {
    await clickSpace(panel, 'Work');
    const title = pinnedTitles(byOrder(fixture.spaces)[0]?.id ?? '')[0] as string;
    const clickPin = (): Promise<void> =>
      panel.evaluate((name) => {
        const row = [...document.querySelectorAll<HTMLElement>('.row.item')].find((el) => el.querySelector('.title')?.textContent === name);
        row?.click();
      }, title);
    const worker = await harness.worker();
    const linked = (): Promise<number> =>
      worker.evaluate(async () => {
        const live = (await chrome.storage.local.get('lifeboat.live'))['lifeboat.live'] as LiveShape;
        return Object.values(live.tabs).filter((tab) => tab.itemId !== null).length;
      });
    await clickPin();
    await waitFor(async () => (await linked()) === 1, 'the pinned item to open its tab');
    await clickPin();
    await new Promise((resolve) => setTimeout(resolve, 600));
    expect(await linked()).toBe(1);
    await panel.waitForFunction((name) => [...document.querySelectorAll('.row.item:not(.closed) .title')].some((el) => el.textContent === name), {}, title);
  });

  it('E1 scenario 3: on a page of the browser itself, the command-bar shortcut opens the command bar in a small window', async () => {
    const internal = await harness.browser.newPage();
    await internal.goto('chrome://version');
    await internal.bringToFront();
    const worker = await harness.worker();

    // Deliver the command as the browser does when the shortcut is pressed on this tab.
    const delivered = await worker.evaluate(async () => {
      const [tab] = await chrome.tabs.query({ url: 'chrome://version/*' });
      if (!tab) return 'no tab';
      const event = chrome.commands.onCommand as unknown as { dispatch?: (name: string, tab: chrome.tabs.Tab) => void };
      if (typeof event.dispatch !== 'function') return 'no dispatch';
      event.dispatch('commandBar.open', tab);
      return 'dispatched';
    });
    if (delivered !== 'dispatched') {
      // This browser build does not expose the event's dispatcher: reach the same handler through the message bus.
      const tabId = await worker.evaluate(async () => (await chrome.tabs.query({ url: 'chrome://version/*' }))[0]?.id);
      await ask(panel, 'command.run', { id: 'commandBar.open', tabId });
    }

    const target = await harness.browser.waitForTarget((candidate) => candidate.url().includes('/commandbar.html'), { timeout: 15_000 });
    expect(new URL(target.url()).searchParams.get('surface')).toBe('window');
    const bar = await target.asPage();
    await bar.waitForSelector('[role="combobox"]');

    // It is a small window of its own, not a tab in the main window, and nothing was put into the page.
    const windowType = await worker.evaluate(async () => {
      const windows = await chrome.windows.getAll({ populate: true });
      return windows.find((win) => win.tabs?.some((tab) => (tab.url ?? '').includes('/commandbar.html')))?.type;
    });
    expect(windowType).toBe('popup');
    expect(await internal.evaluate(() => document.querySelector('lifeboat-command-bar'))).toBeNull();

    // Results come in the documented order.
    await bar.type('[role="combobox"]', 're');
    await bar.waitForFunction(() => document.querySelectorAll('[role="option"]').length > 0);
    const groups = await bar.$$eval('.group-title', (titles) => titles.map((el) => el.textContent));
    const order = ['Open tabs', 'Favorites and pinned', 'Archive', 'Actions', 'Web'];
    expect(groups.length).toBeGreaterThan(1);
    expect(groups).toEqual(order.filter((name) => groups.includes(name)));
    expect(groups[0]).toBe('Open tabs');
    expect(groups[groups.length - 1]).toBe('Web');
    await harness.shot(bar, '05-command-bar');

    // Return goes to the first result, an open tab, and the small window closes.
    const firstTitle = await bar.$eval('[role="option"][aria-selected="true"] .result-title', (el) => el.textContent);
    await bar.keyboard.press('Enter');
    await waitFor(async () => !(await harness.browser.targets()).some((candidate) => candidate.url().includes('/commandbar.html')), 'the command bar window to close');
    const activeTitle = await worker.evaluate(async () => {
      const windows = await chrome.windows.getAll({ populate: true, windowTypes: ['normal'] });
      return windows.flatMap((win) => win.tabs ?? []).filter((tab) => tab.active).map((tab) => tab.title ?? '');
    });
    expect(activeTitle.some((title) => title === firstTitle || (firstTitle ?? '').includes(title))).toBe(true);
    await internal.close();
  });

  it('a copy of the command bar not opened by the worker shows nothing, whatever its address says (X9.9)', async () => {
    // As a web page could open it: top-level, naming a tab and a window, and with a guessed ticket.
    for (const query of ['surface=window&tab=1&window=1', 'surface=window&ticket=00000000-0000-4000-8000-000000000000&tab=1']) {
      const copy = await harness.open(`commandbar.html?${query}`);
      await new Promise((resolve) => setTimeout(resolve, 1500));
      expect(await copy.evaluate(() => document.querySelector('[role="combobox"]') === null && (document.getElementById('app')?.childElementCount ?? 0) === 0)).toBe(true);
      await copy.close();
    }
  });

  it('the mini window opens as a popup window and "Open in Space" turns its page into a tab of the Space', async () => {
    const worker = await harness.worker();
    const glance = harness.site('/a-quick-glance');
    await ask(panel, 'miniWindow.open', { url: glance });
    await waitFor(
      async () =>
        worker.evaluate(async (address) => {
          const windows = await chrome.windows.getAll({ populate: true, windowTypes: ['popup'] });
          return windows.some((win) => win.tabs?.some((tab) => (tab.pendingUrl || tab.url || '') === address));
        }, glance),
      'the mini window',
    );
    await ask(panel, 'miniWindow.openInSpace', {});
    await waitFor(
      async () =>
        worker.evaluate(async (address) => {
          const popups = await chrome.windows.getAll({ populate: true, windowTypes: ['popup'] });
          const normal = await chrome.windows.getAll({ populate: true, windowTypes: ['normal'] });
          const inPopup = popups.some((win) => win.tabs?.some((tab) => (tab.pendingUrl || tab.url || '') === address));
          const tab = normal.flatMap((win) => win.tabs ?? []).find((candidate) => (candidate.pendingUrl || candidate.url || '') === address);
          const live = (await chrome.storage.local.get('lifeboat.live'))['lifeboat.live'] as { tabs: Record<string, { spaceId: string | null }>; noSingleTabGroups?: boolean };
          const recorded = tab?.id !== undefined && typeof live.tabs[String(tab.id)]?.spaceId === 'string';
          // In the Space's tab group; or, where the browser was seen not to keep such groups (Vivaldi 8.3,
          // which settings say beside Spaces), in the Space by Lifeboat's own record.
          const inSpace = Boolean(tab) && recorded && ((tab?.groupId ?? -1) !== -1 || live.noSingleTabGroups === true);
          return !inPopup && inSpace;
        }, glance),
      'the page to move into the Space',
    );
  });

  it('the sidebar draws in under 100 ms with 500 open tabs', async () => {
    const worker = await harness.worker();
    // 500 tab records in the live state, as after a long day. The sidebar draws from storage first
    // and only then asks the service worker to reconcile, so the first draw has all of them in it.
    await worker.evaluate(async () => {
      const live = (await chrome.storage.local.get('lifeboat.live'))['lifeboat.live'] as LiveShape;
      const windowId = Number(Object.keys(live.windows).find((id) => live.windows[id]?.kind === 'normal'));
      const spaceId = live.windows[String(windowId)]?.activeSpaceId ?? null;
      for (let i = 0; i < 500; i++) {
        const id = 2_000_000_000 + i;
        live.tabs[String(id)] = { id, windowId, index: 100 + i, url: `https://site-${i % 40}.example.com/page/${i}`, title: `Page ${i} of a long working day`, spaceId, itemId: null, lastViewed: Date.now() - i * 1000, routed: true };
      }
      await chrome.storage.local.set({ 'lifeboat.live': live });
    });
    // Reload the real side panel and read what it measured about its own first draw.
    await panel.reload();
    await panel.waitForFunction(() => performance.getEntriesByName('lifeboat:painted').length > 0);
    const measured = await panel.evaluate(() => {
      const render = performance.getEntriesByName('lifeboat:render')[0] as PerformanceMeasure;
      const detail = render.detail as { tabs: number; rows: number };
      return {
        render: render.duration,
        open: performance.getEntriesByName('lifeboat:open')[0]?.duration ?? -1,
        painted: performance.getEntriesByName('lifeboat:painted')[0]?.duration ?? -1,
        tabs: detail.tabs,
        rows: detail.rows,
      };
    });
    console.log(
      `Sidebar with ${measured.tabs} open tabs in Chrome for Testing: drawn in ${measured.render.toFixed(1)} ms, ` +
        `${measured.open.toFixed(1)} ms from the page's script starting, ${measured.painted.toFixed(1)} ms to the first painted frame; ${measured.rows} rows in the page`,
    );
    expect(measured.tabs).toBeGreaterThanOrEqual(500);
    expect(measured.render).toBeGreaterThan(0);
    expect(measured.render).toBeLessThan(100);
    expect(measured.open).toBeLessThan(100);
    expect(measured.painted).toBeLessThan(100);
    // Virtualised: a screenful of rows, not 500.
    expect(measured.rows).toBeGreaterThan(5);
    expect(measured.rows).toBeLessThan(80);
    // The reconcile the panel asks for on opening then removes the records that stood for no real tab.
    await ask(panel, 'state.sync', {});
    // (The browser's own tab ids can be as large as the made-up ones, so the made-up ones are told apart by not being real tabs.)
    const left = await worker.evaluate(async () => {
      const real = new Set((await chrome.tabs.query({})).map((tab) => tab.id));
      return Object.keys(((await chrome.storage.local.get('lifeboat.live'))['lifeboat.live'] as LiveShape).tabs).filter((id) => Number(id) >= 2_000_000_000 && !real.has(Number(id))).length;
    });
    expect(left).toBe(0);
    // They never stood for a real tab, so they are not left waiting to be archived either.
    await worker.evaluate(async () => {
      const live = (await chrome.storage.local.get('lifeboat.live'))['lifeboat.live'] as LiveShape;
      const real = new Set((await chrome.tabs.query({})).map((tab) => tab.id));
      live.orphans = live.orphans.filter((orphan) => orphan.id < 2_000_000_000 || real.has(orphan.id));
      await chrome.storage.local.set({ 'lifeboat.live': live });
    });
  });

  it('makes no network request of its own', async () => {
    const worker = await harness.worker();
    // Everything the extension's own pages and worker loaded came from the extension itself.
    const loaded = await panel.evaluate(() => performance.getEntriesByType('resource').map((entry) => entry.name));
    expect(loaded.filter((name) => !name.startsWith(`chrome-extension://`))).toEqual([]);
    const policy = await worker.evaluate(() => chrome.runtime.getManifest().content_security_policy);
    expect(JSON.stringify(policy)).toContain("connect-src 'none'");
  });
});
