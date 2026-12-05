/**
 * Favorites, pinned items and open tabs (F4): opening an item or jumping to
 * its tab, pinning and unpinning, returning to the pinned address, closing.
 */
import { createItem, deleteItem, descendantsOf, dissolveFolder, findItem, findSpace, updateItem } from '../core/document';
import { LifeboatError } from '../core/errors';
import type { Id, Item, ItemKind, LifeboatDocument } from '../core/model';
import { normalizeUrl } from '../core/url';
import type { UndoInfo } from '../bus/protocol';
import { capabilities } from '../platform/capabilities';
import { loadDocument, updateDocument } from '../storage/store';
import { archiveAndClose } from './archive';
import { focusTab, getTab, tabUrl } from './browser';
import { activateSpace, openInSpace } from './layout';
import type { LiveState, LiveTab } from './state';
import { activeSpaceOf, layoutOf, loadLive, tabForItem, updateLive, validSpaceId } from './state';
import { pushUndo } from './undo';

export interface ItemOpenContext {
  item: Item;
  doc: LifeboatDocument;
  live: LiveState;
  spaceId: Id;
  windowId?: number;
}

/**
 * How an item of each kind is opened. The Split View feature replaces the
 * `splitPair` entry with one that puts the two pages side by side; until it
 * does, the two pages open as neighbouring tabs.
 */
export const itemOpeners: Partial<Record<ItemKind, (context: ItemOpenContext) => Promise<void>>> = {
  splitPair: async ({ item, spaceId, windowId }) => {
    if (!item.url) return;
    await openInSpace({ url: item.url, spaceId, itemId: item.id, half: 1, windowId, active: true });
    if (item.secondUrl) await openInSpace({ url: item.secondUrl, spaceId, itemId: item.id, half: 2, windowId, active: false });
  },
};

/** The tab of an item, if it is really still open. */
async function openTabOf(live: LiveState, itemId: Id): Promise<LiveTab | null> {
  const record = tabForItem(live, itemId);
  if (!record) return null;
  return (await getTab(record.id)) ? record : null;
}

/**
 * A click on a favorite or pinned item: opens it if it is closed, or jumps to
 * its tab if it is open. An item never has two tabs (F4 requirement 2). A
 * click on a folder opens or closes the folder.
 */
export async function openItem(id: Id, windowId?: number): Promise<void> {
  const [doc, live] = await Promise.all([loadDocument(), loadLive()]);
  const item = findItem(doc, id);
  if (!item) throw new LifeboatError('noItem', 'That item no longer exists.');
  if (item.kind === 'folder') {
    await updateDocument((draft, now) => updateItem(draft, id, { collapsed: !item.collapsed }, now));
    return;
  }

  const existing = await openTabOf(live, id);
  if (existing) {
    const showing = live.windows[existing.windowId]?.activeSpaceId;
    if (layoutOf(doc) === 'groups' && existing.spaceId && showing !== existing.spaceId) {
      await activateSpace(existing.spaceId, { windowId: existing.windowId, tabId: existing.id });
    }
    await focusTab(existing.id);
    return;
  }

  const spaceId = validSpaceId(doc, item.spaceId) ?? activeSpaceOf(live, doc, windowId ?? live.lastFocusedWindowId);
  if (!spaceId) throw new LifeboatError('noSpace', 'Create a Space first.');
  const opener = itemOpeners[item.kind];
  if (opener) {
    await opener({ item, doc, live, spaceId, windowId });
    return;
  }
  if (!item.url) return;
  await openInSpace({ url: item.url, spaceId, itemId: id, windowId, active: true });
}

/** Sends an item's tab back to the address the item remembers (F4 requirement 3). */
export async function returnToPinned(id: Id): Promise<void> {
  const [doc, live] = await Promise.all([loadDocument(), loadLive()]);
  const item = findItem(doc, id);
  if (!item) throw new LifeboatError('noItem', 'That item no longer exists.');
  for (const record of Object.values(live.tabs)) {
    if (record.itemId !== id) continue;
    const saved = record.half === 2 ? item.secondUrl : item.url;
    if (saved && normalizeUrl(saved) !== normalizeUrl(record.url)) await chrome.tabs.update(record.id, { url: saved }).catch(() => undefined);
  }
}

