/**
 * Keeps the live state in step with the browser. Each function here is the
 * whole handler for one browser event: it reads storage, makes its change and
 * writes storage, so it is safe when the service worker has just been started
 * for this one event, and safe to run twice (constitution 9).
 */
import { recordPageTitle } from '../core/document';
import { isAddressTitle, normalizeUrl } from '../core/url';
import { newId } from '../core/util';
import { capabilities } from '../platform/capabilities';
import { removeArchiveEntries } from '../storage/archive-db';
import { KEYS } from '../storage/keys';
import { loadDocument, readSession, updateDocument, withLock, writeSession } from '../storage/store';
import { getTab, getWindow, NO_GROUP, splitIdOf, takeSnapshot, tabUrl } from './browser';
import { reconcile } from './reconcile';
import type { LiveState, LiveTab } from './state';
import { groupTitle, isOwnWindow, layoutOf, loadLive, updateLive, validSpaceId } from './state';

const MRU_LENGTH = 50;

/**
 * Full reconciliation with the browser. Run when the worker starts for the
 * first time in a browser session, when the extension is installed or updated,
 * on every alarm tick, and whenever the sidebar opens. Idempotent.
 */
/** Held while tabs are being archived and closed, and during a full sync, so neither sees the other half-done. */
export const CLOSING_LOCK = 'closing';

export function syncLive(): Promise<LiveState> {
  return withLock(CLOSING_LOCK, syncLocked);
}

async function syncLocked(): Promise<LiveState> {
  const [doc, snapshot] = await Promise.all([loadDocument(), takeSnapshot()]);
  const hasSession = capabilities().sessionStorage;
  let stamp = hasSession ? await readSession<string>(KEYS.session) : undefined;
  const fresh = hasSession && !stamp;
  if (fresh) {
    stamp = newId();
    await writeSession(KEYS.session, stamp);
  }
  let stale: string[] = [];
  const live = await updateLive((state) => {
    // Without session storage, `markNewSession` clears the stamp when the browser starts.
    const sameSession = hasSession ? !fresh && state.session === stamp : state.session !== null;
    const result = reconcile(state, snapshot, doc, {
      sameSession,
      session: stamp ?? state.session ?? newId(),
      layout: layoutOf(doc),
      now: Date.now(),
    });
    stale = result.staleEntries;
    Object.assign(state, result.live);
    return result.live;
  });
  // An archive entry was written for a tab that is still open: the close did not happen.
  if (stale.length > 0) await removeArchiveEntries(stale.filter((id) => id.includes('-')));
  return live;
}

/** Called when the browser itself starts: every id stored so far is from an earlier session. */
export async function markNewSession(): Promise<void> {
  await updateLive((state) => {
    state.session = null;
  });
}

/** Makes sure a full sync has happened in this browser session before an event is handled. */
export async function ensureSynced(): Promise<void> {
  const live = await loadLive();
  if (capabilities().sessionStorage) {
    const stamp = await readSession<string>(KEYS.session);
    if (stamp && live.session === stamp) return;
  } else if (live.session !== null) {
    return;
  }
  await syncLive();
}

// ───────────────────────────── tabs ─────────────────────────────

export interface CreatedTab {
  record: LiveTab;
  /** Lifeboat opened this tab itself. */
  expected: boolean;
}

