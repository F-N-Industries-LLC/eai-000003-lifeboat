/**
 * Opening the command bar (F7 as adapted by E1 requirement 5): as an overlay
 * on the page when the user has allowed it and the page permits it, and in a
 * small window everywhere else, which includes the browser's own pages.
 */
import { emitToTab } from '../bus/bus';
import { markdownLink } from '../core/url';
import { newId } from '../core/util';
import { hasAccess } from '../platform/permissions';
import { centredOver, focusTab, getTab, isArchivable, tabUrl } from './browser';
import { markGuideStep } from './guide';
import { readHandoff, writeHandoff } from './panel';
import { loadLive, updateLive } from './state';

const BAR_WIDTH = 680;
const BAR_HEIGHT = 460;

export function pageUrl(name: string, params: Record<string, string | number | null | undefined>): string {
  const query = new URLSearchParams();
  for (const [key, value] of Object.entries(params)) if (value !== null && value !== undefined) query.set(key, String(value));
  return `${chrome.runtime.getURL(name)}?${query.toString()}`;
}

/** Opens a small window of Lifeboat's own and writes down that it is not one of the user's. Returns its id. */
export async function openToolWindow(kind: 'commandBar' | 'tool', url: string, bounds: { left?: number; top?: number; width: number; height: number }, origin: chrome.tabs.Tab | undefined): Promise<number | null> {
  const created = await chrome.windows.create({ type: 'popup', url, focused: true, ...bounds });
  if (created?.id === undefined) return null;
  const id = created.id;
  await updateLive((state) => {
    state.windows[id] = { id, kind, activeSpaceId: null, mru: [], origin: { tabId: origin?.id ?? null, windowId: origin?.windowId ?? null } };
    // The tool's own tab is not a tab of the user's.
    for (const tab of created.tabs ?? []) if (tab.id !== undefined) delete state.tabs[tab.id];
  });
  return id;
}

/** Closes any command bar that is open: its window, and the overlay in a tab. */
export async function closeCommandBar(tabId?: number): Promise<boolean> {
  const live = await loadLive();
  const open = Object.values(live.windows).filter((win) => win.kind === 'commandBar');
  for (const win of open) await chrome.windows.remove(win.id).catch(() => undefined);
  if (open.length > 0) {
    await updateLive((state) => {
      for (const win of open) delete state.windows[win.id];
    });
  }
  if (tabId !== undefined) {
    emitToTab(tabId, 'commandBar.dismiss', { tabId });
    // The overlay's ticket is spent: the page cannot be framed again without a new key press.
    const handoff = await readHandoff();
    if (handoff.overlay?.tabId === tabId) await writeHandoff({ overlay: undefined });
  }
  return open.length > 0;
}

/** The command-bar shortcut: opens it, or closes it if it is already open. */
export async function toggleCommandBar(tab: chrome.tabs.Tab | undefined): Promise<'overlay' | 'window' | 'closed'> {
  if (await closeCommandBar()) return 'closed';
  await markGuideStep('commandBar');
  const url = tab ? tabUrl(tab) : '';

  if (tab?.id !== undefined && isArchivable(url) && (await hasAccess('overlay'))) {
    try {
      // The script toggles: a second press removes the overlay it drew.
      await writeHandoff({ overlay: { tabId: tab.id, at: Date.now() } });
      await chrome.scripting.executeScript({ target: { tabId: tab.id }, files: ['content/commandbar-overlay.js'] });
      return 'overlay';
    } catch {
      // The page does not allow it (a store page, a PDF viewer, a blocked site): use the window.
    }
  }
  const bounds = await centredOver(tab?.windowId, BAR_WIDTH, BAR_HEIGHT);
  // The address carries only a one-time nonce; the tab and window wait here for the page to claim them.
  const nonce = newId();
  await writeHandoff({ commandBarWindow: { nonce, tabId: tab?.id ?? null, windowId: tab?.windowId ?? null, at: Date.now() } });
  await openToolWindow('commandBar', pageUrl('commandbar.html', { surface: 'window', ticket: nonce }), bounds, tab);
  return 'window';
}

// ───────────────────────────── quick keys ─────────────────────────────

/**
 * Puts text on the clipboard. A service worker has no clipboard, so the text
 * is written by the page itself when the user has allowed scripts on demand,
 * and otherwise by a very small window of our own. That window copies at once
 * when the user has allowed copying, and otherwise on one press of Return,
 * because a browser only lets a page write to the clipboard in answer to a
 * key press or click made in that page.
 */
export async function copyText(text: string, label: string, tab: chrome.tabs.Tab | undefined): Promise<'page' | 'window'> {
  // Writing from the page needs both: scripts on demand, and leave to copy without a key press in that page.
  if (tab?.id !== undefined && isArchivable(tabUrl(tab)) && (await hasAccess('overlay')) && (await hasAccess('clipboard'))) {
    try {
      const [injected] = await chrome.scripting.executeScript({
        target: { tabId: tab.id },
        func: async (value: string) => {
          try {
            await navigator.clipboard.writeText(value);
            return true;
          } catch {
            return false;
          }
        },
        args: [text],
      });
      if (injected?.result === true) return 'page';
    } catch {
      // Fall through to the window.
    }
  }
  await writeHandoff({ copy: { text, label } });
  const bounds = await centredOver(tab?.windowId, 360, 150);
  await openToolWindow('tool', pageUrl('copy.html', {}), bounds, tab);
  return 'window';
}

export async function copyTabAddress(tab: chrome.tabs.Tab | undefined, format: 'url' | 'markdown'): Promise<void> {
  if (!tab) return;
  const url = tabUrl(tab);
  if (!url) return;
  if (format === 'markdown') await copyText(markdownLink(tab.title ?? '', url), 'Copied as a Markdown link', tab);
  else await copyText(url, 'Copied the address', tab);
}

/** Switches to the tab used before the current one, in the same window. */
export async function previousTab(windowId: number | undefined): Promise<void> {
  const live = await loadLive();
  const win = live.windows[windowId ?? live.lastFocusedWindowId ?? -1];
  if (!win) return;
  for (const id of win.mru.slice(1)) {
    if ((await getTab(id)) && (await focusTab(id))) return;
  }
}