export interface PinOptions {
  kind?: 'pin' | 'favorite';
  spaceId?: Id;
  parentId?: Id | null;
  index?: number;
}

/** Pins an open tab, or adds it to Favorites. The tab becomes the item's one tab. */
export async function pinTab(tabId: number, options: PinOptions = {}): Promise<Item> {
  const tab = await getTab(tabId);
  if (!tab) throw new LifeboatError('noTab', 'That tab is no longer open.');
  const url = tabUrl(tab);
  if (!url) throw new LifeboatError('noAddress', 'This tab has no address to pin yet.');
  const live = await loadLive();
  const record = live.tabs[tabId];
  const kind = options.kind ?? 'pin';

  const item = await updateDocument((doc, now) => {
    const spaceId = kind === 'favorite' ? null : (validSpaceId(doc, options.spaceId) ?? validSpaceId(doc, record?.spaceId) ?? activeSpaceOf(live, doc, tab.windowId));
    if (kind === 'pin' && !spaceId) throw new LifeboatError('noSpace', 'Create a Space first.');
    // The same address is never pinned twice in one Space, or twice in Favorites.
    const wanted = normalizeUrl(url);
    const existing = doc.items.find((i) => i.kind === kind && (kind === 'favorite' || i.spaceId === spaceId) && normalizeUrl(i.url) === wanted);
    if (existing) return existing;
    return createItem(doc, { kind, spaceId, parentId: options.parentId ?? null, title: tab.title || url, url, index: options.index }, now);
  });

  await updateLive((state) => {
    // If the item already had a tab, that tab keeps it: an item never has two.
    const taken = Object.values(state.tabs).some((other) => other.itemId === item.id && other.id !== tabId);
    const current = state.tabs[tabId];
    if (current && !taken) {
      current.itemId = item.id;
      delete current.half;
    }
  });
  return item;
}

/**
 * Removes a favorite, pinned item or folder. Open tabs stay open, as ordinary
 * tabs. Can be undone.
 *
 * A folder goes one of two ways (build document X5.5). `keep` deletes the
 * folder alone and moves what was in it up into its place; `delete` takes
 * everything inside with it. Either is put back whole by one Undo.
 */
export async function removeItem(id: Id, label?: string, contents: 'keep' | 'delete' = 'delete'): Promise<UndoInfo> {
  const docBefore = await loadDocument();
  const before = findItem(docBefore, id);
  if (!before) throw new LifeboatError('noItem', 'That item no longer exists.');
  const name = before.customTitle?.trim() || before.title;
  if (before.kind === 'folder' && contents === 'keep') {
    const kept = descendantsOf(docBefore, id).length;
    const { removed, before: placement } = await updateDocument((doc, now) => dissolveFolder(doc, id, now));
    return pushUndo({ label: label ?? (kept > 0 ? `Deleted folder “${name}”, kept its ${kept === 1 ? 'item' : `${kept} items`}` : `Deleted folder “${name}”`), records: removed, placement });
  }
  const records = await updateDocument((doc, now) => deleteItem(doc, id, now));
  const gone = new Set(records.items.map((item) => item.id));
  const relink = await updateLive((state) => {
    const links: { tabId: number; itemId: Id; half?: 1 | 2 }[] = [];
    for (const record of Object.values(state.tabs)) {
      if (!record.itemId || !gone.has(record.itemId)) continue;
      links.push({ tabId: record.id, itemId: record.itemId, ...(record.half ? { half: record.half } : {}) });
      record.itemId = null;
      delete record.half;
    }
    return links;
  });
  const inside = records.items.length - 1;
  const verb = before.kind === 'folder' ? 'Deleted folder' : before.kind === 'favorite' ? 'Removed favorite' : 'Unpinned';
  return pushUndo({ label: label ?? (before.kind === 'folder' && inside > 0 ? `${verb} “${name}” and its ${inside === 1 ? 'item' : `${inside} items`}` : `${verb} “${name}”`), records, relink });
}