/** A tab appeared. Returns its record, or null when the tab is not one Lifeboat tracks. */
export async function tabCreated(tab: chrome.tabs.Tab): Promise<CreatedTab | null> {
  if (tab.id === undefined || tab.incognito) return null;
  const id = tab.id;
  const doc = await loadDocument();
  const known = (await loadLive()).windows[tab.windowId];
  // The window may be newer than our state: ask the browser what it is.
  const win = known ? null : await getWindow(tab.windowId);
  if (!known && (!win || win.type !== 'normal')) return null; // A popup Lifeboat did not open.
  // Vivaldi 8.3 reports the page in its side panel (Lifeboat's own sidebar among them) as a tab of
  // the window, with an id and an index, that the window does not list: not one of the user's tabs.
  const listed = await chrome.tabs.query({ windowId: tab.windowId }).catch(() => null);
  if (listed && !listed.some((other) => other.id === id)) return null;
  const layout = layoutOf(doc);
  const now = Date.now();

  return updateLive((state) => {
    let liveWindow = state.windows[tab.windowId];
    if (!liveWindow) {
      liveWindow = { id: tab.windowId, kind: 'normal', activeSpaceId: validSpaceId(doc, state.activeSpaceId), mru: [] };
      state.windows[tab.windowId] = liveWindow;
    }
    if (isOwnWindow(liveWindow.kind)) return null;
    const existing = state.tabs[id];
    if (existing) return { record: existing, expected: existing.routed };

    const url = tabUrl(tab);
    state.pending = state.pending.filter((p) => p.expires > now);
    const pendingAt = state.pending.findIndex((p) => (p.url === '' ? !/^https?:/i.test(url) : url !== '' && normalizeUrl(p.url) === normalizeUrl(url)));
    const pending = pendingAt >= 0 ? state.pending.splice(pendingAt, 1)[0] : undefined;
    // A page that was closed moments ago and is back (reopen closed tab, session restore).
    const orphanAt = pending || !url ? -1 : state.orphans.findIndex((orphan) => orphan.url === url);
    const orphan = orphanAt >= 0 ? state.orphans.splice(orphanAt, 1)[0] : undefined;

    let spaceId: string | null;
    if (liveWindow.kind === 'mini' || tab.pinned) spaceId = null;
    else if (pending) spaceId = validSpaceId(doc, pending.spaceId) ?? liveWindow.activeSpaceId;
    else if (layout === 'windows') spaceId = liveWindow.activeSpaceId;
    else if ((tab.groupId ?? NO_GROUP) !== NO_GROUP && state.groups[tab.groupId]) spaceId = state.groups[tab.groupId] as string;
    else spaceId = validSpaceId(doc, orphan?.spaceId) ?? liveWindow.activeSpaceId;

    const itemId = pending?.itemId ?? orphan?.itemId ?? null;
    const record: LiveTab = {
      id,
      windowId: tab.windowId,
      index: tab.index,
      url,
      title: tab.title ?? '',
      spaceId,
      itemId: itemId && doc.items.some((item) => item.id === itemId) ? itemId : null,
      lastViewed: now,
      routed: Boolean(pending) || liveWindow.kind === 'mini',
    };
    const half = pending?.half ?? orphan?.half;
    if (half && record.itemId) record.half = half;
    const splitId = splitIdOf(tab);
    if (splitId !== undefined) record.splitId = splitId;
    state.tabs[id] = record;
    return { record, expected: Boolean(pending) };
  });
}

export interface TabChange {
  record: LiveTab;
  /** The tab's Space changed because the tab changed group. */
  spaceChanged: boolean;
  /** The address is known for the first time since the tab opened. */
  urlArrived: boolean;
  /** The tab was pinned in the browser's own strip and no longer is. */
  unpinned: boolean;
}

