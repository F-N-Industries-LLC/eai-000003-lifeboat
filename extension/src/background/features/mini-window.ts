/** The mini window (F5 as adapted by E1 requirement 6). */
import { spacesInOrder } from '../../core/document';
import { settingValue } from '../../core/model';
import { archiveIdleMiniWindows } from '../archive';
import type { ContextMenuEntry, FeatureModule } from '../feature';
import { moveTabToSpace } from '../layout';
import { openMiniInSpace, openMiniWindow } from '../mini-window';
import { loadLive } from '../state';

const MENU_OPEN_LINK = 'lifeboat.mini.openLink';
const MENU_SPACE_PARENT = 'lifeboat.openInSpace';
const MENU_SPACE_PREFIX = 'lifeboat.openInSpace.';

async function sendToSpace(tab: chrome.tabs.Tab | undefined, spaceId: string): Promise<void> {
  if (tab?.id === undefined) return;
  const live = await loadLive();
  if (live.windows[tab.windowId]?.kind === 'mini') await openMiniInSpace({ tabId: tab.id, spaceId });
  else await moveTabToSpace(tab.id, spaceId);
}

export const miniWindowFeature: FeatureModule = {
  id: 'miniWindow',
  requires: ['windows'],

  handlers: {
    'miniWindow.open': ({ url }) => openMiniWindow(url),
    'miniWindow.openInSpace': (options) => openMiniInSpace(options),
  },

  commands: {
    'miniWindow.open': ({ windowId }) => openMiniWindow(undefined, windowId),
    'miniWindow.openInSpace': ({ tab, spaceId }) => openMiniInSpace({ ...(tab?.id !== undefined ? { tabId: tab.id } : {}), ...(spaceId ? { spaceId } : {}) }),
  },

  contextMenus(doc) {
    if (!settingValue(doc.settings, 'miniWindowEnabled')) return [];
    const entries: ContextMenuEntry[] = [{ id: MENU_OPEN_LINK, title: 'Open link in mini window', contexts: ['link'] }];
    const spaces = spacesInOrder(doc);
    if (spaces.length > 0) {
      // One menu serves a mini window ("Open in Space") and an ordinary tab (move it to that Space).
      entries.push({ id: MENU_SPACE_PARENT, title: 'Open in Space', contexts: ['page'] });
      for (const space of spaces) {
        entries.push({ id: `${MENU_SPACE_PREFIX}${space.id}`, parentId: MENU_SPACE_PARENT, title: space.name, contexts: ['page'] });
      }
    }
    return entries;
  },

  async onContextMenu(info, tab) {
    const id = String(info.menuItemId);
    if (id === MENU_OPEN_LINK && info.linkUrl) await openMiniWindow(info.linkUrl, tab?.windowId);
    else if (id.startsWith(MENU_SPACE_PREFIX)) await sendToSpace(tab, id.slice(MENU_SPACE_PREFIX.length));
  },

  async onTick(now) {
    await archiveIdleMiniWindows(now);
  },
};
