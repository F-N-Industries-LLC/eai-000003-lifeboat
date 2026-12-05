// @vitest-environment happy-dom
/** The command bar's page, the overlay that carries it, and the two small pages beside it. */
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { boot, spaceIds } from '../helpers/worker';
import type { Mounted } from './dom';
import { flush, mount, press, type } from './dom';

type Worker = Awaited<ReturnType<typeof boot>>;

let mounted: Mounted | null = null;

afterEach(() => {
  mounted?.unmount();
  mounted = null;
  document.body.innerHTML = '';
  vi.unstubAllGlobals();
});

async function openBar(worker: Worker, origin: { tabId: number | null; windowId: number | null }, surface: 'window' | 'overlay' = 'window'): Promise<Mounted> {
  mounted = await mount(worker, async () => {
    const { h } = await import('preact');
    const { CommandBar } = await import('../../src/ui/commandbar/CommandBar');
    const { readStored } = await import('../../src/ui/shared/hooks');
    return h(CommandBar, { initial: await readStored(), origin, surface });
  });
  return mounted;
}

async function setUp(): Promise<{ worker: Worker; windowId: number; spaceId: string; originTab: number }> {
  const worker = await boot({ windows: [['https://start.example.com/', 'https://news.example.com/story', 'https://docs.example.com/guide']] });
  const windowId = [...worker.fake.windows.keys()][0] as number;
  const spaceId = spaceIds(await worker.doc())['Personal'] as string;
  worker.fake.userNavigates(worker.fake.tabsIn(windowId)[1]?.id as number, 'https://news.example.com/story', 'Harbour news');
  worker.fake.userNavigates(worker.fake.tabsIn(windowId)[2]?.id as number, 'https://docs.example.com/guide', 'Rowing guide');
  await worker.settle();
  return { worker, windowId, spaceId, originTab: worker.fake.activeTab(windowId)?.id as number };
}

const options = (root: HTMLElement): HTMLElement[] => [...root.querySelectorAll<HTMLElement>('[role="option"]')];
const selected = (root: HTMLElement): string => root.querySelector('[role="option"][aria-selected="true"] .result-title')?.textContent ?? '';

