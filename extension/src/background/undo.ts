/**
 * Undo for destructive actions (constitution 8). An entry holds exactly what
 * was removed, and for 10 seconds `runUndo` puts it back: the records, the
 * tabs that were closed, and the links between tabs and items. Entries live in
 * storage, so Undo still works if the service worker restarts in between.
 */
import type { RemovedRecords } from '../core/document';
import { restoreBoosts } from '../core/boosts';
import { deleteItem, restoreDocumentSnapshot, restorePlacement, restoreRecords } from '../core/document';
import { UNDO_WINDOW_MS } from '../core/model';
import type { Boost, Id, Item, LifeboatDocument } from '../core/model';
import { newId } from '../core/util';
import type { UndoInfo } from '../bus/protocol';
import { pruneArchiveStash, removeArchiveEntries, unstashArchiveEntries } from '../storage/archive-db';
import { KEYS } from '../storage/keys';
import { loadDocument, readKey, updateDocument, updateKey } from '../storage/store';
import type { ClosedTab } from './archive';
import { getTab } from './browser';
import { activateSpace, moveTabToSpace, openInSpace, refreshGroupsOf } from './layout';
import { capabilities } from '../platform/capabilities';
import { firstSpace, loadLive, updateLive, validSpaceId } from './state';

export interface UndoEntry extends UndoInfo {
  records?: Partial<RemovedRecords>;
  closedTabs?: ClosedTab[];
  /** Tabs that were unlinked from an item and stay open; undo links them again. */
  relink?: { tabId: number; itemId: Id; half?: 1 | 2 }[];
  /** Boosts as they were before they were deleted or had their hidden elements shown again. */
  boosts?: Boost[];
  /** The Space to show again afterwards. */
  activateSpaceId?: Id;
  /** Items as they stood before a folder was deleted around them; undo puts each back inside it. */
  placement?: Item[];
  /** Items an action created (several tabs pinned at once); undo removes them and their tabs become ordinary tabs again. */
  unpin?: Id[];
  /** Tabs an action moved to another Space, with the Space each came from. */
  moveBack?: { tabId: number; spaceId: Id }[];
  /** Tabs an action reordered, last first, each with the tab it stood before (null for the end of its Space). */
  reorderBack?: { tabId: number; beforeTabId: number | null }[];
  /** Archive entries a delete or a clear took out, kept in the archive database's stash under this id; undo puts them back. */
  archiveStash?: string;
  /** The whole document as it stood before an import, and what the import changed outside it (constitution 8). */
  restoreDocument?: DocumentRestore;
}

export interface DocumentRestore {
  doc: LifeboatDocument;
  /** Archive entries the import added; undo removes them again. */
  archiveIds: Id[];
  /** Open tabs the import moved to another Space, with the Space each was in. */
  tabSpaces: { tabId: number; spaceId: Id }[];
  /** Tab groups the import gave to another Space, with the Space each belonged to and the title it had. */
  groupSpaces: { groupId: number; spaceId: Id; title: string }[];
}

const MAX_ENTRIES = 10;

export async function pushUndo(entry: Omit<UndoEntry, 'id' | 'expiresAt'>, now = Date.now()): Promise<UndoInfo> {
  const full: UndoEntry = { ...entry, id: newId(), expiresAt: now + UNDO_WINDOW_MS };
  await updateKey<UndoEntry[], void>(KEYS.undo, () => [], (entries) => {
    const alive = entries.filter((e) => e.expiresAt > now);
    entries.length = 0;
    entries.push(...alive.slice(-(MAX_ENTRIES - 1)), full);
  });
  return { id: full.id, label: full.label, expiresAt: full.expiresAt };
}

export async function pendingUndo(now = Date.now()): Promise<UndoInfo[]> {
  const entries = await readKey<UndoEntry[]>(KEYS.undo, () => []);
  return entries.filter((e) => e.expiresAt > now).map(({ id, label, expiresAt }) => ({ id, label, expiresAt }));
}

/** Drops entries whose 10 seconds have passed. */
export async function pruneUndo(now = Date.now()): Promise<void> {
  await updateKey<UndoEntry[], void>(KEYS.undo, () => [], (entries) => {
    const alive = entries.filter((e) => e.expiresAt > now);
    entries.length = 0;
    entries.push(...alive);
  });
  await pruneArchiveStash(now);
}

/** Moves a tab to just before another in the browser's tab strip; null means the end of its group. */
async function placeBefore(tabId: number, beforeTabId: number | null): Promise<void> {
  if (!capabilities().tabsMove) return;
  const tab = await getTab(tabId);
  if (!tab) return;
  const siblings = await chrome.tabs.query({ windowId: tab.windowId });
  const before = beforeTabId === null ? undefined : siblings.find((other) => other.id === beforeTabId);
  if (before) {
    const index = before.index > tab.index ? before.index - 1 : before.index;
    if (index !== tab.index) await chrome.tabs.move(tabId, { index });
    return;
  }
  const group = siblings.filter((other) => (other.groupId ?? -1) === (tab.groupId ?? -1) && other.pinned === tab.pinned);
  const last = group[group.length - 1];
  if (last && last.id !== tabId) await chrome.tabs.move(tabId, { index: last.index });
}

/** Puts a reopened tab at `position` among the tabs of its Space in its window. */
async function putInPlace(tabId: number, windowId: number, spaceId: Id, position: number): Promise<void> {
  if (!capabilities().tabsMove) return;
  const live = await loadLive();
  const strip = (await chrome.tabs.query({ windowId })).sort((a, b) => a.index - b.index);
  const siblings = strip.filter((other) => other.id !== tabId && other.id !== undefined && live.tabs[other.id]?.spaceId === spaceId && live.tabs[other.id]?.closing === undefined);
  const before = siblings[position];
  if (before?.id !== undefined) await placeBefore(tabId, before.id);
  // Last of its Space: at the end of its group. Where the browser put the new tab is not relied
  // on: Chrome adds it at the end, Vivaldi 8.3 next to the active tab.
  else await placeBefore(tabId, null);
}

