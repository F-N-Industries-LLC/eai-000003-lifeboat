/**
 * Small, forgiving wrappers around the browser's tab and window APIs. Every
 * call here tolerates the thing it acts on having just gone away, because the
 * user can close a tab at any moment, and handlers must be safe to run twice
 * (constitution 9).
 */
import { capabilities } from '../platform/capabilities';
import type { Snapshot, SnapshotGroup, SnapshotTab, SnapshotWindow } from './reconcile';

export const NO_GROUP = -1;

/** Addresses an archive entry or a pin can be made from. */
export function isArchivable(url: string | undefined | null): boolean {
  return typeof url === 'string' && /^https?:\/\//i.test(url);
}

export function tabUrl(tab: chrome.tabs.Tab): string {
  return tab.url || tab.pendingUrl || '';
}

/** The browser's Split View a tab is in, or undefined when it is in none or the browser has none. */
export function splitIdOf(tab: chrome.tabs.Tab | { splitViewId?: number }): number | undefined {
  const id = (tab as { splitViewId?: number }).splitViewId;
  return typeof id === 'number' && id >= 0 ? id : undefined;
}

function toSnapshotTab(tab: chrome.tabs.Tab): SnapshotTab | null {
  if (tab.id === undefined || tab.incognito) return null;
  return {
    id: tab.id,
    windowId: tab.windowId,
    index: tab.index,
    url: tabUrl(tab),
    title: tab.title ?? '',
    active: tab.active,
    pinned: tab.pinned,
    groupId: tab.groupId ?? NO_GROUP,
    ...(typeof tab.lastAccessed === 'number' ? { lastAccessed: tab.lastAccessed } : {}),
    ...(splitIdOf(tab) !== undefined ? { splitId: splitIdOf(tab) } : {}),
  };
}

/** Every normal and popup window that is not private, with its tabs, and every tab group. */
export async function takeSnapshot(): Promise<Snapshot> {
  const all = await chrome.windows.getAll({ populate: true, windowTypes: ['normal', 'popup'] });
  const windows: SnapshotWindow[] = [];
  for (const w of all) {
    // Private windows are never listed and never stored.
    if (w.id === undefined || w.incognito) continue;
    windows.push({
      id: w.id,
      type: w.type ?? 'normal',
      focused: Boolean(w.focused),
      tabs: (w.tabs ?? []).map(toSnapshotTab).filter((tab): tab is SnapshotTab => tab !== null),
    });
  }
  let groups: SnapshotGroup[] = [];
  if (capabilities().tabGroups) {
    const found = await chrome.tabGroups.query({}).catch(() => [] as chrome.tabGroups.TabGroup[]);
    const visible = new Set(windows.map((w) => w.id));
    groups = found
      .filter((group) => visible.has(group.windowId))
      .map((group) => ({ id: group.id, windowId: group.windowId, title: group.title ?? '', collapsed: group.collapsed }));
  }
  return { windows, groups };
}

export async function getTab(tabId: number): Promise<chrome.tabs.Tab | null> {
  try {
    const tab = await chrome.tabs.get(tabId);
    return tab.incognito ? null : tab;
  } catch {
    return null;
  }
}

export async function getWindow(windowId: number): Promise<chrome.windows.Window | null> {
  try {
    const w = await chrome.windows.get(windowId, { populate: true });
    return w.incognito ? null : w;
  } catch {
    return null;
  }
}

/** The normal window the user last used, or any normal window. */
export async function currentNormalWindow(preferred?: number | null): Promise<chrome.windows.Window | null> {
  if (preferred != null) {
    const w = await getWindow(preferred);
    if (w?.type === 'normal') return w;
  }
  try {
    const w = await chrome.windows.getLastFocused({ populate: true, windowTypes: ['normal'] });
    if (w && !w.incognito && w.type === 'normal') return w;
  } catch {
    // No window of that type is open.
  }
  const all = await chrome.windows.getAll({ populate: true, windowTypes: ['normal'] }).catch(() => []);
  return all.find((w) => !w.incognito) ?? null;
}

/**
 * Opens a tab at the place Lifeboat wants it: `index` in the window, or its end when left out.
 * Where a browser puts a new tab is not relied on: Chrome honours `index` (and adds a tab at the
 * end without one), but Vivaldi 8.3 opens every tab beside the active one whatever `index` says.
 * So the index is asked for, and the tab is moved there when the browser put it somewhere else.
 */
export async function createTabAt(props: Omit<chrome.tabs.CreateProperties, 'index'> & { windowId: number }, index?: number): Promise<chrome.tabs.Tab> {
  const count = (await chrome.tabs.query({ windowId: props.windowId })).length;
  const wanted = index === undefined || index < 0 || index > count ? count : index;
  const tab = await chrome.tabs.create({ ...props, index: wanted });
  if (tab.id === undefined || tab.index === wanted || !capabilities().tabsMove) return tab;
  const moved = await chrome.tabs.move(tab.id, { index: wanted >= count ? -1 : wanted }).catch(() => null);
  return (Array.isArray(moved) ? moved[0] : moved) ?? (await getTab(tab.id)) ?? tab;
}

const BUSY = /cannot be edited right now|dragging/i;

/**
 * The browser refuses tab changes while the user is dragging a tab. Tries
 * again a few times, briefly; if the user is still dragging, gives up quietly,
 * and the next Space switch tidies up.
 */
export async function whenNotDragging<T>(action: () => Promise<T>): Promise<T | null> {
  for (let attempt = 0; attempt < 6; attempt++) {
    try {
      return await action();
    } catch (error) {
      if (!BUSY.test(String((error as Error)?.message ?? error))) throw error;
      await new Promise((resolve) => setTimeout(resolve, 120 * (attempt + 1)));
    }
  }
  return null;
}

/** Closes tabs. Returns the ids that could not be closed; a tab already gone counts as closed. */
export async function closeTabs(tabIds: readonly number[]): Promise<number[]> {
  const failed: number[] = [];
  for (const id of tabIds) {
    try {
      await chrome.tabs.remove(id);
    } catch (error) {
      if (await getTab(id)) {
        console.warn('[lifeboat] could not close tab', id, error);
        failed.push(id);
      }
    }
  }
  return failed;
}

export async function focusTab(tabId: number): Promise<boolean> {
  try {
    const tab = await chrome.tabs.update(tabId, { active: true });
    if (tab?.windowId !== undefined) await chrome.windows.update(tab.windowId, { focused: true }).catch(() => undefined);
    return true;
  } catch {
    return false;
  }
}

/** A place for a small window, centred over another window. */
export async function centredOver(windowId: number | null | undefined, width: number, height: number): Promise<{ left?: number; top?: number; width: number; height: number }> {
  const parent = windowId != null ? await getWindow(windowId) : await currentNormalWindow();
  if (parent?.left == null || parent.top == null || parent.width == null || parent.height == null) return { width, height };
  const w = Math.min(width, Math.max(320, parent.width));
  const h = Math.min(height, Math.max(200, parent.height));
  return {
    width: w,
    height: h,
    left: Math.round(parent.left + (parent.width - w) / 2),
    top: Math.round(parent.top + Math.max(40, (parent.height - h) / 3)),
  };
}
