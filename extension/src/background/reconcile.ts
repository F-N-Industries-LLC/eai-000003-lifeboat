/**
 * Brings the stored live state into line with what the browser actually has
 * open. Pure: it takes the old state, a snapshot of the browser and the
 * document, and returns the new state.
 *
 * Within one browser session ids are stable and records are matched by id.
 * After a restart every tab, group and window has a new id, so records are
 * re-keyed: tabs by address (in window and tab order), windows by where their
 * tabs went, groups by their title or by the Space most of their tabs were in.
 * Records that match nothing become orphans for a short while, in case the
 * browser is still restoring its session, and are archived after that
 * (src/background/archive.ts), so a tab is never lost.
 */
import type { Id, LifeboatDocument } from '../core/model';
import type { SpaceLayout } from '../platform/capabilities';
import type { LiveState, LiveTab, LiveWindow, OrphanTab } from './state';
import { emptyLive, firstSpace, groupTitle, isOwnWindow, validSpaceId } from './state';

export interface SnapshotTab {
  id: number;
  windowId: number;
  index: number;
  url: string;
  title: string;
  active: boolean;
  pinned: boolean;
  groupId: number;
  lastAccessed?: number;
  /** The browser's Split View the tab is in; left out when it is in none. */
  splitId?: number;
}

export interface SnapshotWindow {
  id: number;
  type: string;
  focused: boolean;
  tabs: SnapshotTab[];
}

export interface SnapshotGroup {
  id: number;
  windowId: number;
  title: string;
  collapsed: boolean;
}

/** Normal and popup windows that are not private, with their tabs, and every tab group. */
export interface Snapshot {
  windows: SnapshotWindow[];
  groups: SnapshotGroup[];
}

export interface ReconcileOptions {
  /** The stored state belongs to this browser session, so its ids can be trusted. */
  sameSession: boolean;
  session: string | null;
  layout: SpaceLayout;
  now: number;
}

export interface ReconcileResult {
  live: LiveState;
  /** Archive entries written for tabs that turned out to still be open; they must be removed. */
  staleEntries: Id[];
}

const NO_GROUP = -1;

function validItemId(doc: LifeboatDocument, id: Id | null | undefined): Id | null {
  return id && doc.items.some((item) => item.id === id && item.kind !== 'folder') ? id : null;
}