describe('the command bar page', () => {
  it('is a combobox over a listbox, with groups in the documented order', async () => {
    const { worker, windowId, spaceId, originTab } = await setUp();
    await worker.ask('item.create', { kind: 'pin', spaceId, title: 'Tide tables', url: 'https://tides.example.org/' });
    const bar = await openBar(worker, { tabId: originTab, windowId });
    const input = bar.root.querySelector('input') as HTMLInputElement;
    expect(input.getAttribute('role')).toBe('combobox');
    expect(input.getAttribute('aria-controls')).toBe('results');
    expect(bar.root.querySelector('#results')?.getAttribute('role')).toBe('listbox');
    expect(document.activeElement).toBe(input);

    type(input, 'e');
    await bar.settle();
    expect([...bar.root.querySelectorAll('.group-title')].map((el) => el.textContent)).toEqual(['Open tabs', 'Favorites and pinned', 'Actions', 'Web']);
    for (const group of bar.root.querySelectorAll('[role="group"]')) expect(document.getElementById(group.getAttribute('aria-labelledby') ?? '')).not.toBeNull();
    // The field points at the chosen option for assistive technology.
    const current = bar.root.querySelector('[role="option"][aria-selected="true"]');
    expect(input.getAttribute('aria-activedescendant')).toBe(current?.id);
    expect(bar.root.querySelectorAll('[role="option"][aria-selected="true"]')).toHaveLength(1);
  });

  it('Return goes to the chosen open tab and closes the bar (F7 acceptance: jump, not a second tab)', async () => {
    const { worker, windowId, originTab } = await setUp();
    await worker.ask('command.run', { id: 'commandBar.open', tabId: originTab, windowId });
    const popup = [...worker.fake.windows.values()].find((win) => win.type === 'popup');
    expect(popup).toBeDefined();
    const bar = await openBar(worker, { tabId: originTab, windowId });
    const close = vi.fn();
    vi.stubGlobal('close', close);
    window.close = close;

    type(bar.root.querySelector('input'), 'rowing');
    await bar.settle();
    expect(selected(bar.root)).toBe('Rowing guide');
    press(bar.root.querySelector('input'), 'Enter');
    await bar.settle();
    expect(worker.fake.activeTab(windowId)?.url).toBe('https://docs.example.com/guide');
    expect(worker.fake.tabsIn(windowId)).toHaveLength(3);
    // The small window is gone, and so is its record.
    expect([...worker.fake.windows.values()].some((win) => win.type === 'popup')).toBe(false);
    expect(Object.values((await worker.live()).windows).some((win) => win.kind === 'commandBar')).toBe(false);
    expect(close).toHaveBeenCalled();
  });

  it('the arrows choose, wrapping at the ends; Escape clears the field first and then closes', async () => {
    const { worker, windowId, originTab } = await setUp();
    const bar = await openBar(worker, { tabId: originTab, windowId });
    const close = vi.fn();
    window.close = close;
    const input = bar.root.querySelector('input') as HTMLInputElement;
    // With nothing typed: the other open tabs, most recently used first.
    const first = selected(bar.root);
    press(input, 'ArrowDown');
    await bar.settle();
    expect(selected(bar.root)).not.toBe(first);
    press(input, 'ArrowUp');
    await bar.settle();
    expect(selected(bar.root)).toBe(first);
    press(input, 'ArrowUp');
    await bar.settle();
    expect(bar.root.querySelector('[role="option"][aria-selected="true"]')).toBe(options(bar.root)[options(bar.root).length - 1]);

    type(input, 'harbour');
    await bar.settle();
    press(input, 'Escape');
    await bar.settle();
    expect(input.value).toBe('');
    expect(close).not.toHaveBeenCalled();
    press(input, 'Escape');
    await bar.settle();
    expect(close).toHaveBeenCalled();
  });

  it('Escape still closes when the browser took the focus out of the field after the first one (Vivaldi 8.3)', async () => {
    const { worker, windowId, originTab } = await setUp();
    const bar = await openBar(worker, { tabId: originTab, windowId });
    const close = vi.fn();
    window.close = close;
    const input = bar.root.querySelector('input') as HTMLInputElement;
    type(input, 'harbour');
    await bar.settle();
    press(input, 'Escape');
    input.blur();
    await bar.settle();
    expect(input.value).toBe('');
    press(document.body, 'Escape');
    await bar.settle();
    expect(close).toHaveBeenCalled();
  });

  it('opens a closed pinned item, restores from the archive, runs a command, and opens an address', async () => {
    const { worker, windowId, spaceId, originTab } = await setUp();
    window.close = vi.fn();
    const pin = await worker.ask('item.create', { kind: 'pin', spaceId, title: 'Tide tables', url: 'https://tides.example.org/' });
    await worker.ask('tab.close', { tabId: worker.fake.tabsIn(windowId)[2]?.id as number });
    expect(await worker.archive()).toHaveLength(1);

    let bar = await openBar(worker, { tabId: originTab, windowId });
    type(bar.root.querySelector('input'), 'tide');
    await bar.settle();
    expect(selected(bar.root)).toBe('Tide tables');
    press(bar.root.querySelector('input'), 'Enter');
    await bar.settle();
    expect(Object.values((await worker.live()).tabs).find((tab) => tab.itemId === pin.id)?.url).toBe('https://tides.example.org/');
    bar.unmount();

    bar = await openBar(worker, { tabId: originTab, windowId });
    type(bar.root.querySelector('input'), 'rowing guide');
    await bar.settle();
    expect(bar.root.querySelector('.group-title')?.textContent).toBe('Archive');
    press(bar.root.querySelector('input'), 'Enter');
    await bar.settle();
    expect(worker.fake.tabsIn(windowId).map((tab) => tab.url)).toContain('https://docs.example.com/guide');
    expect(await worker.archive()).toHaveLength(0);
    bar.unmount();

    bar = await openBar(worker, { tabId: originTab, windowId });
    type(bar.root.querySelector('input'), 'pin this tab');
    await bar.settle();
    expect(selected(bar.root)).toBe('Pin this tab');
    press(bar.root.querySelector('input'), 'Enter');
    await bar.settle();
    expect((await worker.doc()).items.some((item) => item.kind === 'pin' && item.url === 'https://start.example.com/')).toBe(true);
    bar.unmount();

    bar = await openBar(worker, { tabId: originTab, windowId });
    type(bar.root.querySelector('input'), 'charts.example.net/harbour');
    await bar.settle();
    expect(options(bar.root).map((el) => el.querySelector('.result-title')?.textContent)).toEqual(['Open charts.example.net/harbour', 'Search the web for “charts.example.net/harbour”']);
    press(bar.root.querySelector('input'), 'Enter');
    await bar.settle();
    const opened = worker.fake.tabsIn(windowId).find((tab) => tab.url === 'https://charts.example.net/harbour');
    expect(opened).toBeDefined();
    expect((await worker.live()).tabs[opened?.id as number]?.spaceId).toBe(spaceId);
  });

  it('Alt+Return opens the result in a mini window and leaves the tabs as they are', async () => {
    const { worker, windowId, originTab } = await setUp();
    window.close = vi.fn();
    const bar = await openBar(worker, { tabId: originTab, windowId });
    expect(bar.root.querySelector('.bar-foot')?.textContent).toContain('in a mini window');
    type(bar.root.querySelector('input'), 'harbour');
    await bar.settle();
    press(bar.root.querySelector('input'), 'Enter', { altKey: true });
    await bar.settle();
    const live = await worker.live();
    const mini = Object.values(live.windows).find((win) => win.kind === 'mini');
    expect(mini).toBeDefined();
    expect(worker.fake.tabsIn(mini?.id as number)[0]?.url).toBe('https://news.example.com/story');
    expect(worker.fake.activeTab(windowId)?.id).toBe(originTab);
  });

  it('while paired, Alt+Return shows Open With: the mini window, then each other browser and profile (X3)', async () => {
    const { worker, windowId, originTab } = await setUp();
    window.close = vi.fn();
    await worker.edit((doc) => {
      doc.settings.connectedBrowsers = ['chrome', 'edge'];
      doc.spaces[0]!.homeBrowser = 'chrome';
      doc.spaces[0]!.profile = 'Profile 3';
      doc.spaces[0]!.profileName = 'Side project';
    });
    await worker.fake.chrome.storage.local.set({ 'lifeboat.pairing': { enabled: true, status: 'paired' } });
    const update = vi.spyOn(worker.fake.chrome.tabs, 'update').mockImplementation((async () => undefined) as never);
    const bar = await openBar(worker, { tabId: originTab, windowId });
    type(bar.root.querySelector('input'), 'harbour');
    await bar.settle();
    expect(bar.root.querySelector('.bar-foot')?.textContent).toContain('open with');
    press(bar.root.querySelector('input'), 'Enter', { altKey: true });
    await bar.settle();
    // Nothing opened yet: the choices are shown in place of the results.
    expect(Object.values((await worker.live()).windows).some((win) => win.kind === 'mini')).toBe(false);
    expect(bar.root.querySelector('#results')?.getAttribute('aria-label')).toBe('Open with');
    expect(options(bar.root).map((el) => el.querySelector('.result-title')?.textContent)).toEqual(['Mini window', 'Google Chrome, profile Side project', 'Microsoft Edge']);
    expect(selected(bar.root)).toBe('Mini window');

    // Escape goes back to the results, not out of the bar.
    press(bar.root.querySelector('input'), 'Escape');
    await bar.settle();
    expect(bar.root.querySelector('#results')?.getAttribute('aria-label')).toBe('Results');
    expect((bar.root.querySelector('input') as HTMLInputElement).value).toBe('harbour');

    press(bar.root.querySelector('input'), 'Enter', { altKey: true });
    await bar.settle();
    press(bar.root.querySelector('input'), 'ArrowDown');
    press(bar.root.querySelector('input'), 'ArrowDown');
    await bar.settle();
    expect(selected(bar.root)).toBe('Microsoft Edge');
    press(bar.root.querySelector('input'), 'Enter');
    await bar.settle();
    expect(update).toHaveBeenCalledWith(originTab, { url: `lifeboat://open?url=${encodeURIComponent('https://news.example.com/story')}&browser=edge` });
  });

  it('while paired, choosing Mini window from Open With opens the mini window', async () => {
    const { worker, windowId, originTab } = await setUp();
    window.close = vi.fn();
    await worker.fake.chrome.storage.local.set({ 'lifeboat.pairing': { enabled: true, status: 'paired' } });
    const bar = await openBar(worker, { tabId: originTab, windowId });
    type(bar.root.querySelector('input'), 'harbour');
    await bar.settle();
    press(bar.root.querySelector('input'), 'Enter', { altKey: true });
    await bar.settle();
    press(bar.root.querySelector('input'), 'Enter');
    await bar.settle();
    const mini = Object.values((await worker.live()).windows).find((win) => win.kind === 'mini');
    expect(worker.fake.tabsIn(mini?.id as number)[0]?.url).toBe('https://news.example.com/story');
  });

  it('says so in plain words when an action is refused', async () => {
    const { worker, windowId, originTab } = await setUp();
    window.close = vi.fn();
    const bar = await openBar(worker, { tabId: originTab, windowId });
    type(bar.root.querySelector('input'), 'rowing');
    await bar.settle();
    // The tab goes away between the list being drawn and Return being pressed.
    const gone = worker.fake.tabsIn(windowId)[2]?.id as number;
    worker.fake.dropListeners();
    worker.fake.tabs.delete(gone);
    press(bar.root.querySelector('input'), 'Enter');
    await new Promise((resolve) => setTimeout(resolve, 50));
    expect(bar.root.querySelector('[role="alert"]')?.textContent).toMatch(/restarting|Try again/);
  });
});

