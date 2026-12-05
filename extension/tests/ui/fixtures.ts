/** A small document and live state for the tests of the pages' pure logic. */
import { emptyLive } from '../../src/background/state';
import type { LiveState, LiveTab } from '../../src/background/state';
import { createItem, createSpace } from '../../src/core/document';
import type { ArchiveEntry, Item, LifeboatDocument, Space } from '../../src/core/model';
import { emptyDocument } from '../../src/core/model';
import type { Capabilities } from '../../src/platform/capabilities';

export const NOW = Date.UTC(2026, 10, 25, 12, 0, 0);
export const WINDOW = 1;

export const ALL_CAPS: Capabilities = {
  sidePanel: true,
  sidePanelClose: true,
  tabGroups: true,
  splitView: false,
  userScripts: false,
  tabsMove: true,
  windows: true,
  sessionStorage: true,
  contextMenus: true,
  commands: true,
  favicons: true,
  scripting: true,
  nativeMessaging: false,
  downloads: false,
  alarms: true,
  bookmarks: false,
  history: false,
};

export interface Scene {
  doc: LifeboatDocument;
  live: LiveState;
  work: Space;
  home: Space;
  items: Record<string, Item>;
  tab(url: string): LiveTab;
}

let nextTabId = 100;

export function addTab(live: LiveState, tab: Partial<LiveTab> & { url: string }): LiveTab {
  const id = tab.id ?? nextTabId++;
  const windowId = tab.windowId ?? WINDOW;
  const record: LiveTab = { id, windowId, index: Object.keys(live.tabs).length, title: tab.url, spaceId: null, itemId: null, lastViewed: NOW, routed: true, ...tab };
  live.tabs[id] = record;
  live.windows[windowId]?.mru.push(id);
  return record;
}

/**
 * Work:  Mail (pin, open) · Planning (folder) › Roadmap, Q3 (folder) › Goals · Tracker (pin)
 *        open tabs: News, Search
 * Home:  Recipes (pin) ; open tab: Weather
 * Favorites: Chat (open), Calendar
 */
export function scene(): Scene {
  const doc = emptyDocument();
  const work = createSpace(doc, { name: 'Work', color: '#3366CC', homeBrowser: 'chrome' }, NOW);
  const home = createSpace(doc, { name: 'Home', color: '#CC6633', icon: '🏡', homeBrowser: 'chrome' }, NOW);
  const items: Record<string, Item> = {};
  const pin = (name: string, spaceId: string, url: string, parentId: string | null = null): Item => (items[name] = createItem(doc, { kind: 'pin', spaceId, parentId, title: name, url }, NOW));
  const folder = (name: string, spaceId: string, parentId: string | null = null): Item => (items[name] = createItem(doc, { kind: 'folder', spaceId, parentId, title: name }, NOW));
  items.Chat = createItem(doc, { kind: 'favorite', spaceId: null, title: 'Chat', url: 'https://chat.example.com/' }, NOW);
  items.Calendar = createItem(doc, { kind: 'favorite', spaceId: null, title: 'Calendar', url: 'https://calendar.example.com/' }, NOW);
  pin('Mail', work.id, 'https://mail.example.com/inbox');
  folder('Planning', work.id);
  pin('Roadmap', work.id, 'https://docs.example.com/roadmap', items.Planning?.id);
  folder('Q3', work.id, items.Planning?.id);
  pin('Goals', work.id, 'https://docs.example.com/q3-goals', items.Q3?.id);
  pin('Tracker', work.id, 'https://tracker.example.com/board');
  pin('Recipes', home.id, 'https://food.example.org/recipes');

  const live = emptyLive();
  live.windows[WINDOW] = { id: WINDOW, kind: 'normal', activeSpaceId: work.id, mru: [] };
  live.activeSpaceId = work.id;
  live.lastFocusedWindowId = WINDOW;
  addTab(live, { url: 'https://news.example.com/today', title: 'Today’s news', spaceId: work.id, lastViewed: NOW - 1000 });
  addTab(live, { url: 'https://mail.example.com/inbox', title: 'Inbox (3)', spaceId: work.id, itemId: items.Mail?.id ?? null, lastViewed: NOW - 2000 });
  addTab(live, { url: 'https://search.example.com/?q=boats', title: 'boats - Search', spaceId: work.id, lastViewed: NOW - 3000 });
  addTab(live, { url: 'https://weather.example.org/', title: 'Weather', spaceId: home.id, lastViewed: NOW - 4000 });
  addTab(live, { url: 'https://chat.example.com/', title: 'Chat', spaceId: work.id, itemId: items.Chat?.id ?? null, lastViewed: NOW - 5000 });
  return {
    doc,
    live,
    work,
    home,
    items,
    tab: (url) => Object.values(live.tabs).find((tab) => tab.url === url) as LiveTab,
  };
}

export function archiveEntry(index: number, overrides: Partial<ArchiveEntry> = {}): ArchiveEntry {
  return {
    id: `00000000-0000-4000-8000-${String(index).padStart(12, '0')}`,
    title: `Archived page ${index}`,
    url: `https://archive-${index % 97}.example.net/page/${index}`,
    spaceId: null,
    spaceName: null,
    closedAt: new Date(NOW - index * 60_000).toISOString(),
    reason: 'auto',
    ...overrides,
  };
}
