/** The sidebar's rules (F4), tested without rendering anything. */
import { describe, expect, it } from 'vitest';
import { createItem, moveItem } from '../../src/core/document';
import type { ItemRow, Row, TabRow } from '../../src/ui/sidepanel/model';
import { buildPanel, dropAction, EMPTY_OPEN, EMPTY_PINNED, folderChoices, keyboardMove, neighbourKey } from '../../src/ui/sidepanel/model';
import { visibleRange } from '../../src/ui/sidepanel/virtual';
import { addTab, NOW, scene, WINDOW } from './fixtures';

const titles = (rows: Row[]): string[] => rows.map((row) => (row.type === 'section' ? `[${row.label} ${row.count}]` : row.type === 'empty' ? '(empty)' : `${'  '.repeat(row.level - 2)}${row.title}`));
const itemRow = (rows: Row[], title: string): ItemRow => rows.find((row): row is ItemRow => row.type === 'item' && row.title === title) as ItemRow;
const tabRow = (rows: Row[], title: string): TabRow => rows.find((row): row is TabRow => row.type === 'tab' && row.title === title) as TabRow;

describe('what the sidebar lists', () => {
  it('shows favorites, then the Space’s pinned tree, the divider, and its open tabs', () => {
    const { doc, live } = scene();
    const model = buildPanel(doc, live, WINDOW, 'groups');
    expect(model.space?.name).toBe('Work');
    expect(model.spaces.map((space) => space.name)).toEqual(['Work', 'Home']);
    expect(model.favorites.map((cell) => [cell.title, cell.tab !== null])).toEqual([
      ['Chat', true],
      ['Calendar', false],
    ]);
    expect(titles(model.rows)).toEqual(['[Pinned 4]', 'Mail', 'Planning', '  Roadmap', '  Q3', '    Goals', 'Tracker', '[Open tabs 2]', 'Today’s news', 'boats - Search']);
    expect(model.openCount).toBe(2);
  });

  it('lists a pinned item once, as its item, never again among the open tabs (an item never has two rows)', () => {
    const { doc, live } = scene();
    const model = buildPanel(doc, live, WINDOW, 'groups');
    const mail = itemRow(model.rows, 'Mail');
    expect(mail.tab?.title).toBe('Inbox (3)');
    expect(model.rows.filter((row) => row.type === 'tab').some((row) => row.type === 'tab' && row.tab.id === mail.tab?.id)).toBe(false);
    expect(itemRow(model.rows, 'Tracker').tab).toBeNull();
  });

  it('gives each row its place in the tree for assistive technology', () => {
    const { doc, live } = scene();
    const { rows } = buildPanel(doc, live, WINDOW, 'groups');
    expect(rows[0]).toMatchObject({ type: 'section', level: 1, posInSet: 1, setSize: 2 });
    expect(itemRow(rows, 'Mail')).toMatchObject({ level: 2, posInSet: 1, setSize: 3 });
    expect(itemRow(rows, 'Roadmap')).toMatchObject({ level: 3, posInSet: 1, setSize: 2 });
    expect(itemRow(rows, 'Goals')).toMatchObject({ level: 4, posInSet: 1, setSize: 1 });
    expect(itemRow(rows, 'Planning')).toMatchObject({ expanded: true, childCount: 2 });
    expect(tabRow(rows, 'boats - Search')).toMatchObject({ level: 2, posInSet: 2, setSize: 2 });
  });

  it('hides what is inside a collapsed folder', () => {
    const { doc, live, items } = scene();
    (items.Planning as { collapsed?: boolean }).collapsed = true;
    const { rows } = buildPanel(doc, live, WINDOW, 'groups');
    // The heading still counts every pinned tab, the two inside the closed folder included.
    expect(titles(rows).slice(0, 4)).toEqual(['[Pinned 4]', 'Mail', 'Planning', 'Tracker']);
    expect(itemRow(rows, 'Planning').expanded).toBe(false);
  });

  it('marks the tab on screen, and a pinned tab that has wandered from its address', () => {
    const { doc, live, tab } = scene();
    const mailTab = tab('https://mail.example.com/inbox');
    (live.windows[WINDOW] as { mru: number[] }).mru = [mailTab.id];
    let model = buildPanel(doc, live, WINDOW, 'groups');
    expect(itemRow(model.rows, 'Mail')).toMatchObject({ active: true, away: false });
    mailTab.url = 'https://mail.example.com/settings';
    model = buildPanel(doc, live, WINDOW, 'groups');
    expect(itemRow(model.rows, 'Mail').away).toBe(true);
    // The same address written differently is not "away".
    mailTab.url = 'https://www.mail.example.com/inbox/#top';
    expect(itemRow(buildPanel(doc, live, WINDOW, 'groups').rows, 'Mail').away).toBe(false);
  });

  it('shows another Space’s tabs when that Space is active, with helpful words where a zone is empty', () => {
    const { doc, live, home } = scene();
    (live.windows[WINDOW] as { activeSpaceId: string }).activeSpaceId = home.id;
    let model = buildPanel(doc, live, WINDOW, 'groups');
    expect(titles(model.rows)).toEqual(['[Pinned 1]', 'Recipes', '[Open tabs 1]', 'Weather']);
    doc.items = doc.items.filter((item) => item.title !== 'Recipes');
    live.tabs = {};
    model = buildPanel(doc, live, WINDOW, 'groups');
    expect(model.rows.filter((row) => row.type === 'empty').map((row) => row.type === 'empty' && row.text)).toEqual([EMPTY_PINNED, EMPTY_OPEN]);
  });

  it('shows a tab pinned in the browser’s own strip in every Space, and never a tab that is being closed', () => {
    const { doc, live, home } = scene();
    addTab(live, { url: 'https://music.example.com/', title: 'Music', spaceId: null });
    addTab(live, { url: 'https://closing.example.com/', title: 'Going', spaceId: home.id, closing: 'entry' });
    expect(titles(buildPanel(doc, live, WINDOW, 'groups').rows)).toContain('Music');
    (live.windows[WINDOW] as { activeSpaceId: string }).activeSpaceId = home.id;
    const rows = titles(buildPanel(doc, live, WINDOW, 'groups').rows);
    expect(rows).toContain('Music');
    expect(rows).not.toContain('Going');
  });

  it('in the window-per-Space layout lists the Space’s tabs whichever window they are in', () => {
    const { doc, live, work } = scene();
    live.windows[2] = { id: 2, kind: 'normal', activeSpaceId: work.id, mru: [] };
    addTab(live, { url: 'https://far.example.com/', title: 'Far away', spaceId: work.id, windowId: 2 });
    expect(titles(buildPanel(doc, live, WINDOW, 'groups').rows)).not.toContain('Far away');
    expect(titles(buildPanel(doc, live, WINDOW, 'windows').rows)).toContain('Far away');
  });
});