/** Pins the tab if it is an ordinary tab, and unpins it if it is an item's tab (build document X9.6). */
export async function togglePin(tabId: number): Promise<UndoInfo | Item> {
  const itemId = (await loadLive()).tabs[tabId]?.itemId;
  if (itemId && findItem(await loadDocument(), itemId)) return removeItem(itemId);
  return pinTab(tabId);
}

/**
 * Goes to the next or previous tab of the Space the window is showing, in the
 * order of the browser's tab strip, coming round at the ends (X9.6).
 */
export async function stepTabInSpace(direction: 1 | -1, windowId: number | null | undefined): Promise<void> {
  const [doc, live] = await Promise.all([loadDocument(), loadLive()]);
  const target = windowId ?? live.lastFocusedWindowId;
  if (target == null) return;
  const strip = (await chrome.tabs.query({ windowId: target }).catch(() => [] as chrome.tabs.Tab[])).sort((a, b) => a.index - b.index);
  const current = strip.find((tab) => tab.active);
  const spaceId = (current?.id !== undefined ? live.tabs[current.id]?.spaceId : null) ?? activeSpaceOf(live, doc, target);
  const inSpace = strip.filter((tab) => tab.id !== undefined && live.tabs[tab.id]?.spaceId === spaceId && live.tabs[tab.id]?.closing === undefined);
  if (inSpace.length === 0) return;
  const at = inSpace.findIndex((tab) => tab.id === current?.id);
  const next = at < 0 ? inSpace[direction === 1 ? 0 : inSpace.length - 1] : inSpace[(at + direction + inSpace.length) % inSpace.length];
  if (next?.id !== undefined && next.id !== current?.id) await focusTab(next.id);
}

/** Closes a tab from the sidebar. It is archived first, unless it is an item's tab on its saved address. */
export async function closeTab(tabId: number): Promise<void> {
  const closed = await archiveAndClose([tabId], 'manual');
  if (closed.length === 0 && (await getTab(tabId))) {
    // Not a tab Lifeboat tracks (a popup, say): just close it.
    await chrome.tabs.remove(tabId).catch(() => undefined);
  }
}

/** Opens a new tab, or an address, in a Space. */
export async function newTab(options: { url?: string; spaceId?: Id; windowId?: number }): Promise<void> {
  const [doc, live] = await Promise.all([loadDocument(), loadLive()]);
  const spaceId = validSpaceId(doc, options.spaceId) ?? activeSpaceOf(live, doc, options.windowId ?? live.lastFocusedWindowId);
  if (!spaceId || !findSpace(doc, spaceId)) throw new LifeboatError('noSpace', 'Create a Space first.');
  await openInSpace({ ...(options.url ? { url: options.url } : {}), spaceId, windowId: options.windowId, active: true });
}

/**
 * Reorders an open tab in the browser's own tab strip, so the sidebar and the
 * strip always agree. `beforeTabId` null means the end of the tab's group.
 */
export async function reorderTab(tabId: number, beforeTabId: number | null): Promise<void> {
  if (!capabilities().tabsMove) throw new LifeboatError('unsupported', 'This browser cannot reorder tabs from an extension.');
  const tab = await getTab(tabId);
  if (!tab) throw new LifeboatError('noTab', 'That tab is no longer open.');
  const siblings = await chrome.tabs.query({ windowId: tab.windowId });
  if (beforeTabId !== null) {
    const before = siblings.find((t) => t.id === beforeTabId);
    if (!before || before.id === tabId) return;
    // Moving right past our own position shifts the target one place left.
    const index = before.index > tab.index ? before.index - 1 : before.index;
    if (index !== tab.index) await chrome.tabs.move(tabId, { index });
    return;
  }
  const group = siblings.filter((t) => (t.groupId ?? -1) === (tab.groupId ?? -1) && t.pinned === tab.pinned);
  const last = group[group.length - 1];
  if (last && last.id !== tabId) await chrome.tabs.move(tabId, { index: last.index });
}