/** Puts the document, the tabs' Spaces and the archive back as they were before an import. */
async function undoImport(restore: DocumentRestore): Promise<void> {
  await updateDocument((doc, at) => restoreDocumentSnapshot(doc, restore.doc, at));
  await removeArchiveEntries(restore.archiveIds);
  const doc = await loadDocument();
  const tabs = new Set<number>();
  for (const move of restore.tabSpaces) if (validSpaceId(doc, move.spaceId) && (await getTab(move.tabId))) tabs.add(move.tabId);
  const groups = capabilities().tabGroups ? new Set((await chrome.tabGroups.query({})).map((group) => group.id)) : new Set<number>();
  const regrouped = restore.groupSpaces.filter((group) => groups.has(group.groupId) && validSpaceId(doc, group.spaceId));
  await updateLive((state) => {
    for (const move of restore.tabSpaces) {
      const record = state.tabs[move.tabId];
      if (record && tabs.has(move.tabId)) record.spaceId = move.spaceId;
    }
    for (const group of regrouped) state.groups[group.groupId] = group.spaceId;
  });
  // A group the import renamed after the Space it joined takes its own Space's name again.
  for (const group of regrouped) {
    const space = doc.spaces.find((candidate) => candidate.id === group.spaceId);
    const current = capabilities().tabGroups ? await chrome.tabGroups.get(group.groupId).catch(() => null) : null;
    if (space && current) await refreshGroupsOf(space, current.title ?? '').catch(() => undefined);
  }
}

/** Undoes one action. Returns false when its time has passed or it was already undone. */
export async function runUndo(id: string, now = Date.now()): Promise<boolean> {
  // Taking the entry out first makes a second call a no-op.
  const entry = await updateKey<UndoEntry[], UndoEntry | null>(KEYS.undo, () => [], (entries) => {
    const at = entries.findIndex((e) => e.id === id);
    if (at < 0) return null;
    const [found] = entries.splice(at, 1) as [UndoEntry];
    return found.expiresAt > now ? found : null;
  });
  if (!entry) return false;

  if (entry.archiveStash) await unstashArchiveEntries(entry.archiveStash);
  if (entry.restoreDocument) await undoImport(entry.restoreDocument);

  if (entry.records) {
    const records = entry.records;
    await updateDocument((doc, at) => restoreRecords(doc, records, at));
  }

  if (entry.placement && entry.placement.length > 0) {
    const placement = entry.placement;
    await updateDocument((doc, at) => restorePlacement(doc, placement, at));
  }
  if (entry.boosts && entry.boosts.length > 0) {
    const boosts = entry.boosts;
    await updateDocument((doc, at) => restoreBoosts(doc, boosts, at));
  }

  for (const link of entry.relink ?? []) {
    if (!(await getTab(link.tabId))) continue;
    await updateLive((state) => {
      const record = state.tabs[link.tabId];
      if (record) {
        record.itemId = link.itemId;
        if (link.half) record.half = link.half;
      }
    });
  }

  if (entry.unpin && entry.unpin.length > 0) {
    const ids = entry.unpin;
    await updateDocument((doc, at) => {
      for (const id of ids) if (doc.items.some((item) => item.id === id)) deleteItem(doc, id, at);
    });
    await updateLive((state) => {
      for (const record of Object.values(state.tabs)) {
        if (record.itemId && ids.includes(record.itemId)) {
          record.itemId = null;
          delete record.half;
        }
      }
    });
  }
  for (const move of entry.moveBack ?? []) {
    const doc = await loadDocument();
    if ((await getTab(move.tabId)) && validSpaceId(doc, move.spaceId)) await moveTabToSpace(move.tabId, move.spaceId).catch(() => undefined);
  }
  for (const move of entry.reorderBack ?? []) {
    if (await getTab(move.tabId)) await placeBefore(move.tabId, move.beforeTabId).catch(() => undefined);
  }
  // Lowest position first, so each tab lands in a strip that already holds the ones before it.
  const closed = [...(entry.closedTabs ?? [])].sort((a, b) => a.windowId - b.windowId || (a.position ?? Number.MAX_SAFE_INTEGER) - (b.position ?? Number.MAX_SAFE_INTEGER));
  if (closed.length > 0) {
    const doc = await loadDocument();
    for (const tab of closed) {
      const spaceId = validSpaceId(doc, tab.spaceId) ?? firstSpace(doc)?.id;
      if (!spaceId) continue;
      const itemId = tab.itemId && doc.items.some((item) => item.id === tab.itemId) ? tab.itemId : null;
      const home = (await chrome.windows.get(tab.windowId).catch(() => null)) ? tab.windowId : undefined;
      const opened = await openInSpace({ url: tab.url, spaceId, itemId, ...(tab.half ? { half: tab.half } : {}), ...(home !== undefined ? { windowId: home } : {}), active: false });
      // Back where it stood among its Space's tabs (X9.4), not at the end.
      if (opened?.id !== undefined && tab.position !== undefined) await putInPlace(opened.id, opened.windowId, spaceId, tab.position).catch(() => undefined);
    }
    // The pages are open again, so they no longer belong in the archive.
    await removeArchiveEntries(closed.flatMap((tab) => (tab.entryId ? [tab.entryId] : [])));
  }

  if (entry.activateSpaceId) {
    const doc = await loadDocument();
    if (validSpaceId(doc, entry.activateSpaceId)) await activateSpace(entry.activateSpaceId).catch(() => undefined);
  }
  return true;
}