describe('the overlay ticket', () => {
  it('lets the framed page work only for the tab the service worker just opened it in', async () => {
    const { ticketAllows, TICKET_MS } = await import('../../src/ui/commandbar/ticket');
    const now = 1_000_000;
    expect(ticketAllows({ overlay: { tabId: 7, at: now - 200 } }, 7, now)).toBe(true);
    expect(ticketAllows({ overlay: { tabId: 7, at: now - 200 } }, 8, now)).toBe(false);
    expect(ticketAllows({ overlay: { tabId: 7, at: now - TICKET_MS - 1 } }, 7, now)).toBe(false);
    expect(ticketAllows({}, 7, now)).toBe(false);
    expect(ticketAllows(undefined, 7, now)).toBe(false);
  });

  it('is single-use: only the first frame in that tab gets the command bar, so a second frame the page adds gets nothing', async () => {
    const { worker, originTab } = await setUp();
    worker.fake.granted.add('scripting');
    worker.fake.granted.add('activeTab');
    worker.fake.pressCommand('commandBar.open');
    await worker.settle();
    const { claimOverlayTicket } = await import('../../src/ui/commandbar/ticket');
    expect(await claimOverlayTicket('overlay', originTab + 1, Date.now())).toBe(false);
    expect(await claimOverlayTicket('overlay', originTab, Date.now())).toBe(true);
    expect(await claimOverlayTicket('overlay', originTab, Date.now())).toBe(false);
  });

  it('a top-level copy of the page opened by a web page gets nothing, whatever tab and window its address names', async () => {
    await setUp();
    const { windowOrigin } = await import('../../src/ui/commandbar/ticket');
    expect(await windowOrigin(new URLSearchParams('surface=window&tab=5&window=1'), Date.now())).toBeNull();
    expect(await windowOrigin(new URLSearchParams('surface=window&ticket=guess&tab=5&window=1'), Date.now())).toBeNull();
  });

  it('the window the worker opens carries a one-time ticket; the tab and window come from the worker, not the address', async () => {
    const { worker, windowId, originTab } = await setUp();
    worker.fake.pressCommand('commandBar.open');
    await worker.settle();
    const bar = Object.values((await worker.live()).windows).find((w) => w.kind === 'commandBar')!;
    const url = new URL(worker.fake.tabsIn(bar.id)[0]!.url);
    expect(url.searchParams.has('tab')).toBe(false);
    expect(url.searchParams.has('window')).toBe(false);
    const ticket = url.searchParams.get('ticket');
    expect(ticket).toMatch(/^[0-9a-f-]{36}$/);
    const { windowOrigin } = await import('../../src/ui/commandbar/ticket');
    // A forged tab in the address is ignored.
    const forged = new URLSearchParams(url.search);
    forged.set('tab', '999');
    expect(await windowOrigin(forged, Date.now())).toEqual({ tabId: originTab, windowId });
    // Spent: the same address works once.
    expect(await windowOrigin(url.searchParams, Date.now())).toBeNull();
  });

  it('a window ticket goes stale', async () => {
    const { worker } = await setUp();
    worker.fake.pressCommand('commandBar.open');
    await worker.settle();
    const bar = Object.values((await worker.live()).windows).find((w) => w.kind === 'commandBar')!;
    const url = new URL(worker.fake.tabsIn(bar.id)[0]!.url);
    const { windowOrigin, WINDOW_TICKET_MS } = await import('../../src/ui/commandbar/ticket');
    expect(await windowOrigin(url.searchParams, Date.now() + WINDOW_TICKET_MS + 1)).toBeNull();
  });

  it('without session storage, only a window the worker recorded as the command bar gets it', async () => {
    const worker = await boot({ without: ['storage.session'], windows: [['chrome://extensions/']] });
    const windowId = [...worker.fake.windows.keys()][0] as number;
    const originTab = worker.fake.activeTab(windowId)?.id as number;
    const { windowOrigin } = await import('../../src/ui/commandbar/ticket');
    // The page's own window is an ordinary one: refused.
    expect(await windowOrigin(new URLSearchParams(`surface=window&tab=${originTab}`), Date.now(), windowId, 0)).toBeNull();
    worker.fake.pressCommand('commandBar.open');
    await worker.settle();
    const bar = Object.values((await worker.live()).windows).find((w) => w.kind === 'commandBar')!;
    expect(await windowOrigin(new URLSearchParams('surface=window&tab=999'), Date.now(), bar.id, 0)).toEqual({ tabId: originTab, windowId });
  });

  it('is written by the shortcut and spent when the overlay closes', async () => {
    const { worker, windowId, originTab } = await setUp();
    worker.fake.granted.add('scripting');
    worker.fake.granted.add('activeTab');
    worker.fake.pressCommand('commandBar.open');
    await worker.settle();
    expect(worker.fake.injected).toEqual([{ tabId: originTab, files: ['content/commandbar-overlay.js'] }]);
    expect(worker.fake.session.data['lifeboat.handoff']).toMatchObject({ overlay: { tabId: originTab } });
    expect([...worker.fake.windows.keys()]).toEqual([windowId]);

    await worker.ask('commandBar.close', { tabId: originTab });
    expect((worker.fake.session.data['lifeboat.handoff'] as { overlay?: unknown }).overlay).toBeUndefined();
  });
});

