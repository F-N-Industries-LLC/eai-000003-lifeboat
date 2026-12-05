/**
 * The archive at work (F8): closing tabs with an entry written first, the
 * periodic auto-archive check, Clear, restoring, and retention.
 *
 * The order is the rule: the archive entry is written, then the tab is closed.
 * If the close fails, the entry is removed. If the worker stops between the
 * two steps, the next sync finds the tab still open and removes the entry
 * (constitution 8: never lose a tab).
 */
import { isDue, isMiniWindowIdle } from '../core/archive-policy';
import { findItem, findSpace } from '../core/document';
import type { ArchiveEntry, ArchiveReason, Id, LifeboatDocument } from '../core/model';
import { isModuleOn, settingValue } from '../core/model';
import { route } from '../core/routing';
import { normalizeUrl } from '../core/url';
import { newId, toTime } from '../core/util';
import { browserId } from '../platform/browser-id';
import { addArchiveEntries, clearArchive, getArchiveEntry, pruneArchive, removeArchiveEntries } from '../storage/archive-db';
import { loadDevice, loadDocument, updateDevice, withLock } from '../storage/store';
import { CLOSING_LOCK } from './tracker';
import { closeTabs, isArchivable } from './browser';
import type { LiveState, LiveTab } from './state';
import { activeSpaceOf, loadLive, updateLive, validSpaceId } from './state';

/** How long a tab that vanished with its window is kept before it is archived. */
export const ORPHAN_GRACE_MS = 60_000;
const PRUNE_EVERY_MS = 3_600_000;
/** Marks a tab Lifeboat is closing on purpose without an archive entry. */
const NO_ENTRY = 'none';

export function makeEntry(tab: Pick<LiveTab, 'url' | 'title' | 'spaceId'>, doc: LifeboatDocument, reason: ArchiveReason, now: number): ArchiveEntry {
  const space = findSpace(doc, tab.spaceId);
  return {
    id: newId(),
    title: tab.title || tab.url,
    url: tab.url,
    spaceId: space?.id ?? null,
    spaceName: space?.name ?? null,
    browser: browserId(),
    closedAt: toTime(now),
    reason,
  };
}

/** A favorite's or pinned item's tab that still shows the saved address: the item itself is the record. */
function restsOnItem(tab: LiveTab, doc: LifeboatDocument): boolean {
  const item = findItem(doc, tab.itemId);
  if (!item) return false;
  const saved = tab.half === 2 ? item.secondUrl : item.url;
  return normalizeUrl(saved) === normalizeUrl(tab.url);
}

export interface ClosedTab {
  url: string;
  title: string;
  spaceId: Id | null;
  itemId: Id | null;
  half?: 1 | 2;
  windowId: number;
  /** The archive entry written for it, if it needed one. */
  entryId: Id | null;
}

export interface CloseOptions {
  /** Archive linked tabs too, even on their saved address (used when their Space is deleted). */
  includeLinked?: boolean;
}

/**
 * Archives tabs and then closes them. Returns what was closed; a tab that
 * would not close is left open and its entry is removed again.
 */
export function archiveAndClose(tabIds: readonly number[], reason: ArchiveReason, options: CloseOptions = {}): Promise<ClosedTab[]> {
  if (tabIds.length === 0) return Promise.resolve([]);
  return withLock(CLOSING_LOCK, () => closeLocked(tabIds, reason, options));
}

async function closeLocked(tabIds: readonly number[], reason: ArchiveReason, options: CloseOptions): Promise<ClosedTab[]> {
  const [doc, live] = await Promise.all([loadDocument(), loadLive()]);
  const now = Date.now();
  const plan: { record: LiveTab; entry: ArchiveEntry | null }[] = [];
  for (const id of tabIds) {
    const record = live.tabs[id];
    if (!record || record.closing) continue;
    const wanted = isArchivable(record.url) && (options.includeLinked || !restsOnItem(record, doc));
    plan.push({ record, entry: wanted ? makeEntry(record, doc, reason, now) : null });
  }
  if (plan.length === 0) return [];

  // 1. The entries, before anything is closed.
  await addArchiveEntries(plan.flatMap((step) => (step.entry ? [step.entry] : [])));
  // 2. Mark the tabs, so their "closed" events are not taken for the user closing them.
  await updateLive((state) => {
    for (const step of plan) {
      const record = state.tabs[step.record.id];
      if (record) record.closing = step.entry?.id ?? NO_ENTRY;
    }
  });
  // 3. Close.
  const failed = new Set(await closeTabs(plan.map((step) => step.record.id)));
  if (failed.size > 0) {
    await removeArchiveEntries(plan.flatMap((step) => (failed.has(step.record.id) && step.entry ? [step.entry.id] : [])));
    await updateLive((state) => {
      for (const id of failed) delete state.tabs[id]?.closing;
    });
  }
  return plan
    .filter((step) => !failed.has(step.record.id))
    .map(({ record, entry }) => ({
      url: record.url,
      title: record.title,
      spaceId: record.spaceId,
      itemId: record.itemId,
      ...(record.half ? { half: record.half } : {}),
      windowId: record.windowId,
      entryId: entry?.id ?? null,
    }));
}

/** The user closed a tab themselves: it enters the archive too (F8 requirement 5). */
export async function archiveClosedByHand(record: LiveTab): Promise<ArchiveEntry | null> {
  if (!isArchivable(record.url)) return null;
  const doc = await loadDocument();
  if (restsOnItem(record, doc)) return null;
  const entry = makeEntry(record, doc, 'manual', Date.now());
  await addArchiveEntries([entry]);
  return entry;
}

