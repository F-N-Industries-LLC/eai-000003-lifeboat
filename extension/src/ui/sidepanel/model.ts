/**
 * What the sidebar shows, worked out from the document and the live state.
 * Pure functions with no browser or DOM in them, so every rule of the
 * sidebar (zones, nesting, what a drag or its keyboard equivalent does) is
 * tested without rendering anything.
 */
import { childrenOf, favorites as favoritesOf, findItem, findSpace, levelOf, spacesInOrder } from '../../core/document';
import type { MoveTarget } from '../../core/document';
import type { Id, Item, LifeboatDocument, Space } from '../../core/model';
import { displayTitle, MAX_FAVORITES, MAX_FOLDER_DEPTH, SIDEBAR_TEXT_SIZES } from '../../core/model';
import type { Settings, SidebarTextSize } from '../../core/model';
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
  /** Shown although its folder is closed, because its tab is the one on screen (build document X5.9). */
  peeking?: boolean;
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

/** The sidebar's text size. Anything this product does not know (another product may write its own values) reads as medium. */
export function textSizeOf(settings: Settings): SidebarTextSize {
  const value = settings.sidebarTextSize;
  return (SIDEBAR_TEXT_SIZES as readonly unknown[]).includes(value) ? (value as SidebarTextSize) : 'medium';
}

