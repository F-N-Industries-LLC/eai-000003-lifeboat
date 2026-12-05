/**
 * What the sidebar shows, worked out from the document and the live state.
 * Pure functions with no browser or DOM in them, so every rule of the
 * sidebar (zones, nesting, what a drag or its keyboard equivalent does) is
 * tested without rendering anything.
 */
import { childrenOf, favorites as favoritesOf, findItem, findSpace, levelOf, spacesInOrder } from '../../core/document';
import type { MoveTarget } from '../../core/document';
import type { Id, Item, LifeboatDocument, Space } from '../../core/model';
import { displayTitle, MAX_FAVORITES, MAX_FOLDER_DEPTH } from '../../core/model';
import { normalizeUrl } from '../../core/url';
import type { LiveState, LiveTab } from '../../background/state';
import { activeSpaceOf } from '../../background/state';
import type { SpaceLayout } from '../../platform/capabilities';

export type Zone = 'pinned' | 'open';

interface RowBase {
  /** Stable across renders: `h:pinned`, `i:<item id>`, `t:<tab id>`, `e:open`… */
  key: string;
  /** 1 for the two zone headings, 2 and deeper for what is inside them. */
  level: number;
  posInSet: number;
  setSize: number;
}

export interface SectionRow extends RowBase {
  type: 'section';
  zone: Zone;
  label: string;
  count: number;
}

export interface ItemRow extends RowBase {
  type: 'item';
  zone: 'pinned';
  item: Item;
  title: string;
  /** The item's one tab, when it is open. */
  tab: LiveTab | null;
  /** The tab has moved away from the address the item remembers. */
  away: boolean;
  active: boolean;
  /** For a split pair that is open: the tab showing its second page. The row then has two halves. */
  partner?: LiveTab;
  /** For a folder: whether its contents are showing. */
  expanded?: boolean;
  /** How many items are inside, for a folder. */
  childCount?: number;
}

export interface TabRow extends RowBase {
  type: 'tab';
  zone: 'open';
  tab: LiveTab;
  title: string;
  active: boolean;
  /** The tab sharing the browser's Split View with this one. The two are one row with two halves (E3 requirement 2). */
  partner?: LiveTab;
}

export interface PanelOptions {
  /** Show the two tabs of a Split View as one row. Off while the Split View module is off or the browser has none. */
  splitRows?: boolean;
}

export function tabTitle(tab: LiveTab): string {
  return tab.title || tab.url || 'New tab';
}

export interface EmptyRow extends RowBase {
  type: 'empty';
  zone: Zone;
  text: string;
}

export type Row = SectionRow | ItemRow | TabRow | EmptyRow;

export interface FavoriteCell {
  item: Item;
  title: string;
  tab: LiveTab | null;
  away: boolean;
  active: boolean;
}

export interface PanelModel {
  space: Space | null;
  spaces: Space[];
  favorites: FavoriteCell[];
  rows: Row[];
  /** The tab on screen in this window. */
  activeTabId: number | null;
  openCount: number;
}

export const EMPTY_PINNED = 'Pin the tabs you come back to every day. Drag a tab up here, or press P on it.';
export const EMPTY_OPEN = 'No open tabs in this Space. Press + to open one.';

function tabOf(live: LiveState, item: Item): LiveTab | null {
  return Object.values(live.tabs).find((tab) => tab.itemId === item.id && (tab.half ?? 1) === 1 && !tab.closing) ?? null;
}

function isAway(item: Item, tab: LiveTab | null): boolean {
  return Boolean(tab && item.url && normalizeUrl(tab.url) !== normalizeUrl(item.url));
}

