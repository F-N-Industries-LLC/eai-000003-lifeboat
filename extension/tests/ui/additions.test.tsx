// @vitest-environment happy-dom
/**
 * The section X additions as the sidebar shows them, drawn for real (in
 * happy-dom) on the real service worker and the fake browser: icons only and
 * text size, the closed folder's preview and its active item, the Space
 * drawer, selecting several tabs, Clear's question, the guide, the new
 * settings and the log, and "Open in another browser".
 */
import { afterEach, describe, expect, it, vi } from 'vitest';
import type { LiveState } from '../../src/background/state';
import { KEYS } from '../../src/storage/keys';
import { compactLines, dropAction, folderPreview, keyboardMoveMany, NO_SELECTION, selectedInOrder, selectionAfter, textSizeOf, buildPanel } from '../../src/ui/sidepanel/model';
import type { Row } from '../../src/ui/sidepanel/model';
import { boot, spaceIds } from '../helpers/worker';
import type { Mounted } from './dom';
import { byLabel, byText, click, mountSidebar, press, rowTitles } from './dom';

type Worker = Awaited<ReturnType<typeof boot>>;

let mounted: Mounted | null = null;

afterEach(() => {
  mounted?.unmount();
  mounted = null;
  document.body.innerHTML = '';
});

const site = (name: string): string => `https://${name}.example.com/`;

async function setUp(names = ['a', 'b', 'c', 'd', 'e']): Promise<{ worker: Worker; windowId: number; spaceId: string; page: Mounted; ids: Record<string, number>; order(): string[] }> {
  const worker = await boot({ windows: [names.map(site)] });
  const windowId = [...worker.fake.windows.keys()][0] as number;
  const spaceId = spaceIds(await worker.doc())['Personal'] as string;
  const ids = Object.fromEntries(worker.fake.tabsIn(windowId).map((tab) => [new URL(tab.url).host.split('.')[0], tab.id])) as Record<string, number>;
  mounted = await mountSidebar(worker, windowId);
  const order = (): string[] => worker.fake.tabsIn(windowId).map((tab) => new URL(tab.url).host.split('.')[0] as string);
  return { worker, windowId, spaceId, page: mounted, ids, order };
}

const rowOf = (root: ParentNode, text: string): HTMLElement => {
  const found = [...root.querySelectorAll<HTMLElement>('.tree [role="treeitem"]')].find((el) => (el.getAttribute('aria-label') ?? '').includes(text));
  if (!found) throw new Error(`No row for ${text}`);
  return found;
};
const clickWith = (target: Element, modifiers: MouseEventInit): void => {
  target.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, ...modifiers }));
};
const selectedRows = (root: ParentNode): string[] => [...root.querySelectorAll('.tree [aria-selected="true"]')].map((el) => /\/\/(\w+)\./.exec(el.getAttribute('aria-label') ?? '')?.[1] ?? '');
const focused = (): string => document.activeElement?.getAttribute('aria-label') ?? '';
const pendingUndo = async (): Promise<{ label: string }[]> => (await import('../../src/background/undo')).pendingUndo();
const menuEntries = (): string[] => [...document.querySelectorAll('[role="menu"] [role="menuitem"]')].map((el) => el.textContent ?? '');

