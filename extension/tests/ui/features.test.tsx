// @vitest-environment happy-dom
/**
 * The in-page features as the sidebar shows them (E2 to E6), drawn for real
 * on top of the real service worker and the fake browser: a click here goes
 * through the bus to the worker and back into the page.
 */
import { afterEach, describe, expect, it } from 'vitest';
import { exportBoostFile } from '../../src/core/boosts';
import type { FakeNativePort } from '../helpers/fake-chrome';
import { fromTab } from '../helpers/messages';
import { boot, spaceIds } from '../helpers/worker';
import type { Mounted } from './dom';
import { byLabel, byText, click, mountSidebar, press } from './dom';

type Worker = Awaited<ReturnType<typeof boot>>;

let mounted: Mounted | null = null;

afterEach(() => {
  mounted?.unmount();
  mounted = null;
  document.body.innerHTML = '';
});

const URLS = ['https://start.example.com/', 'https://news.example.com/story', 'https://docs.example.com/guide'];

async function setUp(options: Parameters<typeof boot>[0] = {}): Promise<{ worker: Worker; windowId: number; spaceId: string; page: Mounted; tabs: number[] }> {
  const worker = await boot({ windows: [URLS], ...options });
  const windowId = [...worker.fake.windows.keys()][0] as number;
  const spaceId = spaceIds(await worker.doc())['Personal'] as string;
  mounted = await mountSidebar(worker, windowId);
  return { worker, windowId, spaceId, page: mounted, tabs: worker.fake.tabsIn(windowId).map((tab) => tab.id) };
}

async function openView(page: Mounted, label: string): Promise<void> {
  click(byLabel(page.root, 'More'));
  await page.settle();
  click(byText(document, '[role="menuitem"]', label));
  await page.settle();
}

async function openSettings(page: Mounted): Promise<void> {
  click(byLabel(page.root, 'Settings'));
  await page.settle();
}

async function menuOf(page: Mounted, labelPart: string): Promise<string[]> {
  const row = [...page.root.querySelectorAll<HTMLElement>('[role="treeitem"]')].find((el) => (el.getAttribute('aria-label') ?? '').includes(labelPart)) as HTMLElement;
  row.focus();
  press(document.activeElement, 'F10', { shiftKey: true });
  await page.settle();
  return [...document.querySelectorAll('[role="menuitem"]')].map((el) => el.textContent?.trim() ?? '');
}

const featureTitles = (page: Mounted): (string | null | undefined)[] => [...(byText(page.root, 'h2', 'Features')?.closest('section')?.querySelectorAll('.setting') ?? [])].map((row) => row.querySelector('.setting-title')?.textContent);
const toasts = (): string => [...document.querySelectorAll('.toast')].map((el) => el.textContent ?? '').join(' | ');

