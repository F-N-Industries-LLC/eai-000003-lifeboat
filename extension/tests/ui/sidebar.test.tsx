// @vitest-environment happy-dom
/**
 * The sidebar page, drawn for real (in happy-dom) on top of the real service
 * worker and the fake browser: tree roles, full keyboard operation, the views,
 * the seams other features use, and how long it takes to draw 500 open tabs.
 */
import { afterEach, describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { BACKUP_DIR } from '../helpers/fixtures';
import { boot, spaceIds } from '../helpers/worker';
import type { Mounted } from './dom';
import { byLabel, byText, click, mountSidebar, press, rowTitles, type } from './dom';

type Worker = Awaited<ReturnType<typeof boot>>;

let mounted: Mounted | null = null;

afterEach(() => {
  mounted?.unmount();
  mounted = null;
  document.body.innerHTML = '';
});

async function setUp(urls = ['https://start.example.com/', 'https://news.example.com/story', 'https://docs.example.com/guide']): Promise<{ worker: Worker; windowId: number; spaceId: string; page: Mounted }> {
  const worker = await boot({ windows: [urls] });
  const windowId = [...worker.fake.windows.keys()][0] as number;
  const spaceId = spaceIds(await worker.doc())['Personal'] as string;
  mounted = await mountSidebar(worker, windowId);
  return { worker, windowId, spaceId, page: mounted };
}

const focused = (): string => document.activeElement?.getAttribute('aria-label') ?? '';

describe('the sidebar as a tree', () => {
  it('uses tree roles with level, position and set size on every row (constitution 14)', async () => {
    const { worker, spaceId, page } = await setUp();
    const folder = await worker.ask('item.create', { kind: 'folder', spaceId, title: 'Reading' });
    await worker.ask('item.create', { kind: 'pin', spaceId, parentId: folder.id, title: 'Long read', url: 'https://essays.example.org/long' });
    await page.settle();

    const tree = page.root.querySelector('[role="tree"]');
    expect(tree?.getAttribute('aria-label')).toBe('Pinned and open tabs in Personal');
    const rows = [...page.root.querySelectorAll('[role="treeitem"]')];
    expect(rows.map((row) => [row.getAttribute('aria-label'), row.getAttribute('aria-level')])).toEqual([
      ['Pinned, 1 tab', '1'],
      ['Reading', '2'],
      ['Long read, closed', '3'],
      ['Open tabs, 3 tabs', '1'],
      ['start.example.com, current tab', '2'],
      ['news.example.com/story', '2'],
      ['docs.example.com/guide', '2'],
    ].map(([label, level]) => [expect.stringContaining((label as string).split(',')[0] as string), level]));
    const reading = rows[1] as Element;
    expect(reading.getAttribute('aria-expanded')).toBe('true');
    expect(reading.getAttribute('aria-posinset')).toBe('1');
    expect(reading.getAttribute('aria-setsize')).toBe('1');
    // One row is in the tab order; the arrows move within the tree.
    expect(rows.filter((row) => row.getAttribute('tabindex') === '0')).toHaveLength(1);
    expect(page.root.querySelector('[aria-current="page"]')).not.toBeNull();
  });

  it('is fully operable from the keyboard: arrows, Home and End, Return to go to a tab', async () => {
    const { worker, windowId, page } = await setUp();
    const rows = [...page.root.querySelectorAll<HTMLElement>('[role="treeitem"]')];
    rows[0]?.focus();
    press(document.activeElement, 'End');
    await page.settle();
    expect(focused()).toContain('docs.example.com');
    press(document.activeElement, 'ArrowUp');
    await page.settle();
    expect(focused()).toContain('news.example.com');
    press(document.activeElement, 'Home');
    await page.settle();
    expect(focused()).toContain('Pinned');
    // Down skips the words shown in the empty pinned zone: they are not an item.
    press(document.activeElement, 'ArrowDown');
    await page.settle();
    expect(focused()).toContain('Open tabs');
    press(document.activeElement, 'ArrowDown');
    await page.settle();
    press(document.activeElement, 'ArrowDown');
    await page.settle();
    expect(focused()).toContain('news.example.com');

    press(document.activeElement, 'Enter');
    await page.settle();
    expect(worker.fake.activeTab(windowId)?.url).toBe('https://news.example.com/story');
    expect(page.root.querySelector('[aria-current="page"]')?.getAttribute('aria-label')).toContain('news.example.com');
  });

  it('pins with P, moves with Alt and the arrows, files into a folder, and unpins: every drag has its keys', async () => {
    const { worker, spaceId, page } = await setUp();
    await worker.ask('item.create', { kind: 'folder', spaceId, title: 'Reading' });
    await page.settle();
    const row = (label: string): HTMLElement => [...page.root.querySelectorAll<HTMLElement>('[role="treeitem"]')].find((el) => (el.getAttribute('aria-label') ?? '').includes(label)) as HTMLElement;

    row('news.example.com').focus();
    press(document.activeElement, 'p');
    await page.settle();
    let doc = await worker.doc();
    const pin = doc.items.find((item) => item.url === 'https://news.example.com/story');
    expect(pin).toMatchObject({ kind: 'pin', spaceId });
    expect(rowTitles(page.root).slice(0, 3).map((label) => label.split(',')[0])).toEqual(['Pinned', 'Reading', 'https://news.example.com/story']);

    // Alt+Right files it into the folder just above; Alt+Left takes it out again.
    row('news.example.com').focus();
    press(document.activeElement, 'ArrowRight', { altKey: true });
    await page.settle();
    doc = await worker.doc();
    const folder = doc.items.find((item) => item.kind === 'folder');
    expect(doc.items.find((item) => item.id === pin?.id)?.parentId).toBe(folder?.id);
    expect(row('news.example.com').getAttribute('aria-level')).toBe('3');
    row('news.example.com').focus();
    press(document.activeElement, 'ArrowLeft', { altKey: true });
    await page.settle();
    expect((await worker.doc()).items.find((item) => item.id === pin?.id)?.parentId ?? null).toBeNull();

    // Alt+Up moves it above the folder.
    row('news.example.com').focus();
    press(document.activeElement, 'ArrowUp', { altKey: true });
    await page.settle();
    expect(rowTitles(page.root).slice(0, 3).map((label) => label.split(',')[0])).toEqual(['Pinned', 'https://news.example.com/story', 'Reading']);

    // P again unpins: the tab stays open and goes back among the open tabs.
    row('news.example.com').focus();
    press(document.activeElement, 'p');
    await page.settle();
    expect((await worker.doc()).items.some((item) => item.id === pin?.id)).toBe(false);
    expect(row('news.example.com').classList.contains('tab')).toBe(true);
    expect([...worker.fake.tabs.values()].some((tab) => tab.url === 'https://news.example.com/story')).toBe(true);
  });

  it('collapses and expands a folder with the arrows, renames with F2, and closes a tab with Delete', async () => {
    const { worker, spaceId, page } = await setUp();
    const folder = await worker.ask('item.create', { kind: 'folder', spaceId, title: 'Reading' });
    await worker.ask('item.create', { kind: 'pin', spaceId, parentId: folder.id, title: 'Long read', url: 'https://essays.example.org/long' });
    await page.settle();
    const row = (label: string): HTMLElement => [...page.root.querySelectorAll<HTMLElement>('[role="treeitem"]')].find((el) => (el.getAttribute('aria-label') ?? '').includes(label)) as HTMLElement;

    row('Reading').focus();
    press(document.activeElement, 'ArrowLeft');
    await page.settle();
    expect(row('Reading').getAttribute('aria-expanded')).toBe('false');
    expect(rowTitles(page.root).some((label) => label.includes('Long read'))).toBe(false);
    expect((await worker.doc()).items.find((item) => item.id === folder.id)?.collapsed).toBe(true);
    press(document.activeElement, 'ArrowRight');
    await page.settle();
    expect(row('Reading').getAttribute('aria-expanded')).toBe('true');

    row('Long read').focus();
    press(document.activeElement, 'F2');
    await page.settle();
    const field = page.root.querySelector<HTMLInputElement>('input.rename');
    expect(field?.getAttribute('aria-label')).toBe('Rename Long read');
    type(field, 'Sunday essay');
    press(field, 'Enter');
    await page.settle();
    expect((await worker.doc()).items.find((item) => item.url === 'https://essays.example.org/long')).toMatchObject({ customTitle: 'Sunday essay', title: 'Long read' });
    expect(rowTitles(page.root).some((label) => label.startsWith('Sunday essay'))).toBe(true);

    row('docs.example.com').focus();
    press(document.activeElement, 'Delete');
    await page.settle();
    expect([...worker.fake.tabs.values()].some((tab) => tab.url === 'https://docs.example.com/guide')).toBe(false);
    expect((await worker.archive()).map((entry) => entry.url)).toContain('https://docs.example.com/guide');
    // Focus stays in the tree, on a neighbour.
    expect(document.activeElement?.getAttribute('role')).toBe('treeitem');
  });

  it('opens the row menu from the keyboard, and the menu is a menu', async () => {
    const { page } = await setUp();
    const row = [...page.root.querySelectorAll<HTMLElement>('[role="treeitem"]')].find((el) => (el.getAttribute('aria-label') ?? '').includes('news.example.com')) as HTMLElement;
    row.focus();
    press(document.activeElement, 'F10', { shiftKey: true });
    await page.settle();
    const menu = document.querySelector('[role="menu"]');
    expect(menu?.getAttribute('aria-label')).toContain('news.example.com');
    const entries = [...(menu?.querySelectorAll('[role="menuitem"]') ?? [])].map((el) => el.textContent ?? '');
    expect(entries.some((text) => text.startsWith('Pin'))).toBe(true);
    expect(entries.some((text) => text.startsWith('Add to Favorites'))).toBe(true);
    expect(entries.some((text) => text.startsWith('Close'))).toBe(true);
    press(document.activeElement, 'Escape');
    await page.settle();
    expect(document.querySelector('[role="menu"]')).toBeNull();
  });
});

describe('favorites, Spaces and Clear', () => {
  it('shows favorites as a labelled group and opens one with a click, in one tab only', async () => {
    const { worker, page } = await setUp();
    await worker.ask('item.create', { kind: 'favorite', spaceId: null, title: 'Chat', url: 'https://chat.example.com/' });
    await page.settle();
    const group = byLabel(page.root, 'Favorites');
    expect(group?.getAttribute('role')).toBe('group');
    const cell = byLabel(page.root, 'Chat, closed');
    click(cell);
    await page.settle();
    click(byLabel(page.root, 'Chat, current tab'));
    await page.settle();
    expect([...worker.fake.tabs.values()].filter((tab) => tab.url === 'https://chat.example.com/')).toHaveLength(1);
  });

  it('creates a Space from the dialog, switches with the switcher, and tints the panel with the Space’s colour', async () => {
    const { worker, windowId, page } = await setUp();
    click(byLabel(page.root, 'New Space'));
    await page.settle();
    const dialog = document.querySelector('[role="dialog"]');
    expect(dialog?.getAttribute('aria-modal')).toBe('true');
    expect(dialog?.getAttribute('aria-label')).toBe('New Space');
    type(dialog?.querySelector('input[type="text"]') ?? null, 'Research');
    await page.settle();
    click(byLabel(dialog as Element, 'Colour #10B981') ?? dialog?.querySelectorAll('.swatch')[2]);
    await page.settle();
    click(byText(dialog as Element, 'button', 'Create Space'));
    await page.settle();

    const doc = await worker.doc();
    const research = doc.spaces.find((space) => space.name === 'Research');
    expect(research).toBeDefined();
    expect((await worker.live()).windows[windowId]?.activeSpaceId).toBe(research?.id);
    const tabs = [...page.root.querySelectorAll('[role="tablist"] [role="tab"]')];
    expect(tabs.map((tab) => [tab.getAttribute('title')?.split(' · ')[0], tab.getAttribute('aria-selected')])).toEqual([
      ['Personal', 'false'],
      ['Research', 'true'],
    ]);
    expect(document.documentElement.style.getPropertyValue('--space').toUpperCase()).toBe(research?.color);
    expect(document.title).toBe('Lifeboat · Research');

    // Back to the first Space with the switcher.
    click(tabs[0]);
    await page.settle();
    expect((await worker.live()).windows[windowId]?.activeSpaceId).toBe(doc.spaces.find((space) => space.name === 'Personal')?.id);
    expect(page.root.querySelector('[role="tree"]')?.getAttribute('aria-label')).toBe('Pinned and open tabs in Personal');
  });

  it('Clear archives the open tabs but not the pinned ones, and shows Undo for ten seconds (F4 acceptance 2)', async () => {
    const { worker, windowId, page } = await setUp();
    const news = [...worker.fake.tabs.values()].find((tab) => tab.url === 'https://news.example.com/story');
    await worker.ask('tab.pin', { tabId: news?.id as number });
    await page.settle();
    click(byText(page.root, 'button', 'Clear'));
    await page.settle();
    const left = worker.fake.tabsIn(windowId).map((tab) => tab.url);
    expect(left).toContain('https://news.example.com/story');
    expect(left).not.toContain('https://docs.example.com/guide');
    const toast = page.root.querySelector('.toast');
    expect(toast?.textContent).toContain('Undo');
    expect(toast?.closest('[role="status"]')).not.toBeNull();

    click(byText(page.root, '.toast button', 'Undo'));
    await page.settle();
    expect(worker.fake.tabsIn(windowId).map((tab) => tab.url)).toContain('https://docs.example.com/guide');
  });
});

describe('the other views', () => {
  it('settings state every per-browser limit beside its feature, and every feature can be switched off', async () => {
    const { worker, page } = await setUp();
    click(byLabel(page.root, 'Settings'));
    await page.settle();
    expect(page.root.querySelector('h1')?.textContent).toBe('Settings');
    const features = [...(byText(page.root, 'h2', 'Features')?.closest('section')?.querySelectorAll('.setting') ?? [])];
    const titles = features.map((row) => row.querySelector('.setting-title')?.textContent);
    // Split View is not listed: the fake browser has none, and a feature the browser cannot do is hidden entirely.
    expect(titles).toEqual(['Spaces', 'Favorites, pinned tabs and folders', 'Auto-archive', 'Command bar', 'Quick keys', 'Mini window', 'Link routing', 'Arc import', 'Backup and transfer', 'Peek', 'Boosts', 'Media controls', 'Pairing with the Lifeboat app', 'Recent-tab picker', 'Selecting several tabs', 'Bookmarks and other imports', 'Open in another browser', 'Getting-started guide', 'Diagnostics log']);
    for (const row of features) {
      expect(row.querySelector('.limit')?.textContent?.length, row.querySelector('.setting-title')?.textContent ?? '').toBeGreaterThan(20);
      expect(row.querySelector('[role="switch"]')?.getAttribute('aria-checked')).toBe('true');
    }
    click(byLabel(page.root, 'Mini window'));
    await page.settle();
    expect((await worker.doc()).settings.modules?.miniWindow).toBe(false);
    expect(byLabel(page.root, 'Mini window')?.getAttribute('aria-checked')).toBe('false');
    // Its settings section goes with it; the rest stays.
    expect(byText(page.root, 'h2', 'Mini window')).toBeNull();
    expect(byText(page.root, 'h2', 'Link routing')).not.toBeNull();
  });

  it('settings list every command with its shortcut and link to the browser’s own shortcut page', async () => {
    const { page } = await setUp();
    click(byLabel(page.root, 'Settings'));
    await page.settle();
    const section = byText(page.root, 'h2', 'Keyboard shortcuts')?.closest('section') as HTMLElement;
    click(section.querySelector('.disclosure'));
    await page.settle();
    const listed = [...section.querySelectorAll('.shortcut-list li')].map((row) => row.querySelector('span')?.textContent);
    expect(listed).toContain('Open the command bar');
    expect(listed).toContain('Copy this tab as a Markdown link');
    expect(listed).toContain('Go to Space 9');
    expect(listed.length).toBeGreaterThan(25);
    expect(section.querySelectorAll('.shortcut-list kbd').length).toBeGreaterThan(0);
    expect(byText(section, 'button', 'Change shortcuts in the browser…')).not.toBeNull();
  });

  it('optional access is asked for where it is used, with its reason, and can be given back', async () => {
    const { worker, page } = await setUp();
    click(byLabel(page.root, 'Settings'));
    await page.settle();
    const overlay = byLabel(page.root, 'Open the command bar over the page') as HTMLElement;
    expect(overlay.getAttribute('aria-checked')).toBe('false');
    expect(overlay.closest('.setting')?.querySelector('.hint')?.textContent?.length).toBeGreaterThan(20);
    expect(worker.fake.granted.has('scripting')).toBe(false);
    click(overlay);
    await page.settle();
    expect(worker.fake.granted.has('scripting')).toBe(true);
    expect(worker.fake.granted.has('activeTab')).toBe(true);
    expect(byLabel(page.root, 'Open the command bar over the page')?.getAttribute('aria-checked')).toBe('true');
    click(byLabel(page.root, 'Open the command bar over the page'));
    await page.settle();
    expect(worker.fake.granted.has('scripting')).toBe(false);
  });

  it('routing rules are added, tested against an address, and labelled when only the app can apply them', async () => {
    const { worker, spaceId, page } = await setUp();
    await worker.edit((doc) => {
      doc.rules.push({ id: '11111111-1111-4111-8111-111111111111', matchType: 'contains', matchValue: '', sourceApp: 'Slack', destinationKind: 'space', destinationValue: spaceId, enabled: true, order: 1 });
    });
    click(byLabel(page.root, 'Settings'));
    await page.settle();
    expect(page.root.querySelector('.rule.readonly, .rule-body.readonly')?.textContent).toContain('Only the Lifeboat app can apply it');

    type(byLabel(page.root, 'New rule: what to match'), 'zoom.example.com');
    await page.settle();
    click(byText(page.root, 'button', 'Add rule'));
    await page.settle();
    const rule = (await worker.doc()).rules.find((candidate) => candidate.matchValue === 'zoom.example.com');
    expect(rule).toMatchObject({ matchType: 'hostIs', destinationKind: 'space', destinationValue: spaceId });

    type(page.root.querySelector('input[type="url"]'), 'https://zoom.example.com/j/123');
    await page.settle();
    expect(page.root.querySelector('.test-result')?.textContent).toBe('Rule 2 matches: it opens in Personal.');
    type(page.root.querySelector('input[type="url"]'), 'https://elsewhere.example.org/');
    await page.settle();
    expect(page.root.querySelector('.test-result')?.textContent).toContain('No rule matches');
  });

  it('the archive view searches, restores with a click and clears only after confirmation', async () => {
    const { worker, windowId, page } = await setUp();
    for (const tab of worker.fake.tabsIn(windowId).slice(1)) await worker.ask('tab.close', { tabId: tab.id });
    await page.settle();
    click(byLabel(page.root, 'Archive'));
    await page.settle();
    const list = page.root.querySelector('[role="list"]');
    expect(list?.getAttribute('aria-label')).toBe('Archived pages, 2');
    type(page.root.querySelector('input[type="search"]'), 'guide');
    await page.settle();
    const rows = [...page.root.querySelectorAll('.archive-row')];
    expect(rows).toHaveLength(1);
    click(rows[0]?.querySelector('.archive-main'));
    await page.settle();
    expect(worker.fake.tabsIn(windowId).map((tab) => tab.url)).toContain('https://docs.example.com/guide');
    expect((await worker.archive()).map((entry) => entry.url)).toEqual(['https://news.example.com/story']);

    type(page.root.querySelector('input[type="search"]'), '');
    await page.settle();
    click(byText(page.root, 'button', 'Clear archive…'));
    await page.settle();
    expect(await worker.archive()).toHaveLength(1);
    const dialog = document.querySelector('[role="dialog"]');
    expect(dialog?.textContent).toContain('cannot be undone');
    click(byText(dialog as Element, 'button', 'Clear archive'));
    await page.settle();
    expect(await worker.archive()).toHaveLength(0);
    expect(page.root.querySelector('.empty-state')?.textContent).toContain('Nothing archived yet');
  });

  it('a backup made by the Mac app is previewed, then imported, and the sidebar shows its Spaces and pins (E1 scenario 1)', async () => {
    const { worker, page } = await setUp();
    const { importBackup } = await import('../../src/background/features/import-export');
    const text = readFileSync(`${BACKUP_DIR}valid-v1.lifeboat.json`, 'utf8');
    expect(JSON.parse(text).app.product).toBe('mac');
    await importBackup(text, 'replace');
    await page.settle();
    const spaces = [...page.root.querySelectorAll('[role="tablist"] [role="tab"]')].map((tab) => tab.getAttribute('title')?.split(' · ')[0]);
    expect(spaces).toEqual(['Work', 'Home', 'Research', 'Travel']);
    expect([...page.root.querySelectorAll('.favorite')].map((cell) => cell.getAttribute('aria-label'))).toEqual(['Inbox – Example Mail, closed', 'Calendar, closed', 'Example Chat, closed']);
    const pinned = rowTitles(page.root).map((label) => label.replace(/, closed$|, \d+ inside$/, ''));
    expect(pinned.slice(0, 9)).toEqual(['Pinned, 7 tabs', 'Issue tracker', 'Handbook', 'Planning', 'Roadmap 2026', 'Q3', 'Q3 goals', 'Budget', 'Spec']);
    // "Budget" arrived collapsed, so "Q3 budget" is hidden until it is opened.
    expect(pinned).not.toContain('Q3 budget');
    expect((await worker.doc()).settings.appearance).toBe('dark');
    expect(document.documentElement.dataset.theme).toBe('dark');
  });
});

describe('seams for other features', () => {
  it('a contribution appears in its slot while its module is on, and a registered view can be navigated to', async () => {
    const worker = await boot({ windows: [['https://start.example.com/']] });
    const windowId = [...worker.fake.windows.keys()][0] as number;
    const { h } = await import('preact');
    const slots = await import('../../src/ui/sidepanel/slots');
    slots.resetSlots();
    slots.contribute({ id: 'demo.controls', module: 'media', slot: 'sidebar.bottom', render: ({ context }) => h('div', { class: 'media-controls' }, `Playing in ${context.model.space?.name}`) });
    slots.contribute({ id: 'peek.row', module: 'peek', slot: 'tabRow.actions', render: ({ row }) => h('button', { class: 'peek-button', 'aria-label': `Peek at ${row.title}` }) });
    slots.contributeMenu({ id: 'split.menu', module: 'splitView', entry: (row) => ({ label: `Split with ${row.title}`, run: () => undefined }) });
    slots.registerView({ id: 'boosts' as never, module: 'boosts', title: 'Boosts', menuLabel: 'Boosts', render: () => h('p', { class: 'boosts-view' }, 'No Boosts yet') });
    slots.registerModuleInfo({ id: 'boosts', title: 'Boosts', description: 'Your own CSS and scripts for a site.', limit: () => 'Needs the browser’s user scripts switch.' });
    mounted = await mountSidebar(worker, windowId);
    const page = mounted;

    expect(page.root.querySelector('.media-controls')?.textContent).toBe('Playing in Personal');
    expect(byLabel(page.root, 'Peek at https://start.example.com/')).not.toBeNull();

    const row = page.root.querySelector<HTMLElement>('.row.tab');
    row?.focus();
    press(row, 'm');
    await page.settle();
    expect([...document.querySelectorAll('[role="menuitem"]')].some((el) => el.textContent?.startsWith('Split with'))).toBe(true);
    press(document.activeElement, 'Escape');

    click(byLabel(page.root, 'More'));
    await page.settle();
    click(byText(document, '[role="menuitem"]', 'Boosts'));
    await page.settle();
    expect(page.root.querySelector('h1')?.textContent).toBe('Boosts');
    expect(page.root.querySelector('.boosts-view')).not.toBeNull();

    // Switched off, all of it goes away.
    await worker.ask('settings.setModule', { id: 'media', on: false });
    await worker.ask('settings.setModule', { id: 'boosts', on: false });
    await page.settle();
    expect(page.root.querySelector('.boosts-view')).toBeNull();
    click(byLabel(page.root, 'Back to the sidebar'));
    await page.settle();
    expect(page.root.querySelector('.media-controls')).toBeNull();
    slots.resetSlots();
  });
});

describe('500 open tabs', () => {
  it('draws in under 100 ms, with only a screenful of rows in the page (F4 requirement 11)', async () => {
    const urls = Array.from({ length: 500 }, (_, i) => `https://site-${i % 40}.example.com/page/${i}`);
    const worker = await boot({ windows: [urls] });
    const windowId = [...worker.fake.windows.keys()][0] as number;
    expect(Object.keys((await worker.live()).tabs)).toHaveLength(500);

    const { h, render } = await import('preact');
    const { App } = await import('../../src/ui/sidepanel/App');
    const { registerFeatures } = await import('../../src/ui/sidepanel/features');
    const { readStored } = await import('../../src/ui/shared/hooks');
    registerFeatures();
    const initial = await readStored();

    const times: number[] = [];
    let rows = 0;
    for (let run = 0; run < 5; run++) {
      const root = document.createElement('div');
      document.body.append(root);
      const started = performance.now();
      render(h(App, { initial, windowId, surface: 'panel' }), root);
      times.push(performance.now() - started);
      rows = root.querySelectorAll('.row').length;
      expect(root.querySelector('.row.section.open')?.getAttribute('aria-label')).toBe('Open tabs, 500 tabs');
      render(null, root);
      root.remove();
    }
    // The first draw of a freshly loaded page is the one a person waits for.
    expect(times[0], `first draw took ${times[0]?.toFixed(1)} ms; all runs: ${times.map((t) => t.toFixed(1)).join(', ')}`).toBeLessThan(100);
    expect(Math.max(...times)).toBeLessThan(100);
    expect(rows).toBeGreaterThan(10);
    expect(rows).toBeLessThan(60);
  });

  it('scrolling brings other rows into the page without adding to them', async () => {
    const urls = Array.from({ length: 500 }, (_, i) => `https://site-${i % 40}.example.com/page/${i}`);
    const worker = await boot({ windows: [urls] });
    const windowId = [...worker.fake.windows.keys()][0] as number;
    mounted = await mountSidebar(worker, windowId);
    const page = mounted;
    const tree = page.root.querySelector<HTMLElement>('[role="tree"]') as HTMLElement;
    const before = page.root.querySelectorAll('.row').length;
    expect(rowTitles(page.root).some((label) => label.includes('page/450'))).toBe(false);
    expect(page.root.querySelector<HTMLElement>('.tree-sizer')?.style.height).toBe(`${(500 + 3) * 32}px`);

    tree.scrollTop = 450 * 32;
    tree.dispatchEvent(new Event('scroll'));
    await page.settle();
    expect(rowTitles(page.root).some((label) => label.includes('page/450'))).toBe(true);
    expect(rowTitles(page.root).some((label) => label.includes('page/10'))).toBe(false);
    expect(Math.abs(page.root.querySelectorAll('.row').length - before)).toBeLessThanOrEqual(10);

    // The keyboard reaches rows that are not in the page: End goes to the last tab.
    page.root.querySelector<HTMLElement>('[role="treeitem"]')?.focus();
    press(document.activeElement, 'End');
    await page.settle();
    expect(focused()).toContain('page/499');
  });
});

describe('commands that land in the sidebar', () => {
  it('“Edit the current Space” opens that Space’s dialog, filled in', async () => {
    const { worker, windowId, page } = await setUp();
    await worker.ask('command.run', { id: 'space.edit', windowId });
    await page.settle();
    const dialog = document.querySelector('[role="dialog"]');
    expect(dialog?.getAttribute('aria-label')).toBe('Edit Space');
    expect((dialog?.querySelector('input[type="text"]') as HTMLInputElement | null)?.value).toBe('Personal');
  });

  it('“Clear the archive” opens the archive on its confirmation, and Cancel clears nothing', async () => {
    const { worker, windowId, page } = await setUp();
    await worker.ask('tab.close', { tabId: worker.fake.tabsIn(windowId)[1]!.id });
    await worker.ask('command.run', { id: 'archive.clear', windowId });
    await page.settle();
    const dialog = document.querySelector('[role="dialog"]');
    expect(dialog?.getAttribute('aria-label')).toBe('Clear the archive?');
    expect(dialog?.textContent).toContain('cannot be undone');
    expect(await worker.archive()).toHaveLength(1);
    click(byText(dialog as Element, 'button', 'Cancel'));
    await page.settle();
    expect(document.querySelector('[role="dialog"]')).toBeNull();
    expect(await worker.archive()).toHaveLength(1);
    // The confirmation was for that one command: coming back to the archive later does not ask again.
    click(byLabel(page.root, 'Back to the sidebar'));
    await page.settle();
    click(byLabel(page.root, 'Archive'));
    await page.settle();
    expect(document.querySelector('[role="dialog"]')).toBeNull();
  });

  it.each([
    ['routing.open', 'settings-routing'],
    ['shortcuts.open', 'settings-shortcuts'],
  ])('%s shows settings at its own section', async (id, heading) => {
    const { worker, windowId, page } = await setUp();
    const shown: string[] = [];
    const original = Element.prototype.scrollIntoView;
    Element.prototype.scrollIntoView = function (this: Element) {
      shown.push(this.querySelector('h2')?.id ?? this.tagName);
    };
    try {
      await worker.ask('command.run', { id, windowId });
      await page.settle();
    } finally {
      Element.prototype.scrollIntoView = original;
    }
    expect(document.getElementById(heading)).not.toBeNull();
    expect(shown).toContain(heading);
  });
});
