/**
 * Split View (E3): Split with a chosen tab, Open link in split, Unsplit, Swap
 * sides, and pinning a pair as one item. The whole module needs the browser's
 * own Split View; where that is missing none of this is listed anywhere
 * (constitution 5).
 */
import { emit } from '../../bus/bus';
import { LifeboatError } from '../../core/errors';
import type { Item } from '../../core/model';
import { isModuleOn } from '../../core/model';
import { capabilities } from '../../platform/capabilities';
import { loadDocument } from '../../storage/store';
import type { FeatureModule } from '../feature';
import { itemOpeners } from '../items';
import { openLinkInSplit, openSplitPair, pinSplit, splitTabs, swapSplit, unsplitTab } from '../split';
import { loadLive } from '../state';

declare module '../../bus/protocol' {
  interface Requests {
    'split.create': { req: { tabId: number; withTabId: number }; res: void };
    'split.remove': { req: { tabId: number }; res: void };
    'split.swap': { req: { tabId: number }; res: void };
    'split.pin': { req: { tabId: number }; res: Item };
    'split.openLink': { req: { tabId: number; url: string }; res: void };
  }
}

const MENU_OPEN_LINK = 'lifeboat.split.openLink';

function number(value: unknown, name: string): number {
  if (typeof value !== 'number' || !Number.isInteger(value)) throw new LifeboatError('badArguments', `"${name}" must be a tab id.`);
  return value;
}

/** The link that has keyboard focus in a page, or the one under the pointer. Runs inside the page. */
function focusedLink(): string | null {
  const active = document.activeElement instanceof Element ? document.activeElement.closest('a[href]') : null;
  const link = (active ?? document.querySelector('a[href]:hover')) as HTMLAnchorElement | null;
  return link && /^https?:/i.test(link.href) ? link.href : null;
}

// The default way to open a pinned split pair (two neighbouring tabs), kept
// for when this module is switched off or the browser has no Split View.
const openAsNeighbours = itemOpeners.splitPair;

export const splitViewFeature: FeatureModule = {
  id: 'splitView',
  requires: ['splitView'],

  register() {
    itemOpeners.splitPair = async (context) => {
      const on = isModuleOn(context.doc.settings, 'splitView') && capabilities().splitView;
      await (on ? openSplitPair(context) : openAsNeighbours?.(context));
    };
  },

  handlers: {
    'split.create': async ({ tabId, withTabId }) => {
      await splitTabs(tabId, withTabId);
    },
    'split.remove': async ({ tabId }) => {
      await unsplitTab(tabId);
    },
    'split.swap': ({ tabId }) => swapSplit(tabId),
    'split.pin': ({ tabId }) => pinSplit(tabId),
    'split.openLink': ({ tabId, url }) => openLinkInSplit(tabId, url),
  },

  commands: {
    'split.with': async ({ tab, targetTabId }) => {
      if (tab?.id !== undefined && targetTabId !== undefined) await splitTabs(tab.id, targetTabId);
    },
    'split.withPrevious': async ({ tab }) => {
      if (tab?.id === undefined) return;
      const live = await loadLive();
      const previous = (live.windows[tab.windowId]?.mru ?? []).find((id) => id !== tab.id && live.tabs[id] && !live.tabs[id]?.closing);
      if (previous === undefined) throw new LifeboatError('noTab', 'There is no other tab in this window to split with.');
      await splitTabs(tab.id, previous);
    },
    'split.openLink': async ({ tab }) => {
      if (tab?.id === undefined) return;
      let url: string | null;
      try {
        // A shortcut lends access to the page it was pressed on, where the user allowed scripts on demand.
        const [found] = await chrome.scripting.executeScript({ target: { tabId: tab.id }, func: focusedLink });
        url = typeof found?.result === 'string' ? found.result : null;
      } catch {
        url = null;
      }
      if (url) await openLinkInSplit(tab.id, url);
      else emit('panel.notice', { text: 'Point at a link or move focus to it first. You can also right-click a link and choose “Open link in Split View”.', tone: 'info' });
    },
    'split.unsplit': async ({ tab }) => {
      if (tab?.id !== undefined) await unsplitTab(tab.id);
    },
    'split.swap': async ({ tab }) => {
      if (tab?.id !== undefined) await swapSplit(tab.id);
    },
    'split.pin': async ({ tab }) => {
      if (tab?.id !== undefined) await pinSplit(tab.id);
    },
  },

  remote: {
    'split.create': async (args) => {
      await splitTabs(number(args.tabId, 'tabId'), number(args.withTabId, 'withTabId'));
      return {};
    },
    'split.remove': async (args) => {
      await unsplitTab(number(args.tabId, 'tabId'));
      return {};
    },
    'split.swap': async (args) => {
      await swapSplit(number(args.tabId, 'tabId'));
      return {};
    },
  },

  contextMenus() {
    return [{ id: MENU_OPEN_LINK, title: 'Open link in Split View', contexts: ['link'] }];
  },

  async onContextMenu(info, tab) {
    if (info.menuItemId !== MENU_OPEN_LINK || !info.linkUrl || tab?.id === undefined) return;
    const doc = await loadDocument();
    if (isModuleOn(doc.settings, 'splitView')) await openLinkInSplit(tab.id, info.linkUrl);
  },
};