export function buildPanel(doc: LifeboatDocument, live: LiveState, windowId: number | null, layout: SpaceLayout, options: PanelOptions = {}): PanelModel {
  const splitRows = options.splitRows ?? true;
  const spaces = spacesInOrder(doc);
  const space = findSpace(doc, activeSpaceOf(live, doc, windowId)) ?? null;
  const activeTabId = (windowId !== null ? live.windows[windowId]?.mru[0] : undefined) ?? null;

  const favorites: FavoriteCell[] = favoritesOf(doc).map((item) => {
    const tab = tabOf(live, item);
    return { item, title: displayTitle(item), tab, away: isAway(item, tab), active: tab !== null && tab.id === activeTabId };
  });
  if (!space) return { space, spaces, favorites, rows: [], activeTabId, openCount: 0 };

  const rows: Row[] = [];
  const pinned: Row[] = [];
  const walk = (parentId: Id | null, level: number): void => {
    const siblings = childrenOf(doc, space.id, parentId);
    siblings.forEach((item, index) => {
      const tab = item.kind === 'folder' ? null : tabOf(live, item);
      const row: ItemRow = {
        key: `i:${item.id}`,
        type: 'item',
        zone: 'pinned',
        item,
        title: displayTitle(item),
        level,
        posInSet: index + 1,
        setSize: siblings.length,
        tab,
        away: isAway(item, tab),
        active: tab !== null && tab.id === activeTabId,
      };
      if (item.kind === 'splitPair' && tab && splitRows) {
        const second = Object.values(live.tabs).find((other) => other.itemId === item.id && other.half === 2 && !other.closing);
        if (second) {
          row.partner = second;
          row.active = row.active || second.id === activeTabId;
        }
      }
      pinned.push(row);
      if (item.kind === 'folder') {
        row.expanded = !item.collapsed;
        row.childCount = childrenOf(doc, space.id, item.id).length;
        if (row.expanded) walk(item.id, level + 1);
      }
    });
  };
  walk(null, 2);
  // Every pinned tab of the Space, those inside closed folders included.
  const pinnedCount = doc.items.filter((item) => item.spaceId === space.id && item.kind !== 'folder' && item.kind !== 'favorite').length;

  const open = Object.values(live.tabs)
    .filter((tab) => {
      if (tab.closing || tab.itemId !== null) return false;
      const win = live.windows[tab.windowId];
      if (!win || win.kind !== 'normal') return false;
      // A tab pinned in the browser's own strip belongs to no Space and shows in each.
      if (tab.spaceId === null) return tab.windowId === windowId;
      if (tab.spaceId !== space.id) return false;
      return layout === 'windows' || windowId === null || tab.windowId === windowId;
    })
    .sort((a, b) => a.windowId - b.windowId || a.index - b.index);

  // The two tabs of a Split View are one row: the left one leads, the right one rides along.
  const partners = new Map<number, LiveTab>();
  if (splitRows) {
    const bySplit = new Map<string, LiveTab[]>();
    for (const tab of open) {
      if (tab.splitId === undefined) continue;
      const key = `${tab.windowId}:${tab.splitId}`;
      bySplit.set(key, [...(bySplit.get(key) ?? []), tab]);
    }
    for (const pair of bySplit.values()) {
      const [left, right] = pair;
      if (pair.length === 2 && left && right) partners.set(left.id, right);
    }
  }
  const riding = new Set([...partners.values()].map((tab) => tab.id));
  const openRows = open.filter((tab) => !riding.has(tab.id));

  rows.push({ key: 'h:pinned', type: 'section', zone: 'pinned', label: 'Pinned', level: 1, posInSet: 1, setSize: 2, count: pinnedCount });
  if (pinned.length === 0) rows.push({ key: 'e:pinned', type: 'empty', zone: 'pinned', text: EMPTY_PINNED, level: 2, posInSet: 1, setSize: 1 });
  rows.push(...pinned);
  rows.push({ key: 'h:open', type: 'section', zone: 'open', label: 'Open tabs', level: 1, posInSet: 2, setSize: 2, count: open.length });
  if (open.length === 0) rows.push({ key: 'e:open', type: 'empty', zone: 'open', text: EMPTY_OPEN, level: 2, posInSet: 1, setSize: 1 });
  openRows.forEach((tab, index) => {
    const partner = partners.get(tab.id);
    rows.push({
      key: `t:${tab.id}`,
      type: 'tab',
      zone: 'open',
      tab,
      title: tabTitle(tab),
      level: 2,
      posInSet: index + 1,
      setSize: openRows.length,
      active: tab.id === activeTabId || partner?.id === activeTabId,
      ...(partner ? { partner } : {}),
    });
  });
  return { space, spaces, favorites, rows, activeTabId, openCount: open.length };
}

// ───────────────────────────── actions ─────────────────────────────

/** What a drag, or its keyboard equivalent, asks the service worker to do. */
export type PanelAction =
  | { type: 'item.move'; id: Id; target: MoveTarget }
  | { type: 'item.unpin'; id: Id }
  | { type: 'tab.pin'; tabId: number; kind: 'pin' | 'favorite'; spaceId?: Id; parentId?: Id | null; index?: number }
  | { type: 'tab.reorder'; tabId: number; beforeTabId: number | null };