/** How tall a row is at each text size, and how big an icon's square is when the sidebar shows icons only. */
export const ROW_HEIGHTS: Record<SidebarTextSize, number> = { small: 28, medium: 32, large: 36, larger: 42 };
export const TILE_SIZES: Record<SidebarTextSize, number> = { small: 34, medium: 38, large: 44, larger: 50 };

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
  const rowFor = (item: Item, level: number, posInSet: number, setSize: number): ItemRow => {
    const tab = item.kind === 'folder' ? null : tabOf(live, item);
    const row: ItemRow = {
      key: `i:${item.id}`,
      type: 'item',
      zone: 'pinned',
      item,
      title: displayTitle(item),
      level,
      posInSet,
      setSize,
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
    return row;
  };
  /** The item somewhere inside a folder whose tab is the one on screen. */
  const activeInside = (folderId: Id): Item | null => {
    for (const child of childrenOf(doc, space.id, folderId)) {
      if (child.kind === 'folder') {
        const found = activeInside(child.id);
        if (found) return found;
      } else if (activeTabId !== null && live.tabs[activeTabId]?.itemId === child.id && !live.tabs[activeTabId]?.closing) return child;
    }
    return null;
  };
  const walk = (parentId: Id | null, level: number): void => {
    const siblings = childrenOf(doc, space.id, parentId);
    siblings.forEach((item, index) => {
      const row = rowFor(item, level, index + 1, siblings.length);
      pinned.push(row);
      if (item.kind === 'folder') {
        row.expanded = !item.collapsed;
        row.childCount = childrenOf(doc, space.id, item.id).length;
        if (row.expanded) walk(item.id, level + 1);
        else {
          // A closed folder still shows the one item whose tab is on screen (X5.9).
          const current = activeInside(item.id);
          if (current) pinned.push({ ...rowFor(current, level + 1, 1, 1), active: true, peeking: true });
        }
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
  | { type: 'tab.reorder'; tabId: number; beforeTabId: number | null }
  /** The same two for several selected tabs at once, in their order (build document X9.3). */
  | { type: 'tabs.pin'; tabIds: number[]; kind: 'pin' | 'favorite'; spaceId?: Id; parentId?: Id | null; index?: number }
  | { type: 'tabs.reorder'; tabIds: number[]; beforeTabId: number | null };

export type DragSource = { kind: 'tab'; tabId: number } | { kind: 'item'; id: Id } | { kind: 'tabs'; tabIds: number[] };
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
  if (source.kind === 'tabs') return dropMany(doc, model, space, source.tabIds, target);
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

/** Dropping several selected tabs: they land together, in the order they had. */
function dropMany(doc: LifeboatDocument, model: PanelModel, space: Space, tabIds: number[], target: DropTarget): PanelAction | null {
  if (tabIds.length === 0) return null;
  if (target.zone === 'favorites') {
    if (model.favorites.length + tabIds.length > MAX_FAVORITES) return null;
    return { type: 'tabs.pin', tabIds, kind: 'favorite', index: target.index };
  }
  const { row, position } = target;
  const inOpenZone = row.zone === 'open' && !(row.type === 'section' && position === 'before');
  if (inOpenZone) {
    if (row.type !== 'tab') return { type: 'tabs.reorder', tabIds, beforeTabId: null };
    if (tabIds.includes(row.tab.id)) return null;
    if (position === 'before') return { type: 'tabs.reorder', tabIds, beforeTabId: row.tab.id };
    const others = model.rows.filter((r): r is TabRow => r.type === 'tab' && !tabIds.includes(r.tab.id));
    const next = others[others.findIndex((r) => r.tab.id === row.tab.id) + 1];
    return { type: 'tabs.reorder', tabIds, beforeTabId: next?.tab.id ?? null };
  }
  const slot = slotAt(doc, space, row, position, null);
  if (!slot || !fitsInFolder(doc, slot.parentId, null)) return null;
  return { type: 'tabs.pin', tabIds, kind: 'pin', spaceId: space.id, parentId: slot.parentId, ...(slot.index !== undefined ? { index: slot.index } : {}) };
}

// ───────────────────────────── selecting several tabs (X9.3) ─────────────────────────────

export interface Selection {
  /** The selected tabs, in no particular order. */
  tabIds: number[];
  /** Where a Shift-click measures from. */
  anchor: number | null;
}

export const NO_SELECTION: Selection = { tabIds: [], anchor: null };

/** The open tabs of the Space on show, top to bottom: what can be selected. */
export function selectableTabs(model: PanelModel): number[] {
  return model.rows.filter((row): row is TabRow => row.type === 'tab').map((row) => row.tab.id);
}

/**
 * What a Ctrl/Cmd-click (`toggle`) or a Shift-click (`range`) on a tab makes
 * of the selection. A range runs from the anchor to the tab, and replaces
 * whatever range was there before, as in any list.
 */
export function selectionAfter(order: number[], current: Selection, tabId: number, mode: 'toggle' | 'range'): Selection {
  if (!order.includes(tabId)) return current;
  if (mode === 'toggle') {
    const has = current.tabIds.includes(tabId);
    return { tabIds: has ? current.tabIds.filter((id) => id !== tabId) : [...current.tabIds, tabId], anchor: tabId };
  }
  const anchor = current.anchor !== null && order.includes(current.anchor) ? current.anchor : tabId;
  const [from, to] = [order.indexOf(anchor), order.indexOf(tabId)].sort((a, b) => a - b) as [number, number];
  return { tabIds: order.slice(from, to + 1), anchor };
}

/** The selection as it stands now: tabs that have gone are dropped, and the rest are in sidebar order, each with its Split View partner. */
export function selectedInOrder(model: PanelModel, selection: Selection): number[] {
  const out: number[] = [];
  for (const row of model.rows) {
    if (row.type !== 'tab' || !selection.tabIds.includes(row.tab.id)) continue;
    out.push(row.tab.id);
    if (row.partner) out.push(row.partner.id);
  }
  return out;
}

/** The keyboard equivalent of dragging several selected tabs one place up or down; past the divider they are pinned. */
export function keyboardMoveMany(model: PanelModel, tabIds: number[], direction: 'up' | 'down'): PanelAction | null {
  const space = model.space;
  const order = selectableTabs(model);
  const chosen = order.filter((id) => tabIds.includes(id));
  if (!space || chosen.length === 0) return null;
  const others = order.filter((id) => !tabIds.includes(id));
  const firstAt = order.indexOf(chosen[0] as number);
  const lastAt = order.indexOf(chosen[chosen.length - 1] as number);
  if (direction === 'up') {
    const above = order.slice(0, firstAt).filter((id) => others.includes(id));
    const before = above[above.length - 1];
    // Already together at the top: one more step up crosses the divider.
    if (before === undefined) return lastAt - firstAt + 1 === chosen.length ? { type: 'tabs.pin', tabIds: selectedInOrder(model, { tabIds, anchor: null }), kind: 'pin', spaceId: space.id, parentId: null } : { type: 'tabs.reorder', tabIds: chosen, beforeTabId: others[0] ?? null };
    return { type: 'tabs.reorder', tabIds: chosen, beforeTabId: before };
  }
  const below = order.slice(lastAt + 1).filter((id) => others.includes(id));
  if (below.length === 0) return lastAt - firstAt + 1 === chosen.length ? null : { type: 'tabs.reorder', tabIds: chosen, beforeTabId: null };
  return { type: 'tabs.reorder', tabIds: chosen, beforeTabId: below[1] ?? null };
}

// ───────────────────────────── a closed folder's preview (X5.3) ─────────────────────────────

export interface PreviewEntry {
  item: Item;
  title: string;
  tab: LiveTab | null;
  active: boolean;
}

/**
 * What resting the pointer on a closed folder shows: every pinned tab inside
 * it, however deep, the most recently viewed first. Those that are not open
 * follow in their own order.
 */
export function folderPreview(doc: LifeboatDocument, live: LiveState, model: PanelModel, folderId: Id): PreviewEntry[] {
  const space = model.space;
  if (!space) return [];
  const found: PreviewEntry[] = [];
  const walk = (parentId: Id): void => {
    for (const item of childrenOf(doc, space.id, parentId)) {
      if (item.kind === 'folder') walk(item.id);
      else {
        const tab = tabOf(live, item);
        found.push({ item, title: displayTitle(item), tab, active: tab !== null && tab.id === model.activeTabId });
      }
    }
  };
  walk(folderId);
  const viewed = (entry: PreviewEntry): number => entry.tab?.lastViewed ?? 0;
  return found.map((entry, index) => ({ entry, index })).sort((a, b) => viewed(b.entry) - viewed(a.entry) || a.index - b.index).map(({ entry }) => entry);
}

// ───────────────────────────── icons only (X5.1) ─────────────────────────────

/**
 * How the rows are laid out when the sidebar shows icons only: each heading
 * (and each "nothing here" note) has a line to itself, and the icons between
 * them fill lines of `perLine`. Each line lists indexes into `rows`.
 */
export function compactLines(rows: Row[], perLine: number): number[][] {
  const size = Math.max(1, Math.floor(perLine));
  const lines: number[][] = [];
  let open: number[] | null = null;
  rows.forEach((row, index) => {
    if (row.type === 'section' || row.type === 'empty') {
      lines.push([index]);
      open = null;
      return;
    }
    if (!open || open.length >= size) {
      open = [];
      lines.push(open);
    }
    open.push(index);
  });
  return lines;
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