describe('selecting several tabs (X9.3)', () => {
  it('the rules of the selection: toggle, range from the anchor, order, and tabs that have gone', async () => {
    const order = [1, 2, 3, 4, 5];
    let selection = selectionAfter(order, NO_SELECTION, 2, 'toggle');
    selection = selectionAfter(order, selection, 5, 'toggle');
    expect(selection).toEqual({ tabIds: [2, 5], anchor: 5 });
    expect(selectionAfter(order, selection, 2, 'toggle').tabIds).toEqual([5]);
    // Shift-click: from the anchor to the tab, replacing what was there, whichever way round.
    expect(selectionAfter(order, { tabIds: [4], anchor: 4 }, 2, 'range')).toEqual({ tabIds: [2, 3, 4], anchor: 4 });
    expect(selectionAfter(order, { tabIds: [2, 3, 4], anchor: 4 }, 5, 'range')).toEqual({ tabIds: [4, 5], anchor: 4 });
    expect(selectionAfter(order, NO_SELECTION, 3, 'range')).toEqual({ tabIds: [3], anchor: 3 });
    expect(selectionAfter(order, selection, 99, 'toggle')).toBe(selection);
  });

  it('Ctrl-click and Shift-click select tabs that are not next to each other, and say so to assistive technology', async () => {
    const { page } = await setUp();
    expect(page.root.querySelector('[role="tree"]')?.getAttribute('aria-multiselectable')).toBe('true');
    clickWith(rowOf(page.root, 'b.example.com'), { ctrlKey: true });
    clickWith(rowOf(page.root, 'e.example.com'), { metaKey: true });
    await page.settle();
    expect(selectedRows(page.root)).toEqual(['b', 'e']);
    const bar = page.root.querySelector('[role="toolbar"]');
    expect(bar?.getAttribute('aria-label')).toBe('2 tabs selected');
    // Shift-click runs from the last tab clicked.
    clickWith(rowOf(page.root, 'c.example.com'), { shiftKey: true });
    await page.settle();
    expect(selectedRows(page.root)).toEqual(['c', 'd', 'e']);
    // An ordinary click goes to the tab and lets the selection go.
    click(rowOf(page.root, 'a.example.com'));
    await page.settle();
    expect(selectedRows(page.root)).toEqual([]);
    expect(page.root.querySelector('[role="toolbar"]')).toBeNull();
  });

  it('Close acts on all of them and one Undo brings every one back in place', async () => {
    const { worker, page, order } = await setUp();
    clickWith(rowOf(page.root, 'b.example.com'), { ctrlKey: true });
    clickWith(rowOf(page.root, 'd.example.com'), { ctrlKey: true });
    await page.settle();
    click(byText(page.root, '[role="toolbar"] button', 'Close'));
    await page.settle();
    expect(order()).toEqual(['a', 'c', 'e']);
    expect(await pendingUndo()).toHaveLength(1);
    expect(page.root.querySelector('.toast')?.textContent).toContain('Closed 2 tabs');
    click(byText(page.root, '.toast button', 'Undo'));
    await page.settle();
    expect(order()).toEqual(['a', 'b', 'c', 'd', 'e']);
    expect(await worker.archive()).toEqual([]);
  });

  it('works from the keyboard alone: X, Shift and the arrows, select all, then P, Delete and Escape', async () => {
    const { worker, page, order, spaceId } = await setUp();
    rowOf(page.root, 'b.example.com').focus();
    press(document.activeElement, 'x');
    await page.settle();
    press(document.activeElement, 'ArrowDown', { shiftKey: true });
    await page.settle();
    press(document.activeElement, 'ArrowDown', { shiftKey: true });
    await page.settle();
    expect(selectedRows(page.root)).toEqual(['b', 'c', 'd']);
    expect(focused()).toContain('d.example.com');
    // Alt+Up moves the three together, one place.
    press(document.activeElement, 'ArrowUp', { altKey: true });
    await page.settle();
    expect(order()).toEqual(['b', 'c', 'd', 'a', 'e']);
    expect((await pendingUndo()).at(-1)?.label).toBe('Moved 3 tabs');
    // P pins all three, in order.
    press(rowOf(page.root, 'c.example.com'), 'p');
    await page.settle();
    const pins = (await worker.doc()).items.filter((item) => item.kind === 'pin' && item.spaceId === spaceId).sort((x, y) => x.order - y.order);
    expect(pins.map((item) => item.url)).toEqual([site('b'), site('c'), site('d')]);
    expect(selectedRows(page.root)).toEqual([]);

    // Select every open tab, then let go of the lot with Escape.
    rowOf(page.root, 'a.example.com').focus();
    press(document.activeElement, 'a', { ctrlKey: true });
    await page.settle();
    expect(selectedRows(page.root)).toEqual(['a', 'e']);
    press(document.activeElement, 'Escape');
    await page.settle();
    expect(selectedRows(page.root)).toEqual([]);
    // Ctrl+Space selects as X does; Delete then closes them all.
    press(document.activeElement, ' ', { ctrlKey: true });
    await page.settle();
    press(document.activeElement, 'ArrowDown', { shiftKey: true });
    await page.settle();
    press(document.activeElement, 'Delete');
    await page.settle();
    expect(order()).toEqual(['b', 'c', 'd']);
    expect((await pendingUndo()).at(-1)?.label).toBe('Closed 2 tabs');
  });

  it('the menu of a selected tab acts on the selection: pin, move to a Space, close', async () => {
    const { worker, page, ids } = await setUp();
    const work = await worker.ask('space.create', { name: 'Work' });
    await page.settle();
    clickWith(rowOf(page.root, 'b.example.com'), { ctrlKey: true });
    clickWith(rowOf(page.root, 'c.example.com'), { ctrlKey: true });
    await page.settle();
    rowOf(page.root, 'c.example.com').focus();
    press(document.activeElement, 'm');
    await page.settle();
    expect(menuEntries().map((text) => text.replace(/(P|F|Del|Esc)$/, ''))).toEqual(['Pin 2 tabs', 'Add 2 tabs to Favorites', 'Move 2 tabs to Work', 'Clear the selection', 'Close 2 tabs']);
    click(byText(document, '[role="menuitem"] span', 'Move 2 tabs to Work')?.closest('button'));
    await page.settle();
    const live = await worker.live();
    expect([live.tabs[ids.b!]?.spaceId, live.tabs[ids.c!]?.spaceId, live.tabs[ids.a!]?.spaceId]).toEqual([work.id, work.id, expect.not.stringMatching(work.id)]);
    expect((await pendingUndo()).at(-1)?.label).toBe('Moved 2 tabs to “Work”');
    // An unselected tab's menu is about that tab alone.
    rowOf(page.root, 'a.example.com').focus();
    press(document.activeElement, 'm');
    await page.settle();
    expect(menuEntries().some((text) => text.startsWith('Select'))).toBe(true);
    expect(menuEntries().some((text) => text === 'CloseDel')).toBe(true);
  });

  it('dragging one of the selected tabs drags them all: to a place among the open tabs, above the divider, or onto the favorites', async () => {
    const { worker, windowId } = await setUp();
    const [doc, live] = [await worker.doc(), await worker.live()];
    const model = buildPanel(doc, live as LiveState, windowId, 'groups');
    const tabs = model.rows.filter((row): row is Extract<Row, { type: 'tab' }> => row.type === 'tab');
    const [a, b, c, d, e] = tabs.map((row) => row.tab.id) as [number, number, number, number, number];
    const source = { kind: 'tabs' as const, tabIds: [b, d] };
    expect(dropAction(doc, model, source, { zone: 'row', row: tabs[4] as Row, position: 'before' })).toEqual({ type: 'tabs.reorder', tabIds: [b, d], beforeTabId: e });
    expect(dropAction(doc, model, source, { zone: 'row', row: tabs[0] as Row, position: 'after' })).toEqual({ type: 'tabs.reorder', tabIds: [b, d], beforeTabId: c });
    expect(dropAction(doc, model, source, { zone: 'row', row: tabs[4] as Row, position: 'after' })).toEqual({ type: 'tabs.reorder', tabIds: [b, d], beforeTabId: null });
    // Onto one of themselves means nothing.
    expect(dropAction(doc, model, source, { zone: 'row', row: tabs[1] as Row, position: 'before' })).toBeNull();
    const heading = model.rows.find((row) => row.type === 'section' && row.zone === 'pinned') as Row;
    expect(dropAction(doc, model, source, { zone: 'row', row: heading, position: 'inside' })).toMatchObject({ type: 'tabs.pin', tabIds: [b, d], kind: 'pin', parentId: null, index: 0 });
    expect(dropAction(doc, model, source, { zone: 'favorites', index: 0 })).toEqual({ type: 'tabs.pin', tabIds: [b, d], kind: 'favorite', index: 0 });
    // The keyboard's version of the same drag.
    expect(keyboardMoveMany(model, [b, d], 'down')).toEqual({ type: 'tabs.reorder', tabIds: [b, d], beforeTabId: null });
    expect(keyboardMoveMany(model, [b, d], 'up')).toEqual({ type: 'tabs.reorder', tabIds: [b, d], beforeTabId: a });
    expect(keyboardMoveMany(model, [a, b], 'up')).toMatchObject({ type: 'tabs.pin', tabIds: [a, b], kind: 'pin' });
    expect(keyboardMoveMany(model, [d, e], 'down')).toBeNull();
    expect(selectedInOrder(model, { tabIds: [e, 9999, b], anchor: null })).toEqual([b, e]);
  });

  it('is not there at all while the feature is switched off', async () => {
    const { worker, page } = await setUp();
    await worker.ask('settings.setModule', { id: 'multiSelect', on: false });
    await page.settle();
    expect(page.root.querySelector('[role="tree"]')?.hasAttribute('aria-multiselectable')).toBe(false);
    clickWith(rowOf(page.root, 'b.example.com'), { ctrlKey: true });
    await page.settle();
    expect(page.root.querySelector('[role="toolbar"]')).toBeNull();
    expect(page.root.querySelector('.tree [aria-selected]')).toBeNull();
  });
});

