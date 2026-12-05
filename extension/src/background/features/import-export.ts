/**
 * Arc import (F2) and the backup file (F9). The user picks the file in the
 * sidebar; the sidebar reads it and sends its text here, and all changes to
 * stored data happen in this one place. A file that is refused changes
 * nothing: it is rejected before anything is written.
 */
import { applyArcImport } from '../../core/arc-import';
import type { BookmarksParsed, BookmarksPreview } from '../../core/bookmarks-import';
import { applyBookmarks } from '../../core/bookmarks-import';
import type { PlanCounts } from '../../core/import-plan';
import type { SearchSpacesResult } from '../../core/search-spaces-import';
import { applySearchSpaces } from '../../core/search-spaces-import';
import { spacesInOrder, touch } from '../../core/document';
import type { ImportOutcome, ImportPreview } from '../../core/backup';
import { applyMerge, applyReplace, backupFileName, ensureSpace, exportBackup, previewImport, readBackup, serializeBackup, validateBackup } from '../../core/backup';
import { LifeboatError } from '../../core/errors';
import type { BackupFile } from '../../core/model';
import { browserId } from '../../platform/browser-id';
import { addNewArchiveEntries, allArchiveEntries } from '../../storage/archive-db';
import type { UndoInfo } from '../../bus/protocol';
import { loadDocument, updateDocument } from '../../storage/store';
import type { ClosedTab } from '../archive';
import { archiveAndClose } from '../archive';
import { automaticBackup, runDailyBackup } from '../backups';
import { record } from '../diagnostics';
import type { FeatureModule } from '../feature';
import { markGuideStep } from '../guide';
import { activateSpace, refreshGroupsOf } from '../layout';
import { showPanel } from '../panel';
import { activeSpaceOf, groupTitle, layoutOf, loadLive, updateLive } from '../state';
import { syncLive } from '../tracker';
import type { DocumentRestore } from '../undo';
import { pushUndo } from '../undo';

function read(text: string): BackupFile {
  const outcome = readBackup(text);
  if (!outcome.ok) throw new LifeboatError(`backup.${outcome.reason}`, outcome.message);
  return outcome.file;
}

/** What `backup.apply` answers: the preview the user was shown, now carried out, and its Undo offer. */
export interface ImportApplied extends ImportPreview {
  undo: UndoInfo;
}

/**
 * Imports a backup. Returns the same preview the user was shown, now carried
 * out, with an Undo offer that takes the whole import back (constitution 8).
 */
export async function importBackup(text: string, mode: 'merge' | 'replace'): Promise<ImportApplied> {
  const file = read(text);
  const now = Date.now();
  const device = await loadDocument();
  const preview = previewImport(device, file, mode, now);
  const planned: ImportOutcome = mode === 'merge' ? applyMerge(device, file, now) : applyReplace(device, file, now);
  const liveBefore = await loadLive();
  const activeBefore = activeSpaceOf(liveBefore, device, liveBefore.lastFocusedWindowId);
  let closedTabs: ClosedTab[] = [];
  const tabSpaces: DocumentRestore['tabSpaces'] = [];
  const groupSpaces: DocumentRestore['groupSpaces'] = [];

  // Spaces the import removes: their open tabs are archived first, so nothing is deleted without an archive entry.
  if (planned.deletedSpaceIds.length > 0) {
    const live = await loadLive();
    const gone = new Set(planned.deletedSpaceIds);
    const survivor = planned.doc.spaces[0]?.id;
    if (layoutOf(device) === 'groups' && survivor && device.spaces.some((space) => space.id === survivor)) {
      for (const win of Object.values(live.windows)) {
        if (win.kind === 'normal' && win.activeSpaceId && gone.has(win.activeSpaceId)) await activateSpace(survivor, { windowId: win.id });
      }
    }
    if (mode === 'merge') {
      const tabIds = Object.values(live.tabs)
        .filter((tab) => tab.spaceId && gone.has(tab.spaceId))
        .map((tab) => tab.id);
      closedTabs = await archiveAndClose(tabIds, 'spaceDeleted', { includeLinked: true });
    }
  }

  // Apply against the document as it is now, inside the lock, so an edit made
  // while the preview was open is not overwritten by a stale copy. The copy
  // taken just before is what Undo puts back. An import stamps no setting:
  // Replace keeps the file's settingsUpdatedAt as it is, and Merge keeps the
  // file's stamp for a setting it takes (shared/schema/README.md).
  const snapshot = await updateDocument(
    (doc, at) => {
      const before = structuredClone(doc);
      const outcome = mode === 'merge' ? applyMerge(doc, file, at) : applyReplace(doc, file, at);
      for (const key of Object.keys(doc)) delete doc[key];
      Object.assign(doc, outcome.doc);
      ensureSpace(doc, browserId(), at);
      return before;
    },
    { stampSettings: false },
  );
  const archiveIds = await addNewArchiveEntries(planned.archive);

  // Open tabs keep their place where their Space survived, and join the first Space otherwise.
  // A tab group whose Space is gone goes with its tabs, and takes the name of the Space it joins.
  const after = await loadDocument();
  const heir = spacesInOrder(after)[0];
  const orphaned = new Set<string>();
  await updateLive((state) => {
    for (const [groupId, owner] of Object.entries(state.groups)) {
      if (after.spaces.some((space) => space.id === owner)) continue;
      const before = device.spaces.find((space) => space.id === owner);
      groupSpaces.push({ groupId: Number(groupId), spaceId: owner, title: before ? groupTitle(before) : '' });
      if (mode === 'replace' && heir) {
        state.groups[groupId] = heir.id;
        if (before) orphaned.add(groupTitle(before));
      } else {
        delete state.groups[groupId];
      }
    }
    if (mode === 'replace' && heir) {
      for (const tab of Object.values(state.tabs)) {
        if (tab.spaceId && !after.spaces.some((space) => space.id === tab.spaceId)) {
          tabSpaces.push({ tabId: tab.id, spaceId: tab.spaceId });
          tab.spaceId = heir.id;
        }
      }
    }
  });
  await syncLive();
  if (heir) for (const title of orphaned) await refreshGroupsOf(heir, title);
  if (mode === 'replace') {
    const [doc, live] = await Promise.all([loadDocument(), loadLive()]);
    const spaceId = activeSpaceOf(live, doc, live.lastFocusedWindowId);
    if (spaceId && layoutOf(doc) === 'groups') await activateSpace(spaceId, { follow: true }).catch(() => undefined);
  }
  const undo = await pushUndo({
    label: mode === 'replace' ? 'Replaced everything with the backup' : 'Merged the backup',
    restoreDocument: { doc: snapshot, archiveIds, tabSpaces, groupSpaces },
    closedTabs,
    ...(activeBefore ? { activateSpaceId: activeBefore } : {}),
  });
  return { ...preview, undo };
}

