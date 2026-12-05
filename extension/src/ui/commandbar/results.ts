/**
 * What the command bar shows for what has been typed (F7). Pure: the same
 * function serves the overlay, the small window and the tests.
 *
 * The order is fixed, group by group:
 *   1. Open tabs
 *   2. Favorites and pinned tabs (those with no open tab; an open one is already in group 1)
 *   3. Archive (only once something is typed)
 *   4. Actions (the command registry, src/core/commands.ts)
 *   5. Open the address, then Search the web (only once something is typed)
 * Inside a group the best match comes first. With nothing typed, tabs are
 * listed most recently used first.
 */
import type { LiveState, LiveTab } from '../../background/state';
import type { CommandDef } from '../../core/commands';
import { availableCommands, manifestName, shortcutParts } from '../../core/commands';
import { fuzzyRank } from '../../core/fuzzy';
import type { ArchiveEntry, Id, Item, LifeboatDocument, Space } from '../../core/model';
import { displayTitle, isModuleOn, settingValue } from '../../core/model';
import { addressFromInput, hostOf, isWebAddress, searchUrl } from '../../core/url';
import { sortedByOrder } from '../../core/util';
import type { Capabilities } from '../../platform/capabilities';

export type ResultGroup = 'tabs' | 'items' | 'archive' | 'actions' | 'web';

export const GROUP_TITLES: Record<ResultGroup, string> = {
  tabs: 'Open tabs',
  items: 'Favorites and pinned',
  archive: 'Archive',
  actions: 'Actions',
  web: 'Web',
};

export const GROUP_ORDER: readonly ResultGroup[] = ['tabs', 'items', 'archive', 'actions', 'web'];

export type ResultAction =
  | { do: 'focusTab'; tabId: number }
  | { do: 'openItem'; itemId: Id }
  | { do: 'restore'; entryId: Id }
  | { do: 'command'; commandId: string; spaceId?: Id; targetTabId?: number }
  | { do: 'openAddress'; url: string };

export interface Result {
  /** Unique in the list; also the element id of the option. */
  key: string;
  group: ResultGroup;
  title: string;
  /** The quieter second line: a host, a Space, what will happen. */
  detail: string;
  /** The address behind the result, when it has one: for the site icon, and for Alt+Return. */
  url: string | null;
  icon: 'site' | 'archive' | 'action' | 'address' | 'search';
  /** The keys of the command's shortcut, when it has one. */
  shortcut: string[];
  action: ResultAction;
}

export interface ResultSources {
  doc: LifeboatDocument;
  live: LiveState;
  /** Newest first. Empty until the archive has been read. */
  archive: readonly ArchiveEntry[];
  caps: Capabilities;
  /** The tab and window the command bar was opened from. */
  origin: { tabId: number | null; windowId: number | null };
  /** chrome.commands names to the shortcut the browser reports for each. */
  shortcuts: Readonly<Record<string, string>>;
}

export interface ResultLimits {
  tabs: number;
  items: number;
  archive: number;
  actions: number;
}

/** How many of each group are listed once something is typed, and with nothing typed. */
export const TYPED_LIMITS: ResultLimits = { tabs: 8, items: 6, archive: 5, actions: 6 };
export const IDLE_LIMITS: ResultLimits = { tabs: 8, items: 6, archive: 0, actions: 40 };

