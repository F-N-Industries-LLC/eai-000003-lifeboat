/** The command bar and the three quick keys (F7 as adapted by E1 requirement 5). */
import { closeCommandBar, copyTabAddress, previousTab, toggleCommandBar } from '../command-bar';
import type { FeatureModule } from '../feature';

export const commandBarFeature: FeatureModule = {
  id: 'commandBar',

  handlers: {
    'commandBar.close': async ({ tabId }, sender) => {
      await closeCommandBar(tabId ?? sender.tab?.id);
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
    'quickKeys.copyUrl': ({ tab }) => copyTabAddress(tab, 'url'),
    'quickKeys.copyMarkdown': ({ tab }) => copyTabAddress(tab, 'markdown'),
    'quickKeys.previousTab': ({ tab, windowId }) => previousTab(tab?.windowId ?? windowId),
  },
};
