/**
 * Peek's page script (E2). It runs only on sites the user has allowed, and
 * does three small things:
 *
 *   - catches the click on a link that should open in a preview, before the
 *     page or the browser acts on it, and asks the service worker to open it;
 *   - while a preview is open over this page, dims the page and shows the
 *     preview's three buttons beside it; a click on the dimmed page closes
 *     the preview;
 *   - when this page is itself the preview, closes it on Escape.
 *
 * It never reads the page's content, and what it draws sits in a closed
 * shadow root that the page cannot reach into.
 */
import { request } from '../bus/bus';
import type { ClickPlace, PeekPageContext } from '../background/features/peek';
import { shouldPeek } from '../core/peek-rules';

const SLOT = '__lifeboatPeek';
const scope = globalThis as unknown as Record<string, boolean | undefined>;

function start(): void {
  let context: PeekPageContext = { enabled: false, pinned: false, inPeek: false };
  let backdrop: HTMLElement | null = null;
  let alive = true;

  const ask = async <T>(work: () => Promise<T>): Promise<T | undefined> => {
    if (!alive) return undefined;
    try {
      return await work();
    } catch (error) {
      // The extension was updated or removed under this page: go quiet.
      if (String(error).includes('Extension context invalidated')) {
        alive = false;
        hideBackdrop();
      }
      return undefined;
    }
  };

  const refresh = (): void => {
    void ask(() => request('peek.context', {})).then((answer) => {
      if (answer) context = answer;
    });
  };

  function linkOf(event: Event): HTMLAnchorElement | HTMLAreaElement | null {
    for (const node of event.composedPath()) {
      if ((node instanceof HTMLAnchorElement || node instanceof HTMLAreaElement) && node.href) return node;
    }
    return null;
  }

  function onClick(event: MouseEvent): void {
    if (!alive || event.defaultPrevented || !event.isTrusted) return;
    const link = linkOf(event);
    if (!link) return;
    const peek = shouldPeek(
      { href: link.href, page: location.href, button: event.button, shiftKey: event.shiftKey, ctrlKey: event.ctrlKey, metaKey: event.metaKey, altKey: event.altKey, download: link.hasAttribute('download') },
      context,
    );
    if (!peek) return;
    event.preventDefault();
    event.stopImmediatePropagation();
    // A click made with the keyboard has no place on the screen.
    const place: ClickPlace | undefined =
      event.detail > 0 ? { screenX: event.screenX, screenY: event.screenY, clientX: event.clientX, clientY: event.clientY, innerWidth: window.innerWidth, innerHeight: window.innerHeight } : undefined;
    void ask(() => request('peek.open', { url: link.href, ...(place ? { place } : {}) }));
  }

  function onKeyDown(event: KeyboardEvent): void {
    if (event.key === 'Enter') refresh();
    if (event.key !== 'Escape' || !alive) return;
    if (!context.inPeek && !backdrop) return;
    event.preventDefault();
    event.stopImmediatePropagation();
    void ask(() => request('peek.close', {}));
  }

  function button(label: string, path: string, act: () => void): HTMLButtonElement {
    const element = document.createElement('button');
    element.type = 'button';
    element.title = label;
    element.setAttribute('aria-label', label);
    element.innerHTML = `<svg viewBox="0 0 16 16" width="16" height="16" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><path d="${path}"/></svg>`;
    element.addEventListener('pointerdown', () => void ask(() => request('peek.hold', {})));
    element.addEventListener('click', (event) => {
      event.stopPropagation();
      act();
    });
    return element;
  }

  function showBackdrop(canSplit: boolean): void {
    hideBackdrop();
    const host = document.createElement('lifeboat-peek');
    host.style.cssText = 'all: initial; position: fixed; inset: 0; z-index: 2147483647;';
    const root = host.attachShadow({ mode: 'closed' });
    const style = document.createElement('style');
    style.textContent = `
      .scrim { position: fixed; inset: 0; background: rgba(10, 14, 20, 0.45); cursor: default; }
      .bar { position: fixed; top: 14px; right: 10px; display: flex; flex-direction: column; gap: 8px; }
      button {
        all: unset; box-sizing: border-box; width: 32px; height: 32px; border-radius: 16px; display: grid; place-items: center;
        background: rgba(255, 255, 255, 0.94); color: #1b2330; cursor: pointer; box-shadow: 0 1px 4px rgba(0, 0, 0, 0.35);
      }
      button:hover { background: #ffffff; }
      button:focus-visible { outline: 2px solid #4c9ffe; outline-offset: 2px; }
      @media (prefers-color-scheme: dark) { button { background: rgba(40, 46, 56, 0.96); color: #f2f4f7; } button:hover { background: #333a46; } }
    `;
    const scrim = document.createElement('div');
    scrim.className = 'scrim';
    scrim.addEventListener('click', () => void ask(() => request('peek.close', {})));
    const bar = document.createElement('div');
    bar.className = 'bar';
    bar.setAttribute('role', 'toolbar');
    bar.setAttribute('aria-label', 'Peek preview');
    bar.append(button('Close the preview', 'M4 4l8 8M12 4l-8 8', () => void ask(() => request('peek.close', {}))));
    bar.append(button('Open as a tab', 'M9.5 3H13v3.5M13 3L8.5 7.5M6.5 13H3V9.5M3 13l4.5-4.5', () => void ask(() => request('peek.expand', {}))));
    if (canSplit) bar.append(button('Open beside this page', 'M2.5 3.5h11v9h-11zM8 3.5v9', () => void ask(() => request('peek.split', {}))));
    root.append(style, scrim, bar);
    (document.documentElement ?? document).appendChild(host);
    backdrop = host;
  }

  function hideBackdrop(): void {
    backdrop?.remove();
    backdrop = null;
  }

  chrome.runtime.onMessage.addListener((message: unknown, _sender, sendResponse) => {
    const envelope = message as { lifeboat?: number; kind?: string; type?: string; payload?: { open?: boolean; canSplit?: boolean } } | null;
    if (envelope?.lifeboat !== 1 || envelope.kind !== 'event') return undefined;
    // What the worker knows about this tab changed (it is now a pinned item's tab, or the preview itself).
    if (envelope.type === 'peek.refresh') refresh();
    if (envelope.type !== 'peek.backdrop' || window !== window.top) return undefined;
    if (envelope.payload?.open) showBackdrop(Boolean(envelope.payload.canSplit));
    else hideBackdrop();
    sendResponse(true); // The worker learns that the page behind is dimmed, and leaves "click outside" to it.
    return undefined;
  });

  window.addEventListener('click', onClick, true);
  window.addEventListener('keydown', onKeyDown, true);
  // Whether this tab is a pinned one can change at any time: ask again just before it matters.
  window.addEventListener('mousedown', refresh, true);
  window.addEventListener('pageshow', refresh);
  document.addEventListener('visibilitychange', () => {
    if (!document.hidden) refresh();
  });
  refresh();
}

if (!scope[SLOT]) {
  scope[SLOT] = true;
  start();
}