/** Where a result lives, in a word or two: a site's host, or what kind of page it is. */
function placeOf(url: string | null | undefined): string {
  if (!url) return '';
  if (isWebAddress(url)) return hostOf(url) ?? url;
  // A page of an extension has an id for a host, which tells a person nothing.
  if (/^[a-z-]+-extension:\/\//i.test(url)) return 'Extension page';
  return url.replace(/\/$/, '');
}

function detailFor(url: string | null | undefined, spaceName: string | undefined): string {
  const place = placeOf(url);
  return spaceName ? (place ? `${place} · ${spaceName}` : spaceName) : place;
}

/** The commands that make sense for the tab the bar was opened from. */
function commandsFor(sources: ResultSources, originTab: LiveTab | undefined): CommandDef[] {
  const { doc, live, caps } = sources;
  const hasMini = Object.values(live.windows).some((win) => win.kind === 'mini');
  const hasPeek = Object.values(live.windows).some((win) => win.kind === 'peek');
  return availableCommands(doc.settings, caps).filter((command) => {
    if (command.hiddenInCommandBar) return false;
    switch (command.id) {
      case 'tab.pin':
      case 'tab.addToFavorites':
        return originTab !== undefined && originTab.itemId === null;
      case 'tab.unpin':
      case 'tab.returnToPinnedAddress':
        return originTab !== undefined && originTab.itemId !== null;
      case 'tab.moveToSpace':
      case 'tab.close':
      case 'tab.copyUrl':
      case 'tab.copyMarkdownLink':
        return originTab !== undefined;
      case 'miniWindow.openInSpace':
        return hasMini;
      case 'peek.expand':
      case 'peek.split':
      case 'peek.close':
        return hasPeek;
      case 'split.remove':
      case 'split.swap':
      case 'split.pin':
        return originTab?.splitId !== undefined;
      case 'split.with':
      case 'split.withPrevious':
      case 'split.openLink':
        return originTab !== undefined && originTab.splitId === undefined;
      case 'boosts.open':
      case 'boosts.zap':
      case 'boosts.restore':
        return originTab !== undefined && /^https?:/i.test(originTab.url);
      default:
        return true;
    }
  });
}

interface ActionRow {
  command: CommandDef;
  space?: Space;
  tab?: LiveTab;
  title: string;
}

export function buildResults(query: string, sources: ResultSources, limits?: ResultLimits): Result[] {
  const { doc, live, archive, origin, shortcuts } = sources;
  const typed = query.trim();
  const limit = limits ?? (typed ? TYPED_LIMITS : IDLE_LIMITS);
  const spaces = sortedByOrder(doc.spaces);
  const spaceNames = new Map(spaces.map((space) => [space.id, space.name]));
  const userWindows = new Set(Object.values(live.windows).filter((win) => win.kind === 'normal' || win.kind === 'mini').map((win) => win.id));
  const originTab = origin.tabId !== null ? live.tabs[origin.tabId] : undefined;
  const results: Result[] = [];

  // 1. Open tabs.
  let tabs = Object.values(live.tabs).filter((tab) => userWindows.has(tab.windowId) && tab.closing === undefined);
  // With nothing typed the tab you are on is not a place to go.
  if (!typed) tabs = tabs.filter((tab) => tab.id !== origin.tabId);
  tabs.sort((a, b) => b.lastViewed - a.lastViewed);
  for (const { value: tab } of fuzzyRank(typed, tabs, (tab) => ({ title: tab.title, url: tab.url }), limit.tabs)) {
    results.push({
      key: `tab-${tab.id}`,
      group: 'tabs',
      title: tab.title || tab.url || 'New tab',
      detail: detailFor(tab.url, tab.spaceId ? spaceNames.get(tab.spaceId) : undefined),
      url: tab.url || null,
      icon: 'site',
      shortcut: [],
      action: { do: 'focusTab', tabId: tab.id },
    });
  }

  // 2. Favorites and pinned tabs that are not open.
  if (isModuleOn(doc.settings, 'sidebar')) {
    const open = new Set<Id>();
    for (const tab of Object.values(live.tabs)) if (tab.itemId) open.add(tab.itemId);
    const items = sortedByOrder(doc.items.filter((item: Item) => item.kind !== 'folder' && !open.has(item.id) && Boolean(item.url)));
    // Favorites first, then each Space's pinned tabs in Space order.
    const rank = new Map(spaces.map((space, index) => [space.id, index + 1]));
    items.sort((a, b) => (a.kind === 'favorite' ? 0 : (rank.get(a.spaceId ?? '') ?? 99)) - (b.kind === 'favorite' ? 0 : (rank.get(b.spaceId ?? '') ?? 99)));
    for (const { value: item } of fuzzyRank(typed, items, (item) => ({ title: displayTitle(item), url: item.url ?? null }), limit.items)) {
      results.push({
        key: `item-${item.id}`,
        group: 'items',
        title: displayTitle(item),
        detail: detailFor(item.url, item.kind === 'favorite' ? 'Favorite' : spaceNames.get(item.spaceId ?? '')),
        url: item.url ?? null,
        icon: 'site',
        shortcut: [],
        action: { do: 'openItem', itemId: item.id },
      });
    }
  }

  // 3. The archive, once something is typed.
  if (typed && limit.archive > 0 && archive.length > 0) {
    for (const { value: entry } of fuzzyRank(typed, archive, (entry) => entry, limit.archive)) {
      results.push({
        key: `archive-${entry.id}`,
        group: 'archive',
        title: entry.title || entry.url,
        detail: detailFor(entry.url, entry.spaceName ?? undefined),
        url: entry.url,
        icon: 'archive',
        shortcut: [],
        action: { do: 'restore', entryId: entry.id },
      });
    }
  }

  // 4. Actions.
  const currentSpaceId = originTab?.spaceId ?? (origin.windowId !== null ? live.windows[origin.windowId]?.activeSpaceId : null) ?? live.activeSpaceId;
  const actions: ActionRow[] = [];
  for (const command of commandsFor(sources, originTab)) {
    if (command.perTab) {
      // Once per other tab of the same window: the tab to act with.
      if (!originTab) continue;
      for (const tab of tabs) {
        if (tab.id === originTab.id || tab.windowId !== originTab.windowId || live.windows[tab.windowId]?.kind !== 'normal') continue;
        actions.push({ command, tab, title: `${command.title} ${tab.title || tab.url || 'a new tab'}` });
      }
      continue;
    }
    if (!command.perSpace) {
      actions.push({ command, title: command.title });
      continue;
    }
    for (const space of spaces) {
      // Going to, or moving a tab to, the Space it is already in is not offered.
      if (space.id === currentSpaceId) continue;
      actions.push({ command, space, title: `${command.title}: ${space.name}` });
    }
  }
  for (const { value: row } of fuzzyRank(typed, actions, (row) => ({ title: row.title, url: row.command.keywords ?? null }), limit.actions)) {
    results.push({
      key: `action-${row.command.id}${row.space ? `-${row.space.id}` : ''}${row.tab ? `-${row.tab.id}` : ''}`,
      group: 'actions',
      title: row.title,
      detail: '',
      url: null,
      icon: 'action',
      shortcut: shortcutParts(shortcuts[manifestName(row.command)]),
      action: { do: 'command', commandId: row.command.id, ...(row.space ? { spaceId: row.space.id } : {}), ...(row.tab ? { targetTabId: row.tab.id } : {}) },
    });
  }

  // 5. Open the address, and search the web.
  if (typed) {
    const address = addressFromInput(typed);
    if (address) {
      results.push({ key: 'web-address', group: 'web', title: `Open ${typed}`, detail: 'In a new tab', url: address, icon: 'address', shortcut: [], action: { do: 'openAddress', url: address } });
    }
    const search = searchUrl(settingValue(doc.settings, 'searchEngine'), typed);
    results.push({ key: 'web-search', group: 'web', title: `Search the web for “${typed}”`, detail: hostOf(search) ?? '', url: search, icon: 'search', shortcut: [], action: { do: 'openAddress', url: search } });
  }
  return results;
}

/** The results split into their groups, in order, for drawing. */
export function groupResults(results: readonly Result[]): { group: ResultGroup; title: string; results: Result[] }[] {
  return GROUP_ORDER.map((group) => ({ group, title: GROUP_TITLES[group], results: results.filter((result) => result.group === group) })).filter((section) => section.results.length > 0);
}