describe('drag and drop', () => {
  it('dropping an open tab on the pinned zone pins it there; on Favorites makes it a favorite', () => {
    const { doc, live, work, items, tab } = scene();
    const model = buildPanel(doc, live, WINDOW, 'groups');
    const news = tab('https://news.example.com/today');
    expect(dropAction(doc, model, { kind: 'tab', tabId: news.id }, { zone: 'row', row: itemRow(model.rows, 'Tracker'), position: 'before' })).toEqual({ type: 'tab.pin', tabId: news.id, kind: 'pin', spaceId: work.id, parentId: null, index: 2 });
    expect(dropAction(doc, model, { kind: 'tab', tabId: news.id }, { zone: 'row', row: itemRow(model.rows, 'Planning'), position: 'inside' })).toMatchObject({ type: 'tab.pin', parentId: items.Planning?.id });
    expect(dropAction(doc, model, { kind: 'tab', tabId: news.id }, { zone: 'favorites', index: 1 })).toEqual({ type: 'tab.pin', tabId: news.id, kind: 'favorite', index: 1 });
  });

  it('dropping a pinned item among the open tabs unpins it', () => {
    const { doc, live, items } = scene();
    const model = buildPanel(doc, live, WINDOW, 'groups');
    expect(dropAction(doc, model, { kind: 'item', id: items.Mail?.id ?? '' }, { zone: 'row', row: tabRow(model.rows, 'Today’s news'), position: 'after' })).toEqual({ type: 'item.unpin', id: items.Mail?.id });
  });

  it('reorders pinned items and files them into folders', () => {
    const { doc, live, items, work } = scene();
    const model = buildPanel(doc, live, WINDOW, 'groups');
    const tracker = { kind: 'item' as const, id: items.Tracker?.id ?? '' };
    expect(dropAction(doc, model, tracker, { zone: 'row', row: itemRow(model.rows, 'Mail'), position: 'before' })).toEqual({ type: 'item.move', id: tracker.id, target: { spaceId: work.id, parentId: null, index: 0 } });
    expect(dropAction(doc, model, tracker, { zone: 'row', row: itemRow(model.rows, 'Q3'), position: 'inside' })).toEqual({ type: 'item.move', id: tracker.id, target: { spaceId: work.id, parentId: items.Q3?.id } });
    expect(dropAction(doc, model, tracker, { zone: 'row', row: itemRow(model.rows, 'Roadmap'), position: 'after' })).toEqual({ type: 'item.move', id: tracker.id, target: { spaceId: work.id, parentId: items.Planning?.id, index: 1 } });
  });

  it('refuses a folder dropped into itself or deeper than three levels', () => {
    const { doc, live, items, work } = scene();
    const deep = createItem(doc, { kind: 'folder', spaceId: work.id, parentId: items.Q3?.id ?? null, title: 'Budget' }, NOW);
    const model = buildPanel(doc, live, WINDOW, 'groups');
    const planning = { kind: 'item' as const, id: items.Planning?.id ?? '' };
    expect(dropAction(doc, model, planning, { zone: 'row', row: itemRow(model.rows, 'Q3'), position: 'inside' })).toBeNull();
    expect(dropAction(doc, model, planning, { zone: 'row', row: itemRow(model.rows, 'Planning'), position: 'inside' })).toBeNull();
    // A folder that already holds a folder cannot go a level down where the limit would be passed.
    const other = createItem(doc, { kind: 'folder', spaceId: work.id, title: 'Other' }, NOW);
    const again = buildPanel(doc, live, WINDOW, 'groups');
    expect(dropAction(doc, again, { kind: 'item', id: other.id }, { zone: 'row', row: itemRow(again.rows, 'Budget'), position: 'inside' })).toBeNull();
    expect(deep.parentId).toBe(items.Q3?.id);
  });

  it('reorders open tabs', () => {
    const { doc, live, tab } = scene();
    const model = buildPanel(doc, live, WINDOW, 'groups');
    const search = tab('https://search.example.com/?q=boats');
    const news = tab('https://news.example.com/today');
    expect(dropAction(doc, model, { kind: 'tab', tabId: search.id }, { zone: 'row', row: tabRow(model.rows, 'Today’s news'), position: 'before' })).toEqual({ type: 'tab.reorder', tabId: search.id, beforeTabId: news.id });
    expect(dropAction(doc, model, { kind: 'tab', tabId: news.id }, { zone: 'row', row: tabRow(model.rows, 'boats - Search'), position: 'after' })).toEqual({ type: 'tab.reorder', tabId: news.id, beforeTabId: null });
  });
});

