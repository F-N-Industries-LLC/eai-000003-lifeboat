/**
 * Link routing in the extension (F6 as adapted by E1 requirement 7): rules
 * apply by address to every newly opened tab. The extension cannot see which
 * app a link came from, so rules with a source app never match here, and it
 * cannot hand a tab to another browser or profile, so those destinations
 * leave the tab where it is. Tabs no rule matches stay in the Space they
 * opened in: the fallback setting describes links from other apps, which only
 * the Lifeboat app can catch.
 */
import { isModuleOn, settingValue } from '../core/model';
import type { RouteResult } from '../core/routing';
import { route } from '../core/routing';
import { loadDocument } from '../storage/store';
import { moveTabToSpace } from './layout';
import { moveTabToMiniWindow } from './mini-window';
import { updateLive, validSpaceId } from './state';

/** Applies the rules to a tab once, as soon as its address is known. Returns what was decided. */
export async function routeNewTab(tabId: number): Promise<RouteResult | null> {
  const doc = await loadDocument();
  const claimed = await updateLive((state) => {
    const record = state.tabs[tabId];
    if (!record || record.routed) return null;
    if (!record.url || /^about:blank/i.test(record.url)) return null; // Not known yet; wait for the address.
    record.routed = true; // Claimed here, so a second event for the same tab does nothing.
    if (!/^https?:\/\//i.test(record.url)) return null;
    if (state.windows[record.windowId]?.kind !== 'normal') return null;
    return { ...record };
  });
  if (!claimed || !isModuleOn(doc.settings, 'routing')) return null;

  const result = route({ url: claimed.url, sourceApp: null, rules: doc.rules, spaceIds: doc.spaces.map((s) => s.id), fallback: doc.routingFallback });
  if (result.ruleId === null) return result;

  if (result.kind === 'space') {
    const spaceId = validSpaceId(doc, result.value);
    if (spaceId && spaceId !== claimed.spaceId && isModuleOn(doc.settings, 'spaces')) await moveTabToSpace(tabId, spaceId);
  } else if (result.kind === 'miniWindow') {
    if (isModuleOn(doc.settings, 'miniWindow') && settingValue(doc.settings, 'miniWindowEnabled')) await moveTabToMiniWindow(tabId);
  }
  // `browser` and `profile` destinations cannot be honoured from inside one
  // browser profile; the tab stays, and settings label those rules.
  for (const listener of routedListeners) listener({ tabId, url: claimed.url, result });
  return result;
}

export interface RoutedLink {
  tabId: number;
  url: string;
  result: RouteResult;
}

// Who wants to hear that a rule matched a new tab (the pairing module tells
// the app). Wiring, not data: listeners are added synchronously at start-up.
const routedListeners: ((link: RoutedLink) => void)[] = [];

export function onLinkRouted(listener: (link: RoutedLink) => void): void {
  routedListeners.push(listener);
}
