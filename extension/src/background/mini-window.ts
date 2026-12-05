/**
 * The mini window (F5 as adapted by E1 requirement 6): a popup-type window of
 * the user's own browser, opened from a shortcut or from "Open link in mini
 * window" in the right-click menu. It is signed in like any other window,
 * because it is one.
 */
import { LifeboatError } from '../core/errors';
import type { Id } from '../core/model';
import { capabilities } from '../platform/capabilities';
import { loadDocument } from '../storage/store';
import { centredOver, getTab, isArchivable, tabUrl } from './browser';
import { moveTabToSpace, openInSpace } from './layout';
import type { LiveTab } from './state';
import { activeSpaceOf, loadLive, updateLive } from './state';

const WIDTH = 760;
const HEIGHT = 600;

async function register(window: chrome.windows.Window | undefined): Promise<void> {
  if (window?.id === undefined) return;
  const id = window.id;
  const tabs = window.tabs ?? (await chrome.tabs.query({ windowId: id }).catch(() => []));
  const now = Date.now();
  await updateLive((state) => {
    state.windows[id] = { id, kind: 'mini', activeSpaceId: null, mru: tabs.flatMap((tab) => (tab.id !== undefined ? [tab.id] : [])), lastUsed: now };
    for (const tab of tabs) {
      if (tab.id === undefined) continue;
      const existing = state.tabs[tab.id];
      const record: LiveTab = existing ?? { id: tab.id, windowId: id, index: tab.index, url: tabUrl(tab), title: tab.title ?? '', spaceId: null, itemId: null, lastViewed: now, routed: true };
      record.windowId = id;
      record.spaceId = null;
      record.routed = true;
      state.tabs[tab.id] = record;
    }
  });
}

/** Opens a mini window on an address, or an empty one with a search field (F5 requirement 5). */
export async function openMiniWindow(url?: string, overWindowId?: number): Promise<void> {
  if (!capabilities().windows) throw new LifeboatError('unsupported', 'This browser cannot open a mini window.');
  const bounds = await centredOver(overWindowId, WIDTH, HEIGHT);
  const created = await chrome.windows.create({ type: 'popup', url: url || chrome.runtime.getURL('mini.html'), focused: true, ...bounds });
  await register(created);
}

/** Moves an open tab into a mini window of its own. */
export async function moveTabToMiniWindow(tabId: number): Promise<void> {
  const tab = await getTab(tabId);
  if (!tab) return;
  const bounds = await centredOver(tab.windowId, WIDTH, HEIGHT);
  try {
    const created = await chrome.windows.create({ type: 'popup', tabId, focused: tab.active, ...bounds });
    await register(created);
  } catch {
    // This browser cannot turn a tab into a popup: open the page in one and close the tab.
    await openMiniWindow(tabUrl(tab), tab.windowId);
    await updateLive((state) => {
      const record = state.tabs[tabId];
      if (record) record.closing = 'moved';
    });
    await chrome.tabs.remove(tabId).catch(() => undefined);
  }
}

/**
 * "Open in Space": the mini window's page becomes an open tab in a Space and
 * the mini window closes (F5 requirement 4).
 */
export async function openMiniInSpace(options: { windowId?: number; tabId?: number; spaceId?: Id }): Promise<void> {
  const [doc, live] = await Promise.all([loadDocument(), loadLive()]);
  const minis = Object.values(live.windows).filter((win) => win.kind === 'mini');
  const fromTab = options.tabId !== undefined ? live.tabs[options.tabId] : undefined;
  const mini =
    minis.find((win) => win.id === (fromTab?.windowId ?? options.windowId)) ??
    // No window named: the mini window used most recently.
    [...minis].sort((a, b) => (b.lastUsed ?? 0) - (a.lastUsed ?? 0))[0];
  if (!mini) throw new LifeboatError('noMiniWindow', 'There is no mini window open.');
  const record = fromTab ?? Object.values(live.tabs).find((tab) => tab.windowId === mini.id);
  const tab = record ? await getTab(record.id) : null;
  const spaceId = options.spaceId ?? activeSpaceOf(live, doc, live.lastFocusedWindowId);
  if (!spaceId) throw new LifeboatError('noSpace', 'Create a Space first.');

  if (!tab || !isArchivable(tabUrl(tab))) {
    // An empty mini window has nothing to keep: just close it.
    await chrome.windows.remove(mini.id).catch(() => undefined);
    return;
  }
  if (capabilities().tabsMove) {
    await moveTabToSpace(tab.id as number, spaceId);
    await chrome.tabs.update(tab.id as number, { active: true }).catch(() => undefined);
    const moved = await getTab(tab.id as number);
    if (moved) await chrome.windows.update(moved.windowId, { focused: true }).catch(() => undefined);
  } else {
    await updateLive((state) => {
      const current = state.tabs[tab.id as number];
      if (current) current.closing = 'moved';
    });
    await openInSpace({ url: tabUrl(tab), spaceId, active: true });
  }
  // The window closes by itself when its last tab leaves; make sure either way.
  await chrome.windows.remove(mini.id).catch(() => undefined);
}
