/** Auto-archive and the archive view (F8). */
import { emit } from '../../bus/bus';
import { LifeboatError } from '../../core/errors';
import { loadDocument } from '../../storage/store';
import { deleteArchiveEntry, discardArchiveEntries, restoreTarget, runAutoArchive, takeArchiveEntry } from '../archive';
import type { FeatureModule } from '../feature';
import { openInSpace } from '../layout';
import { openMiniWindow } from '../mini-window';
import { showPanel } from '../panel';
import { loadLive } from '../state';

export const archiveFeature: FeatureModule = {
  id: 'autoArchive',

  handlers: {
    'archive.restore': async ({ id, windowId }) => {
      const entry = await takeArchiveEntry(id);
      if (!entry) throw new LifeboatError('noEntry', 'That page is no longer in the archive.');
      const [doc, live] = await Promise.all([loadDocument(), loadLive()]);
      const target = restoreTarget(entry, doc, live, windowId);
      if (target.kind === 'miniWindow') await openMiniWindow(entry.url, windowId);
      else if (target.spaceId) await openInSpace({ url: entry.url, spaceId: target.spaceId, windowId, active: true });
      else throw new LifeboatError('noSpace', 'Create a Space first.');
      // The page is open again; it re-enters the archive when it is next closed.
      await deleteArchiveEntry(id);
    },
    // Both keep what they took for Undo's 10 seconds (constitution 8).
    'archive.delete': ({ id }) => discardArchiveEntries([id], 'Deleted archived page'),
    'archive.clear': () => discardArchiveEntries(null, 'Cleared the archive'),
    'archive.runNow': async () => ({ archived: await runAutoArchive() }),
  },

  commands: {
    'archive.open': ({ windowId }) => showPanel('archive', undefined, windowId),
    'archive.runCheck': async () => {
      const archived = await runAutoArchive();
      emit('panel.notice', { text: archived === 0 ? 'No tab has been idle long enough to archive.' : `Archived ${archived} idle ${archived === 1 ? 'tab' : 'tabs'}. They are in the archive.`, tone: 'info' });
    },
    // Clearing asks first (F8 requirement 9), so the command opens the archive's own confirmation instead of clearing.
    'archive.clear': ({ windowId }) => showPanel('archive', 'clear', windowId),
  },

  async onTick(now) {
    await runAutoArchive(now);
  },
};