describe('Peek in the sidebar', () => {
  it('shows a bar while a preview is open, and its buttons expand or close it', async () => {
    const { worker, windowId, page, tabs } = await setUp();
    expect(byLabel(page.root, 'Peek preview')).toBeNull();
    await fromTab(worker.fake, tabs[0]!, 'peek.open', { url: 'https://other.example.org/article' });
    await page.settle();
    const bar = byLabel(page.root, 'Peek preview') as HTMLElement;
    expect(bar.textContent).toContain('Peek: other.example.org');
    // This browser has no Split View: there is no "open beside" button.
    expect(byLabel(bar, 'Open the preview beside this page')).toBeNull();

    click(byLabel(bar, 'Open the preview as a tab'));
    await page.settle();
    expect(byLabel(page.root, 'Peek preview')).toBeNull();
    expect(worker.fake.tabsIn(windowId).map((tab) => tab.url)).toContain('https://other.example.org/article');
    // The expanded preview is a row like any other.
    expect([...page.root.querySelectorAll('[role="treeitem"]')].some((row) => (row.getAttribute('aria-label') ?? '').includes('other.example.org'))).toBe(true);

    await fromTab(worker.fake, tabs[0]!, 'peek.open', { url: 'https://again.example.org/' });
    await page.settle();
    click(byLabel(page.root, 'Close the preview'));
    await page.settle();
    expect(byLabel(page.root, 'Peek preview')).toBeNull();
    expect([...worker.fake.windows.values()].filter((win) => win.type === 'popup')).toHaveLength(0);
    expect(await worker.archive()).toEqual([]);
  });

  it('offers "open beside" where the browser has Split View', async () => {
    const { worker, page, tabs } = await setUp({ with: ['splitView'] });
    await fromTab(worker.fake, tabs[0]!, 'peek.open', { url: 'https://other.example.org/article' });
    await page.settle();
    click(byLabel(page.root, 'Open the preview beside this page'));
    await page.settle();
    expect(worker.fake.tabs.get(tabs[0]!)?.splitViewId).toBeGreaterThan(0);
    expect(byLabel(page.root, 'Peek preview')).toBeNull();
  });

  it('can be turned off for one pinned item from its menu, and settings ask for one pinned site at a time', async () => {
    const { worker, spaceId, page } = await setUp();
    const item = await worker.ask('item.create', { kind: 'pin', spaceId, title: 'Mail', url: 'https://mail.example.com/inbox' });
    await page.settle();
    expect(await menuOf(page, 'Mail')).toContain('Turn Peek off for this item');
    click(byText(document, '[role="menuitem"]', 'Turn Peek off for this item'));
    await page.settle();
    expect((await worker.doc()).items.find((i) => i.id === item.id)?.peekDisabled).toBe(true);
    expect(await menuOf(page, 'Mail')).toContain('Turn Peek on for this item');
    click(byText(document, '[role="menuitem"]', 'Turn Peek on for this item'));
    await page.settle();

    await openSettings(page);
    const section = byText(page.root, 'h2', 'Peek')?.closest('section') as HTMLElement;
    expect(section.textContent).toContain('listens for clicks on links');
    expect(section.querySelector('.limit')?.textContent).toContain('not with Escape');
    click(byLabel(section, 'Allow Peek on mail.example.com'));
    await page.settle();
    // That one site, and nothing wider.
    expect(worker.fake.permissionRequests).toEqual([{ permissions: ['scripting'], origins: ['*://mail.example.com/*', '*://www.mail.example.com/*'] }]);
    expect(worker.fake.registered.get('lifeboat.peek')).toMatchObject({ matches: ['*://mail.example.com/*', '*://www.mail.example.com/*'] });
    expect(byLabel(section, 'Allow Peek on mail.example.com')).toBeNull();

    click(byLabel(section, 'Peek on every site'));
    await page.settle();
    expect(worker.fake.permissionRequests.at(-1)?.origins).toEqual(['*://*/*']);
    expect(byLabel(section, 'Peek on every site')?.getAttribute('aria-checked')).toBe('true');
  });
});