describe('Clear says what it will do (X9.4)', () => {
  it('names the number and waits for a yes when there are more than a handful; Cancel changes nothing', async () => {
    const names = ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h'];
    const { page, order } = await setUp(names);
    const clear = byText(page.root, 'button', 'Clear') as HTMLElement;
    expect(clear.getAttribute('title')).toBe('Archive 7 open tabs in this Space. The tab you are on stays.');
    click(clear);
    await page.settle();
    const dialog = document.querySelector('[role="dialog"]') as HTMLElement;
    expect(dialog.getAttribute('aria-label')).toBe('Clear 7 tabs?');
    expect(dialog.textContent).toContain('7 open tabs in Personal will be closed and kept in the archive');
    expect(dialog.textContent).toContain('Undo reopens every one of them where it was');
    expect(order()).toEqual(names);
    click(byText(dialog, 'button', 'Cancel'));
    await page.settle();
    expect(document.querySelector('[role="dialog"]')).toBeNull();
    expect(order()).toEqual(names);

    click(byText(page.root, 'button', 'Clear'));
    await page.settle();
    click(byText(document, '[role="dialog"] button', 'Archive 7 tabs'));
    await page.settle();
    expect(order()).toEqual(['a']);
    click(byText(page.root, '.toast button', 'Undo'));
    await page.settle();
    expect(order()).toEqual(names);
  });

  it('the shortcut asks the same question in the sidebar', async () => {
    const names = ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h'];
    const { worker, page, order } = await setUp(names);
    worker.fake.pressCommand('sidebar.clear');
    await page.settle();
    expect(document.querySelector('[role="dialog"]')?.getAttribute('aria-label')).toBe('Clear 7 tabs?');
    expect(order()).toEqual(names);
  });
});

