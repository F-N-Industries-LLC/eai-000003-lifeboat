/**
 * When a click on a link becomes a Peek preview (E2 requirements 1, 2 and 6).
 * Pure, so the page script and the tests share one rule.
 */
import { registrableDomain } from './site';
import { isWebAddress } from './url';

export interface LinkClick {
  /** The link's address, resolved. */
  href: string;
  /** The address of the page the link is on. */
  page: string;
  /** Mouse button: 0 is the main one. */
  button: number;
  shiftKey: boolean;
  ctrlKey: boolean;
  metaKey: boolean;
  altKey: boolean;
  /** The link saves a file instead of opening a page. */
  download: boolean;
}

export interface PeekContext {
  /** Peek is switched on, and the worker is there to open it. */
  enabled: boolean;
  /** The tab is the one tab of a favorite or pinned item that has not turned Peek off. */
  pinned: boolean;
  /** The page is itself showing inside a Peek preview: links there behave normally. */
  inPeek: boolean;
}

/**
 * Two addresses are on the same site when their registrable domains match
 * (`mail.google.com` and `docs.google.com` are one site; `alice.github.io` and
 * `bob.github.io` are two). Local and IP hosts must match exactly.
 */
export function sameSite(a: string, b: string): boolean {
  const first = registrableDomain(a);
  return first !== null && first === registrableDomain(b);
}

export function shouldPeek(click: LinkClick, context: PeekContext): boolean {
  if (!context.enabled || context.inPeek) return false;
  if (click.button !== 0 || click.download) return false;
  // Ctrl, Command and Alt already mean something to the browser (a new tab, a download): leave them alone.
  if (click.ctrlKey || click.metaKey || click.altKey) return false;
  if (!isWebAddress(click.href)) return false;
  // Shift+click peeks at any link, in any tab.
  if (click.shiftKey) return true;
  // A plain click peeks only from a favorite or pinned tab, and only at another site.
  return context.pinned && !sameSite(click.href, click.page);
}
