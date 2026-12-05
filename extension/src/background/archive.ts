/**
 * The archive at work (F8): closing tabs with an entry written first, the
 * periodic auto-archive check, Clear, restoring, and retention.
 *
 * The order is the rule: the archive entry is written, then the tab is closed.
 * If the close fails, the entry is removed. If the worker stops between the
 * two steps, the next sync finds the tab still open and removes the entry
 * (constitution 8: never lose a tab).
 */
import type { TabCandidate } from '../core/archive-policy';
import { dueGroups, isMiniWindowIdle } from '../core/archive-policy';
import { findItem, findSpace } from '../core/document';
import type { ArchiveEntry, ArchiveReason, Id, LifeboatDocument } from '../core/model';
import { isModuleOn, settingValue, UNDO_WINDOW_MS } from '../core/model';
import { route } from '../core/routing';
import { normalizeUrl } from '../core/url';
import { newId, toTime } from '../core/util';
import { browserId } from '../platform/browser-id';
import type { UndoInfo } from '../bus/protocol';
import { addArchiveEntries, getArchiveEntry, pruneArchive, removeArchiveEntries, stashArchiveEntries } from '../storage/archive-db';
import { loadDevice, loadDocument, updateDevice, withLock } from '../storage/store';
import { CLOSING_LOCK } from './tracker';
import { closeTabs, isArchivable, splitIdOf } from './browser';
import { record } from './diagnostics';
import type { LiveState, LiveTab } from './state';
import { activeSpaceOf, loadLive, updateLive, validSpaceId } from './state';
import { pushUndo } from './undo';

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
  /**
   * Where the tab stood among its Space's tabs in its window, counting from 0,
   * so that Undo can put it back in place (build document X9.4).
   */
  position?: number;
}

export interface CloseOptions {
  /** Archive linked tabs too, even on their saved address (used when their Space is deleted). */
  includeLinked?: boolean;
  /**
   * Tabs that go together or not at all (the two tabs of a split pair, build
   * document X7): when the first of a group will not close, the rest of the
   * group is left open too.
   */
  together?: readonly (readonly number[])[];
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

  // Where each tab stands among its Space's tabs, read from the tab strip itself before anything moves.
  const positions = new Map<number, number>();
  const strip = await chrome.tabs.query({}).catch(() => [] as chrome.tabs.Tab[]);
  strip.sort((a, b) => a.windowId - b.windowId || a.index - b.index);
  const counters = new Map<string, number>();
  for (const tab of strip) {
    const known = tab.id === undefined ? undefined : live.tabs[tab.id];
    if (!known) continue;
    const key = `${tab.windowId}:${known.spaceId ?? ''}`;
    const at = counters.get(key) ?? 0;
    positions.set(known.id, at);
    counters.set(key, at + 1);
  }

