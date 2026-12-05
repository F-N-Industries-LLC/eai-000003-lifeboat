/**
 * The media controls' isolated page script (E5). It carries messages between
 * the service worker and Lifeboat's script in the page's own world
 * (media-main.ts): the page's playing state one way, and play, pause, next
 * and previous the other. It reads nothing else from the page.
 */
import { request } from '../bus/bus';
import type { PageMediaState } from '../core/media';
import { cleanPageState } from '../core/media';

const SLOT = '__lifeboatMedia';
const scope = globalThis as unknown as Record<string, boolean | undefined>;

declare module '../bus/protocol' {
  interface Events {
    /** Service worker to a tab: carry out a media action in the page, or report its state again. */
    'media.command': { action: string };
  }
}

function startRelay(): void {
  let sent = '';
  let alive = true;

  function report(state: PageMediaState): void {
    const key = JSON.stringify(state);
    if (key === sent || !alive) return;
    sent = key;
    request('media.report', { state }).catch((error: unknown) => {
      if (String(error).includes('Extension context invalidated')) alive = false;
      sent = '';
    });
  }

  document.addEventListener('lifeboat-media-state', (event) => {
    const detail = (event as CustomEvent<unknown>).detail;
    if (typeof detail !== 'string' || detail.length > 4000) return;
    try {
      report(cleanPageState(JSON.parse(detail)));
    } catch {
      // Not ours, or not JSON: ignore.
    }
  });

  chrome.runtime.onMessage.addListener((message: unknown, _sender, sendResponse) => {
    const envelope = message as { lifeboat?: number; kind?: string; type?: string; payload?: { action?: unknown } } | null;
    if (envelope?.lifeboat !== 1 || envelope.kind !== 'event' || envelope.type !== 'media.command') return undefined;
    const action = envelope.payload?.action;
    if (typeof action !== 'string') return undefined;
    if (action === 'report') sent = '';
    document.dispatchEvent(new CustomEvent('lifeboat-media-command', { detail: action }));
    sendResponse(true);
    return undefined;
  });

  // Ask the page's half for where things stand, now and once the page has settled.
  const ask = (): void => void document.dispatchEvent(new CustomEvent('lifeboat-media-command', { detail: 'report' }));
  ask();
  setTimeout(ask, 500);
}

if (!scope[SLOT] && window === window.top) {
  scope[SLOT] = true;
  startRelay();
}
