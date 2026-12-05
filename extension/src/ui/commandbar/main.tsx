/**
 * The command bar's page. It is shown two ways: inside a frame the content
 * script draws over the page, and as a small window of its own everywhere
 * else, which includes the browser's own pages.
 */
import { render } from 'preact';
import type { Handoff } from '../../background/panel';
import { KEYS } from '../../storage/keys';
import { readStored } from '../shared/hooks';
import '../shared/theme.css';
import { CommandBar } from './CommandBar';
import type { Origin } from './CommandBar';
import './commandbar.css';
import { ticketAllows } from './ticket';

function numberParam(params: URLSearchParams, name: string): number | null {
  const value = Number(params.get(name));
  return params.has(name) && Number.isInteger(value) ? value : null;
}

/**
 * Inside a frame, the page only works for the tab whose overlay the service
 * worker just opened. Any web page can put this address in a frame of its own;
 * without a fresh ticket for that tab, such a frame stays empty.
 */
async function overlayOrigin(): Promise<Origin | null> {
  const tab = await chrome.tabs.getCurrent().catch(() => undefined);
  if (tab?.id === undefined) return null;
  const found = await chrome.storage.session.get(KEYS.handoff).catch(() => ({}) as Record<string, unknown>);
  if (!ticketAllows(found[KEYS.handoff] as Handoff | undefined, tab.id, Date.now())) return null;
  return { tabId: tab.id, windowId: tab.windowId };
}

async function start(): Promise<void> {
  const root = document.getElementById('app');
  if (!root) return;
  const params = new URLSearchParams(location.search);
  const framed = window.top !== window;
  let origin: Origin | null;
  if (framed) origin = await overlayOrigin();
  else origin = { tabId: numberParam(params, 'tab'), windowId: numberParam(params, 'window') };
  if (!origin) return;
  const initial = await readStored();
  render(<CommandBar initial={initial} origin={origin} surface={framed ? 'overlay' : 'window'} />, root);
}

void start();