export type DragSource = { kind: 'tab'; tabId: number } | { kind: 'item'; id: Id };
export type DropPosition = 'before' | 'after' | 'inside';
export type DropTarget = { zone: 'favorites'; index: number } | { zone: 'row'; row: Row; position: DropPosition };

/** Where a pinned item would land: its parent folder and its place among the items there. */
function slotAt(doc: LifeboatDocument, space: Space, row: Row, position: DropPosition, movingId: Id | null): { parentId: Id | null; index?: number } | null {
  if (row.type === 'section' || row.type === 'empty') {
    // On the "Pinned" heading: the top. On the divider above the open tabs: the bottom.
    if (row.zone === 'pinned') return { parentId: null, index: 0 };
    return { parentId: null };
  }
  if (row.type !== 'item') return null;
  if (position === 'inside' && row.item.kind === 'folder') return { parentId: row.item.id };
  const parentId = row.item.parentId ?? null;
  const siblings = childrenOf(doc, space.id, parentId).filter((item) => item.id !== movingId);
  const at = siblings.findIndex((item) => item.id === row.item.id);
  if (at < 0) return { parentId };
  return { parentId, index: position === 'before' ? at : at + 1 };
}

function fitsInFolder(doc: LifeboatDocument, parentId: Id | null, moving: Item | null): boolean {
  if (parentId === null) return true;
  const parent = findItem(doc, parentId);
  if (!parent || parent.kind !== 'folder') return false;
  if (!moving || moving.kind !== 'folder') return true;
  if (moving.id === parentId) return false;
  // A folder may sit at levels 1 to 3; its own depth comes with it.
  let height = 1;
  const measure = (id: Id, depth: number): void => {
    height = Math.max(height, depth);
    for (const child of doc.items) if (child.parentId === id && child.kind === 'folder') measure(child.id, depth + 1);
  };
  measure(moving.id, 1);
  let cursor: Item | undefined = parent;
  while (cursor) {
    if (cursor.id === moving.id) return false; // Into itself.
    cursor = findItem(doc, cursor.parentId);
  }
  return levelOf(doc, parent) + height <= MAX_FOLDER_DEPTH;
}

/**
 * What dropping something somewhere does (F4 requirement 5): reorder, pin an
 * open tab by dropping it above the divider, unpin by dropping below it, file
 * into a folder by dropping onto it, or make a favorite by dropping on the grid.
 * Returns null when the drop means nothing, so no drop target is shown.
 */
export function dropAction(doc: LifeboatDocument, model: PanelModel, source: DragSource, target: DropTarget): PanelAction | null {
  const space = model.space;
  if (!space) return null;
  const moving = source.kind === 'item' ? (findItem(doc, source.id) ?? null) : null;
  if (source.kind === 'item' && !moving) return null;

  if (target.zone === 'favorites') {
    if (moving?.kind === 'folder' || moving?.kind === 'splitPair') return null;
    const full = model.favorites.length >= MAX_FAVORITES;
    if (source.kind === 'tab') return full ? null : { type: 'tab.pin', tabId: source.tabId, kind: 'favorite', index: target.index };
    if (moving?.kind !== 'favorite' && full) return null;
    return { type: 'item.move', id: source.id, target: { kind: 'favorite', spaceId: null, parentId: null, index: target.index } };
  }

  const { row, position } = target;
  const inOpenZone = row.zone === 'open' && !(row.type === 'section' && position === 'before');
  if (inOpenZone) {
    if (source.kind === 'item') return moving?.kind === 'folder' ? null : { type: 'item.unpin', id: source.id };
    if (row.type !== 'tab') return { type: 'tab.reorder', tabId: source.tabId, beforeTabId: null };
    if (row.tab.id === source.tabId) return null;
    if (position === 'before') return { type: 'tab.reorder', tabId: source.tabId, beforeTabId: row.tab.id };
    const tabs = model.rows.filter((r): r is TabRow => r.type === 'tab' && r.tab.id !== source.tabId);
    const next = tabs[tabs.findIndex((r) => r.tab.id === row.tab.id) + 1];
    return { type: 'tab.reorder', tabId: source.tabId, beforeTabId: next?.tab.id ?? null };
  }

  if (row.type === 'item' && moving && row.item.id === moving.id) return null;
  const slot = slotAt(doc, space, row, position, moving?.id ?? null);
  if (!slot || !fitsInFolder(doc, slot.parentId, moving)) return null;
  if (source.kind === 'tab') return { type: 'tab.pin', tabId: source.tabId, kind: 'pin', spaceId: space.id, parentId: slot.parentId, ...(slot.index !== undefined ? { index: slot.index } : {}) };
  const kind = moving?.kind === 'favorite' ? { kind: 'pin' as const } : {};
  return { type: 'item.move', id: source.id, target: { spaceId: space.id, parentId: slot.parentId, ...(slot.index !== undefined ? { index: slot.index } : {}), ...kind } };
}

