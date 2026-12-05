/** The command bar and the three quick keys (F7 as adapted by E1 requirement 5). */
import { fromOwnPage } from '../../bus/bus';
import { closeCommandBar, copyTabAddress, previousTab, toggleCommandBar } from '../command-bar';
import type { FeatureModule } from '../feature';
import { stepTabInSpace } from '../items';

export const commandBarFeature: FeatureModule = {
  id: 'commandBar',

  // The overlay's own script says "Escape was pressed": it may only close the bar of the tab it runs in.
  contentHandlers: {
    'commandBar.close': async ({ tabId }, sender) => {
      await closeCommandBar(fromOwnPage(sender) ? (tabId ?? sender.tab?.id) : sender.tab?.id);
    },
  },

  commands: {
    'commandBar.open': async ({ tab }) => {
      await toggleCommandBar(tab);
    },
  },
};

export const quickKeysFeature: FeatureModule = {
  id: 'quickKeys',

  commands: {
    'tab.copyUrl': ({ tab }) => copyTabAddress(tab, 'url'),
    'tab.copyMarkdownLink': ({ tab }) => copyTabAddress(tab, 'markdown'),
    'tab.switchToPrevious': ({ tab, windowId }) => previousTab(tab?.windowId ?? windowId),
    'tab.nextInSpace': ({ tab, windowId }) => stepTabInSpace(1, tab?.windowId ?? windowId),
    'tab.previousInSpace': ({ tab, windowId }) => stepTabInSpace(-1, tab?.windowId ?? windowId),
  },
};