/** A tab's address, title, group or pinned state changed. */
export async function tabUpdated(tabId: number, change: chrome.tabs.OnUpdatedInfo, tab: chrome.tabs.Tab): Promise<TabChange | null> {
  if (tab.incognito) return null;
  const splitChange = (change as { splitViewId?: number }).splitViewId;
  const relevant = change.url !== undefined || change.title !== undefined || change.groupId !== undefined || change.pinned !== undefined || splitChange !== undefined;
  if (!relevant) return null;
  if (!(await loadLive()).tabs[tabId]) {
    const created = await tabCreated(tab);
    if (!created) return null;
  }
  const doc = await loadDocument();
  const layout = layoutOf(doc);
  // A group change is acted on only if it still holds: Opera 141 puts a tab in a group for a moment
  // when asked for a group of one tab, and takes it out again; the first report would otherwise move
  // the tab to the Space on show.
  const joined = change.groupId !== undefined && change.groupId !== NO_GROUP && (await getTab(tabId))?.groupId === change.groupId;

  const result = await updateLive((state): TabChange | null => {
    const record = state.tabs[tabId];
    if (!record) return null;
    const win = state.windows[record.windowId];
    let spaceChanged = false;
    // Only a tab Lifeboat knew as pinned (no Space) has really been unpinned: a `pinned: false` in a
    // change report for any other tab moves nothing.
    const unpinned = change.pinned === false && win?.kind === 'normal' && record.spaceId === null;
    const hadUrl = /^https?:/i.test(record.url);
    if (change.url !== undefined) record.url = change.url;
    if (change.title !== undefined) record.title = change.title;
    if (splitChange !== undefined) {
      if (splitChange >= 0) record.splitId = splitChange;
      else delete record.splitId;
    }
    if (change.url && !record.routed) {
      // The address was not known when the tab appeared; it may be one Lifeboat opened itself.
      const now = Date.now();
      const at = state.pending.findIndex((p) => p.expires > now && p.url !== '' && normalizeUrl(p.url) === normalizeUrl(change.url));
      const pending = at >= 0 ? state.pending.splice(at, 1)[0] : undefined;
      if (pending) {
        record.routed = true;
        record.spaceId = validSpaceId(doc, pending.spaceId) ?? record.spaceId;
        if (pending.itemId && doc.items.some((item) => item.id === pending.itemId)) {
          record.itemId = pending.itemId;
          if (pending.half) record.half = pending.half;
        }
      }
    }
    if (win?.kind === 'normal') {
      if (change.pinned === true) record.spaceId = null;
      if (change.pinned === false && record.spaceId === null) record.spaceId = win.activeSpaceId;
      if (joined && layout === 'groups' && change.groupId !== undefined && !tab.pinned) {
        let owner = validSpaceId(doc, state.groups[change.groupId]);
        if (!owner) {
          // A group Lifeboat has not seen yet belongs to the Space the window is showing.
          owner = win.activeSpaceId;
          if (owner) state.groups[change.groupId] = owner;
        }
        if (owner && record.spaceId !== owner) {
          record.spaceId = owner;
          spaceChanged = true;
        }
      }
    }
    return { record: { ...record }, spaceChanged, unpinned, urlArrived: change.url !== undefined && !hadUrl && /^https?:/i.test(record.url) };
  });
  if (!result) return null;

  // Keep a pinned item's title fresh while its tab is on the pinned address.
  const { record } = result;
  // A title that is only the address means the page is still loading, or failed to load: not its title.
  if (change.title && record.itemId && !isAddressTitle(change.title, record.url)) {
    const item = doc.items.find((i) => i.id === record.itemId);
    const pinnedUrl = record.half === 2 ? item?.secondUrl : item?.url;
    if (item && record.half !== 2 && item.title !== change.title && normalizeUrl(pinnedUrl) === normalizeUrl(record.url)) {
      await updateDocument((draft) => recordPageTitle(draft, item.id, change.title as string));
    }
  }
  return result;
}

/** The user switched tabs in a window. */
export async function tabActivated(tabId: number, windowId: number): Promise<void> {
  const now = Date.now();
  await updateLive((state) => {
    const win = state.windows[windowId];
    if (!win) return;
    const previous = win.mru[0];
    // Leaving a tab counts as having looked at it until now.
    if (previous !== undefined && state.tabs[previous]) (state.tabs[previous] as LiveTab).lastViewed = now;
    const record = state.tabs[tabId];
    if (record) record.lastViewed = now;
    win.mru = [tabId, ...win.mru.filter((id) => id !== tabId)].slice(0, MRU_LENGTH);
    if (win.kind === 'mini') win.lastUsed = now;
  });
}

export interface RemovedTab {
  record: LiveTab;
  /** The tab went because the user closed it, not Lifeboat and not a closing window. */
  byHand: boolean;
}

/** A tab closed. */
export async function tabRemoved(tabId: number, info: { windowId: number; isWindowClosing: boolean }): Promise<RemovedTab | null> {
  const now = Date.now();
  return updateLive((state) => {
    const record = state.tabs[tabId];
    for (const win of Object.values(state.windows)) win.mru = win.mru.filter((id) => id !== tabId);
    if (!record) return null;
    delete state.tabs[tabId];
    // A tab that ended its life in one of Lifeboat's own windows (a Peek preview, the command bar) was not the user's.
    const kind = state.windows[info.windowId]?.kind;
    if (isOwnWindow(kind)) return null;
    if (record.closing) return { record, byHand: false };
    if (info.isWindowClosing) {
      // The whole window is going, perhaps the whole browser. Keep the record
      // for a while: if the browser restores the tab, it is matched again; if
      // not, it is archived (src/background/archive.ts, flushOrphans).
      state.orphans.push({ ...record, since: now });
      return { record, byHand: false };
    }
    return { record, byHand: true };
  });
}

