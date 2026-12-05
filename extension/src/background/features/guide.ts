/**
 * The getting-started guide (build document X9.7) and the diagnostics log
 * (X9.8): two small features of their own, each switched off like any other.
 */
import type { LogEntry } from '../../core/diagnostics';
import type { GuideState } from '../../core/guide';
import { MODULE_IDS, isModuleOn } from '../../core/model';
import { clearLog, readLog, record } from '../diagnostics';
import type { FeatureModule } from '../feature';
import { loadGuide, markGuideStep, setGuideDismissed } from '../guide';
import { showPanel } from '../panel';

declare module '../../bus/protocol' {
  interface Requests {
    'guide.get': { req: Record<string, never>; res: GuideState };
    'guide.dismiss': { req: Record<string, never>; res: void };
    'guide.show': { req: Record<string, never>; res: void };
    'log.read': { req: Record<string, never>; res: LogEntry[] };
    'log.clear': { req: Record<string, never>; res: void };
  }
}

export const guideFeature: FeatureModule = {
  id: 'guide',
  handlers: {
    'guide.get': () => loadGuide(),
    'guide.dismiss': () => setGuideDismissed(true),
    'guide.show': () => setGuideDismissed(false),
  },
  commands: {
    'help.guide': async ({ windowId }) => {
      await setGuideDismissed(false);
      await showPanel('sidebar', 'guide', windowId);
    },
  },
  // A step ticks itself the first time the user really does the thing.
  async onDocumentChanged(doc, previous) {
    if (!previous) return;
    if (doc.spaces.length > previous.spaces.length) await markGuideStep('space');
    const pinned = (list: typeof doc.items): number => list.filter((item) => item.kind === 'pin' || item.kind === 'favorite' || item.kind === 'splitPair').length;
    if (pinned(doc.items) > pinned(previous.items)) await markGuideStep('pin');
  },
};

export const diagnosticsFeature: FeatureModule = {
  id: 'diagnostics',
  handlers: {
    'log.read': () => readLog(),
    'log.clear': () => clearLog(),
  },
  async onStart(reason) {
    await record(reason === 'install' ? 'worker.installed' : reason === 'update' ? 'worker.updated' : 'worker.started');
  },
  async onDocumentChanged(doc, previous) {
    if (!previous) return;
    for (const id of MODULE_IDS) {
      const now = isModuleOn(doc.settings, id);
      if (now !== isModuleOn(previous.settings, id)) await record(now ? 'module.on' : 'module.off', { module: id });
    }
  },
};