export function reconcile(previous: LiveState, snapshot: Snapshot, doc: LifeboatDocument, options: ReconcileOptions): ReconcileResult {
  const { sameSession, now, layout } = options;
  const next: LiveState = {
    ...emptyLive(),
    session: options.session,
    activeSpaceId: validSpaceId(doc, previous.activeSpaceId),
    pending: (previous.pending ?? []).filter((entry) => entry.expires > now),
  };
  const staleEntries: Id[] = [];

  const currentTabs = snapshot.windows.flatMap((w) => [...w.tabs].sort((a, b) => a.index - b.index));
  const oldRecords = Object.values(previous.tabs);
  const taken = new Set<LiveTab>();
  const matched = new Map<number, LiveTab>();

  // 1. Same id. Within a session that is the whole story; after a restart it
  //    only counts when the address agrees too (an extension reload keeps ids).
  const oldById = new Map(oldRecords.map((record) => [record.id, record]));
  for (const tab of currentTabs) {
    const old = oldById.get(tab.id);
    if (old && (sameSession || old.url === tab.url)) {
      matched.set(tab.id, old);
      taken.add(old);
    }
  }

  // 2. By address, in window and tab order, among the records still free; then among orphans.
  const byUrl = new Map<string, LiveTab[]>();
  for (const record of [...oldRecords].sort((a, b) => a.windowId - b.windowId || a.index - b.index)) {
    if (taken.has(record) || sameSession) continue;
    const queue = byUrl.get(record.url);
    if (queue) queue.push(record);
    else byUrl.set(record.url, [record]);
  }
  const orphans = [...previous.orphans];
  for (const tab of currentTabs) {
    if (matched.has(tab.id) || !tab.url) continue;
    const old = byUrl.get(tab.url)?.shift();
    if (old) {
      matched.set(tab.id, old);
      taken.add(old);
      continue;
    }
    const at = orphans.findIndex((orphan) => orphan.url === tab.url);
    if (at >= 0) {
      const [orphan] = orphans.splice(at, 1) as [OrphanTab];
      matched.set(tab.id, orphan);
    }
  }

  // 3. Whatever matched nothing is kept aside, never dropped.
  for (const record of oldRecords) {
    if (taken.has(record)) continue;
    if (record.closing) continue; // Lifeboat closed it and its archive entry is already written.
    orphans.push({ ...record, since: now });
  }
  // After a restart, orphans from the old session get a fresh grace period.
  next.orphans = sameSession ? orphans : orphans.map((orphan) => ({ ...orphan, since: now }));

  // 4. Windows: by id, or after a restart by where most of their tabs came from.
  const oldToNewTab = new Map<number, number>();
  for (const [newId, old] of matched) oldToNewTab.set(old.id, newId);
  const windowFor = new Map<number, LiveWindow>();
  if (sameSession) {
    for (const w of snapshot.windows) {
      const old = previous.windows[w.id];
      if (old) windowFor.set(w.id, old);
    }
  } else {
    const votes: { newId: number; oldId: number; count: number }[] = [];
    for (const w of snapshot.windows) {
      const tally = new Map<number, number>();
      for (const tab of w.tabs) {
        const old = matched.get(tab.id);
        if (old) tally.set(old.windowId, (tally.get(old.windowId) ?? 0) + 1);
      }
      for (const [oldId, count] of tally) votes.push({ newId: w.id, oldId, count });
    }
    votes.sort((a, b) => b.count - a.count);
    const usedOld = new Set<number>();
    for (const vote of votes) {
      if (windowFor.has(vote.newId) || usedOld.has(vote.oldId)) continue;
      const old = previous.windows[vote.oldId];
      if (!old) continue;
      windowFor.set(vote.newId, old);
      usedOld.add(vote.oldId);
    }
  }

  for (const w of snapshot.windows) {
    const old = windowFor.get(w.id);
    const kind = old?.kind ?? (w.type === 'normal' ? 'normal' : 'tool');
    // A popup Lifeboat did not open (a site's sign-in window, say) is left alone.
    if (!old && w.type !== 'normal') continue;
    const present = new Set(w.tabs.map((tab) => tab.id));
    const mru = (old?.mru ?? [])
      .map((id) => (sameSession ? id : oldToNewTab.get(id)))
      .filter((id): id is number => id !== undefined && present.has(id));
    const active = w.tabs.find((tab) => tab.active);
    if (active && mru[0] !== active.id) mru.unshift(active.id);
    next.windows[w.id] = {
      id: w.id,
      kind,
      activeSpaceId: kind === 'normal' ? validSpaceId(doc, old?.activeSpaceId) : null,
      mru: [...new Set(mru)],
      ...(old?.lastUsed !== undefined ? { lastUsed: old.lastUsed } : kind === 'mini' ? { lastUsed: now } : {}),
      ...(old?.origin ? { origin: old.origin } : {}),
    };
    if (w.focused) next.lastFocusedWindowId = w.id;
  }
  if (next.lastFocusedWindowId === null && sameSession && previous.lastFocusedWindowId !== null && next.windows[previous.lastFocusedWindowId]) {
    next.lastFocusedWindowId = previous.lastFocusedWindowId;
  }

  // 5. Groups: the stored binding, or the group's title, or where most of its tabs were.
  const titles = new Map<string, Id>();
  for (const space of doc.spaces) {
    titles.set(groupTitle(space).trim().toLowerCase(), space.id);
    if (!titles.has(space.name.trim().toLowerCase())) titles.set(space.name.trim().toLowerCase(), space.id);
  }
  for (const group of snapshot.groups) {
    if (!next.windows[group.windowId] || next.windows[group.windowId]?.kind !== 'normal') continue;
    let spaceId = sameSession ? validSpaceId(doc, previous.groups[group.id]) : null;
    if (!spaceId) spaceId = titles.get(group.title.trim().toLowerCase()) ?? null;
    if (!spaceId) {
      const tally = new Map<Id, number>();
      for (const tab of currentTabs) {
        if (tab.groupId !== group.id) continue;
        const old = validSpaceId(doc, matched.get(tab.id)?.spaceId);
        if (old) tally.set(old, (tally.get(old) ?? 0) + 1);
      }
      spaceId = [...tally.entries()].sort((a, b) => b[1] - a[1])[0]?.[0] ?? null;
    }
    if (spaceId) next.groups[group.id] = spaceId;
  }

  // 6. Each window's Space: what it had; else the Space of its active tab; else the last used; else the first.
  const fallbackSpace = next.activeSpaceId ?? firstSpace(doc)?.id ?? null;
  for (const w of snapshot.windows) {
    const win = next.windows[w.id];
    if (!win || win.kind !== 'normal') continue;
    const active = w.tabs.find((tab) => tab.active);
    const ofActive = active
      ? ((active.groupId !== NO_GROUP ? next.groups[active.groupId] : undefined) ?? validSpaceId(doc, matched.get(active.id)?.spaceId))
      : null;
    if (layout === 'groups') {
      // In a shared window the active Space follows the active tab.
      win.activeSpaceId = (active && !active.pinned ? ofActive : null) ?? win.activeSpaceId ?? fallbackSpace;
    } else {
      win.activeSpaceId = win.activeSpaceId ?? ofActive ?? fallbackSpace;
    }
  }
  // A group that still has no Space takes its window's.
  for (const group of snapshot.groups) {
    const win = next.windows[group.windowId];
    if (win?.kind === 'normal' && !next.groups[group.id] && win.activeSpaceId) next.groups[group.id] = win.activeSpaceId;
  }

  // 7. Tabs.
  for (const w of snapshot.windows) {
    const win = next.windows[w.id];
    if (!win || isOwnWindow(win.kind)) continue;
    for (const tab of w.tabs) {
      const old = matched.get(tab.id);
      if (old?.closing) staleEntries.push(old.closing);
      let spaceId: Id | null;
      if (win.kind === 'mini' || tab.pinned) spaceId = null;
      else if (layout === 'windows') spaceId = win.activeSpaceId;
      else if (tab.groupId !== NO_GROUP) spaceId = next.groups[tab.groupId] ?? validSpaceId(doc, old?.spaceId) ?? win.activeSpaceId;
      else spaceId = validSpaceId(doc, old?.spaceId) ?? win.activeSpaceId;

      const seen = Math.max(old?.lastViewed ?? 0, tab.lastAccessed ?? 0);
      const record: LiveTab = {
        id: tab.id,
        windowId: w.id,
        index: tab.index,
        url: tab.url || old?.url || '',
        title: tab.title || old?.title || '',
        spaceId,
        itemId: validItemId(doc, old?.itemId),
        lastViewed: tab.active || seen === 0 ? now : seen,
        // A tab first seen here was already open: routing is for newly opened tabs.
        routed: old?.routed ?? true,
      };
      if (old?.half && record.itemId) record.half = old.half;
      if (tab.splitId !== undefined) record.splitId = tab.splitId;
      next.tabs[tab.id] = record;
    }
  }

  const focused = next.lastFocusedWindowId !== null ? next.windows[next.lastFocusedWindowId] : undefined;
  if (focused?.kind === 'normal' && focused.activeSpaceId) next.activeSpaceId = focused.activeSpaceId;
  if (!next.activeSpaceId) next.activeSpaceId = fallbackSpace;
  return { live: next, staleEntries };
}