describe('folders (X5.3, X5.9, X5.10)', () => {
  async function withFolder() {
    const made = await setUp(['a', 'b']);
    const { worker, spaceId } = made;
    const folder = await worker.ask('item.create', { kind: 'folder', spaceId, title: 'Reading' });
    const pin = (title: string) => worker.ask('item.create', { kind: 'pin', spaceId, parentId: folder.id, title, url: `https://${title.toLowerCase()}.example.org/` });
    const [one, two, three] = [await pin('One'), await pin('Two'), await pin('Three')];
    await made.page.settle();
    return { ...made, folder, one, two, three };
  }

  it('a closed folder still shows the item whose tab is on screen, and only that one', async () => {
    const { worker, page, folder, two, windowId } = await withFolder();
    await worker.ask('item.open', { id: two.id, windowId });
    await worker.ask('item.update', { id: folder.id, patch: { collapsed: true } });
    await page.settle();
    const labels = rowTitles(page.root);
    expect(labels.slice(0, 3)).toEqual(['Pinned, 3 tabs', 'Reading, 3 inside', 'Two, current tab, inside a closed folder']);
    expect(labels.some((label) => label.startsWith('One') || label.startsWith('Three'))).toBe(false);
    const row = rowOf(page.root, 'Two, current tab');
    expect(row.getAttribute('aria-level')).toBe('3');
    expect(row.classList.contains('peeking')).toBe(true);
    // Going to another tab takes it out of sight again.
    worker.fake.userActivates(worker.fake.tabsIn(windowId)[0]!.id);
    await page.settle();
    expect(rowTitles(page.root).slice(0, 3)).toEqual(['Pinned, 3 tabs', 'Reading, 3 inside', expect.stringContaining('Open tabs')]);
  });

  it('the preview lists what is inside, most recently viewed first, and is reached and used from the keyboard', async () => {
    const { worker, page, folder, one, three, windowId } = await withFolder();
    await worker.ask('item.open', { id: three.id, windowId });
    await new Promise((resolve) => setTimeout(resolve, 5));
    await worker.ask('item.open', { id: one.id, windowId });
    worker.fake.userActivates(worker.fake.tabsIn(windowId)[0]!.id);
    await worker.ask('item.update', { id: folder.id, patch: { collapsed: true } });
    await page.settle();
    const [doc, live] = [await worker.doc(), await worker.live()];
    expect(folderPreview(doc, live as LiveState, buildPanel(doc, live as LiveState, windowId, 'groups'), folder.id).map((entry) => entry.title)).toEqual(['One', 'Three', 'Two']);

    rowOf(page.root, 'Reading').focus();
    press(document.activeElement, 'v');
    await page.settle();
    const preview = document.querySelector('.folder-preview') as HTMLElement;
    expect(preview.getAttribute('role')).toBe('menu');
    expect(preview.getAttribute('aria-label')).toBe('Inside Reading');
    const name = (el: Element | null | undefined): string => el?.querySelector('.title')?.textContent ?? '';
    expect([...preview.querySelectorAll('[role="menuitem"]')].map(name)).toEqual(['One', 'Three', 'Two']);
    expect(name(document.activeElement)).toBe('One');
    press(document.activeElement, 'ArrowDown');
    expect(name(document.activeElement)).toBe('Three');
    press(document.activeElement, 'End');
    expect(name(document.activeElement)).toBe('Two');
    // Escape closes it and gives the folder the keyboard back.
    press(document.activeElement, 'Escape');
    await page.settle();
    expect(document.querySelector('.folder-preview')).toBeNull();
    expect(focused()).toContain('Reading');

    // A click on an entry opens it.
    press(document.activeElement, 'v');
    await page.settle();
    click(byText(document, '.folder-preview [role="menuitem"] .title', 'Two')?.closest('button'));
    await page.settle();
    expect(worker.fake.activeTab(windowId)?.url).toBe('https://two.example.org/');
    expect(document.querySelector('.folder-preview')).toBeNull();
  });

  it('resting the pointer on a closed folder opens the preview, unless the setting is off', async () => {
    const { worker, page, folder } = await withFolder();
    await worker.ask('item.update', { id: folder.id, patch: { collapsed: true } });
    await page.settle();
    const rest = async (): Promise<void> => {
      rowOf(page.root, 'Reading').dispatchEvent(new Event('pointerenter', { bubbles: false }));
      await new Promise((resolve) => setTimeout(resolve, 450));
      await page.settle();
    };
    await rest();
    expect(document.querySelector('.folder-preview')).not.toBeNull();
    // The pointer did not ask for the keyboard.
    expect(document.activeElement?.closest('.folder-preview')).toBeNull();
    rowOf(page.root, 'Reading').dispatchEvent(new Event('pointerleave', { bubbles: false }));
    await new Promise((resolve) => setTimeout(resolve, 320));
    await page.settle();
    expect(document.querySelector('.folder-preview')).toBeNull();

    await worker.ask('settings.set', { patch: { folderHoverPreview: false } });
    await page.settle();
    await rest();
    expect(document.querySelector('.folder-preview')).toBeNull();
  });

  it('Delete on a folder keeps its items in its place; the menu offers both ways, each one Undo', async () => {
    const { worker, page, folder } = await withFolder();
    rowOf(page.root, 'Reading').focus();
    press(document.activeElement, 'm');
    await page.settle();
    const entries = menuEntries();
    expect(entries.filter((text) => text.startsWith('Delete folder')).map((text) => text.replace(/Del$/, ''))).toEqual(['Delete folder, keep its items', 'Delete folder and its items']);
    press(document.activeElement, 'Escape');
    await page.settle();

    press(rowOf(page.root, 'Reading'), 'Delete');
    await page.settle();
    expect(rowTitles(page.root).slice(0, 4).map((label) => label.split(',')[0])).toEqual(['Pinned', 'One', 'Two', 'Three']);
    expect((await worker.doc()).items.find((item) => item.id === folder.id)).toBeUndefined();
    click(byText(page.root, '.toast button', 'Undo'));
    await page.settle();
    expect(rowTitles(page.root).slice(0, 5).map((label) => label.split(',')[0])).toEqual(['Pinned', 'Reading', 'One', 'Two', 'Three']);

    rowOf(page.root, 'Reading').focus();
    press(document.activeElement, 'm');
    await page.settle();
    click(byText(document, '[role="menuitem"] span', 'Delete folder and its items')?.closest('button'));
    await page.settle();
    expect((await worker.doc()).items).toEqual([]);
    click(byText(page.root, '.toast button', 'Undo'));
    await page.settle();
    expect((await worker.doc()).items).toHaveLength(4);
  });
});