describe('the overlay content script', () => {
  // The frames the script makes, kept from loading anything: nothing is fetched in a test.
  let frames: { element: HTMLIFrameElement; src: string }[] = [];
  beforeEach(() => {
    frames = [];
    const create = document.createElement.bind(document);
    vi.spyOn(document, 'createElement').mockImplementation(((tag: string, options?: ElementCreationOptions) => {
      const element = create(tag, options);
      if (tag === 'iframe') {
        const frame = { element: element as HTMLIFrameElement, src: '' };
        // The address is noted here instead of being handed to happy-dom, which would try to load it.
        Object.defineProperty(element, 'src', { get: () => '', set: (value: string) => void (frame.src = value) });
        element.setAttribute('srcdoc', '');
        frames.push(frame);
      }
      return element;
    }) as typeof document.createElement);
  });

  it('draws the bar over the page on the first injection and removes it on the second', async () => {
    const worker = await boot({ windows: [['https://start.example.com/']] });
    delete (globalThis as Record<string, unknown>).__lifeboatCommandBar;
    const field = document.createElement('input');
    document.body.append(field);
    field.focus();

    await import('../../src/content/commandbar-overlay');
    const host = document.querySelector('lifeboat-command-bar') as HTMLElement;
    expect(host).not.toBeNull();
    // Closed to the page: nothing of the overlay can be reached from the page's own scripts.
    expect(host.shadowRoot).toBeNull();
    expect(host.style.zIndex).toBe('2147483647');
    // The bar itself is a frame of the extension's own page, named for assistive technology.
    expect(frames).toHaveLength(1);
    expect(frames[0]?.src).toBe('chrome-extension://lifeboat-test-extension-id/commandbar.html?surface=overlay');
    expect(frames[0]?.element.title).toBe('Lifeboat command bar');

    // The service worker injects the same file again when the shortcut is pressed again.
    vi.resetModules();
    await import('../../src/content/commandbar-overlay');
    expect(document.querySelector('lifeboat-command-bar')).toBeNull();
    expect(document.activeElement).toBe(field);
    await flush(worker);
    // Closing tells the service worker, which spends the ticket.
    expect(worker.fake.messages.some((message) => (message as { type?: string }).type === 'commandBar.close')).toBe(true);

    // A third press draws it again; Escape in the page takes it away.
    vi.resetModules();
    await import('../../src/content/commandbar-overlay');
    expect(document.querySelector('lifeboat-command-bar')).not.toBeNull();
    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
    expect(document.querySelector('lifeboat-command-bar')).toBeNull();
    delete (globalThis as Record<string, unknown>).__lifeboatCommandBar;
  });

  it('goes away when the service worker says the bar has closed', async () => {
    const worker = await boot({ windows: [['https://start.example.com/']] });
    delete (globalThis as Record<string, unknown>).__lifeboatCommandBar;
    await import('../../src/content/commandbar-overlay');
    expect(document.querySelector('lifeboat-command-bar')).not.toBeNull();
    worker.fake.events.message.fire({ lifeboat: 1, kind: 'event', type: 'commandBar.dismiss', payload: {} }, { id: 'lifeboat-test-extension-id' }, () => undefined);
    expect(document.querySelector('lifeboat-command-bar')).toBeNull();
    delete (globalThis as Record<string, unknown>).__lifeboatCommandBar;
  });
});

