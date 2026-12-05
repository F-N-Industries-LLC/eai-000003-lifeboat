/**
 * How Spaces appear in the browser (F3 as adapted by E1 requirement 3).
 *
 *  - "groups" layout: a Space is a set of tab groups in a window. Entering a
 *    Space expands its groups and collapses the others. The active Space of a
 *    window is the Space of its active tab.
 *  - "windows" layout: each Space has a window of its own. Entering a Space
 *    brings its window forward. Used when the user asks for it, and wherever
 *    the browser has no tab groups.
 *
 * Everything that rearranges tabs runs under one lock, so two events arriving
 * together cannot both create a group for the same Space. The browser's own
 * tab groups and windows do the work; nothing here re-implements them
 * (constitution 4).
 */
import { findSpace, spacesInOrder } from '../core/document';
import { LifeboatError } from '../core/errors';
import type { Id, LifeboatDocument, Space } from '../core/model';
import { settingValue } from '../core/model';
import { capabilities } from '../platform/capabilities';
import { loadDocument, withLock } from '../storage/store';
import { createTabAt, currentNormalWindow, getTab, getWindow, NO_GROUP, splitIdOf, tabUrl, whenNotDragging } from './browser';
import type { LiveState, LiveTab, PendingOpen } from './state';
import { activeSpaceOf, groupColor, groupTitle, layoutOf, loadLive, updateLive, validSpaceId } from './state';

/** Held by everything that rearranges tabs, here and in the Split View module. Not re-entrant. */
export const LAYOUT_LOCK = 'layout';
const PENDING_TTL_MS = 15_000;

function locked<T>(fn: () => Promise<T>): Promise<T> {
  return withLock(LAYOUT_LOCK, fn);
}

function requireSpace(doc: LifeboatDocument, id: Id): Space {
  const space = findSpace(doc, id);
  if (!space) throw new LifeboatError('noSpace', 'That Space no longer exists.');
  return space;
}

function newRecord(tab: chrome.tabs.Tab, spaceId: Id | null, now: number): LiveTab {
  return {
    id: tab.id as number,
    windowId: tab.windowId,
    index: tab.index,
    url: tabUrl(tab),
    title: tab.title ?? '',
    spaceId,
    itemId: null,
    lastViewed: now,
    routed: true,
  };
}

// ───────────────────────────── groups ─────────────────────────────

/**
 * The window's tab groups, with the Space each belongs to. A group Lifeboat has no record of, whose
 * tabs all belong to one Space, is that Space's: Vivaldi 8.3 sends no tab-group events and gives a
 * group a new id when it rearranges it, without its name. Such a group is recorded, and named and
 * coloured after its Space if it has no name. Lock held.
 */
async function windowGroups(windowId: number): Promise<{ groups: chrome.tabGroups.TabGroup[]; live: LiveState }> {
  const [groups, live] = await Promise.all([chrome.tabGroups.query({ windowId }), loadLive()]);
  const unknown = groups.filter((group) => live.groups[group.id] === undefined);
  if (unknown.length === 0) return { groups, live };
  const [tabs, doc] = await Promise.all([chrome.tabs.query({ windowId }), loadDocument()]);
  const found = new Map<number, Space>();
  for (const group of unknown) {
    const spaces = new Set(tabs.filter((tab) => tab.groupId === group.id && tab.id !== undefined).map((tab) => live.tabs[tab.id as number]?.spaceId ?? null));
    const [only] = [...spaces];
    const space = spaces.size === 1 && only ? findSpace(doc, only) : undefined;
    if (space) found.set(group.id, space);
  }
  if (found.size === 0) return { groups, live };
  for (const group of groups) {
    const space = found.get(group.id);
    if (space && !group.title) {
      const updated = await chrome.tabGroups.update(group.id, { title: groupTitle(space), color: groupColor(space.color) }).catch(() => undefined);
      if (updated) Object.assign(group, { title: updated.title, color: updated.color });
    }
  }
  await updateLive((state) => {
    for (const [groupId, space] of found) state.groups[groupId] = space.id;
  });
  return { groups, live: await loadLive() };
}