describe('Split View in the sidebar', () => {
  it('shows a split pair as one row with two halves, each of which goes to its page (requirement 2)', async () => {
    const { worker, windowId, page, tabs } = await setUp({ with: ['splitView'] });
    expect(page.root.querySelectorAll('.row.tab')).toHaveLength(3);
    await worker.ask('split.create', { tabId: tabs[1]!, withTabId: tabs[2]! });
    await page.settle();
    expect(page.root.querySelectorAll('.row.tab')).toHaveLength(2);
    const halves = page.root.querySelector('[data-split]') as HTMLElement;
    expect([...halves.querySelectorAll('.half')].map((half) => half.getAttribute('data-half'))).toEqual(['left', 'right']);
    expect(halves.closest('[role="treeitem"]')?.getAttribute('aria-label')).toContain('split with');
    click(halves.querySelector('[data-half="right"]'));
    await page.settle();
    expect(worker.fake.activeTab(windowId)?.id).toBe(tabs[2]);
    click(page.root.querySelector('[data-split] [data-half="left"]'));
    await page.settle();
    expect(worker.fake.activeTab(windowId)?.id).toBe(tabs[1]);
  });

  it('the row menu splits, swaps, unsplits and pins the pair as one item', async () => {
    const { worker, windowId, page, tabs } = await setUp({ with: ['splitView'] });
    expect(await menuOf(page, 'docs.example.com')).toContain('Split with the current tab');
    click(byText(document, '[role="menuitem"]', 'Split with the current tab'));
    await page.settle();
    expect(worker.fake.tabs.get(tabs[2]!)?.splitViewId).toBe(worker.fake.tabs.get(tabs[0]!)?.splitViewId);
    expect(worker.fake.tabs.get(tabs[0]!)?.splitViewId).toBeGreaterThan(0);

    const entries = await menuOf(page, 'split with');
    expect(entries).toEqual(expect.arrayContaining(['Swap sides', 'Unsplit', 'Pin this split pair']));
    expect(entries).not.toContain('Split with the current tab');
    click(byText(document, '[role="menuitem"]', 'Swap sides'));
    await page.settle();
    expect(worker.fake.tabsIn(windowId)[0]?.id).toBe(tabs[2]);

    await menuOf(page, 'split with');
    click(byText(document, '[role="menuitem"]', 'Pin this split pair'));
    await page.settle();
    const pair = (await worker.doc()).items.find((item) => item.kind === 'splitPair');
    expect(pair).toMatchObject({ url: 'https://docs.example.com/guide', secondUrl: 'https://start.example.com/' });
    // Still one row, now among the pinned items, still with two halves.
    expect(page.root.querySelectorAll('.row.item [data-split] .half')).toHaveLength(2);

    await menuOf(page, 'split with');
    click(byText(document, '[role="menuitem"]', 'Unsplit'));
    await page.settle();
    expect(worker.fake.tabs.get(tabs[0]!)?.splitViewId ?? -1).toBe(-1);
    expect(worker.fake.tabs.get(tabs[2]!)?.splitViewId ?? -1).toBe(-1);
    // The pinned pair is still one item with both of its pages; the browser just shows them one at a time.
    expect(page.root.querySelectorAll('.row.item')).toHaveLength(1);
    expect(page.root.querySelectorAll('.row.tab [data-split]')).toHaveLength(0);
  });

  it('is listed in Features where the browser has it, and switching it off removes its rows and menu entries only', async () => {
    const { worker, page, tabs } = await setUp({ with: ['splitView'] });
    await worker.ask('split.create', { tabId: tabs[1]!, withTabId: tabs[2]! });
    await openSettings(page);
    expect(featureTitles(page)).toContain('Split View');
    const row = byText(page.root, '.setting-title', 'Split View')?.closest('.setting') as HTMLElement;
    expect(row.querySelector('.limit')?.textContent).toContain('no command to swap the sides');
    click(byLabel(page.root, 'Split View'));
    await page.settle();
    expect((await worker.doc()).settings.modules?.splitView).toBe(false);
    click(byLabel(page.root, 'Back to the sidebar'));
    await page.settle();
    // The two tabs are two rows again, and the menu has no Split entries; everything else is there.
    expect(page.root.querySelector('[data-split]')).toBeNull();
    expect(page.root.querySelectorAll('.row.tab')).toHaveLength(3);
    const entries = await menuOf(page, 'news.example.com');
    expect(entries.filter((text) => /split|swap/i.test(text))).toEqual([]);
    expect(entries.some((text) => text.startsWith('Pin'))).toBe(true);
  });

  it('does not exist where the browser has no Split View', async () => {
    const { page } = await setUp();
    const entries = await menuOf(page, 'news.example.com');
    expect(entries.filter((text) => /split|swap/i.test(text))).toEqual([]);
    press(document.activeElement, 'Escape');
    await openSettings(page);
    expect(featureTitles(page)).not.toContain('Split View');
  });
});

