/**
 * The recent-tab picker at work (build document X9.1).
 *
 * What the browser's command system allows shapes all of this. An extension
 * is told when its shortcut is pressed and never when it is let go, and it
 * sees no other key unless one of its own pages has the keyboard. So:
 *
 *   - One press switches to the previously used tab at once. Nothing has to
 *     be seen being released for a tap to work.
 *   - A second press within WALK_MS, the modifier still held, opens the
 *     picker one tab further back; every press after that moves down the list.
 *   - The picker is one of Lifeboat's own pages with the keyboard, so it sees
 *     the modifier being let go, and that switches to the chosen tab. Return
 *     and a click switch too; Escape goes back to where the walk began.
 *
 * The picker is drawn over the page (a frame of our own origin inside a closed
 * shadow root, so the page never sees a title) where the user has allowed
 * scripts on demand and the page permits it, and in a small window otherwise.
 * The walk lives in session storage; the worker holds nothing in memory.
 */
import { emitToTab } from '../bus/bus';
import type { RecentWalk } from '../core/recent';
import { pressMeans, recentTabs, stepIndex } from '../core/recent';
import { newId } from '../core/util';
import { hasAccess } from '../platform/permissions';
import { KEYS } from '../storage/keys';
import { loadDocument, readSession, removeSession, writeSession } from '../storage/store';
import { centredOver, focusTab, getTab, isArchivable, tabUrl } from './browser';
import { openToolWindow, pageUrl } from './command-bar';
import { activateSpace } from './layout';
import { writeHandoff } from './panel';
import { layoutOf, loadLive, updateLive } from './state';

const PICKER_WIDTH = 440;
const PICKER_HEIGHT = 520;

export async function currentWalk(): Promise<RecentWalk | null> {
  return (await readSession<RecentWalk>(KEYS.recent)) ?? null;
}

/** Shows a tab: its Space first when another one is showing, then the tab, then its window. */
export async function goToTab(tabId: number): Promise<boolean> {
  if (!(await getTab(tabId))) return false;
  const [doc, live] = await Promise.all([loadDocument(), loadLive()]);
  const record = live.tabs[tabId];
  if (record?.spaceId && layoutOf(doc) === 'groups' && live.windows[record.windowId]?.activeSpaceId !== record.spaceId) {
    await activateSpace(record.spaceId, { windowId: record.windowId, tabId }).catch(() => undefined);
  }
  return focusTab(tabId);
}

async function closeSurface(walk: RecentWalk): Promise<void> {
  if (walk.surface === 'overlay' && walk.surfaceTabId !== undefined) {
    emitToTab(walk.surfaceTabId, 'recent.dismiss', { tabId: walk.surfaceTabId });
    // The ticket is spent: the page cannot frame the picker again without a new key press.
    await writeHandoff({ recentOverlay: undefined });
  }
  if (walk.surface === 'window' && walk.surfaceWindowId !== undefined) {
    const id = walk.surfaceWindowId;
    await chrome.windows.remove(id).catch(() => undefined);
    await updateLive((state) => {
      delete state.windows[id];
    });
  }
}

async function openSurface(walk: RecentWalk, tab: chrome.tabs.Tab | undefined): Promise<RecentWalk> {
  // The page reads the walk as it loads, so the walk is written first.
  await writeSession(KEYS.recent, walk);
  const url = tab ? tabUrl(tab) : '';
  if (tab?.id !== undefined && isArchivable(url) && (await hasAccess('overlay'))) {
    try {
      await writeHandoff({ recentOverlay: { tabId: tab.id, at: Date.now() } });
      await chrome.scripting.executeScript({ target: { tabId: tab.id }, files: ['content/recent-overlay.js'] });
      return { ...walk, surface: 'overlay', surfaceTabId: tab.id };
    } catch {
      // The page does not allow it (a store page, a PDF viewer, a blocked site): use the window.
    }
  }
  const bounds = await centredOver(tab?.windowId, PICKER_WIDTH, PICKER_HEIGHT);
  // The address carries only a one-time nonce, so a web page that opens recent.html itself gets nothing.
  const nonce = newId();
  await writeHandoff({ recentWindow: { nonce, tabId: tab?.id ?? null, windowId: tab?.windowId ?? null, at: Date.now() } });
  const windowId = await openToolWindow('tool', pageUrl('recent.html', { surface: 'window', ticket: nonce }), bounds, tab);
  return windowId === null ? walk : { ...walk, surface: 'window', surfaceWindowId: windowId };
}

