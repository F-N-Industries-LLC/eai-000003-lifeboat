/**
 * Undo for destructive actions (constitution 8). An entry holds exactly what
 * was removed, and for 10 seconds `runUndo` puts it back: the records, the
 * tabs that were closed, and the links between tabs and items. Entries live in
 * storage, so Undo still works if the service worker restarts in between.
 */
import type { RemovedRecords } from '../core/document';
import { restoreBoosts } from '../core/boosts';
import { restoreRecords } from '../core/document';
import { UNDO_WINDOW_MS } from '../core/model';
import type { Boost, Id } from '../core/model';
import { newId } from '../core/util';
import type { UndoInfo } from '../bus/protocol';
import { removeArchiveEntries } from '../storage/archive-db';
import { KEYS } from '../storage/keys';
import { loadDocument, readKey, updateDocument, updateKey } from '../storage/store';
import type { ClosedTab } from './archive';
import { getTab } from './browser';
import { activateSpace, openInSpace } from './layout';
import { firstSpace, updateLive, validSpaceId } from './state';

export interface UndoEntry extends UndoInfo {
  records?: Partial<RemovedRecords>;
  closedTabs?: ClosedTab[];
  /** Tabs that were unlinked from an item and stay open; undo links them again. */
  relink?: { tabId: number; itemId: Id; half?: 1 | 2 }[];
  /** Boosts as they were before they were deleted or had their hidden elements shown again. */
  boosts?: Boost[];
  /** The Space to show again afterwards. */
  activateSpaceId?: Id;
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

  if (entry.records) {
    const records = entry.records;
    await updateDocument((doc, at) => restoreRecords(doc, records, at));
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

  const closed = entry.closedTabs ?? [];
  if (closed.length > 0) {
    const doc = await loadDocument();
    for (const tab of closed) {
      const spaceId = validSpaceId(doc, tab.spaceId) ?? firstSpace(doc)?.id;
      if (!spaceId) continue;
      const itemId = tab.itemId && doc.items.some((item) => item.id === tab.itemId) ? tab.itemId : null;
      await openInSpace({ url: tab.url, spaceId, itemId, ...(tab.half ? { half: tab.half } : {}), active: false });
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