  // 1. The entries, before anything is closed.
  await addArchiveEntries(plan.flatMap((step) => (step.entry ? [step.entry] : [])));
  // 2. Mark the tabs, so their "closed" events are not taken for the user closing them.
  await updateLive((state) => {
    for (const step of plan) {
      const record = state.tabs[step.record.id];
      if (record) record.closing = step.entry?.id ?? NO_ENTRY;
    }
  });
  // 3. Close. A group that goes together stops at its first tab that will not close.
  const planned = new Set(plan.map((step) => step.record.id));
  const grouped = new Set<number>();
  const failed = new Set<number>();
  for (const group of options.together ?? []) {
    const members = group.filter((id) => planned.has(id));
    for (const id of members) grouped.add(id);
    // A group with a tab that is not in the plan (already gone, already closing) is not whole: leave it open.
    let stopped = members.length !== group.length;
    for (const id of members) {
      if (stopped) failed.add(id);
      else if ((await closeTabs([id])).length > 0) {
        failed.add(id);
        stopped = true;
      }
    }
  }
  for (const id of await closeTabs(plan.map((step) => step.record.id).filter((id) => !grouped.has(id)))) failed.add(id);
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
      ...(positions.has(record.id) ? { position: positions.get(record.id) as number } : {}),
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
 * The auto-archive check (F8 requirements 1 to 3, X7). A tab is due when it has
 * not been viewed for its Space's period, by the wall clock: the hours the
 * browser spent quit count. Never archived: favorites, pinned items, the
 * active tab of each window, tabs pinned in the browser's strip, and a tab
 * that is playing sound. The two tabs of a split pair go together or stay.
 */
export async function runAutoArchive(now = Date.now()): Promise<number> {
  const doc = await loadDocument();
  if (!isModuleOn(doc.settings, 'autoArchive')) return 0;
  const tabs = await chrome.tabs.query({});
  const byId = new Map(tabs.filter((tab) => tab.id !== undefined && !tab.incognito).map((tab) => [tab.id as number, tab]));

  const live = await updateLive((state) => {
    // Whatever is on screen right now has been viewed right now, and whatever is playing is in use right now:
    // a tab gets its whole period again from the moment its sound stops (X7).
    for (const tab of byId.values()) {
      const record = state.tabs[tab.id as number];
      if (record && (tab.active || tab.audible === true)) record.lastViewed = now;
    }
    return state;
  });

  const candidates: TabCandidate[] = [];
  for (const record of Object.values(live.tabs)) {
    const tab = byId.get(record.id);
    const space = findSpace(doc, record.spaceId);
    if (!tab || !space || record.closing || tab.pinned) continue;
    if (live.windows[record.windowId]?.kind !== 'normal') continue;
    // Both clocks are wall-clock time kept in storage (ours) or by the browser (its own), so time
    // spent with the browser quit counts as idle time (X7).
    const lastViewed = Math.max(record.lastViewed, typeof tab.lastAccessed === 'number' ? tab.lastAccessed : 0);
    const splitId = splitIdOf(tab);
    candidates.push({
      id: record.id,
      period: space.archivePeriod,
      lastViewed,
      active: tab.active,
      linked: record.itemId !== null,
      // A tab playing sound is in use even when nobody looks at it (X7).
      audible: tab.audible === true,
      splitKey: splitId === undefined ? null : `${tab.windowId}:${splitId}`,
    });
  }
  const groups = dueGroups(candidates, now);
  const closed = (await archiveAndClose(groups.flat(), 'auto', { together: groups.filter((group) => group.length > 1) })).length;
  if (closed > 0) await record('archive.auto', { count: closed, module: 'autoArchive' });
  return closed;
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

/** The tabs Clear would archive: every open tab of a Space except each window's active tab and the pinned ones (F4 requirement 8). */
export async function clearableTabs(spaceId: Id): Promise<number[]> {
  const live = await loadLive();
  const tabs = await chrome.tabs.query({});
  const active = new Set(tabs.filter((tab) => tab.active).map((tab) => tab.id));
  return Object.values(live.tabs)
    .filter((record) => record.spaceId === spaceId && record.itemId === null && record.closing === undefined && !active.has(record.id) && live.windows[record.windowId]?.kind === 'normal')
    .map((record) => record.id);
}

/** Clear: archives what `clearableTabs` lists. */
export async function clearSpace(spaceId: Id): Promise<ClosedTab[]> {
  return archiveAndClose(await clearableTabs(spaceId), 'clear');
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

/** Removes an entry for good: only for an entry whose page is open again (restore). */
export async function deleteArchiveEntry(id: Id): Promise<void> {
  await removeArchiveEntries([id]);
}

/**
 * Deletes entries at the user's request (null: clear the archive), keeping
 * them for Undo's 10 seconds (constitution 8). Returns the Undo offer, or
 * null when nothing was there to delete.
 */
export async function discardArchiveEntries(ids: readonly Id[] | null, label: string, now = Date.now()): Promise<UndoInfo | null> {
  const stashId = newId();
  const taken = await stashArchiveEntries(ids, stashId, now + UNDO_WINDOW_MS);
  if (taken === 0) return null;
  return pushUndo({ label, archiveStash: stashId }, now);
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