describe('icons only, and text size (X5.1, X5.2)', () => {
  it('lays the rows out as lines of icons: headings alone, icons filling each line', () => {
    const row = (type: Row['type'], key: string): Row => ({ type, key }) as unknown as Row;
    const rows = [row('section', 'h:pinned'), row('item', 'i:1'), row('item', 'i:2'), row('item', 'i:3'), row('section', 'h:open'), row('empty', 'e:open')];
    expect(compactLines(rows, 2)).toEqual([[0], [1, 2], [3], [4], [5]]);
    expect(compactLines(rows, 10)).toEqual([[0], [1, 2, 3], [4], [5]]);
    expect(compactLines(rows, 0)).toEqual([[0], [1], [2], [3], [4], [5]]);
  });

  it('the command switches to icons only: every tab is a square with its name kept for hover and for assistive technology', async () => {
    const { worker, page, windowId } = await setUp();
    expect(page.root.querySelector('.app')?.classList.contains('compact')).toBe(false);
    await worker.ask('command.run', { id: 'sidebar.toggleCompact', windowId });
    await page.settle();
    expect(page.root.querySelector('.app')?.classList.contains('compact')).toBe(true);
    const tiles = [...page.root.querySelectorAll<HTMLElement>('.tree .row.tile')];
    expect(tiles).toHaveLength(5);
    expect(tiles.every((tile) => tile.parentElement?.classList.contains('line') && tile.style.width === tile.style.height)).toBe(true);
    expect(tiles[1]?.getAttribute('aria-label')).toContain('b.example.com');
    expect(tiles[1]?.getAttribute('title')).toContain(site('b'));
    // The same tree, to assistive technology.
    expect(rowTitles(page.root)).toHaveLength(7);
    // Arrows move along the line; Return still goes to the tab.
    tiles[0]?.focus();
    press(document.activeElement, 'ArrowRight');
    await page.settle();
    press(document.activeElement, 'ArrowRight');
    await page.settle();
    expect(focused()).toContain('c.example.com');
    press(document.activeElement, 'ArrowLeft');
    await page.settle();
    expect(focused()).toContain('b.example.com');
    press(document.activeElement, 'ArrowUp');
    await page.settle();
    expect(focused()).toContain('Open tabs');
    press(document.activeElement, 'ArrowDown');
    await page.settle();
    press(document.activeElement, 'Enter');
    await page.settle();
    expect(worker.fake.activeTab(windowId)?.url).toBe(site('a'));
    await worker.ask('command.run', { id: 'sidebar.toggleCompact', windowId });
    await page.settle();
    expect(page.root.querySelectorAll('.tree .row.tile')).toHaveLength(0);
  });

  it('text size changes the rows, and a value this product does not know reads as medium', async () => {
    const { worker, page } = await setUp();
    const height = (): string => rowOf(page.root, 'a.example.com').style.height;
    expect(page.root.querySelector('.app')?.classList.contains('text-medium')).toBe(true);
    expect(height()).toBe('32px');
    await worker.ask('settings.set', { patch: { sidebarTextSize: 'larger' } });
    await page.settle();
    expect(page.root.querySelector('.app')?.classList.contains('text-larger')).toBe(true);
    expect(height()).toBe('42px');
    expect(textSizeOf({ sidebarTextSize: 14 } as never)).toBe('medium');
    expect(textSizeOf({})).toBe('medium');
  });
});

describe('the Space drawer (X5.5)', () => {
  it('opens from the Space’s name: switch with Return, reorder with Alt and the arrows, add a Space', async () => {
    const { worker, page, windowId } = await setUp(['a']);
    await worker.ask('space.create', { name: 'Work' });
    await worker.ask('space.create', { name: 'Play' });
    await page.settle();
    const names = async (): Promise<string[]> => (await worker.doc()).spaces.slice().sort((x, y) => x.order - y.order).map((space) => space.name);
    click(byLabel(page.root, 'Personal. Show all Spaces'));
    await page.settle();
    const drawer = document.querySelector('[role="dialog"]') as HTMLElement;
    expect(drawer.getAttribute('aria-label')).toBe('Spaces');
    const options = (): HTMLElement[] => [...document.querySelectorAll<HTMLElement>('[role="dialog"] [role="option"]')];
    expect(options().map((el) => [el.getAttribute('aria-label'), el.getAttribute('aria-selected')])).toEqual([
      ['Personal, 1 open tab, current Space', 'true'],
      ['Work, 0 open tabs', 'false'],
      ['Play, 0 open tabs', 'false'],
    ]);
    // Focus starts on the Space on show.
    expect(document.activeElement?.getAttribute('aria-label')).toContain('Personal');
    press(document.activeElement, 'ArrowDown', { altKey: true });
    await page.settle();
    expect(await names()).toEqual(['Work', 'Personal', 'Play']);
    await new Promise((resolve) => setTimeout(resolve, 30));
    press(options()[2] as HTMLElement, 'Enter');
    await page.settle();
    expect(document.querySelector('[role="dialog"]')).toBeNull();
    const [doc, live] = [await worker.doc(), await worker.live()];
    expect(doc.spaces.find((space) => space.id === live.windows[windowId]?.activeSpaceId)?.name).toBe('Play');

    click(byLabel(page.root, 'Play. Show all Spaces'));
    await page.settle();
    click(byText(document, '[role="dialog"] button', 'New Space…'));
    await page.settle();
    expect(document.querySelector('[role="dialog"]')?.getAttribute('aria-label')).toMatch(/New Space/);
  });
});

