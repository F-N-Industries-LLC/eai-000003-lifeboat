/**
 * Peek (E2): a link opens in a preview over the page, and the tab it was
 * clicked in stays where it is.
 *
 * The preview is a chromeless popup window of the user's own browser, placed
 * over the page, with the page behind dimmed by Lifeboat's page script. That
 * choice follows from two rules. A page shown inside a frame would not be
 * signed in the way a tab is (browsers keep a framed site's cookies apart),
 * and most sites refuse to be framed at all; making them accept it would mean
 * removing their security headers, which Lifeboat never does (constitution
 * 12). A popup window is a real top-level page: signed in like any tab
 * (E2 requirement 5), never in the user's tab strip, and gone without trace
 * when it closes (requirement 4), because Lifeboat registers the window as one
 * of its own and the tab tracker ignores what happens inside those.
 *
 * Nothing is remembered in memory: the open preview is one record in
 * storage.local under `lifeboat.peek`.
 */
import { emitToTab } from '../bus/bus';
import { findItem } from '../core/document';
import { LifeboatError } from '../core/errors';
import { isModuleOn } from '../core/model';
import { isWebAddress } from '../core/url';
import { capabilities } from '../platform/capabilities';
import { KEYS } from '../storage/keys';
import { loadDocument, readKey, updateKey } from '../storage/store';
import { getTab, getWindow, tabUrl } from './browser';
import { adoptTab, openInSpace } from './layout';
import { askTab } from './page-scripts';
import { activeSpaceOf, loadLive, updateLive } from './state';

declare module '../bus/protocol' {
  interface Events {
    /** The page behind a preview should dim itself and show the preview's buttons, or stop doing so. */
    'peek.backdrop': { open: boolean; canSplit?: boolean };
  }
}

/** Where the page that was clicked sits on the screen, as the page script measured it at the click. */
export interface Viewport {
  left: number;
  top: number;
  width: number;
  height: number;
}

export interface PeekRecord {
  windowId: number;
  tabId: number;
  /** The tab the link was clicked in. */
  originTabId: number | null;
  originWindowId: number | null;
  url: string;
  /** The page behind is dimmed by its own script, which then decides what a click outside does. */
  backdrop: boolean;
  openedAt: number;
}

export interface PeekState {
  open: PeekRecord | null;
  /** Until when a press on Lifeboat's own Peek controls keeps a change of focus from closing the preview. */
  holdUntil?: number;
}

const empty = (): PeekState => ({ open: null });
/** Focus settles for a moment after a window opens; a change inside this time is not the user clicking away. */
export const FOCUS_GRACE_MS = 400;

export async function currentPeek(): Promise<PeekRecord | null> {
  return (await readKey<PeekState>(KEYS.peek, empty)).open;
}

/** Takes the record out of storage, so whoever gets it is the only one to close that preview. */
function takePeek(match?: (record: PeekRecord) => boolean): Promise<PeekRecord | null> {
  return updateKey<PeekState, PeekRecord | null>(KEYS.peek, empty, (state) => {
    const record = state.open;
    if (!record || (match && !match(record))) return null;
    state.open = null;
    return record;
  });
}

function canSplit(doc: Awaited<ReturnType<typeof loadDocument>>): boolean {
  return capabilities().splitView && isModuleOn(doc.settings, 'splitView');
}

/** A place for the preview: inside the page it covers, leaving a margin of the dimmed page showing all round. */
export async function peekBounds(originWindowId: number | null, viewport?: Viewport): Promise<{ left?: number; top?: number; width: number; height: number }> {
  if (viewport && viewport.width >= 480 && viewport.height >= 360) {
    const side = Math.round(Math.min(72, Math.max(48, viewport.width * 0.06)));
    return { left: Math.round(viewport.left + side), top: Math.round(viewport.top + 10), width: Math.round(viewport.width - side * 2), height: Math.round(viewport.height - 26) };
  }
  const parent = originWindowId !== null ? await getWindow(originWindowId) : null;
  if (parent?.left == null || parent.top == null || parent.width == null || parent.height == null) return { width: 1000, height: 700 };
  const width = Math.max(480, Math.round(parent.width * 0.86));
  const height = Math.max(360, parent.height - 130);
  return { left: Math.round(parent.left + (parent.width - width) / 2), top: parent.top + 100, width, height };
}