describe('Boosts in the sidebar', () => {
  it('creating a site’s first Boost asks for access to that site and no other (requirement 7)', async () => {
    const { worker, page } = await setUp();
    await openView(page, 'Boosts');
    expect(page.root.querySelector('h1')?.textContent).toBe('Boosts');
    expect(page.root.querySelector('.boost-new h2')?.textContent).toBe('start.example.com');
    expect(worker.fake.permissionRequests).toEqual([]);

    click(byText(page.root, 'button', 'Boost start.example.com'));
    await page.settle();
    expect(worker.fake.permissionRequests).toEqual([{ permissions: ['scripting'], origins: ['*://start.example.com/*', '*://www.start.example.com/*'] }]);
    expect((await worker.doc()).boosts.map((b) => b.site)).toEqual(['start.example.com']);
    expect(page.root.querySelector('[data-boost-site="start.example.com"]')).not.toBeNull();
    expect(page.root.querySelector('[data-testid="boost-no-access"]')).toBeNull();
  });

  it('a refused prompt still saves the Boost, says why it does nothing yet, and offers the prompt again', async () => {
    const { worker, page } = await setUp();
    worker.fake.refusePermissions = true;
    await openView(page, 'Boosts');
    click(byText(page.root, 'button', 'Boost start.example.com'));
    await page.settle();
    expect((await worker.doc()).boosts).toHaveLength(1);
    expect(toasts()).toContain('Lifeboat was not given access to start.example.com');
    expect(page.root.querySelector('[data-testid="boost-no-access"]')?.textContent).toContain('Lifeboat has no access to start.example.com');
    expect(worker.fake.registered.has('lifeboat.boost')).toBe(false);
    // Zap needs the page: it waits for access too.
    expect((byText(page.root, 'button', 'Zap something on this page') as HTMLButtonElement).disabled).toBe(true);

    worker.fake.refusePermissions = false;
    click(byText(page.root, 'button', 'Allow access to start.example.com'));
    await page.settle();
    expect(page.root.querySelector('[data-testid="boost-no-access"]')).toBeNull();
  });

  it('the controls change the Boost, a boosted tab is marked in the list, and one button switches all Boosts off', async () => {
    const { worker, page, tabs } = await setUp();
    await openView(page, 'Boosts');
    click(byText(page.root, 'button', 'Boost start.example.com'));
    await page.settle();

    const scheme = page.root.querySelector('#boost-scheme') as HTMLSelectElement;
    scheme.value = 'dark';
    scheme.dispatchEvent(new Event('change', { bubbles: true }));
    const font = page.root.querySelector('#boost-font') as HTMLSelectElement;
    font.value = 'serif';
    font.dispatchEvent(new Event('change', { bubbles: true }));
    const size = page.root.querySelector('#boost-size') as HTMLInputElement;
    size.value = '130';
    size.dispatchEvent(new Event('change', { bubbles: true }));
    const tint = page.root.querySelector('#boost-tint') as HTMLInputElement;
    tint.value = '#ff8800';
    tint.dispatchEvent(new Event('input', { bubbles: true }));
    await page.settle();
    expect((await worker.doc()).boosts[0]).toMatchObject({ colorScheme: 'dark', font: 'serif', textSize: 130, tint: '#FF8800', enabled: true });

    // Zap goes to the page of the current tab.
    click(byText(page.root, 'button', 'Zap something on this page'));
    await page.settle();
    expect(worker.fake.injected.at(-1)).toMatchObject({ tabId: tabs[0], files: ['content/boost.js', 'content/zap.js'] });
    await fromTab(worker.fake, tabs[0]!, 'boosts.zap', { selector: '#cookie-banner' });
    await page.settle();
    const hidden = byLabel(page.root, 'Hidden elements') as HTMLElement;
    expect(hidden.textContent).toContain('#cookie-banner');
    click(byLabel(hidden, 'Show #cookie-banner again'));
    await page.settle();
    expect((await worker.doc()).boosts[0]?.hiddenElements ?? []).toEqual([]);

    click(byLabel(page.root, 'Back to the sidebar'));
    await page.settle();
    // The tab the Boost is changing carries the mark; the others do not (requirement 4).
    const marks = [...page.root.querySelectorAll('.boost-mark')];
    expect(marks).toHaveLength(1);
    expect(marks[0]?.closest('[role="treeitem"]')?.getAttribute('aria-label')).toContain('start.example.com');

    click(marks[0]);
    await page.settle();
    expect(page.root.querySelector('h1')?.textContent).toBe('Boosts');
    click(byText(page.root, 'button', 'Switch all Boosts off'));
    await page.settle();
    expect(page.root.querySelector('.boost-paused')?.textContent).toContain('All Boosts are switched off. Nothing has been deleted.');
    expect((await worker.doc()).boosts[0]?.enabled).toBe(true);
    click(byLabel(page.root, 'Back to the sidebar'));
    await page.settle();
    expect(page.root.querySelectorAll('.boost-mark')).toHaveLength(0);
  });

  it('the JavaScript editor is off, with the risk spelled out first, until the browser’s own switch is on (requirement 3)', async () => {
    const { worker, page } = await setUp();
    await openView(page, 'Boosts');
    click(byText(page.root, 'button', 'Boost start.example.com'));
    await page.settle();

    const section = (): HTMLElement => page.root.querySelector('[data-boost-section="javascript"]') as HTMLElement;
    const editor = (): HTMLTextAreaElement => byLabel(section(), 'JavaScript for this site') as HTMLTextAreaElement;
    const risk = section().querySelector('[data-testid="js-risk"]') as HTMLElement;
    expect(risk.textContent).toContain('can read what you type there');
    expect(risk.textContent).toContain('Only use code you wrote yourself or have read and understood.');
    // The warning comes before the editor in the page.
    expect(risk.compareDocumentPosition(editor()) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
    expect(editor().disabled).toBe(true);
    expect(byLabel(section(), 'Run this JavaScript')).toBeNull();

    // Step one: the permission, asked for from the button.
    click(byText(section(), 'button', 'Let Lifeboat register user scripts'));
    await page.settle();
    expect(worker.fake.permissionRequests.at(-1)).toEqual({ permissions: ['userScripts'] });
    expect(section().textContent).toContain('Lifeboat may register user scripts. Done.');
    expect(editor().disabled).toBe(true);

    // Step two is the user's, on the browser's own page. When they come back, the editor is on.
    worker.fake.userScriptsAllowed = true;
    window.dispatchEvent(new Event('focus'));
    await page.settle();
    expect(editor().disabled).toBe(false);
    expect(section().querySelector('.boost-steps')).toBeNull();

    // Running the code is a second, deliberate step.
    const run = (): HTMLElement => byLabel(section(), 'Run this JavaScript') as HTMLElement;
    expect((run() as HTMLButtonElement).disabled).toBe(true);
    const box = editor();
    box.value = 'document.title = "mine"';
    box.dispatchEvent(new Event('input', { bubbles: true }));
    box.dispatchEvent(new Event('blur'));
    await new Promise((resolve) => setTimeout(resolve, 300));
    await page.settle();
    expect((await worker.doc()).boosts[0]?.javascript).toBe('document.title = "mine"');
    expect((run() as HTMLButtonElement).disabled).toBe(true);
    expect(worker.fake.userScripts.size).toBe(0);
    click(section().querySelector('.check input'));
    await page.settle();
    expect((run() as HTMLButtonElement).disabled).toBe(false);
    click(run());
    await page.settle();
    expect((await worker.doc()).boosts[0]?.javascriptEnabled).toBe(true);
    expect(worker.fake.userScripts.size).toBe(1);
  });

  it('JavaScript switched on elsewhere shows as not running here until the user approves it in the editor (X9.9)', async () => {
    const { worker, page } = await setUp();
    worker.fake.userGrants('userScripts');
    worker.fake.userScriptsAllowed = true;
    await openView(page, 'Boosts');
    click(byText(page.root, 'button', 'Boost start.example.com'));
    await page.settle();
    // The paired app (or a backup) brings this Boost's JavaScript, switched on.
    await worker.edit((doc) => {
      doc.boosts[0]!.javascript = 'fromElsewhere()';
      doc.boosts[0]!.javascriptEnabled = true;
    });
    window.dispatchEvent(new Event('focus'));
    await page.settle();
    const section = (): HTMLElement => page.root.querySelector('[data-boost-section="javascript"]') as HTMLElement;
    const run = (): HTMLElement => byLabel(section(), 'Run this JavaScript') as HTMLElement;
    expect(section().querySelector('[data-testid="js-awaiting-approval"]')?.textContent).toContain('does not run in this browser until you read it');
    expect(run().getAttribute('aria-checked')).toBe('false');
    expect((run() as HTMLButtonElement).disabled).toBe(true);
    expect(worker.fake.userScripts.size).toBe(0);
    click(section().querySelector('.check input'));
    await page.settle();
    click(run());
    await page.settle();
    expect(worker.fake.userScripts.size).toBe(1);
    expect(section().querySelector('[data-testid="js-awaiting-approval"]')).toBeNull();
  });

  it('an imported Boost arrives with its JavaScript off, and says so (requirement 6)', async () => {
    const { worker, page } = await setUp();
    await openView(page, 'Boosts');
    const text = exportBoostFile({ id: 'x', site: 'shop.example.net', enabled: true, tint: '#112233', javascript: 'theirs()', javascriptEnabled: true }, Date.now());
    const input = byLabel(page.root, 'Boost file to import') as HTMLInputElement;
    Object.defineProperty(input, 'files', { configurable: true, value: [new File([text], 'shop.example.net.lifeboat-boost.json', { type: 'application/json' })] });
    input.dispatchEvent(new Event('change', { bubbles: true }));
    await page.settle();
    await page.settle();
    expect((await worker.doc()).boosts[0]).toMatchObject({ site: 'shop.example.net', tint: '#112233', javascript: 'theirs()', javascriptEnabled: false });
    expect(toasts()).toContain('Imported the Boost for shop.example.net.');
    expect(toasts()).toContain('It came with JavaScript, which is switched off. Read it before you turn it on.');
    // Importing asked for nothing: access to that site is the user's to give.
    expect(worker.fake.permissionRequests).toEqual([]);
    expect(page.root.querySelector('[data-boost-site="shop.example.net"]')).not.toBeNull();
    expect(page.root.querySelector('[data-testid="boost-no-access"]')).not.toBeNull();
  });

  it('in a browser without user scripts, the JavaScript part is labelled and has no editor', async () => {
    const { worker, page } = await setUp({ target: 'safari', without: ['tabGroups', 'sidePanel'] });
    await openView(page, 'Boosts');
    click(byText(page.root, 'button', 'Boost start.example.com'));
    await page.settle();
    const section = page.root.querySelector('[data-boost-section="javascript"]') as HTMLElement;
    expect(section.textContent).toContain('This browser does not run user-written scripts from extensions');
    expect(section.querySelector('textarea')).toBeNull();
    expect(section.querySelector('[role="switch"]')).toBeNull();
    // Colours, fonts and Zap are all there.
    expect(page.root.querySelector('#boost-tint')).not.toBeNull();
    expect(page.root.querySelector('#boost-font')).not.toBeNull();
    expect(byText(page.root, 'button', 'Zap something on this page')).not.toBeNull();
    expect(worker.fake.permissionRequests.flatMap((r) => r.permissions ?? [])).not.toContain('userScripts');
  });
});

describe('media controls in the sidebar', () => {
  it('a playing tab gets a row with its title, mute and "go to tab", with no access to the page (requirements 1 and 2)', async () => {
    const { worker, windowId, page, tabs } = await setUp();
    expect(page.root.querySelector('.players')).toBeNull();
    worker.fake.userNavigates(tabs[1]!, 'https://news.example.com/story', 'Morning briefing');
    worker.fake.setAudible(tabs[1]!, true);
    await page.settle();
    const row = page.root.querySelector(`[data-player-tab="${tabs[1]}"]`) as HTMLElement;
    expect(row.getAttribute('aria-label')).toBe('Player: Morning briefing');
    expect(row.querySelector('.player-name')?.textContent).toBe('Morning briefing');
    expect(byLabel(row, 'Pause Morning briefing')).not.toBeNull();
    // Nothing the page has not offered: no next, no previous, no picture-in-picture.
    expect(byLabel(row, 'Next track')).toBeNull();
    expect(byLabel(row, 'Previous track')).toBeNull();
    expect(row.querySelector('[data-action="pip"]')).toBeNull();

    click(row.querySelector('[data-action="mute"]'));
    await page.settle();
    expect(worker.fake.tabs.get(tabs[1]!)?.muted).toBe(true);
    expect(page.root.querySelector(`[data-player-tab="${tabs[1]}"] [data-action="mute"]`)?.getAttribute('aria-pressed')).toBe('true');
    click(byLabel(page.root, 'Go to the tab playing Morning briefing'));
    await page.settle();
    expect(worker.fake.activeTab(windowId)?.id).toBe(tabs[1]);
    expect(worker.fake.permissionRequests).toEqual([]);
  });

  it('play and pause ask for access to that site the first time, and say so when it is refused', async () => {
    const { worker, page, tabs } = await setUp();
    worker.fake.setAudible(tabs[1]!, true);
    await page.settle();
    worker.fake.refusePermissions = true;
    click(page.root.querySelector(`[data-player-tab="${tabs[1]}"] [data-action="toggle"]`));
    await page.settle();
    expect(worker.fake.permissionRequests).toEqual([{ permissions: ['scripting'], origins: ['*://news.example.com/*', '*://www.news.example.com/*'] }]);
    expect(toasts()).toContain('Lifeboat needs access to news.example.com to control its player.');
    expect(worker.fake.injected).toEqual([]);

    worker.fake.refusePermissions = false;
    const heard: unknown[] = [];
    worker.fake.tabScripts.set(tabs[1]!, (message) => {
      heard.push((message as { type: string; payload: unknown }).payload);
      return true;
    });
    click(page.root.querySelector(`[data-player-tab="${tabs[1]}"] [data-action="toggle"]`));
    await page.settle();
    expect(heard).toContainEqual({ action: 'pause' });
    expect(worker.fake.registered.get('lifeboat.media')).toMatchObject({ matches: ['*://news.example.com/*', '*://www.news.example.com/*'] });
  });

  it('next, previous and picture-in-picture appear when the page offers them, and each playing tab has its own row (requirements 3 to 5)', async () => {
    const { worker, page, tabs } = await setUp();
    worker.fake.setAudible(tabs[1]!, true);
    worker.fake.setAudible(tabs[2]!, true);
    await page.settle();
    expect(page.root.querySelectorAll('.players .player')).toHaveLength(2);

    const state = { hasMedia: true, playing: true, title: 'Track one', artist: 'The Band', hasNext: true, hasPrevious: true, canPictureInPicture: true, inPictureInPicture: false };
    await fromTab(worker.fake, tabs[1]!, 'media.report', { state });
    await page.settle();
    const row = page.root.querySelector(`[data-player-tab="${tabs[1]}"]`) as HTMLElement;
    expect(row.querySelector('.player-name')?.textContent).toBe('Track one');
    expect(row.querySelector('.player-artist')?.textContent).toBe('The Band');
    expect(byLabel(row, 'Next track')).not.toBeNull();
    expect(byLabel(row, 'Previous track')).not.toBeNull();
    expect(byLabel(row, 'Picture-in-picture')?.getAttribute('aria-pressed')).toBe('false');
    // The other tab's row is unchanged.
    const other = page.root.querySelector(`[data-player-tab="${tabs[2]}"]`) as HTMLElement;
    expect(byLabel(other, 'Next track')).toBeNull();
    expect(other.querySelector('[data-action="pip"]')).toBeNull();

    worker.fake.userGrants('scripting', '*://news.example.com/*', '*://www.news.example.com/*');
    const heard: unknown[] = [];
    worker.fake.tabScripts.set(tabs[1]!, (message) => {
      heard.push((message as { payload: unknown }).payload);
      return true;
    });
    await page.settle();
    click(byLabel(page.root.querySelector(`[data-player-tab="${tabs[1]}"]`) as HTMLElement, 'Next track'));
    await page.settle();
    expect(heard).toContainEqual({ action: 'next' });

    worker.fake.injectionResult = 'entered';
    click(page.root.querySelector(`[data-player-tab="${tabs[1]}"] [data-action="pip"]`));
    await page.settle();
    expect(worker.fake.injected.some((injection) => injection.tabId === tabs[1] && typeof injection.func === 'function')).toBe(true);
    await fromTab(worker.fake, tabs[1]!, 'media.report', { state: { ...state, inPictureInPicture: true } });
    await page.settle();
    expect(byLabel(page.root, 'Leave picture-in-picture')?.getAttribute('aria-pressed')).toBe('true');
  });

  it('switched off in Features, the rows go and nothing else changes', async () => {
    const { worker, page, tabs } = await setUp();
    worker.fake.setAudible(tabs[1]!, true);
    await page.settle();
    expect(page.root.querySelectorAll('.players .player')).toHaveLength(1);
    await worker.ask('settings.setModule', { id: 'media', on: false });
    await page.settle();
    expect(page.root.querySelector('.players')).toBeNull();
    expect(page.root.querySelectorAll('.row.tab')).toHaveLength(3);
  });
});

describe('pairing in settings', () => {
  it('asks the browser for native messaging only when the switch is turned on, then follows the handshake in plain words', async () => {
    const { worker, page } = await setUp();
    let port: FakeNativePort | null = null;
    worker.fake.nativeHost = (opened) => {
      port = opened;
    };
    await openSettings(page);
    const section = byText(page.root, 'h2', 'Lifeboat app')?.closest('section') as HTMLElement;
    const status = (): HTMLElement => section.querySelector('[data-testid="pairing-status"]') as HTMLElement;
    expect(status().textContent).toBe('Not paired. Lifeboat in this browser works by itself.');
    expect(section.querySelector('.limit')?.textContent).toContain('Nothing leaves the computer');
    expect(worker.fake.permissionRequests).toEqual([]);

    click(byLabel(section, 'Pair with the Lifeboat app'));
    await page.settle();
    expect(worker.fake.permissionRequests).toEqual([{ permissions: ['nativeMessaging'] }]);
    expect(status().getAttribute('data-status')).toBe('connecting');
    const deliver = async (message: unknown): Promise<void> => {
      (port as FakeNativePort | null)?.deliver(message);
      await page.settle();
    };
    await deliver({ v: 1, type: 'welcome', payload: { appVersion: '1.2.0', product: 'mac', paired: false, needsConfirmation: true } });
    expect(status().textContent).toBe('Waiting for you to say yes in the Lifeboat app.');
    await deliver({ v: 1, type: 'pair.confirmed', payload: { token: 'abc' } });
    expect(status().textContent).toBe('Paired with Lifeboat for Mac 1.2.0.');
    expect(byLabel(section, 'Pair with the Lifeboat app')?.getAttribute('aria-checked')).toBe('true');

    // The app is quit. The sidebar says so, and everything in it still works.
    (port as FakeNativePort | null)?.close();
    worker.fake.nativeHost = null;
    await page.settle();
    expect(status().textContent).toContain('The Lifeboat app went away. Lifeboat carries on by itself with all your data');
    click(byLabel(page.root, 'Back to the sidebar'));
    await page.settle();
    expect(page.root.querySelectorAll('.row.tab')).toHaveLength(3);
    await worker.ask('command.run', { id: 'tab.pin' });
    await page.settle();
    expect(page.root.querySelectorAll('.row.item')).toHaveLength(1);
  });

  it('a refused prompt leaves pairing off, and says so', async () => {
    const { worker, page } = await setUp();
    worker.fake.refusePermissions = true;
    await openSettings(page);
    click(byLabel(page.root, 'Pair with the Lifeboat app'));
    await page.settle();
    expect(toasts()).toContain('The browser did not allow Lifeboat to talk to the app, so pairing stays off.');
    expect(byLabel(page.root, 'Pair with the Lifeboat app')?.getAttribute('aria-checked')).toBe('false');
    expect(worker.fake.nativePorts).toHaveLength(0);
  });

  it('with no app installed, says how to fix it and stays usable', async () => {
    const { page } = await setUp();
    await openSettings(page);
    click(byLabel(page.root, 'Pair with the Lifeboat app'));
    await page.settle();
    const status = page.root.querySelector('[data-testid="pairing-status"]') as HTMLElement;
    expect(status.getAttribute('data-status')).toBe('hostMissing');
    expect(status.textContent).toContain('Install it and open it once');
  });

  it('in the Safari build the switch pairs with the app it ships in, with no browser prompt: the permission comes with the install', async () => {
    const { worker, page } = await setUp({ target: 'safari', without: ['tabGroups', 'sidePanel'] });
    const queue: unknown[] = [{ v: 1, type: 'welcome', payload: { appVersion: '1.0.0', product: 'mac', paired: true, needsConfirmation: false } }];
    worker.fake.nativeReply = () => ({ messages: queue.splice(0) });
    await openSettings(page);
    click(byLabel(page.root, 'Pair with the Lifeboat app'));
    await page.settle();
    expect(worker.fake.permissionRequests).toEqual([]);
    expect(toasts()).toBe('');
    expect((worker.fake.nativeMessages[0] as { type: string }).type).toBe('hello');
    const status = page.root.querySelector('[data-testid="pairing-status"]') as HTMLElement;
    expect(status.textContent).toBe('Paired with Lifeboat for Mac 1.0.0.');
    expect(byLabel(page.root, 'Pair with the Lifeboat app')?.getAttribute('aria-checked')).toBe('true');
  });

  it('the Safari build states its own limits: no Split View, no user JavaScript, and pairing by asking the app once a second', async () => {
    const { page } = await setUp({ target: 'safari', without: ['tabGroups', 'sidePanel'] });
    await openSettings(page);
    const titles = featureTitles(page);
    expect(titles).toEqual(expect.arrayContaining(['Peek', 'Boosts', 'Media controls', 'Pairing with the Lifeboat app']));
    expect(titles).not.toContain('Split View');
    const boosts = byText(page.root, '.setting-title', 'Boosts')?.closest('.setting') as HTMLElement;
    expect(boosts.querySelector('.limit')?.textContent).toContain('This browser does not run user-written scripts from extensions');
    const section = byText(page.root, 'h2', 'Lifeboat app')?.closest('section') as HTMLElement;
    expect(section.querySelector('.limit')?.textContent).toContain('asks it for news once a second while the sidebar is open');
  });
});
