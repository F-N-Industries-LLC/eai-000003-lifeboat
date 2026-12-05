/**
 * The overlay's ticket. The command bar's page can be put in a frame by any
 * web page, because the overlay needs it to be. So inside a frame it only
 * works for the tab whose overlay the service worker opened a moment ago, in
 * answer to the user's own key press; the worker writes that down in session
 * storage, which web pages and content scripts cannot read or write.
 */
import type { Handoff } from '../../background/panel';

/** How long a ticket is good for after the key press that wrote it. */
export const TICKET_MS = 5000;

export function ticketAllows(handoff: Handoff | undefined, tabId: number, now: number): boolean {
  const ticket = handoff?.overlay;
  return ticket !== undefined && ticket.tabId === tabId && Math.abs(now - ticket.at) <= TICKET_MS;
}