/** A new walk from the tab the user is on. Null when there is nowhere else to go. */
async function beginWalk(tab: chrome.tabs.Tab | undefined, byKey: boolean, now: number): Promise<RecentWalk | null> {
  const list = recentTabs(await loadLive(), tab?.id ?? null);
  const onOrigin = tab?.id !== undefined && list[0]?.id === tab.id;
  if (list.length < (onOrigin ? 2 : 1)) return null;
  return {
    tabIds: list.map((entry) => entry.id),
    index: onOrigin ? 1 : 0,
    originTabId: tab?.id ?? null,
    originWindowId: tab?.windowId ?? null,
    pressedAt: now,
    surface: 'none',
    byKey,
  };
}

/**
 * The command. From its shortcut (`byKey`) it follows the tap-then-walk rule
 * above. From the command bar or the sidebar there is no key being held, so
 * the picker opens at once and waits for Return, a click or Escape.
 */
export async function showRecent(tab: chrome.tabs.Tab | undefined, byKey: boolean, now = Date.now()): Promise<'tap' | 'picker' | 'step' | 'nothing'> {
  const walk = await currentWalk();
  const meaning = pressMeans(walk, now);

  if (walk && meaning === 'step') {
    await writeSession(KEYS.recent, { ...walk, index: stepIndex(walk.tabIds.length, walk.index, 1), pressedAt: now });
    return 'step';
  }
  if (walk && meaning === 'openPicker') {
    const further: RecentWalk = { ...walk, index: stepIndex(walk.tabIds.length, walk.index, 1), pressedAt: now };
    await writeSession(KEYS.recent, await openSurface(further, tab));
    return 'picker';
  }

  // A walk whose picker was left open is over; so is one that timed out.
  if (walk) await closeSurface(walk);
  const fresh = await beginWalk(tab, byKey, now);
  if (!fresh) {
    await removeSession(KEYS.recent);
    return 'nothing';
  }
  if (!byKey) {
    await writeSession(KEYS.recent, await openSurface(fresh, tab));
    return 'picker';
  }
  // The tap: go to the previous tab now. If the key comes again at once, the walk goes on from here.
  await writeSession(KEYS.recent, fresh);
  await goToTab(fresh.tabIds[fresh.index] as number);
  return 'tap';
}

/** Moves the picker's choice up or down. */
export async function stepRecent(direction: 1 | -1, now = Date.now()): Promise<void> {
  const walk = await currentWalk();
  if (!walk || walk.surface === 'none') return;
  await writeSession(KEYS.recent, { ...walk, index: stepIndex(walk.tabIds.length, walk.index, direction), pressedAt: now });
}

/** Ends the walk on the chosen tab, or on `tabId` when a row was clicked. */
export async function commitRecent(tabId?: number): Promise<void> {
  const walk = await currentWalk();
  if (!walk) return;
  await removeSession(KEYS.recent);
  await closeSurface(walk);
  const target = tabId !== undefined && walk.tabIds.includes(tabId) ? tabId : walk.tabIds[walk.index];
  if (target !== undefined) await goToTab(target);
}

/** Ends the walk without choosing. With `restore`, the tab the walk began on is shown again. */
export async function cancelRecent(restore: boolean): Promise<void> {
  const walk = await currentWalk();
  if (!walk) return;
  await removeSession(KEYS.recent);
  await closeSurface(walk);
  if (restore && walk.byKey && walk.originTabId !== null) await goToTab(walk.originTabId);
}

/** The picker's own window was closed by hand: the walk is over. */
export async function recentWindowGone(windowId: number): Promise<void> {
  const walk = await currentWalk();
  if (walk?.surface === 'window' && walk.surfaceWindowId === windowId) await removeSession(KEYS.recent);
}
