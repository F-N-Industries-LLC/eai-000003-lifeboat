/**
 * Draws the command bar over the page. The service worker injects this file
 * each time the command-bar shortcut is pressed in a tab where the user has
 * allowed scripts on demand; nothing of Lifeboat's runs in a page otherwise.
 * The first injection draws the overlay; a second removes it, so the shortcut
 * toggles.
 *
 * The page cannot reach into the overlay: it sits in a closed shadow root and
 * the bar itself is a frame of the extension's own origin.
 */
import { on, request } from '../bus/bus';

interface Overlay {
  toggle(): void;
}

const SLOT = '__lifeboatCommandBar';
const scope = globalThis as unknown as Record<string, Overlay | undefined>;

function createOverlay(): Overlay {
  let host: HTMLElement | null = null;
  let previousFocus: Element | null = null;

  const onKeyDown = (event: KeyboardEvent): void => {
    if (event.key !== 'Escape') return;
    event.preventDefault();
    event.stopPropagation();
    dismiss(true);
  };

  function remove(): void {
    if (!host) return;
    host.remove();
    host = null;
    window.removeEventListener('keydown', onKeyDown, true);
    if (previousFocus instanceof HTMLElement) previousFocus.focus({ preventScroll: true });
    previousFocus = null;
  }

  /** Takes the overlay away. `tell` lets the service worker spend the ticket. */
  function dismiss(tell: boolean): void {
    if (!host) return;
    remove();
    if (tell) void request('commandBar.close', {}).catch(() => undefined);
  }

  function show(): void {
    previousFocus = document.activeElement;
    host = document.createElement('lifeboat-command-bar');
    host.style.cssText = 'all: initial; position: fixed; inset: 0; z-index: 2147483647;';
    const root = host.attachShadow({ mode: 'closed' });

    const style = document.createElement('style');
    style.textContent = `
      .scrim { position: fixed; inset: 0; background: rgba(10, 14, 20, 0.28); }
      iframe {
        position: fixed; top: min(18vh, 160px); left: 50%; transform: translateX(-50%);
        width: min(680px, calc(100vw - 32px)); height: min(460px, calc(100vh - 64px));
        border: 1px solid rgba(128, 128, 128, 0.35); border-radius: 14px;
        box-shadow: 0 24px 70px rgba(0, 0, 0, 0.35), 0 2px 6px rgba(0, 0, 0, 0.2);
        background: Canvas; color-scheme: light dark;
      }
      @media (prefers-reduced-motion: no-preference) {
        .scrim { animation: fade 120ms ease-out; }
        iframe { animation: pop 140ms cubic-bezier(0.2, 0.8, 0.2, 1); }
      }
      @keyframes fade { from { opacity: 0; } }
      @keyframes pop { from { opacity: 0; transform: translateX(-50%) scale(0.98); } }
    `;
    const scrim = document.createElement('div');
    scrim.className = 'scrim';
    scrim.addEventListener('pointerdown', (event) => {
      event.preventDefault();
      dismiss(true);
    });
    const frame = document.createElement('iframe');
    frame.title = 'Lifeboat command bar';
    frame.src = chrome.runtime.getURL('commandbar.html?surface=overlay');
    frame.addEventListener('load', () => frame.focus());
    root.append(style, scrim, frame);

    (document.body ?? document.documentElement).append(host);
    window.addEventListener('keydown', onKeyDown, true);
    frame.focus();
  }

  // The bar closes itself through the service worker, which tells this tab.
  on('commandBar.dismiss', () => dismiss(false));

  return {
    toggle(): void {
      if (host) dismiss(true);
      else show();
    },
  };
}

const overlay = scope[SLOT] ?? (scope[SLOT] = createOverlay());
overlay.toggle();