/** Tabs were reordered in a window, or a tab arrived from another window. */
export async function refreshWindowTabs(windowId: number): Promise<void> {
  const tabs = await chrome.tabs.query({ windowId }).catch(() => [] as chrome.tabs.Tab[]);
  if (tabs.length === 0) return;
  const doc = await loadDocument();
  const layout = layoutOf(doc);
  await updateLive((state) => {
    const win = state.windows[windowId];
    for (const tab of tabs) {
      if (tab.id === undefined) continue;
      const record = state.tabs[tab.id];
      if (!record) continue;
      const arrived = record.windowId !== windowId;
      record.windowId = windowId;
      record.index = tab.index;
      if (!arrived || !win) continue;
      for (const other of Object.values(state.windows)) if (other.id !== windowId) other.mru = other.mru.filter((id) => id !== tab.id);
      if (isOwnWindow(win.kind)) {
        // Moved into one of Lifeboat's own windows (a Peek preview): no longer one of the user's tabs.
        delete state.tabs[tab.id];
        continue;
      }
      if (win.kind === 'mini') record.spaceId = null;
      else if (win.kind === 'normal' && !tab.pinned && (layout === 'windows' || record.spaceId === null)) record.spaceId = win.activeSpaceId;
    }
  });
}

export async function tabReplaced(addedTabId: number, removedTabId: number): Promise<void> {
  await updateLive((state) => {
    const record = state.tabs[removedTabId];
    if (!record) return;
    delete state.tabs[removedTabId];
    state.tabs[addedTabId] = { ...record, id: addedTabId };
    for (const win of Object.values(state.windows)) win.mru = win.mru.map((id) => (id === removedTabId ? addedTabId : id));
  });
}

// ───────────────────────────── windows ─────────────────────────────

export async function windowCreated(window: chrome.windows.Window): Promise<void> {
  if (window.id === undefined || window.incognito || window.type !== 'normal') return;
  const id = window.id;
  const doc = await loadDocument();
  await updateLive((state) => {
    if (state.windows[id]) return;
    state.windows[id] = { id, kind: 'normal', activeSpaceId: validSpaceId(doc, state.activeSpaceId), mru: [] };
  });
}

export async function windowRemoved(windowId: number): Promise<void> {
  await updateLive((state) => {
    delete state.windows[windowId];
    if (state.lastFocusedWindowId === windowId) state.lastFocusedWindowId = null;
  });
}

export async function windowFocused(windowId: number): Promise<void> {
  if (windowId < 0) return; // No browser window has focus.
  const now = Date.now();
  await updateLive((state) => {
    const win = state.windows[windowId];
    if (!win) return;
    if (win.kind === 'normal') {
      state.lastFocusedWindowId = windowId;
      if (win.activeSpaceId) state.activeSpaceId = win.activeSpaceId;
    }
    if (win.kind === 'mini') win.lastUsed = now;
    const active = win.mru[0];
    if (active !== undefined && state.tabs[active]) (state.tabs[active] as LiveTab).lastViewed = now;
  });
}

// ───────────────────────────── tab groups ─────────────────────────────

export async function groupCreated(group: chrome.tabGroups.TabGroup): Promise<void> {
  const doc = await loadDocument();
  await updateLive((state) => {
    if (state.groups[group.id]) return;
    const win = state.windows[group.windowId];
    if (!win || win.kind !== 'normal') return;
    const title = (group.title ?? '').trim().toLowerCase();
    const named = title ? doc.spaces.find((space) => groupTitle(space).trim().toLowerCase() === title || space.name.trim().toLowerCase() === title) : undefined;
    const owner = named?.id ?? win.activeSpaceId;
    if (owner) state.groups[group.id] = owner;
  });
}

export async function groupRemoved(group: chrome.tabGroups.TabGroup): Promise<void> {
  await updateLive((state) => {
    delete state.groups[group.id];
  });
}