/**
 * Puts tabs into a Space's own group in a window, creating the group if the
 * Space has none there. Returns the group id, or null when the browser would
 * not do it right now. Must be called with the layout lock held.
 */
async function groupIntoSpace(windowId: number, space: Space, tabIds: number[]): Promise<number | null> {
  if (tabIds.length === 0 || !capabilities().tabGroups) return null;
  const { groups, live } = await windowGroups(windowId);
  const mine = groups.filter((group) => live.groups[group.id] === space.id);
  const wanted = groupTitle(space);
  const main = mine.find((group) => group.title === wanted) ?? mine[0];

  let groupId: number | null;
  if (main) {
    groupId = main.id;
    // Only the tabs not in it yet: Vivaldi 8.3 moves a tab already in the group to its end.
    const inside = new Set((await chrome.tabs.query({ windowId })).filter((tab) => tab.groupId === main.id).map((tab) => tab.id));
    const joining = tabIds.filter((tabId) => !inside.has(tabId));
    if (joining.length > 0) {
      const done = await whenNotDragging(() => chrome.tabs.group({ tabIds: joining as [number, ...number[]], groupId: main.id }));
      if (done === null) return null;
    }
  } else {
    // The Space's other loose tabs in this window join the new group too. Vivaldi 8.3 and Opera 141
    // make no group of a single tab (the call answers with an id, and no group exists), so a
    // Space's second tab is what lets its group form there.
    const strip = (await chrome.tabs.query({ windowId })).sort((a, b) => a.index - b.index);
    const loose = strip
      .filter((tab) => tab.id !== undefined && !tabIds.includes(tab.id) && !tab.pinned && (tab.groupId ?? NO_GROUP) === NO_GROUP && splitIdOf(tab) === undefined)
      .filter((tab) => live.tabs[tab.id as number]?.spaceId === space.id && live.tabs[tab.id as number]?.closing === undefined)
      .map((tab) => tab.id as number);
    // In the order they stand in the strip, so the group keeps it.
    const at = (id: number): number => strip.find((tab) => tab.id === id)?.index ?? Number.MAX_SAFE_INTEGER;
    const ids = [...tabIds, ...loose].sort((a, b) => at(a) - at(b)) as [number, ...number[]];
    const made = await newGroup(windowId, ids);
    if (made === 'busy') return null;
    groupId = made;
    if (groupId === null) {
      // No group: the tabs still belong to the Space in Lifeboat's own record, and settings say why.
      // A tab still in another Space's group leaves it, so the strip does not show it there.
      const grouped = strip.filter((tab) => tab.id !== undefined && tabIds.includes(tab.id) && (tab.groupId ?? NO_GROUP) !== NO_GROUP && live.groups[tab.groupId] !== space.id);
      if (grouped.length > 0) await whenNotDragging(() => chrome.tabs.ungroup(grouped.map((tab) => tab.id as number) as [number, ...number[]])).catch(() => undefined);
      await updateLive((state) => {
        if (ids.length === 1) state.noSingleTabGroups = true;
        for (const tabId of tabIds) {
          const record = state.tabs[tabId];
          if (record) record.spaceId = space.id;
        }
      });
      return null;
    }
    await chrome.tabGroups.update(groupId, { title: wanted, color: groupColor(space.color) }).catch(() => undefined);
  }
  const id = groupId;
  await updateLive((state) => {
    state.groups[id] = space.id;
    for (const tabId of tabIds) {
      const record = state.tabs[tabId];
      if (record) record.spaceId = space.id;
    }
  });
  return id;
}

