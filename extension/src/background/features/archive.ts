/** Auto-archive and the archive view (F8). */
import { LifeboatError } from '../../core/errors';
import { loadDocument } from '../../storage/store';
import { deleteArchiveEntry, emptyArchive, restoreTarget, runAutoArchive, takeArchiveEntry } from '../archive';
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
    'archive.delete': ({ id }) => deleteArchiveEntry(id),
    'archive.clear': () => emptyArchive(),
    'archive.runNow': async () => ({ archived: await runAutoArchive() }),
  },

  commands: {
    'archive.open': ({ windowId }) => showPanel('archive', undefined, windowId),
  },

  async onTick(now) {
    await runAutoArchive(now);
  },
};
