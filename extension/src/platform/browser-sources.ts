/**
 * The browser's own bookmarks and history as sources for the command bar
 * (build document X9.2). Both are off until the user turns each on, which is
 * when the browser's permission is asked for. The browser does the searching;
 * Lifeboat keeps nothing of what it returns.
 *
 * Used by the command bar's page and by the service worker (for a paired
 * app's `bookmarks.search` and `history.search`), which is why it lives here.
 */
import type { Settings } from '../core/model';
import { isModuleOn, settingValue } from '../core/model';
import { toTime } from '../core/util';
import { hasAccess } from './permissions';

export type BrowserSource = 'bookmarks' | 'history';

export const SOURCE_SETTINGS = { bookmarks: 'bookmarksInCommandBar', history: 'historyInCommandBar' } as const;

export interface BookmarkHit {
  title: string;
  url: string;
}

export interface HistoryHit extends BookmarkHit {
  /** When the page was last visited, as a UTC time. */
  lastVisited: string;
}

/** On means all three: the command bar is on, the user turned the source on, and the browser still grants the access. */
export async function sourceOn(settings: Settings, source: BrowserSource): Promise<boolean> {
  if (!isModuleOn(settings, 'commandBar')) return false;
  if (settingValue(settings, SOURCE_SETTINGS[source]) !== true) return false;
  return hasAccess(source);
}

const isWeb = (url: string | undefined): url is string => typeof url === 'string' && /^https?:\/\//i.test(url);

function limitOf(limit: unknown, fallback: number): number {
  return typeof limit === 'number' && Number.isFinite(limit) ? Math.max(1, Math.min(100, Math.floor(limit))) : fallback;
}

/** Searches the browser's bookmarks. Empty when the browser has no such API or refuses. */
export async function searchBookmarks(query: string, limit?: number): Promise<BookmarkHit[]> {
  const text = query.trim();
  const api = (chrome as { bookmarks?: typeof chrome.bookmarks }).bookmarks;
  if (!text || typeof api?.search !== 'function') return [];
  try {
    const found = await api.search(text);
    const hits: BookmarkHit[] = [];
    const max = limitOf(limit, 20);
    for (const node of found) {
      if (!isWeb(node.url)) continue; // A folder, or a page that is not on the web.
      hits.push({ title: node.title || node.url, url: node.url });
      if (hits.length >= max) break;
    }
    return hits;
  } catch {
    return [];
  }
}

/** Searches the browser's history, most recently visited first. */
export async function searchHistory(query: string, limit?: number): Promise<HistoryHit[]> {
  const text = query.trim();
  const api = (chrome as { history?: typeof chrome.history }).history;
  if (!text || typeof api?.search !== 'function') return [];
  try {
    const max = limitOf(limit, 20);
    // From the beginning of the browser's history, not only the last day, which is the API's default.
    const found = await api.search({ text, startTime: 0, maxResults: max * 2 });
    return found
      .filter((item) => isWeb(item.url))
      .sort((a, b) => (b.lastVisitTime ?? 0) - (a.lastVisitTime ?? 0))
      .slice(0, max)
      .map((item) => ({ title: item.title || (item.url as string), url: item.url as string, lastVisited: toTime(item.lastVisitTime ?? 0) }));
  } catch {
    return [];
  }
}