describe('the getting-started guide (X9.7)', () => {
  it('shows four steps, ticks them as the user does each, and closes for good until asked back', async () => {
    const { worker, page, ids } = await setUp(['a', 'b']);
    const guide = (): HTMLElement | null => page.root.querySelector('.guide');
    const steps = (): [string, boolean][] => [...(guide()?.querySelectorAll('.guide-step') ?? [])].map((el) => [el.querySelector('.guide-title')?.textContent ?? '', el.classList.contains('done')]);
    expect(guide()?.getAttribute('aria-label')).toBe('Getting started');
    expect(steps()).toEqual([
      ['Make a Space', false],
      ['Pin a tab', false],
      ['Open the command bar', false],
      ['Import from Arc', false],
    ]);
    await worker.ask('tab.pin', { tabId: ids.b! });
    await page.settle();
    expect(steps()[1]).toEqual(['Pin a tab', true]);
    expect(guide()?.querySelector('.guide-progress')?.textContent).toBe('1/4');
    // Each step's button does the thing.
    click(byText(guide() as HTMLElement, 'button', 'New Space'));
    await page.settle();
    expect(document.querySelector('[role="dialog"]')?.getAttribute('aria-label')).toMatch(/New Space/);
    press(document.activeElement, 'Escape');
    await page.settle();
    click(byText(guide() as HTMLElement, 'button', 'Open it'));
    await page.settle();
    expect(steps()[2]).toEqual(['Open the command bar', true]);

    click(byLabel(page.root, 'Close the guide'));
    await page.settle();
    expect(guide()).toBeNull();
    // Back from settings.
    click(byLabel(page.root, 'Settings'));
    await page.settle();
    click(byText(page.root, 'button', 'Show the guide again'));
    await page.settle();
    expect(guide()).not.toBeNull();
    // A step whose feature is off is not asked for; the whole feature off, no guide.
    await worker.ask('settings.setModule', { id: 'arcImport', on: false });
    await page.settle();
    expect(steps().map(([title]) => title)).toEqual(['Make a Space', 'Pin a tab', 'Open the command bar']);
    await worker.ask('settings.setModule', { id: 'guide', on: false });
    await page.settle();
    expect(guide()).toBeNull();
  });
});