describe('the copy window', () => {
  async function openCopy(worker: Worker, clipboard: { writeText: (text: string) => Promise<void> }): Promise<{ status: () => string; close: ReturnType<typeof vi.fn> }> {
    document.body.innerHTML = '<div id="app"></div>';
    Object.defineProperty(navigator, 'clipboard', { value: clipboard, configurable: true });
    document.execCommand = () => false;
    const close = vi.fn();
    window.close = close;
    vi.resetModules();
    await import('../../src/ui/copy/main');
    await flush(worker);
    return { status: () => document.querySelector('[role="status"]')?.textContent ?? '', close };
  }

  it('copies at once when the browser allows it, says so, and forgets the text', async () => {
    const worker = await boot({ windows: [['https://start.example.com/']] });
    await worker.fake.session.set({ 'lifeboat.handoff': { copy: { text: 'https://start.example.com/', label: 'Copied the address' }, panel: { view: 'archive', at: 1 } } });
    const written: string[] = [];
    const page = await openCopy(worker, { writeText: async (text) => void written.push(text) });
    expect(written).toEqual(['https://start.example.com/']);
    expect(page.status()).toBe('Copied the address');
    expect(worker.fake.session.data['lifeboat.handoff']).toEqual({ panel: { view: 'archive', at: 1 } });
  });

  it('asks for one press of Return when the browser wants a key press in the window first', async () => {
    const worker = await boot({ windows: [['https://start.example.com/']] });
    await worker.fake.session.set({ 'lifeboat.handoff': { copy: { text: '[Start](https://start.example.com/)', label: 'Copied as a Markdown link' } } });
    const written: string[] = [];
    let allowed = false;
    const page = await openCopy(worker, {
      writeText: async (text) => {
        if (!allowed) throw new Error('Document is not focused');
        written.push(text);
      },
    });
    expect(page.status()).toBe('Press Return to copy');
    expect(document.querySelector('.copy-text')?.textContent).toBe('[Start](https://start.example.com/)');
    expect(document.activeElement?.textContent).toBe('Copy');
    allowed = true;
    document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }));
    await flush(worker);
    expect(written).toEqual(['[Start](https://start.example.com/)']);
    expect(page.status()).toBe('Copied as a Markdown link');
  });

  it('says there is nothing to copy when opened by hand', async () => {
    const worker = await boot({ windows: [['https://start.example.com/']] });
    const page = await openCopy(worker, { writeText: async () => undefined });
    expect(page.status()).toBe('Nothing to copy.');
  });
});