export type MoveDirection = 'up' | 'down' | 'in' | 'out';

/**
 * The keyboard equivalent of every drag (constitution 11):
 *   up / down  reorder among neighbours; an open tab moved up past the divider
 *              is pinned, and a pinned tab moved down past it is unpinned;
 *   in         file into the folder just above;
 *   out        take out of its folder, to sit just after it.
 */
export function keyboardMove(doc: LifeboatDocument, model: PanelModel, row: Row, direction: MoveDirection): PanelAction | null {
  const space = model.space;
  if (!space) return null;

  if (row.type === 'tab') {
    const tabs = model.rows.filter((r): r is TabRow => r.type === 'tab');
    const at = tabs.findIndex((r) => r.tab.id === row.tab.id);
    if (direction === 'up') {
      if (at === 0) return { type: 'tab.pin', tabId: row.tab.id, kind: 'pin', spaceId: space.id, parentId: null };
      return { type: 'tab.reorder', tabId: row.tab.id, beforeTabId: (tabs[at - 1] as TabRow).tab.id };
    }
    if (direction === 'down') {
      if (at === tabs.length - 1) return null;
      return { type: 'tab.reorder', tabId: row.tab.id, beforeTabId: tabs[at + 2]?.tab.id ?? null };
    }
    return null;
  }
  if (row.type !== 'item') return null;

  const item = row.item;
  const parentId = item.parentId ?? null;
  const siblings = childrenOf(doc, space.id, parentId);
  const at = siblings.findIndex((s) => s.id === item.id);
  if (direction === 'up') {
    if (at <= 0) return null;
    return { type: 'item.move', id: item.id, target: { parentId, index: at - 1 } };
  }
  if (direction === 'down') {
    if (at < siblings.length - 1) return { type: 'item.move', id: item.id, target: { parentId, index: at + 1 } };
    // The last pinned tab at the top level, moved down, crosses the divider.
    if (parentId === null && item.kind !== 'folder') return { type: 'item.unpin', id: item.id };
    return null;
  }
  if (direction === 'in') {
    const above = siblings[at - 1];
    if (!above || above.kind !== 'folder' || !fitsInFolder(doc, above.id, item)) return null;
    return { type: 'item.move', id: item.id, target: { parentId: above.id } };
  }
  const parent = findItem(doc, parentId);
  if (!parent) return null;
  const grandparentId = parent.parentId ?? null;
  const uncles = childrenOf(doc, space.id, grandparentId);
  return { type: 'item.move', id: item.id, target: { parentId: grandparentId, index: uncles.findIndex((u) => u.id === parent.id) + 1 } };
}

/** The folders a pinned item or tab can be filed into, for the row menu. */
export function folderChoices(doc: LifeboatDocument, space: Space, moving: Item | null): { id: Id; label: string }[] {
  const out: { id: Id; label: string }[] = [];
  const walk = (parentId: Id | null, path: string[]): void => {
    for (const item of childrenOf(doc, space.id, parentId)) {
      if (item.kind !== 'folder') continue;
      const label = [...path, displayTitle(item)];
      if (item.id !== moving?.parentId && fitsInFolder(doc, item.id, moving)) out.push({ id: item.id, label: label.join(' › ') });
      walk(item.id, label);
    }
  };
  walk(null, []);
  return out;
}

/** The row that takes focus when the focused row disappears: the one after it, or the one before. */
export function neighbourKey(rows: readonly Row[], key: string): string | null {
  const focusable = rows.filter((row) => row.type !== 'empty');
  const at = focusable.findIndex((row) => row.key === key);
  if (at < 0) return focusable[0]?.key ?? null;
  return (focusable[at + 1] ?? focusable[at - 1])?.key ?? null;
}
