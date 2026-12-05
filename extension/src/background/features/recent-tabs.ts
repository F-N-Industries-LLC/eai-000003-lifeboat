/** The recent-tab picker (build document X9.1). How it works, and why, is in ../recent.ts. */
import { fromOwnPage } from '../../bus/bus';
import type { FeatureModule } from '../feature';
import { guard } from '../guard';
import { cancelRecent, commitRecent, currentWalk, recentWindowGone, showRecent, stepRecent } from '../recent';

declare module '../../bus/protocol' {
  interface Requests {
    /** Switch to the chosen tab, or to `tabId` when a row was clicked. */
    'recent.commit': { req: { tabId?: number }; res: void };
    /** Close the picker without choosing; with `restore`, show the tab the walk began on again. */
    'recent.cancel': { req: { restore?: boolean }; res: void };
    'recent.step': { req: { direction: 1 | -1 }; res: void };
    /** From the page under the overlay: the keyboard was still with the page when the modifier was let go, or Escape was pressed. */
    'recent.release': { req: { cancel?: boolean }; res: void };
  }
  interface Events {
    /** The picker drawn over this tab should go away. */
    'recent.dismiss': { tabId?: number };
  }
}

export const recentTabsFeature: FeatureModule = {
  id: 'recentTabs',
  requires: ['windows'],
  handlers: {
    'recent.commit': ({ tabId }) => commitRecent(tabId),
    'recent.cancel': ({ restore }) => cancelRecent(restore === true),
    'recent.step': ({ direction }) => stepRecent(direction === -1 ? -1 : 1),
  },
  // The page's script can say only "the user let go" or "the user pressed Escape", and only for the
  // picker drawn over its own tab. Either way the most it causes is the switch the user was making.
  contentHandlers: {
    'recent.release': async ({ cancel }, sender) => {
      const walk = await currentWalk();
      if (!walk) return;
      if (!fromOwnPage(sender) && !(walk.surface === 'overlay' && walk.surfaceTabId !== undefined && sender.tab?.id === walk.surfaceTabId)) return;
      if (cancel === true) await cancelRecent(true);
      else if (walk.byKey) await commitRecent();
    },
  },
  commands: {
    'tab.showRecent': async ({ tab, trigger }) => {
      await showRecent(tab, trigger === 'key');
    },
  },
  register() {
    chrome.windows.onRemoved.addListener(guard('recentTabs', (windowId) => recentWindowGone(windowId)));
  },
};
