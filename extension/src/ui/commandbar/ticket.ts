/**
 * Tickets for the command bar's and the recent-tab picker's pages. Both pages
 * are web accessible, because the overlays need them to be, so any web page can
 * put them in a frame of its own or open them as a page of their own. They only
 * work when the service worker opened them, in answer to the user's own key
 * press; the worker writes that down in session storage, which web pages and
 * content scripts cannot read or write.
 *
 *  - Inside a frame (the overlay): a ticket for that tab, at most 5 seconds
 *    old, spent by the first frame that claims it. A second frame the page adds
 *    in those seconds gets nothing.
 *  - As a window of its own: the worker puts a random one-time nonce in the
 *    page's address and keeps the tab and window the bar is for beside it. The
 *    page claims the record that matches its nonce, takes the tab and window
 *    from it (never from its own address) and spends it.
 */
import type { Handoff, WindowTicket } from '../../background/panel';
import type { LiveState } from '../../background/state';
import { HANDOFF_LOCK, KEYS } from '../../storage/keys';
import { readKey, readSession, withLock, writeSession } from '../../storage/store';
import type { Origin } from './CommandBar';

/** How long an overlay ticket is good for after the key press that wrote it. */
export const TICKET_MS = 5000;
/** How long a window ticket is good for: opening a window takes longer than drawing a frame. */
export const WINDOW_TICKET_MS = 15_000;

export function ticketAllows(handoff: Handoff | undefined, tabId: number, now: number): boolean {
  const ticket = handoff?.overlay;
  return ticket !== undefined && ticket.tabId === tabId && Math.abs(now - ticket.at) <= TICKET_MS;
}

function sessionAvailable(): boolean {
  return typeof chrome !== 'undefined' && chrome.storage?.session !== undefined;
}

/**
 * Claims the overlay ticket for `tabId`: true for the first caller within the
 * ticket's 5 seconds, false for everyone else. Read, check and clear happen
 * under one lock, so two frames cannot both pass.
 */
export function claimOverlayTicket(field: 'overlay' | 'recentOverlay', tabId: number, now: number): Promise<boolean> {
  if (!sessionAvailable()) return Promise.resolve(false);
  return withLock(HANDOFF_LOCK, async () => {
    const handoff = (await readSession<Handoff>(KEYS.handoff)) ?? {};
    const ticket = handoff[field];
    if (ticket === undefined || ticket.tabId !== tabId || Math.abs(now - ticket.at) > TICKET_MS) return false;
    delete handoff[field];
    await writeSession(KEYS.handoff, handoff);
    return true;
  });
}

/** Claims and spends the window ticket that matches `nonce`, or returns null. */
export function claimWindowTicket(field: 'commandBarWindow' | 'recentWindow', nonce: string | null, now: number): Promise<WindowTicket | null> {
  if (!nonce || !sessionAvailable()) return Promise.resolve(null);
  return withLock(HANDOFF_LOCK, async () => {
    const handoff = (await readSession<Handoff>(KEYS.handoff)) ?? {};
    const ticket = handoff[field];
    if (ticket === undefined || ticket.nonce !== nonce) return null;
    // A wrong-but-present nonce leaves the real ticket alone; a matching one is spent whether fresh or not.
    delete handoff[field];
    await writeSession(KEYS.handoff, handoff);
    return Math.abs(now - ticket.at) <= WINDOW_TICKET_MS ? ticket : null;
  });
}

/**
 * Where a command bar shown as a window of its own came from: the tab and
 * window the worker recorded for its ticket. Null when the page was not opened
 * by the worker.
 *
 * A browser without session storage has nowhere to keep a ticket; there the
 * page must be in a window the worker recorded as the command bar's own (it
 * writes that just after creating the window, so the page waits up to
 * `waitMs` for it), and the tab and window come from that record.
 */
export async function windowOrigin(params: URLSearchParams, now: number, currentWindowId?: number, waitMs = 2000): Promise<Origin | null> {
  if (sessionAvailable()) {
    const ticket = await claimWindowTicket('commandBarWindow', params.get('ticket'), now);
    return ticket ? { tabId: ticket.tabId, windowId: ticket.windowId } : null;
  }
  const own = currentWindowId ?? (await chrome.windows.getCurrent().catch(() => undefined))?.id;
  if (own === undefined) return null;
  const until = Date.now() + waitMs;
  for (;;) {
    const live = await readKey<Partial<LiveState>>(KEYS.live, () => ({}));
    const record = live.windows?.[own];
    if (record?.kind === 'commandBar') return { tabId: record.origin?.tabId ?? null, windowId: record.origin?.windowId ?? null };
    if (Date.now() >= until) return null;
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
}
