/**
 * Showing the sidebar and steering it to a view. The sidebar is the browser's
 * side panel where there is one; elsewhere it is the same page opened in a
 * tab (constitution 5).
 */
import { emit } from '../bus/bus';
import type { PanelView } from '../bus/protocol';
import { capabilities } from '../platform/capabilities';
import { HANDOFF_LOCK, KEYS } from '../storage/keys';
import { readSession, withLock, writeSession } from '../storage/store';
import { createTabAt, currentNormalWindow } from './browser';

export interface PanelIntent {
  view: PanelView;
  /** Something for the view to start doing, for example `newSpace` or `newFolder`. */
  action?: string;
  at: number;
}

export interface Handoff {
  panel?: PanelIntent;
  /** Text waiting to be copied by the small copy window. */
  copy?: { text: string; label: string };
  /**
   * The tab the command-bar overlay was just opened in. The command bar's page
   * refuses to work inside a frame unless it finds its own tab here, so a web
   * page cannot embed it on its own.
   */
  overlay?: { tabId: number; at: number };
  /** The same kind of ticket for the recent-tab picker drawn over a page. */
  recentOverlay?: { tabId: number; at: number };
  /**
   * The command bar opened as a window of its own: the one-time nonce in its
   * address, and the tab and window it is for. The page takes those from here,
   * never from its address, so a web page that opens it gets nothing.
   */
  commandBarWindow?: WindowTicket;
  /** The same for the recent-tab picker's window. */
  recentWindow?: WindowTicket;
}

export interface WindowTicket {
  nonce: string;
  tabId: number | null;
  windowId: number | null;
  at: number;
}

export async function readHandoff(): Promise<Handoff> {
  return (await readSession<Handoff>(KEYS.handoff)) ?? {};
}

export async function writeHandoff(patch: Partial<Handoff>): Promise<void> {
  // Under the same lock the pages take to claim a ticket, so neither write is lost.
  await withLock(HANDOFF_LOCK, async () => {
    const next: Handoff = { ...(await readHandoff()), ...patch };
    for (const key of Object.keys(next) as (keyof Handoff)[]) if (next[key] === undefined) delete next[key];
    await writeSession(KEYS.handoff, next);
  });
}

/**
 * Opens the side panel in a window. The browser only allows this in direct
 * response to a user action, so callers handling a shortcut or a menu click
 * call it before doing anything asynchronous.
 */
export function openSidePanelNow(windowId: number | undefined): void {
  if (windowId === undefined || !capabilities().sidePanel) return;
  try {
    void chrome.sidePanel.open({ windowId }).catch(() => undefined);
  } catch {
    // Not in response to a user action: the view is still handed over below.
  }
}

/** Shows a view of the sidebar, opening the sidebar if it can. */
export async function showPanel(view: PanelView, action?: string, windowId?: number): Promise<void> {
  await writeHandoff({ panel: { view, ...(action ? { action } : {}), at: Date.now() } });
  emit('panel.navigate', { view, ...(action ? { action } : {}), ...(windowId !== undefined ? { windowId } : {}) });
  if (capabilities().sidePanel) {
    openSidePanelNow(windowId ?? (await currentNormalWindow())?.id);
    return;
  }
  // No side panel in this browser: the sidebar is a page.
  const url = chrome.runtime.getURL('sidepanel.html');
  const [existing] = await chrome.tabs.query({ url: `${url}*` }).catch(() => []);
  if (existing?.id !== undefined) {
    await chrome.tabs.update(existing.id, { active: true });
    await chrome.windows.update(existing.windowId, { focused: true }).catch(() => undefined);
  } else {
    const win = await currentNormalWindow(windowId);
    if (win?.id !== undefined) await createTabAt({ windowId: win.id, url: `${url}?surface=tab` });
    else await chrome.tabs.create({ url: `${url}?surface=tab` });
  }
}

/** Commands that end in the sidebar; their shortcut handler opens the panel first, while it still may. */
export const PANEL_COMMANDS: Record<string, { view: PanelView; action?: string }> = {
  'archive.open': { view: 'archive' },
  'settings.open': { view: 'settings' },
  'arcImport.start': { view: 'arcImport' },
  'backup.export': { view: 'backup', action: 'export' },
  'backup.import': { view: 'backup', action: 'import' },
  'space.new': { view: 'sidebar', action: 'newSpace' },
  'sidebar.newFolder': { view: 'sidebar', action: 'newFolder' },
  'space.edit': { view: 'sidebar', action: 'editSpace' },
  'archive.clear': { view: 'archive', action: 'clear' },
  'routing.open': { view: 'settings', action: 'routing' },
  'shortcuts.open': { view: 'settings', action: 'shortcuts' },
  'boosts.open': { view: 'boosts' },
  'pairing.open': { view: 'settings', action: 'pairing' },
  // Clear's count, its Undo and the selection all live in the sidebar.
  'sidebar.clear': { view: 'sidebar' },
  'sidebar.selectAll': { view: 'sidebar', action: 'selectAll' },
  'help.guide': { view: 'sidebar', action: 'guide' },
};