type Bounds = Awaited<ReturnType<typeof peekBounds>>;

/** The places to try for the preview, best first: over the page that was clicked, over its window, then wherever the browser puts it. */
async function boundsToTry(originWindowId: number | null, viewport?: Viewport): Promise<Bounds[]> {
  const first = await peekBounds(originWindowId, viewport);
  const overWindow = viewport ? await peekBounds(originWindowId) : first;
  const list: Bounds[] = [first];
  if (JSON.stringify(overWindow) !== JSON.stringify(first)) list.push(overWindow);
  list.push({ width: Math.min(first.width, 1000), height: Math.min(first.height, 700) });
  return list;
}

/**
 * Opens the popup window. A browser refuses a window that would sit mostly
 * off the screen (a page measured on a display that has since gone, a window
 * dragged half out of view), so each place is tried in turn rather than
 * letting the preview fail.
 */
async function createPreviewWindow(what: { url: string } | { tabId: number }, places: readonly Bounds[]): Promise<chrome.windows.Window | undefined> {
  let failure: unknown;
  for (const bounds of places) {
    try {
      return await chrome.windows.create({ type: 'popup', focused: true, ...what, ...bounds });
    } catch (error) {
      failure = error;
    }
  }
  throw failure;
}

/** Registers the preview's window as Lifeboat's own, so its tab is never listed, archived or routed. */
async function claimWindow(window: chrome.windows.Window, origin: chrome.tabs.Tab | null): Promise<void> {
  if (window.id === undefined) return;
  const id = window.id;
  const tabs = window.tabs ?? (await chrome.tabs.query({ windowId: id }).catch(() => []));
  await updateLive((state) => {
    state.windows[id] = { id, kind: 'peek', activeSpaceId: null, mru: [], origin: { tabId: origin?.id ?? null, windowId: origin?.windowId ?? null } };
    for (const tab of tabs) if (tab.id !== undefined) delete state.tabs[tab.id];
  });
}

async function remember(window: chrome.windows.Window | undefined, origin: chrome.tabs.Tab | null, url: string): Promise<PeekRecord> {
  const tab = window?.tabs?.[0] ?? (window?.id !== undefined ? (await chrome.tabs.query({ windowId: window.id }).catch(() => []))[0] : undefined);
  if (window?.id === undefined || tab?.id === undefined) throw new LifeboatError('peekFailed', 'The preview could not be opened.');
  await claimWindow(window, origin);
  const record: PeekRecord = { windowId: window.id, tabId: tab.id, originTabId: origin?.id ?? null, originWindowId: origin?.windowId ?? null, url, backdrop: false, openedAt: Date.now() };
  await updateKey<PeekState, void>(KEYS.peek, empty, (state) => {
    state.open = record;
  });
  // The page behind dims itself if Lifeboat's script is there to do it.
  if (origin?.id !== undefined) {
    const doc = await loadDocument();
    const drawn = (await askTab<boolean>(origin.id, 'peek.backdrop', { open: true, canSplit: canSplit(doc) })) === true;
    if (drawn) {
      record.backdrop = true;
      await updateKey<PeekState, void>(KEYS.peek, empty, (state) => {
        if (state.open?.windowId === record.windowId) state.open.backdrop = true;
      });
    }
  }
  return record;
}

export interface OpenPeekOptions {
  url: string;
  originTabId?: number | null;
  viewport?: Viewport;
}

/** Opens a link in a preview over the page it was clicked on. Any preview already open gives way. */
export async function openPeek({ url, originTabId, viewport }: OpenPeekOptions): Promise<PeekRecord> {
  if (!capabilities().windows) throw new LifeboatError('unsupported', 'This browser cannot open a preview window.');
  if (!isWebAddress(url)) throw new LifeboatError('noAddress', 'Only web addresses can be opened in Peek.');
  await closePeek();
  const origin = originTabId != null ? await getTab(originTabId) : null;
  const created = await createPreviewWindow({ url }, await boundsToTry(origin?.windowId ?? null, viewport));
  return remember(created, origin, url);
}

/**
 * Turns a tab the browser has just opened into the preview. This is how Peek
 * works on a pinned site Lifeboat has no access to: a link there that opens a
 * new tab is caught after the fact, and the pinned tab still has not moved.
 */
