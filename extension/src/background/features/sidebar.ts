/**
 * The sidebar's actions (F4): favorites, pinned items, folders, open tabs,
 * Clear, and Undo for all of them.
 */
import { emit } from '../../bus/bus';
import { createItem, findItem, moveItem, renameItem, setModule, setSetting, updateItem } from '../../core/document';
import { LifeboatError } from '../../core/errors';
import type { Settings } from '../../core/model';
import { loadDocument, updateDocument } from '../../storage/store';
import { clearSpace } from '../archive';
import { focusTab } from '../browser';
import type { FeatureModule } from '../feature';
import { openMiniWindow } from '../mini-window';
import { capabilities } from '../../platform/capabilities';
import { closeTab, newTab, openItem, pinTab, removeItem, reorderTab, returnToPinned } from '../items';
import { showPanel } from '../panel';
import { activeSpaceOf, loadLive } from '../state';
import { syncLive } from '../tracker';
import { pendingUndo, pushUndo, runUndo } from '../undo';

async function clearWithUndo(spaceId: string) {
  const closedTabs = await clearSpace(spaceId);
  if (closedTabs.length === 0) return null;
  const count = closedTabs.length;
  return pushUndo({ label: `Cleared ${count} ${count === 1 ? 'tab' : 'tabs'}`, closedTabs });
}

export const sidebarFeature: FeatureModule = {
  id: 'sidebar',

  handlers: {
    'item.open': ({ id, windowId }) => openItem(id, windowId),
    'item.create': ({ kind, spaceId, parentId, title, url, index }) =>
      updateDocument((doc, now) => createItem(doc, { kind, spaceId, parentId: parentId ?? null, title, url: url ?? null, index }, now)),
    'item.update': ({ id, patch }) => updateDocument((doc, now) => updateItem(doc, id, patch, now)),
    'item.rename': ({ id, name }) => updateDocument((doc, now) => renameItem(doc, id, name, now)),
    'item.move': ({ id, target }) => updateDocument((doc, now) => moveItem(doc, id, target, now)),
    'item.delete': ({ id }) => removeItem(id),
    'item.unpin': ({ id }) => removeItem(id),
    'item.returnToPinned': ({ id }) => returnToPinned(id),
    'tab.focus': async ({ tabId }) => {
      if (!(await focusTab(tabId))) throw new LifeboatError('noTab', 'That tab is no longer open.');
    },
    'tab.close': ({ tabId }) => closeTab(tabId),
    'tab.pin': ({ tabId, ...options }) => pinTab(tabId, options),
    'tab.reorder': ({ tabId, beforeTabId }) => reorderTab(tabId, beforeTabId),
    'tab.new': async ({ url, spaceId, windowId, miniWindow }) => {
      if (miniWindow && capabilities().windows) await openMiniWindow(url, windowId);
      else await newTab({ url, spaceId, windowId });
    },
    'sidebar.clear': ({ spaceId }) => clearWithUndo(spaceId),
    'undo.run': ({ id }) => runUndo(id),
    'panel.show': ({ view, action, windowId }) => showPanel(view, action, windowId),
    'settings.set': ({ patch }) =>
      updateDocument((doc) => {
        for (const [key, value] of Object.entries(patch)) setSetting(doc, key as keyof Settings & string, value);
      }),
    'settings.setModule': ({ id, on }) => updateDocument((doc) => setModule(doc, id, on)),
    'state.sync': async () => {
      await syncLive();
    },
  },

  commands: {
    // The browser toggles the side panel itself for the toolbar button and its
    // shortcut. This entry is for the command bar, which can only ask for it to be shown.
    'sidebar.toggle': ({ windowId }) => showPanel('sidebar', undefined, windowId),
    'tab.pin': async ({ tab }) => {
      if (tab?.id !== undefined) await pinTab(tab.id);
    },
    'tab.addToFavorites': async ({ tab }) => {
      if (tab?.id !== undefined) await pinTab(tab.id, { kind: 'favorite' });
    },
    'tab.unpin': async ({ tab }) => {
      if (tab?.id === undefined) return;
      const itemId = (await loadLive()).tabs[tab.id]?.itemId;
      if (itemId && findItem(await loadDocument(), itemId)) await removeItem(itemId);
    },
    'tab.returnToPinnedAddress': async ({ tab }) => {
      if (tab?.id === undefined) return;
      const itemId = (await loadLive()).tabs[tab.id]?.itemId;
      if (itemId) await returnToPinned(itemId);
    },
    'sidebar.clear': async ({ windowId }) => {
      const [doc, live] = await Promise.all([loadDocument(), loadLive()]);
      const spaceId = activeSpaceOf(live, doc, windowId ?? live.lastFocusedWindowId);
      if (spaceId) await clearWithUndo(spaceId);
    },
    'sidebar.newFolder': ({ windowId }) => showPanel('sidebar', 'newFolder', windowId),
    'settings.open': ({ windowId }) => showPanel('settings', undefined, windowId),
    'shortcuts.open': ({ windowId }) => showPanel('settings', 'shortcuts', windowId),
    'tab.close': async ({ tab }) => {
      if (tab?.id !== undefined) await closeTab(tab.id);
    },
    'edit.undo': async () => {
      const latest = (await pendingUndo()).pop();
      if (!latest || !(await runUndo(latest.id))) emit('panel.notice', { text: 'There is nothing to undo. An action can be undone for 10 seconds.', tone: 'info' });
    },
  },
};
