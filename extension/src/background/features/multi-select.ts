/** Selecting several open tabs and acting on them together (build document X9.3). The work is in ../multi.ts. */
import type { Id } from '../../core/model';
import type { FeatureModule } from '../feature';
import { closeMany, moveManyToSpace, pinMany, reorderMany } from '../multi';
import { showPanel } from '../panel';

declare module '../../bus/protocol' {
  interface Requests {
    'tabs.close': { req: { tabIds: number[] }; res: UndoInfo | null };
    'tabs.pin': { req: { tabIds: number[]; kind?: 'pin' | 'favorite'; spaceId?: Id; parentId?: Id | null; index?: number }; res: UndoInfo | null };
    'tabs.moveToSpace': { req: { tabIds: number[]; spaceId: Id }; res: UndoInfo | null };
    'tabs.reorder': { req: { tabIds: number[]; beforeTabId: number | null }; res: UndoInfo | null };
  }
}

export const multiSelectFeature: FeatureModule = {
  id: 'multiSelect',
  handlers: {
    'tabs.close': ({ tabIds }) => closeMany(tabIds),
    'tabs.pin': ({ tabIds, ...options }) => pinMany(tabIds, options),
    'tabs.moveToSpace': ({ tabIds, spaceId }) => moveManyToSpace(tabIds, spaceId),
    'tabs.reorder': ({ tabIds, beforeTabId }) => reorderMany(tabIds, beforeTabId),
  },
  commands: {
    // The selection lives in the sidebar, so the command hands the sidebar the job.
    'sidebar.selectAll': ({ windowId }) => showPanel('sidebar', 'selectAll', windowId),
  },
};