/** Whether the browser really put the tab in the group it named. */
async function inGroup(tabId: number, groupId: number): Promise<boolean> {
  for (let attempt = 0; attempt < 3; attempt++) {
    if ((await getTab(tabId))?.groupId === groupId) return true;
    // A group that does not exist will not start to: stop asking.
    if (!(await chrome.tabGroups.get(groupId).then(() => true, () => false))) return false;
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  return false;
}

/**
 * Makes a new group of these tabs, and checks that the browser made it: Vivaldi 8.3 and Opera 141
 * answer `tabs.group` for a single tab with a group id and make no group. Tries once more, then
 * gives up for this time only (the next tab of the Space tries again); tab groups stay on.
 * 'busy': the user is dragging a tab, and nothing was tried.
 */
async function newGroup(windowId: number, tabIds: [number, ...number[]]): Promise<number | null | 'busy'> {
  for (let attempt = 0; attempt < 2; attempt++) {
    const groupId = await whenNotDragging(() => chrome.tabs.group({ tabIds, createProperties: { windowId } }));
    if (groupId === null) return 'busy';
    if (await inGroup(tabIds[0], groupId)) return groupId;
  }
  return null;
}

/** Expands the groups of one Space and collapses every other group in the window. Lock held. */
async function showOnly(windowId: number, spaceId: Id): Promise<void> {
  if (!capabilities().tabGroups) return;
  const { groups, live } = await windowGroups(windowId);
  // Expand first: collapsing the group that holds the active tab would make the browser pick another tab.
  for (const group of groups) {
    if (live.groups[group.id] === spaceId && group.collapsed) {
      await whenNotDragging(() => chrome.tabGroups.update(group.id, { collapsed: false })).catch(() => undefined);
    }
  }
  for (const group of groups) {
    if (live.groups[group.id] !== spaceId && !group.collapsed) {
      await whenNotDragging(() => chrome.tabGroups.update(group.id, { collapsed: true })).catch(() => undefined);
    }
  }
}

/** Gathers a window's loose tabs into the groups of the Spaces they belong to. Lock held. */
async function gatherLooseTabs(windowId: number, doc: LifeboatDocument, fallbackSpaceId: Id): Promise<void> {
  if (!capabilities().tabGroups) return;
  const [tabs, live] = await Promise.all([chrome.tabs.query({ windowId }), loadLive()]);
  const bySpace = new Map<Id, number[]>();
  for (const tab of tabs) {
    if (tab.id === undefined || tab.pinned || (tab.groupId ?? NO_GROUP) !== NO_GROUP) continue;
    const spaceId = validSpaceId(doc, live.tabs[tab.id]?.spaceId) ?? fallbackSpaceId;
    const list = bySpace.get(spaceId);
    if (list) list.push(tab.id);
    else bySpace.set(spaceId, [tab.id]);
  }
  for (const [spaceId, ids] of bySpace) {
    const space = findSpace(doc, spaceId);
    if (space) await groupIntoSpace(windowId, space, ids);
  }
}

// ───────────────────────────── entering a Space ─────────────────────────────

export interface ActivateOptions {
  windowId?: number | null;
  /** Make this tab the active one. */
  tabId?: number;
  /** The active tab already changed; only the Space needs to follow it. */
  follow?: boolean;
}

async function activateInGroups(doc: LifeboatDocument, space: Space, options: ActivateOptions): Promise<void> {
  let win = await currentNormalWindow(options.windowId ?? (await loadLive()).lastFocusedWindowId);
  if (!win?.id) {
    win = (await chrome.windows.create({ focused: true })) ?? null;
    if (!win?.id) return;
  }
  const windowId = win.id;
  await updateLive((state) => {
    const existing = state.windows[windowId];
    if (existing) existing.activeSpaceId = space.id;
    else state.windows[windowId] = { id: windowId, kind: 'normal', activeSpaceId: space.id, mru: [] };
    state.activeSpaceId = space.id;
  });
  await gatherLooseTabs(windowId, doc, space.id);

  if (!options.follow) {
    const [tabs, live] = await Promise.all([chrome.tabs.query({ windowId }), loadLive()]);
    const current = tabs.find((tab) => tab.active);
    const mine = tabs.filter((tab) => tab.id !== undefined && live.tabs[tab.id]?.spaceId === space.id && !live.tabs[tab.id]?.closing);
    let target = options.tabId;
    if (target === undefined) {
      if (current && mine.some((tab) => tab.id === current.id)) target = current.id;
      else {
        target = [...mine].sort((a, b) => (live.tabs[b.id as number]?.lastViewed ?? 0) - (live.tabs[a.id as number]?.lastViewed ?? 0))[0]?.id;
      }
    }
    if (target === undefined) {
      // The Space has nothing open here: give it a new tab, so there is something to show.
      const created = await createTabAt({ windowId, active: true });
      if (created.id !== undefined) {
        const id = created.id;
        const now = Date.now();
        await updateLive((state) => {
          state.tabs[id] = { ...(state.tabs[id] ?? newRecord(created, space.id, now)), spaceId: space.id, routed: true };
        });
        await groupIntoSpace(windowId, space, [id]);
      }
    } else if (target !== current?.id) {
      await chrome.tabs.update(target, { active: true }).catch(() => undefined);
    }
  }
  await showOnly(windowId, space.id);
}

async function windowsOfSpace(live: LiveState, spaceId: Id): Promise<number[]> {
  const ids: number[] = [];
  for (const win of Object.values(live.windows)) {
    if (win.kind === 'normal' && win.activeSpaceId === spaceId && (await getWindow(win.id))) ids.push(win.id);
  }
  // The window used last comes first.
  return ids.sort((a, b) => Number(b === live.lastFocusedWindowId) - Number(a === live.lastFocusedWindowId));
}

/** Registers a window as a Space's own, with every tab in it. Lock held. */
async function claimWindow(windowId: number, spaceId: Id): Promise<void> {
  const tabs = await chrome.tabs.query({ windowId }).catch(() => []);
  const now = Date.now();
  await updateLive((state) => {
    const existing = state.windows[windowId];
    state.windows[windowId] = { id: windowId, kind: 'normal', mru: existing?.mru ?? [], activeSpaceId: spaceId };
    state.activeSpaceId = spaceId;
    for (const tab of tabs) {
      if (tab.id === undefined) continue;
      const record = state.tabs[tab.id] ?? newRecord(tab, spaceId, now);
      record.spaceId = tab.pinned ? null : spaceId;
      record.windowId = windowId;
      state.tabs[tab.id] = record;
    }
  });
}

async function activateInWindows(space: Space, options: ActivateOptions): Promise<void> {
  const live = await loadLive();
  const [existing] = await windowsOfSpace(live, space.id);
  if (existing !== undefined) {
    await updateLive((state) => {
      state.activeSpaceId = space.id;
    });
    if (options.tabId !== undefined) await chrome.tabs.update(options.tabId, { active: true }).catch(() => undefined);
    if (!options.follow) await chrome.windows.update(existing, { focused: true }).catch(() => undefined);
    return;
  }
  const created = await chrome.windows.create({ focused: true });
  if (created?.id !== undefined) await claimWindow(created.id, space.id);
}

/** Enters a Space: shows its tabs and hides the others' (groups), or brings its window forward (windows). */
export function activateSpace(spaceId: Id, options: ActivateOptions = {}): Promise<void> {
  return locked(async () => {
    const doc = await loadDocument();
    const space = requireSpace(doc, spaceId);
    if (layoutOf(doc) === 'groups') await activateInGroups(doc, space, options);
    else await activateInWindows(space, options);
  });
}

/**
 * Called when a window's active tab changed. In the groups layout the active
 * Space follows the active tab, so clicking a tab in another Space's group
 * enters that Space.
 */
export function followActiveTab(windowId: number, tabId: number): Promise<void> {
  return locked(async () => {
    const doc = await loadDocument();
    if (layoutOf(doc) !== 'groups') return;
    const live = await loadLive();
    const record = live.tabs[tabId];
    const win = live.windows[windowId];
    if (!record || !win || win.kind !== 'normal') return;
    const spaceId = validSpaceId(doc, record.spaceId);
    if (!spaceId || spaceId === win.activeSpaceId) return;
    const tab = await getTab(tabId);
    if (!tab?.active || tab.windowId !== windowId) return; // Already moved on.
    await activateInGroups(doc, requireSpace(doc, spaceId), { windowId, tabId, follow: true });
  });
}

/** Next or previous Space, wrapping round. */
export async function stepSpace(direction: 1 | -1, windowId?: number | null): Promise<void> {
  const [doc, live] = await Promise.all([loadDocument(), loadLive()]);
  const spaces = spacesInOrder(doc);
  if (spaces.length === 0) return;
  const current = activeSpaceOf(live, doc, windowId ?? live.lastFocusedWindowId);
  const at = Math.max(0, spaces.findIndex((space) => space.id === current));
  // Past the last Space comes the first, and the other way, unless the user prefers the ends to stop (X5.6).
  const wrap = settingValue(doc.settings, 'spaceWrapAround') !== false;
  const to = at + direction;
  if (!wrap && (to < 0 || to >= spaces.length)) return;
  const next = spaces[(to + spaces.length) % spaces.length] as Space;
  if (next.id === current) return;
  await activateSpace(next.id, { windowId });
}

/** Space number `n`, counting from 1. Does nothing when there is no such Space. */
export async function activateSpaceNumber(n: number, windowId?: number | null): Promise<void> {
  const space = spacesInOrder(await loadDocument())[n - 1];
  if (space) await activateSpace(space.id, { windowId });
}

// ───────────────────────────── opening and moving tabs ─────────────────────────────

export interface OpenOptions {
  /** Left out for the browser's new-tab page. */
  url?: string;
  spaceId: Id;
  itemId?: Id | null;
  half?: 1 | 2;
  windowId?: number | null;
  active?: boolean;
}

async function expectTab(entry: Omit<PendingOpen, 'expires'>): Promise<void> {
  const now = Date.now();
  await updateLive((state) => {
    state.pending = state.pending.filter((p) => p.expires > now);
    state.pending.push({ ...entry, expires: now + PENDING_TTL_MS });
  });
}

/** Writes down what Lifeboat knows about a tab it has just opened. */
async function settleTab(tab: chrome.tabs.Tab, options: OpenOptions): Promise<void> {
  if (tab.id === undefined) return;
  const id = tab.id;
  const now = Date.now();
  await updateLive((state) => {
    const record = state.tabs[id] ?? newRecord(tab, options.spaceId, now);
    record.windowId = tab.windowId;
    record.spaceId = options.spaceId;
    record.itemId = options.itemId ?? null;
    if (options.half) record.half = options.half;
    record.routed = true;
    if (!record.url) record.url = options.url ?? '';
    state.tabs[id] = record;
    const at = state.pending.findIndex((p) => p.url === (options.url ?? '') && p.spaceId === options.spaceId && (p.itemId ?? null) === (options.itemId ?? null));
    if (at >= 0) state.pending.splice(at, 1);
  });
}

async function openLocked(doc: LifeboatDocument, options: OpenOptions): Promise<chrome.tabs.Tab | null> {
  const space = requireSpace(doc, options.spaceId);
  const active = options.active ?? true;
  await expectTab({ url: options.url ?? '', spaceId: space.id, itemId: options.itemId ?? null, ...(options.half ? { half: options.half } : {}) });

  if (layoutOf(doc) === 'groups') {
    let win = await currentNormalWindow(options.windowId ?? (await loadLive()).lastFocusedWindowId);
    let tab: chrome.tabs.Tab | undefined;
    if (!win?.id) {
      win = (await chrome.windows.create({ focused: true, ...(options.url ? { url: options.url } : {}) })) ?? null;
      tab = win?.tabs?.[0];
    } else {
      // At the end of the window; grouping then puts it at the end of its Space's group.
      tab = await createTabAt({ windowId: win.id, active, ...(options.url ? { url: options.url } : {}) });
    }
    if (!win?.id || !tab || tab.id === undefined) return null;
    await settleTab(tab, options);
    const groupId = await groupIntoSpace(win.id, space, [tab.id]);
    const live = await loadLive();
    const showing = live.windows[win.id]?.activeSpaceId;
    if (active) {
      await activateInGroups(doc, space, { windowId: win.id, tabId: tab.id });
      await chrome.windows.update(win.id, { focused: true }).catch(() => undefined);
    } else if (groupId !== null && showing !== space.id) {
      await chrome.tabGroups.update(groupId, { collapsed: true }).catch(() => undefined);
    }
    return tab;
  }

  const [target] = await windowsOfSpace(await loadLive(), space.id);
  if (target === undefined) {
    const created = await chrome.windows.create({ focused: active, ...(options.url ? { url: options.url } : {}) });
    const tab = created?.tabs?.[0] ?? (created?.id !== undefined ? (await chrome.tabs.query({ windowId: created.id }))[0] : undefined);
    if (created?.id === undefined || !tab) return null;
    await claimWindow(created.id, space.id);
    await settleTab(tab, options);
    return tab;
  }
  const tab = await createTabAt({ windowId: target, active, ...(options.url ? { url: options.url } : {}) });
  await settleTab(tab, options);
  if (active) await chrome.windows.update(target, { focused: true }).catch(() => undefined);
  return tab;
}

/** Opens a tab in a Space. The tab is Lifeboat's own: routing rules do not move it. */
export function openInSpace(options: OpenOptions): Promise<chrome.tabs.Tab | null> {
  return locked(async () => openLocked(await loadDocument(), options));
}

async function reopenElsewhere(tab: chrome.tabs.Tab, record: LiveTab | undefined, doc: LifeboatDocument, spaceId: Id): Promise<void> {
  // This browser cannot move tabs between windows: open the page there, then close this one.
  const id = tab.id as number;
  await openLocked(doc, { url: tabUrl(tab), spaceId, itemId: record?.itemId ?? null, ...(record?.half ? { half: record.half } : {}), active: tab.active });
  await updateLive((state) => {
    const old = state.tabs[id];
    if (old) old.closing = 'moved';
  });
  await chrome.tabs.remove(id).catch(() => undefined);
}

async function moveLocked(tabId: number, spaceId: Id): Promise<void> {
  const doc = await loadDocument();
  const space = requireSpace(doc, spaceId);
  let tab = await getTab(tabId);
  if (!tab) throw new LifeboatError('noTab', 'That tab is no longer open.');
  const live = await loadLive();
  const record = live.tabs[tabId];
  const caps = capabilities();

  if (tab.pinned) {
    // A tab pinned in the browser's own strip cannot be grouped; unpin it there first.
    tab = (await chrome.tabs.update(tabId, { pinned: false })) ?? tab;
  }

  if (layoutOf(doc) === 'groups') {
    const win = live.windows[tab.windowId];
    if (!win || win.kind !== 'normal') {
      // From a mini window (or any other popup) into the user's main window.
      const target = await currentNormalWindow(live.lastFocusedWindowId);
      if (target?.id !== undefined && caps.tabsMove) {
        await chrome.tabs.move(tabId, { windowId: target.id, index: -1 });
        tab = (await getTab(tabId)) ?? tab;
      } else {
        await reopenElsewhere(tab, record, doc, spaceId);
        return;
      }
    }
    const groupId = await groupIntoSpace(tab.windowId, space, [tabId]);
    await updateLive((state) => {
      const current = state.tabs[tabId];
      if (current) {
        current.spaceId = space.id;
        current.windowId = (tab as chrome.tabs.Tab).windowId;
      }
    });
    const showing = (await loadLive()).windows[tab.windowId]?.activeSpaceId;
    if (showing !== space.id) {
      const fresh = await getTab(tabId);
      if (fresh?.active) await activateInGroups(doc, space, { windowId: tab.windowId, tabId, follow: true });
      else if (groupId !== null) await chrome.tabGroups.update(groupId, { collapsed: true }).catch(() => undefined);
    }
    return;
  }

  const [target] = await windowsOfSpace(live, space.id);
  if (target === tab.windowId) return;
  if (target !== undefined && caps.tabsMove) {
    await chrome.tabs.move(tabId, { windowId: target, index: -1 });
    await updateLive((state) => {
      const current = state.tabs[tabId];
      if (current) {
        current.spaceId = space.id;
        current.windowId = target;
      }
    });
    return;
  }
  if (target === undefined && caps.tabsMove) {
    const created = await chrome.windows.create({ tabId, focused: false }).catch(() => null);
    if (created?.id !== undefined) {
      await claimWindow(created.id, space.id);
      return;
    }
  }
  await reopenElsewhere(tab, record, doc, spaceId);
}

/** Moves an open tab to another Space. */
export function moveTabToSpace(tabId: number, spaceId: Id): Promise<void> {
  return locked(() => moveLocked(tabId, spaceId));
}

/** Puts a newly opened, loose tab into the group of the Space it belongs to. */
export function adoptTab(tabId: number): Promise<void> {
  return locked(async () => {
    const doc = await loadDocument();
    if (layoutOf(doc) !== 'groups') return;
    const tab = await getTab(tabId);
    if (!tab || tab.pinned || (tab.groupId ?? NO_GROUP) !== NO_GROUP) return;
    const live = await loadLive();
    const win = live.windows[tab.windowId];
    if (!win || win.kind !== 'normal') return;
    const spaceId = validSpaceId(doc, live.tabs[tabId]?.spaceId) ?? activeSpaceOf(live, doc, tab.windowId);
    const space = findSpace(doc, spaceId);
    if (!space) return;
    const groupId = await groupIntoSpace(tab.windowId, space, [tabId]);
    if (groupId !== null && win.activeSpaceId !== space.id && !tab.active) {
      await chrome.tabGroups.update(groupId, { collapsed: true }).catch(() => undefined);
    }
  });
}

/** After a Space is renamed, recoloured or given an icon, its own groups follow. */
export function refreshGroupsOf(space: Space, previousTitle: string): Promise<void> {
  return locked(async () => {
    if (!capabilities().tabGroups) return;
    const [groups, live] = await Promise.all([chrome.tabGroups.query({}), loadLive()]);
    const title = groupTitle(space);
    const color = groupColor(space.color);
    for (const group of groups) {
      if (live.groups[group.id] !== space.id) continue;
      // Only the Space's own group carries its name; groups the user named are left alone.
      if (group.title !== previousTitle && group.title !== title && (group.title ?? '') !== '') continue;
      if (group.title !== title || group.color !== color) {
        await chrome.tabGroups.update(group.id, { title, color }).catch(() => undefined);
      }
    }
  });
}

/**
 * Applies the layout to everything that is open, after the "window per Space"
 * setting changes or on start-up.
 *  - to groups: each window's tabs are grouped under their Spaces where they are;
 *  - to windows: in each window, tabs of Spaces other than the window's own
 *    move to those Spaces' windows.
 */
export function applyLayout(): Promise<void> {
  return locked(async () => {
    const doc = await loadDocument();
    const live = await loadLive();
    const layout = layoutOf(doc);
    for (const win of Object.values(live.windows)) {
      if (win.kind !== 'normal' || !(await getWindow(win.id))) continue;
      const spaceId = activeSpaceOf(live, doc, win.id);
      if (!spaceId) continue;
      if (layout === 'groups') {
        await gatherLooseTabs(win.id, doc, spaceId);
        await showOnly(win.id, spaceId);
        continue;
      }
      const tabs = await chrome.tabs.query({ windowId: win.id });
      for (const tab of tabs) {
        if (tab.id === undefined || tab.pinned) continue;
        const owner = validSpaceId(doc, (await loadLive()).tabs[tab.id]?.spaceId);
        if (owner && owner !== spaceId) await moveLocked(tab.id, owner).catch((error: unknown) => console.warn('[lifeboat] could not move tab', error));
      }
    }
  });
}