describe('settings for the additions', () => {
  async function inSettings(names?: string[]) {
    const made = await setUp(names);
    click(byLabel(made.page.root, 'Settings'));
    await made.page.settle();
    return made;
  }

  it('says what the browser decides instead of Lifeboat: the panel’s side and its width', async () => {
    const { page } = await inSettings();
    const text = page.root.querySelector('#sidebar-browser-decides')?.textContent ?? '';
    expect(text).toContain('decides where the sidebar sits and how wide it is');
    expect(text).toContain('Side panel position');
    expect(text).toContain('cannot float');
  });

  it('says so beside Spaces when the browser was seen to make no tab group of a single tab (Vivaldi 8.3, Opera 141), and only then', async () => {
    const { worker, page } = await inSettings();
    expect(page.root.querySelector('#spaces-browser-groups')).toBeNull();
    await (await import('../../src/background/state')).updateLive((state) => {
      state.noSingleTabGroups = true;
    });
    await worker.settle();
    await page.settle();
    expect(page.root.querySelector('#spaces-browser-groups')?.textContent).toContain('makes no tab group of a single tab');
  });

  it('icons only, text size, the folder preview, wrap-around and typing mistakes are each a control that saves', async () => {
    const { worker, page } = await inSettings();
    click(byLabel(page.root, 'Icons only'));
    click(byLabel(page.root, 'Preview a closed folder'));
    click(byLabel(page.root, 'Wrap around at the ends'));
    click(byLabel(page.root, 'Forgive small typing mistakes'));
    const size = byLabel(page.root, 'Text size') as HTMLSelectElement;
    size.value = 'large';
    size.dispatchEvent(new Event('change', { bubbles: true }));
    await page.settle();
    expect((await worker.doc()).settings).toMatchObject({ compactSidebar: true, folderHoverPreview: false, spaceWrapAround: false, commandBarTypos: false, sidebarTextSize: 'large' });
  });

  it('bookmarks and history are off until turned on, ask the browser at that moment, and give the access back when turned off', async () => {
    const { worker, page } = await inSettings();
    const bookmarks = (): HTMLElement => byLabel(page.root, 'Search the browser’s bookmarks') as HTMLElement;
    expect(bookmarks().getAttribute('aria-checked')).toBe('false');
    expect(worker.fake.permissionRequests).toEqual([]);
    click(bookmarks());
    await page.settle();
    expect(worker.fake.permissionRequests).toEqual([{ permissions: ['bookmarks'] }]);
    expect(worker.fake.granted.has('bookmarks')).toBe(true);
    expect((await worker.doc()).settings.bookmarksInCommandBar).toBe(true);
    expect(bookmarks().getAttribute('aria-checked')).toBe('true');
    expect((await worker.doc()).settings.historyInCommandBar ?? false).toBe(false);
    click(bookmarks());
    await page.settle();
    expect((await worker.doc()).settings.bookmarksInCommandBar).toBe(false);
    expect(worker.fake.granted.has('bookmarks')).toBe(false);

    // The browser says no: the setting stays off, and the user is told why.
    worker.fake.refusePermissions = true;
    click(byLabel(page.root, 'Search the browser’s history'));
    await page.settle();
    expect((await worker.doc()).settings.historyInCommandBar ?? false).toBe(false);
    expect(page.root.querySelector('.toast')?.textContent).toContain('did not give Lifeboat access to your history');
  });

  it('hand-off tabs are off by default; turning them on shows the built-in pattern and takes the user’s own, cleaned', async () => {
    const { worker, page } = await inSettings();
    const toggle = byLabel(page.root, 'Close leftover hand-off tabs') as HTMLElement;
    expect(toggle.getAttribute('aria-checked')).toBe('false');
    expect(page.root.querySelector('#handoff-patterns')).toBeNull();
    click(toggle);
    await page.settle();
    const field = page.root.querySelector('#handoff-patterns') as HTMLTextAreaElement;
    expect(field.closest('.setting')?.textContent).toContain('Zoom join links (zoom.us/j/<digits>)');
    field.value = 'https://Meet.example.net/launch/*\nnot a pattern\n';
    field.dispatchEvent(new Event('change', { bubbles: true }));
    await page.settle();
    expect((await worker.doc()).settings).toMatchObject({ closeHandoffTabs: true, handoffPatterns: ['meet.example.net/launch/*'] });
    expect(field.value).toBe('meet.example.net/launch/*');
    expect(page.root.querySelector('.toast')?.textContent).toContain('1 line was not a pattern');
  });

  it('auto-archive and routing say what is true here: the clock runs while the browser is closed, and nothing uses the fallback', async () => {
    const { page } = await inSettings();
    const row = (title: string): string => byText(page.root, '.setting-title', title)?.closest('.setting')?.textContent ?? '';
    expect(row('Auto-archive')).toContain('Time spent with the browser closed still counts');
    expect(row('Link routing')).toContain('a tab no rule matches stays in the Space it opened in');
    expect(byText(page.root, 'h2', 'Archive')?.closest('section')?.textContent).toContain('A tab that is playing sound is never archived');
  });

  it('a regex rule that uses \\w, \\d or \\b is shown with the portability warning, and still saved', async () => {
    const { worker, page } = await inSettings();
    const warning = '\\w, \\d and \\b match only ASCII letters and digits in the browser extension but letters and digits of every language on Mac and Windows. Use [A-Za-z0-9_] or [0-9] for a rule that works the same everywhere.';
    await worker.ask('rule.create', { matchType: 'regex', matchValue: '[\\w-]+\\.example', destinationKind: 'miniWindow', destinationValue: null });
    await worker.ask('rule.create', { matchType: 'regex', matchValue: '[A-Za-z0-9_-]+\\.example', destinationKind: 'miniWindow', destinationValue: null });
    await page.settle();
    const rules = [...page.root.querySelectorAll('ol.rules > li')];
    expect(rules).toHaveLength(2);
    expect(rules[0]?.textContent).toContain(warning);
    expect(rules[1]?.textContent).not.toContain(warning);
    expect((await worker.doc()).rules.map((rule) => rule.matchValue)).toEqual(['[\\w-]+\\.example', '[A-Za-z0-9_-]+\\.example']);
  });

  it('the recent-tab picker section is exact about what the browser’s shortcuts allow', async () => {
    const { page } = await inSettings();
    const text = byText(page.root, 'h2', 'Recent-tab picker')?.closest('section')?.textContent ?? '';
    expect(text).toContain('never when its keys are let go');
    expect(text).toContain('only four shortcuts');
    expect(text).toContain('Ctrl+Tab');
    expect(text).toContain('If you let go before the picker has appeared');
  });

  it('the log can be read and cleared, and holds no address or title', async () => {
    const { worker, page } = await inSettings(['bank', 'mail']);
    await worker.ask('settings.setModule', { id: 'peek', on: false });
    await page.settle();
    const section = (): HTMLElement => byText(page.root, 'h2', 'Diagnostics log')?.closest('section') as HTMLElement;
    click([...section().querySelectorAll('button')].find((button) => button.textContent?.startsWith('Show the log')));
    await page.settle();
    const lines = [...section().querySelectorAll('.log-line')].map((line) => line.querySelector('span')?.textContent ?? '');
    expect(lines).toEqual(expect.arrayContaining(['A feature was switched off: peek', 'Lifeboat was installed']));
    expect(section().querySelector('.log')?.textContent).not.toMatch(/example\.com|https?:|bank|mail/);
    click(byText(section(), 'button', 'Clear'));
    await page.settle();
    expect([...section().querySelectorAll('.log-line')].map((line) => line.querySelector('span')?.textContent)).toEqual(['The log was cleared']);
  });
});

