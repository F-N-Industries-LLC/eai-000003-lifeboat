/**
 * The recent-tab picker's page. Like the command bar it is shown two ways: in
 * a frame the content script draws over the page, and as a small window of its
 * own everywhere else.
 */
import { render } from 'preact';
import type { RecentWalk } from '../../core/recent';
import { KEYS } from '../../storage/keys';
import { claimOverlayTicket, claimWindowTicket } from '../commandbar/ticket';
import { readStored } from '../shared/hooks';
import '../shared/theme.css';
import { Picker } from './Picker';
import './recent.css';

/**
 * Inside a frame the page only works for the tab whose picker the service
 * worker just opened, and only for the first frame that claims it; as a
 * window of its own, only with the one-time ticket the worker put in its
 * address. Any web page can frame or open this address; such a copy stays
 * empty and shows no tab title to anyone.
 */
async function allowed(framed: boolean): Promise<boolean> {
  if (!framed) return (await claimWindowTicket('recentWindow', new URLSearchParams(location.search).get('ticket'), Date.now()).catch(() => null)) !== null;
  const tab = await chrome.tabs.getCurrent().catch(() => undefined);
  if (tab?.id === undefined) return false;
  return claimOverlayTicket('recentOverlay', tab.id, Date.now()).catch(() => false);
}

async function start(): Promise<void> {
  const root = document.getElementById('app');
  if (!root) return;
  const framed = window.top !== window;
  if (!(await allowed(framed))) {
    if (!framed) window.close();
    return;
  }
  const found = await chrome.storage.session.get(KEYS.recent).catch(() => ({}) as Record<string, unknown>);
  const walk = found[KEYS.recent] as RecentWalk | undefined;
  if (!walk) {
    if (!framed) window.close();
    return;
  }
  const commands = typeof chrome.commands?.getAll === 'function' ? await chrome.commands.getAll().catch(() => []) : [];
  const shortcut = commands.find((command) => command.name === 'tab.showRecent')?.shortcut ?? '';
  render(<Picker initial={await readStored()} walk={walk} surface={framed ? 'overlay' : 'window'} shortcut={shortcut} />, root);
}

void start();