/** Archives tabs that vanished with their window and did not come back. */
export async function flushOrphans(now = Date.now()): Promise<number> {
  const due = await updateLive((state) => {
    const ready = state.orphans.filter((orphan) => now - orphan.since >= ORPHAN_GRACE_MS);
    if (ready.length > 0) state.orphans = state.orphans.filter((orphan) => now - orphan.since < ORPHAN_GRACE_MS);
    return ready;
  });
  if (due.length === 0) return 0;
  const doc = await loadDocument();
  const entries = due
    .filter((orphan) => isArchivable(orphan.url) && !restsOnItem(orphan, doc))
    .map((orphan) => ({ ...makeEntry(orphan, doc, 'manual', orphan.since) }));
  await addArchiveEntries(entries);
  return entries.length;
}

/**
 * The auto-archive check (F8 requirements 1 to 3). A tab is due when it has
 * not been viewed for its Space's period. Never archived: favorites, pinned
 * items, the active tab of each window, and tabs pinned in the browser's strip.
 */
export async function runAutoArchive(now = Date.now()): Promise<number> {
  const doc = await loadDocument();
  if (!isModuleOn(doc.settings, 'autoArchive')) return 0;
  const tabs = await chrome.tabs.query({});
  const byId = new Map(tabs.filter((tab) => tab.id !== undefined && !tab.incognito).map((tab) => [tab.id as number, tab]));

  const live = await updateLive((state) => {
    // Whatever is on screen right now has been viewed right now.
    for (const tab of byId.values()) {
      const record = state.tabs[tab.id as number];
      if (record && tab.active) record.lastViewed = now;
    }
    return state;
  });

  const due: number[] = [];
  for (const record of Object.values(live.tabs)) {
    const tab = byId.get(record.id);
    const space = findSpace(doc, record.spaceId);
    if (!tab || !space || record.closing || tab.pinned) continue;
    if (live.windows[record.windowId]?.kind !== 'normal') continue;
    const lastViewed = Math.max(record.lastViewed, typeof tab.lastAccessed === 'number' ? tab.lastAccessed : 0);
    if (isDue({ lastViewed, active: tab.active, linked: record.itemId !== null }, space.archivePeriod, now)) due.push(record.id);
  }
  return (await archiveAndClose(due, 'auto')).length;
}

/** Archives and closes mini windows nobody has used for the configured time (F5 requirement 6). */
export async function archiveIdleMiniWindows(now = Date.now()): Promise<number> {
  const [doc, live] = await Promise.all([loadDocument(), loadLive()]);
  if (!isModuleOn(doc.settings, 'miniWindow')) return 0;
  const hours = settingValue(doc.settings, 'miniWindowIdleHours');
  const idle = Object.values(live.windows).filter((win) => win.kind === 'mini' && isMiniWindowIdle(win.lastUsed ?? now, hours, now));
  let closed = 0;
  for (const win of idle) {
    const tabIds = Object.values(live.tabs)
      .filter((tab) => tab.windowId === win.id)
      .map((tab) => tab.id);
    if (tabIds.length === 0) {
      await chrome.windows.remove(win.id).catch(() => undefined);
      continue;
    }
    closed += (await archiveAndClose(tabIds, 'miniWindow')).length;
  }
  return closed;
}

/** Clear: archives every open tab of a Space except each window's active tab and the pinned ones (F4 requirement 8). */
export async function clearSpace(spaceId: Id): Promise<ClosedTab[]> {
  const live = await loadLive();
  const tabs = await chrome.tabs.query({});
  const active = new Set(tabs.filter((tab) => tab.active).map((tab) => tab.id));
  const ids = Object.values(live.tabs)
    .filter((record) => record.spaceId === spaceId && record.itemId === null && !active.has(record.id) && live.windows[record.windowId]?.kind === 'normal')
    .map((record) => record.id);
  return archiveAndClose(ids, 'clear');
}

export interface RestoreTarget {
  kind: 'space' | 'miniWindow';
  spaceId: Id | null;
}

/** Where a restored entry opens: its own Space, unless a routing rule says otherwise (F8 requirement 8). */
export function restoreTarget(entry: ArchiveEntry, doc: LifeboatDocument, live: LiveState, windowId?: number | null): RestoreTarget {
  if (isModuleOn(doc.settings, 'routing')) {
    const result = route({ url: entry.url, sourceApp: null, rules: doc.rules, spaceIds: doc.spaces.map((s) => s.id), fallback: doc.routingFallback });
    if (result.ruleId !== null && result.kind === 'space' && validSpaceId(doc, result.value)) return { kind: 'space', spaceId: result.value };
    if (result.ruleId !== null && result.kind === 'miniWindow' && isModuleOn(doc.settings, 'miniWindow') && settingValue(doc.settings, 'miniWindowEnabled')) {
      return { kind: 'miniWindow', spaceId: null };
    }
  }
  return { kind: 'space', spaceId: validSpaceId(doc, entry.spaceId) ?? activeSpaceOf(live, doc, windowId) };
}

export async function takeArchiveEntry(id: Id): Promise<ArchiveEntry | undefined> {
  return getArchiveEntry(id);
}

export async function deleteArchiveEntry(id: Id): Promise<void> {
  await removeArchiveEntries([id]);
}

export async function emptyArchive(): Promise<void> {
  await clearArchive();
}

/** Applies the retention period, at most once an hour. */
export async function pruneArchiveIfDue(now = Date.now()): Promise<number> {
  const device = await loadDevice();
  if (device.lastArchivePrune && now - device.lastArchivePrune < PRUNE_EVERY_MS) return 0;
  const doc = await loadDocument();
  const removed = await pruneArchive(settingValue(doc.settings, 'archiveRetentionDays'), now);
  await updateDevice((state) => {
    state.lastArchivePrune = now;
  });
  return removed;
}
