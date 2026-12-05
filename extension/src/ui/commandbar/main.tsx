/**
 * The command bar's page. It is shown two ways: inside a frame the content
 * script draws over the page, and as a small window of its own everywhere
 * else, which includes the browser's own pages.
 */
import { render } from 'preact';
import { readStored } from '../shared/hooks';
import '../shared/theme.css';
import { CommandBar } from './CommandBar';
import type { Origin } from './CommandBar';
import './commandbar.css';
import { claimOverlayTicket, windowOrigin } from './ticket';

/**
 * Inside a frame, the page only works for the tab whose overlay the service
 * worker just opened, and only for the first frame that claims it. Any web
 * page can put this address in a frame of its own; such a frame stays empty.
 */
async function overlayOrigin(): Promise<Origin | null> {
  const tab = await chrome.tabs.getCurrent().catch(() => undefined);
  if (tab?.id === undefined) return null;
  if (!(await claimOverlayTicket('overlay', tab.id, Date.now()).catch(() => false))) return null;
  return { tabId: tab.id, windowId: tab.windowId };
}

async function start(): Promise<void> {
  const root = document.getElementById('app');
  if (!root) return;
  const params = new URLSearchParams(location.search);
  const framed = window.top !== window;
  let origin: Origin | null;
  // As a window of its own, only the window the worker opened works: see ticket.ts.
  if (framed) origin = await overlayOrigin();
  else origin = await windowOrigin(params, Date.now()).catch(() => null);
  if (!origin) return;
  const initial = await readStored();
  render(<CommandBar initial={initial} origin={origin} surface={framed ? 'overlay' : 'window'} />, root);
}

void start();