export async function adoptAsPeek(tab: chrome.tabs.Tab, origin: chrome.tabs.Tab): Promise<PeekRecord | null> {
  if (tab.id === undefined || !capabilities().windows) return null;
  await closePeek();
  try {
    const created = await createPreviewWindow({ tabId: tab.id }, await boundsToTry(origin.windowId));
    return await remember(created, origin, tabUrl(tab));
  } catch {
    return null; // This browser cannot turn a tab into a popup: the tab stays an ordinary tab.
  }
}

async function hideBackdrop(record: PeekRecord): Promise<void> {
  if (record.originTabId !== null) emitToTab(record.originTabId, 'peek.backdrop', { open: false });
}

/** Closes the preview. Nothing is archived and no tab is left behind (E2 requirement 4). */
export async function closePeek(match?: (record: PeekRecord) => boolean): Promise<boolean> {
  const record = await takePeek(match);
  if (!record) return false;
  await hideBackdrop(record);
  await chrome.windows.remove(record.windowId).catch(() => undefined);
  await updateLive((state) => {
    delete state.windows[record.windowId];
    delete state.tabs[record.tabId];
  });
  if (record.originWindowId !== null) await chrome.windows.update(record.originWindowId, { focused: true }).catch(() => undefined);
  return true;
}

/** The preview's window went away by itself (its own close button, or its page closed it). */
export async function peekWindowGone(windowId: number): Promise<void> {
  const record = await takePeek((open) => open.windowId === windowId);
  if (record) await hideBackdrop(record);
}

/**
 * "Expand": the previewed page becomes an open tab in the current Space, right
 * after the tab it was opened from, and the preview closes. Returns the tab.
 */
export async function expandPeek(): Promise<chrome.tabs.Tab | null> {
  const record = await takePeek();
  if (!record) throw new LifeboatError('noPeek', 'There is no Peek preview open.');
  await hideBackdrop(record);
  const [doc, live, tab, origin] = await Promise.all([loadDocument(), loadLive(), getTab(record.tabId), record.originTabId !== null ? getTab(record.originTabId) : null]);
  const windowId = origin?.windowId ?? record.originWindowId ?? live.lastFocusedWindowId;
  const spaceId = activeSpaceOf(live, doc, windowId);
  const url = tab ? tabUrl(tab) || record.url : record.url;
  const target = windowId != null ? await getWindow(windowId) : null;

  if (tab?.id !== undefined && target?.id !== undefined && target.type === 'normal' && capabilities().tabsMove) {
    const tabId = tab.id;
    try {
      // The page itself moves, so nothing typed or scrolled in the preview is lost.
      const moved = await chrome.tabs.move(tabId, { windowId: target.id, index: origin ? origin.index + 1 : -1 });
      const now = Date.now();
      await updateLive((state) => {
        delete state.windows[record.windowId];
        state.tabs[tabId] = { id: tabId, windowId: target.id as number, index: moved.index, url, title: tab.title ?? '', spaceId, itemId: null, lastViewed: now, routed: true };
      });
      if (isModuleOn(doc.settings, 'spaces')) await adoptTab(tabId);
      await chrome.tabs.update(tabId, { active: true }).catch(() => undefined);
      await chrome.windows.update(target.id, { focused: true }).catch(() => undefined);
      await chrome.windows.remove(record.windowId).catch(() => undefined); // Already gone where the browser closes an emptied window.
      return await getTab(tabId);
    } catch {
      // Fall through: open the address afresh.
    }
  }
  await chrome.windows.remove(record.windowId).catch(() => undefined);
  await updateLive((state) => {
    delete state.windows[record.windowId];
  });
  if (!spaceId) throw new LifeboatError('noSpace', 'Create a Space first.');
  return openInSpace({ url, spaceId, windowId, active: true });
}

/** Whether a tab is the one tab of a favorite or pinned item that still wants Peek. */
export async function isPeekSource(tabId: number): Promise<boolean> {
  const [doc, live] = await Promise.all([loadDocument(), loadLive()]);
  const item = findItem(doc, live.tabs[tabId]?.itemId);
  return Boolean(item) && item?.peekDisabled !== true;
}
