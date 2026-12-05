/**
 * The recent-tab picker's page. Like the command bar it is shown two ways: in
 * a frame the content script draws over the page, and as a small window of its
 * own everywhere else.
 */
import { render } from 'preact';
import type { Handoff } from '../../background/panel';
import type { RecentWalk } from '../../core/recent';
import { KEYS } from '../../storage/keys';
import { TICKET_MS } from '../commandbar/ticket';
import { readStored } from '../shared/hooks';
import '../shared/theme.css';
import { Picker } from './Picker';
import './recent.css';

/**
 * Inside a frame the page only works for the tab whose picker the service
 * worker just opened. Any web page can put this address in a frame of its own;
 * without a fresh ticket for that tab, such a frame stays empty and shows no
 * tab title to anyone.
 */
async function framedAllowed(): Promise<boolean> {
  const tab = await chrome.tabs.getCurrent().catch(() => undefined);
  if (tab?.id === undefined) return false;
  const found = await chrome.storage.session.get(KEYS.handoff).catch(() => ({}) as Record<string, unknown>);
  const ticket = (found[KEYS.handoff] as Handoff | undefined)?.recentOverlay;
  return ticket !== undefined && ticket.tabId === tab.id && Math.abs(Date.now() - ticket.at) <= TICKET_MS;
}

async function start(): Promise<void> {
  const root = document.getElementById('app');
  if (!root) return;
  const framed = window.top !== window;
  if (framed && !(await framedAllowed())) return;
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