export const arcImportFeature: FeatureModule = {
  id: 'arcImport',

  handlers: {
    // Import opens no tabs: imported items appear closed until clicked (F2 requirement 5).
    'arc.apply': async ({ result }) => {
      const outcome = await updateDocument((doc, now) => {
        // A new Lifeboat holds one empty Space. If Arc has a Space of the same
        // name the two become one, and the Spaces then follow Arc's order, so
        // the sidebar shows what Arc showed (F2 acceptance scenario 1).
        const lone = doc.spaces.length === 1 && !doc.items.some((item) => item.spaceId === doc.spaces[0]?.id) ? doc.spaces[0] : undefined;
        const applied = applyArcImport(doc, result, { now, homeBrowser: browserId() });
        const key = (name: string): string => name.trim().toLowerCase();
        const arcOrder = new Map(result.spaces.map((space, index) => [key(space.name), index]));
        if (lone && arcOrder.has(key(lone.name)) && doc.spaces.every((space) => arcOrder.has(key(space.name)))) {
          for (const space of doc.spaces) {
            const order = (arcOrder.get(key(space.name)) as number) + 1;
            if (space.order !== order) {
              space.order = order;
              touch(space, now);
            }
          }
        }
        return applied;
      });
      await markGuideStep('arcImport');
      await record('import.arc', { count: outcome.added.pinnedTabs + outcome.added.favorites });
      return { added: outcome.added };
    },
  },

  commands: {
    'arcImport.start': ({ windowId }) => showPanel('arcImport', undefined, windowId),
  },
};

declare module '../../bus/protocol' {
  interface PanelViews {
    otherImports: true;
  }
  interface Requests {
    /** A bookmarks file, read and checked in the page, into one Space the user chose (X2). */
    'bookmarks.apply': { req: { parsed: BookmarksParsed; spaceId: string }; res: BookmarksPreview };
    /** A Search spaces export, read and checked in the page (X2). */
    'searchSpaces.apply': { req: { result: SearchSpacesResult }; res: { added: PlanCounts } };
  }
}

/**
 * The other ways in (build document X2). As with Arc import, the page reads
 * and checks the file, so a refused file never reaches this worker; what
 * arrives is applied against the document as it is now, inside the lock.
 * Nothing is opened.
 */
export const otherImportsFeature: FeatureModule = {
  id: 'otherImports',

  handlers: {
    'bookmarks.apply': async ({ parsed, spaceId }) => {
      const outcome = await updateDocument((doc, now) => applyBookmarks(doc, parsed, spaceId, { now, homeBrowser: browserId() }));
      if (!outcome) throw new LifeboatError('noSpace', 'That Space no longer exists. Choose another one.');
      await record('import.bookmarks', { count: outcome.added.pinnedTabs });
      return outcome;
    },
    'searchSpaces.apply': async ({ result }) => {
      const outcome = await updateDocument((doc, now) => applySearchSpaces(doc, result, { now, homeBrowser: browserId() }));
      await record('import.searchSpaces', { count: outcome.added.pinnedTabs + outcome.added.favorites });
      return { added: outcome.added };
    },
  },

  commands: {
    'import.bookmarks': ({ windowId }) => showPanel('otherImports', 'bookmarks', windowId),
  },
};

export const backupFeature: FeatureModule = {
  id: 'backup',

  handlers: {
    'backup.preview': async ({ text, mode }) => previewImport(await loadDocument(), read(text), mode, Date.now()),
    'backup.apply': async ({ text, mode }) => {
      const outcome = await importBackup(text, mode);
      await record('import.backup', { code: mode });
      return outcome;
    },
    'backup.export': async ({ includeArchive }) => {
      const now = Date.now();
      const file = exportBackup(await loadDocument(), {
        now,
        appVersion: chrome.runtime.getManifest().version,
        archive: includeArchive ? await allArchiveEntries() : null,
      });
      const issues = validateBackup(file);
      if (issues.length > 0) {
        // Never hand the user a file another copy of Lifeboat would refuse.
        throw new LifeboatError('backup.invalid', `The backup could not be written: ${issues[0]?.path ?? ''} ${issues[0]?.message ?? ''}.`);
      }
      await record('backup.exported');
      return { fileName: backupFileName(now), text: serializeBackup(file) };
    },
    'backup.automatic': async ({ date }) => {
      const { fileName, text } = await automaticBackup(date);
      return { fileName, text };
    },
  },

  async onTick(now) {
    await runDailyBackup(now);
  },

  commands: {
    'backup.export': ({ windowId }) => showPanel('backup', 'export', windowId),
    'backup.import': ({ windowId }) => showPanel('backup', 'import', windowId),
  },
};
