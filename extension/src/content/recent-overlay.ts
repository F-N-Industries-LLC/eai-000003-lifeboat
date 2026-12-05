/**
 * Draws the recent-tab picker over the page (build document X9.1). The service
 * worker injects this file when the picker opens in a tab where the user has
 * allowed scripts on demand; nothing of Lifeboat's runs in a page otherwise.
 *
 * The page cannot reach into the picker: it sits in a closed shadow root and
 * the list itself is a frame of the extension's own origin, so no tab title
 * ever enters the page. This script knows nothing about the tabs. All it can
 * tell the service worker is "the modifier was let go" or "Escape was
 * pressed", for the case where the keyboard is still with the page rather
 * than with the picker's frame.
 */
import { on, request } from '../bus/bus';

interface Overlay {
  show(): void;
}

const SLOT = '__lifeboatRecentTabs';
const scope = globalThis as unknown as Record<string, Overlay | undefined>;

function createOverlay(): Overlay {
  let host: HTMLElement | null = null;
  let previousFocus: Element | null = null;

  const onKeyUp = (event: KeyboardEvent): void => {
    // A modifier key going up, with no modifier left held: the user let go.
    if (!['Alt', 'Control', 'Meta', 'OS'].includes(event.key)) return;
    if (event.altKey || event.ctrlKey || event.metaKey) return;
    void request('recent.release', {}).catch(() => undefined);
  };
  const onKeyDown = (event: KeyboardEvent): void => {
    if (event.key !== 'Escape') return;
    event.preventDefault();
    event.stopPropagation();
    void request('recent.release', { cancel: true }).catch(() => undefined);
  };

  function remove(): void {
    if (!host) return;
    host.remove();
    host = null;
    window.removeEventListener('keyup', onKeyUp, true);
    window.removeEventListener('keydown', onKeyDown, true);
    if (previousFocus instanceof HTMLElement) previousFocus.focus({ preventScroll: true });
    previousFocus = null;
  }

  function show(): void {
    if (host) return;
    previousFocus = document.activeElement;
    host = document.createElement('lifeboat-recent-tabs');
    host.style.cssText = 'all: initial; position: fixed; inset: 0; z-index: 2147483647;';
    const root = host.attachShadow({ mode: 'closed' });

    const style = document.createElement('style');
    style.textContent = `
      .scrim { position: fixed; inset: 0; background: rgba(10, 14, 20, 0.22); }
      iframe {
        position: fixed; top: 50%; left: 50%; transform: translate(-50%, -50%);
        width: min(440px, calc(100vw - 32px)); height: min(520px, calc(100vh - 64px));
        border: 1px solid rgba(128, 128, 128, 0.35); border-radius: 14px;
        box-shadow: 0 24px 70px rgba(0, 0, 0, 0.35), 0 2px 6px rgba(0, 0, 0, 0.2);
        background: Canvas; color-scheme: light dark;
      }
      @media (prefers-reduced-motion: no-preference) {
        .scrim { animation: fade 100ms ease-out; }
        iframe { animation: pop 110ms cubic-bezier(0.2, 0.8, 0.2, 1); }
      }
      @keyframes fade { from { opacity: 0; } }
      @keyframes pop { from { opacity: 0; transform: translate(-50%, -50%) scale(0.98); } }
    `;
    const scrim = document.createElement('div');
    scrim.className = 'scrim';
    scrim.addEventListener('pointerdown', (event) => {
      event.preventDefault();
      void request('recent.release', { cancel: true }).catch(() => undefined);
    });
    const frame = document.createElement('iframe');
    frame.title = 'Lifeboat recent tabs';
    frame.src = chrome.runtime.getURL('recent.html?surface=overlay');
    frame.addEventListener('load', () => frame.focus());
    root.append(style, scrim, frame);

    (document.body ?? document.documentElement).append(host);
    window.addEventListener('keyup', onKeyUp, true);
    window.addEventListener('keydown', onKeyDown, true);
    frame.focus();
  }

  // The service worker ends the walk and tells this tab.
  on('recent.dismiss', () => remove());

  return { show };
}

const overlay = scope[SLOT] ?? (scope[SLOT] = createOverlay());
overlay.show();