describe('the empty mini window', () => {
  it('is one search field that takes an address or a search', async () => {
    const worker = await boot({ windows: [['https://start.example.com/']] });
    await worker.edit((doc) => {
      doc.settings.searchEngine = 'https://search.example.com/find?q=%s';
    });
    document.body.innerHTML = '<div id="app"></div>';
    const assign = vi.fn();
    vi.stubGlobal('location', { assign, search: '', href: 'chrome-extension://lifeboat-test-extension-id/mini.html' });
    vi.resetModules();
    await import('../../src/ui/mini/main');
    await flush(worker);

    const form = document.querySelector('form') as HTMLFormElement;
    expect(form.getAttribute('role')).toBe('search');
    const input = form.querySelector('input') as HTMLInputElement;
    expect(input.getAttribute('aria-label')).toBe('Search, or type an address');
    expect(document.activeElement).toBe(input);

    form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }));
    expect(assign).not.toHaveBeenCalled();
    input.value = 'tides.example.org/today';
    form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }));
    expect(assign).toHaveBeenLastCalledWith('https://tides.example.org/today');
    input.value = 'high tide tomorrow';
    form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }));
    expect(assign).toHaveBeenLastCalledWith('https://search.example.com/find?q=high%20tide%20tomorrow');
  });
});