describe('the keyboard equivalent of every drag', () => {
  it('moves a pinned item up and down among its neighbours', () => {
    const { doc, live, items } = scene();
    const model = buildPanel(doc, live, WINDOW, 'groups');
    expect(keyboardMove(doc, model, itemRow(model.rows, 'Tracker'), 'up')).toEqual({ type: 'item.move', id: items.Tracker?.id, target: { parentId: null, index: 1 } });
    expect(keyboardMove(doc, model, itemRow(model.rows, 'Mail'), 'down')).toEqual({ type: 'item.move', id: items.Mail?.id, target: { parentId: null, index: 1 } });
    expect(keyboardMove(doc, model, itemRow(model.rows, 'Mail'), 'up')).toBeNull();
  });

  it('carries a tab across the divider: up pins the first open tab, down unpins the last pinned tab', () => {
    const { doc, live, items, work, tab } = scene();
    const model = buildPanel(doc, live, WINDOW, 'groups');
    expect(keyboardMove(doc, model, tabRow(model.rows, 'Today’s news'), 'up')).toEqual({ type: 'tab.pin', tabId: tab('https://news.example.com/today').id, kind: 'pin', spaceId: work.id, parentId: null });
    expect(keyboardMove(doc, model, itemRow(model.rows, 'Tracker'), 'down')).toEqual({ type: 'item.unpin', id: items.Tracker?.id });
    expect(keyboardMove(doc, model, tabRow(model.rows, 'boats - Search'), 'down')).toBeNull();
    expect(keyboardMove(doc, model, tabRow(model.rows, 'boats - Search'), 'up')).toEqual({ type: 'tab.reorder', tabId: tab('https://search.example.com/?q=boats').id, beforeTabId: tab('https://news.example.com/today').id });
  });

  it('files an item into the folder above it, and takes it out again to sit after the folder', () => {
    const { doc, live, items } = scene();
    let model = buildPanel(doc, live, WINDOW, 'groups');
    expect(keyboardMove(doc, model, itemRow(model.rows, 'Tracker'), 'in')).toEqual({ type: 'item.move', id: items.Tracker?.id, target: { parentId: items.Planning?.id } });
    expect(keyboardMove(doc, model, itemRow(model.rows, 'Mail'), 'in')).toBeNull();
    expect(keyboardMove(doc, model, itemRow(model.rows, 'Goals'), 'out')).toEqual({ type: 'item.move', id: items.Goals?.id, target: { parentId: items.Planning?.id, index: 2 } });
    expect(keyboardMove(doc, model, itemRow(model.rows, 'Mail'), 'out')).toBeNull();
    // The move it describes is one the document accepts.
    moveItem(doc, items.Goals?.id ?? '', { parentId: items.Planning?.id ?? null, index: 2 }, NOW);
    model = buildPanel(doc, live, WINDOW, 'groups');
    expect(titles(model.rows).slice(2, 6)).toEqual(['Planning', '  Roadmap', '  Q3', '  Goals']);
  });

  it('offers only folders an item can go into', () => {
    const { doc, items, work } = scene();
    expect(folderChoices(doc, work, items.Tracker ?? null).map((choice) => choice.label)).toEqual(['Planning', 'Planning › Q3']);
    // Not the folder it is already in.
    expect(folderChoices(doc, work, items.Roadmap ?? null).map((choice) => choice.label)).toEqual(['Planning › Q3']);
    // A folder cannot go into itself or below itself.
    expect(folderChoices(doc, work, items.Planning ?? null)).toEqual([]);
  });

  it('keeps focus beside a row that goes away', () => {
    const { doc, live } = scene();
    const { rows } = buildPanel(doc, live, WINDOW, 'groups');
    expect(neighbourKey(rows, rows[1]?.key ?? '')).toBe(rows[2]?.key);
    expect(neighbourKey(rows, rows[rows.length - 1]?.key ?? '')).toBe(rows[rows.length - 2]?.key);
    expect(neighbourKey(rows, 'gone')).toBe(rows[0]?.key);
  });
});

describe('windowing the list', () => {
  it('keeps a screenful of rows in the page, however many there are', () => {
    expect(visibleRange(0, 640, 32, 500, 8)).toEqual({ start: 0, end: 29 });
    expect(visibleRange(3200, 640, 32, 500, 8)).toEqual({ start: 92, end: 129 });
    const last = visibleRange(500 * 32, 640, 32, 500, 8);
    expect(last.end).toBe(500);
    expect(last.end - last.start).toBeLessThanOrEqual(8);
  });

  it('copes with a short list, no measured height yet, and a scroll position past the end', () => {
    expect(visibleRange(0, 640, 32, 3, 8)).toEqual({ start: 0, end: 3 });
    // Before the list has been measured it assumes a tall panel, never zero rows.
    expect(visibleRange(0, 0, 32, 500, 8).end).toBeGreaterThan(20);
    expect(visibleRange(-50, 640, 32, 500, 8).start).toBe(0);
    expect(visibleRange(99_999, 640, 32, 10, 8)).toEqual({ start: 2, end: 10 });
  });
});