describe('“Open in another browser” (X3)', () => {
  const menuItems = (): HTMLElement[] => [...document.querySelectorAll<HTMLElement>('[role="menu"] [role="menuitem"]')];

  it('is offered only while the app is connected; then it lists each other browser and profile and hands the page to the app', async () => {
    const { worker, page, ids } = await setUp(['a', 'b']);
    const update = vi.spyOn(worker.fake.chrome.tabs, 'update');
    const open = async (): Promise<HTMLElement[]> => {
      rowOf(page.root, 'b.example.com').focus();
      press(document.activeElement, 'm');
      await page.settle();
      return menuItems();
    };
    expect((await open()).some((el) => el.textContent?.includes('another browser'))).toBe(false);
    press(document.activeElement, 'Escape');
    await page.settle();

    await worker.edit((doc) => {
      doc.settings.connectedBrowsers = ['chrome', 'brave', 'edge'];
      doc.spaces[0]!.homeBrowser = 'brave';
      doc.spaces[0]!.profile = 'Profile 2';
      doc.spaces[0]!.profileName = 'Work';
    });
    await worker.fake.chrome.storage.local.set({ [KEYS.pairing]: { enabled: true, status: 'paired' } });
    await page.settle();
    const entry = (await open()).find((el) => el.textContent?.includes('Open in another browser')) as HTMLElement;
    expect(entry.getAttribute('aria-disabled')).toBeNull();
    expect(entry.getAttribute('aria-haspopup')).toBe('menu');
    click(entry);
    await page.settle();
    // One entry per browser and per profile; this browser only through its profiles.
    expect(menuItems().map((el) => el.querySelector('span')?.textContent)).toEqual(['Back', 'Brave', 'Brave, profile Work', 'Microsoft Edge']);
    expect(document.querySelector('[role="menu"]')?.getAttribute('aria-label')).toBe('Open in another browser');
    // Back, and in again from the keyboard.
    press(document.activeElement, 'ArrowLeft');
    await page.settle();
    expect(menuItems().some((el) => el.textContent?.includes('Open in another browser'))).toBe(true);
    press(document.activeElement, 'Escape');
    await page.settle();

    await open();
    click(menuItems().find((el) => el.textContent?.includes('Open in another browser')));
    await page.settle();
    click(menuItems().find((el) => el.textContent === 'Brave, profile Work'));
    await page.settle();
    const sent = update.mock.calls.at(-1)!;
    expect(sent[1]).toEqual({ url: `lifeboat://open?url=${encodeURIComponent('https://b.example.com/')}&browser=brave&profile=Profile%202` });
    expect(worker.fake.tabs.has(ids['b'] as number)).toBe(true);

    await worker.ask('settings.setModule', { id: 'openInBrowser', on: false });
    await page.settle();
    expect((await open()).some((el) => el.textContent?.includes('another browser'))).toBe(false);
  });

  it('is offered for pinned tabs, favorites and archived pages too, never for a folder', async () => {
    const { worker, page, spaceId } = await setUp(['a']);
    await worker.fake.chrome.storage.local.set({ [KEYS.pairing]: { enabled: true, status: 'paired' } });
    await worker.ask('item.create', { kind: 'pin', spaceId, title: 'Notes', url: 'https://notes.example.com/' });
    await worker.ask('item.create', { kind: 'folder', spaceId, title: 'Stuff', url: null } as never);
    await worker.ask('item.create', { kind: 'favorite', spaceId: null, title: 'Mail', url: 'https://mail.example.com/' });
    await page.settle();
    const menuOf = async (row: HTMLElement): Promise<string[]> => {
      row.focus();
      press(document.activeElement, 'm');
      await page.settle();
      const labels = menuItems().map((el) => el.textContent ?? '');
      press(document.activeElement, 'Escape');
      await page.settle();
      return labels;
    };
    expect((await menuOf(rowOf(page.root, 'Notes'))).some((label) => label.includes('Open in another browser'))).toBe(true);
    expect((await menuOf(rowOf(page.root, 'Stuff'))).some((label) => label.includes('Open in another browser'))).toBe(false);

    const favorite = page.root.querySelector<HTMLElement>('[aria-label^="Mail"]') ?? byText(page.root, '*', 'Mail');
    favorite?.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true, clientX: 10, clientY: 10 }));
    await page.settle();
    expect(menuItems().some((el) => el.textContent?.includes('Open in another browser'))).toBe(true);
    press(document.activeElement, 'Escape');
    await page.settle();

    const { addArchiveEntries } = await import('../../src/storage/archive-db');
    await addArchiveEntries([{ id: 'aaaaaaaa-0000-4000-8000-0000000000e1', title: 'Old page', url: 'https://old.example.com/', spaceId: null, spaceName: null, browser: 'chrome', closedAt: '2026-11-30T09:00:00Z', reason: 'manual' }]);
    click(byLabel(page.root, 'More'));
    await page.settle();
    click(menuItems().find((el) => el.textContent?.includes('Archive')));
    await new Promise((resolve) => setTimeout(resolve, 50));
    await page.settle();
    click(byLabel(page.root, 'Open in another browser: Old page'));
    await page.settle();
    expect(menuItems().length).toBeGreaterThan(1);
    expect(document.querySelector('[role="menu"]')?.getAttribute('aria-label')).toBe('Open in another browser: Old page');
  });
});
