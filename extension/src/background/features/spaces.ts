/**
 * Spaces (F3, as adapted by E1 requirement 3): create, rename, reorder,
 * recolour, icon, delete with undo, switch, and moving a tab between Spaces.
 * The layout itself is in ../layout.ts.
 */
import { createSpace, deleteSpace, findSpace, reorderSpace, spacesInOrder, updateSpace } from '../../core/document';
import { LifeboatError } from '../../core/errors';
import type { Id, Space } from '../../core/model';
import type { UndoInfo } from '../../bus/protocol';
import { browserId } from '../../platform/browser-id';
import { loadDocument, updateDocument } from '../../storage/store';
import { archiveAndClose } from '../archive';
import { quietly } from '../guard';
import type { FeatureModule } from '../feature';
import { activateSpace, activateSpaceNumber, applyLayout, moveTabToSpace, refreshGroupsOf, stepSpace } from '../layout';
import { showPanel } from '../panel';
import { activeSpaceOf, groupTitle, layoutOf, loadLive, updateLive } from '../state';
import { pushUndo } from '../undo';

/** Deletes a Space. Its open tabs are archived first (F3 requirement 8), and it can be undone for 10 seconds. */
export async function deleteSpaceWithUndo(id: Id): Promise<UndoInfo> {
  const doc = await loadDocument();
  const space = findSpace(doc, id);
  if (!space) throw new LifeboatError('noSpace', 'That Space no longer exists.');
  if (doc.spaces.length <= 1) throw new LifeboatError('lastSpace', 'This is your only Space. Create another one before deleting it.');

  const ordered = spacesInOrder(doc);
  const at = ordered.findIndex((s) => s.id === id);
  const neighbour = (ordered[at + 1] ?? ordered[at - 1]) as Space;
  const live = await loadLive();
  const showing = Object.values(live.windows).filter((win) => win.kind === 'normal' && win.activeSpaceId === id);
  const wasActive = showing.length > 0;

  // A shared window showing this Space moves to its neighbour first, so that
  // closing the Space's tabs cannot close the window.
  if (layoutOf(doc) === 'groups') {
    for (const win of showing) await activateSpace(neighbour.id, { windowId: win.id });
  }

  const tabIds = Object.values((await loadLive()).tabs)
    .filter((tab) => tab.spaceId === id)
    .map((tab) => tab.id);
  const closedTabs = await archiveAndClose(tabIds, 'spaceDeleted', { includeLinked: true });
  const records = await updateDocument((draft, now) => deleteSpace(draft, id, now));
  await updateLive((state) => {
    for (const [groupId, owner] of Object.entries(state.groups)) if (owner === id) delete state.groups[groupId];
    for (const win of Object.values(state.windows)) if (win.activeSpaceId === id) win.activeSpaceId = neighbour.id;
    if (state.activeSpaceId === id) state.activeSpaceId = neighbour.id;
  });
  return pushUndo({ label: `Deleted “${space.name}”`, records, closedTabs, ...(wasActive ? { activateSpaceId: id } : {}) });
}

export const spacesFeature: FeatureModule = {
  id: 'spaces',

  handlers: {
    'space.create': async ({ name, color, icon, archivePeriod, activate, windowId }) => {
      const space = await updateDocument((doc, now) => createSpace(doc, { name, color, icon, archivePeriod, homeBrowser: browserId() }, now));
      if (activate) await activateSpace(space.id, { windowId });
      return space;
    },
    'space.update': async ({ id, patch }) => {
      const before = findSpace(await loadDocument(), id);
      const previousTitle = before ? groupTitle(before) : '';
      const space = await updateDocument((doc, now) => updateSpace(doc, id, patch, now));
      await quietly('refresh groups', () => refreshGroupsOf(space, previousTitle));
      return space;
    },
    'space.reorder': ({ id, index }) => updateDocument((doc, now) => reorderSpace(doc, id, index, now)),
    'space.delete': ({ id }) => deleteSpaceWithUndo(id),
    'space.activate': ({ id, windowId }) => activateSpace(id, { windowId }),
    'space.step': ({ direction, windowId }) => stepSpace(direction, windowId),
    'tab.moveToSpace': ({ tabId, spaceId }) => moveTabToSpace(tabId, spaceId),
  },

  commands: {
    'space.next': ({ windowId }) => stepSpace(1, windowId),
    'space.previous': ({ windowId }) => stepSpace(-1, windowId),
    ...Object.fromEntries([1, 2, 3, 4, 5, 6, 7, 8, 9].map((n) => [`space.switch${n}`, ({ windowId }: { windowId?: number }) => activateSpaceNumber(n, windowId)])),
    'space.switch': async ({ spaceId, windowId }) => {
      if (spaceId) await activateSpace(spaceId, { windowId });
    },
    'space.new': ({ windowId }) => showPanel('sidebar', 'newSpace', windowId),
    'space.edit': ({ windowId }) => showPanel('sidebar', 'editSpace', windowId),
    'space.delete': async ({ windowId }) => {
      const [doc, live] = await Promise.all([loadDocument(), loadLive()]);
      const spaceId = activeSpaceOf(live, doc, windowId ?? live.lastFocusedWindowId);
      // Its open tabs are archived first, and the sidebar offers Undo for 10 seconds.
      if (spaceId) await deleteSpaceWithUndo(spaceId);
    },
    'tab.moveToSpace': async ({ tab, spaceId }) => {
      if (tab?.id !== undefined && spaceId) await moveTabToSpace(tab.id, spaceId);
    },
  },

  async onDocumentChanged(doc, previous) {
    // The "window per Space" setting changed: rearrange what is open to match.
    if (previous && Boolean(previous.settings.spacePerWindow) !== Boolean(doc.settings.spacePerWindow)) await applyLayout();
  },
};
