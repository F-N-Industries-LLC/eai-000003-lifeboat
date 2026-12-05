/**
 * Every feature module, in the order their handlers are wired. To add a
 * feature, import its module here and add it to the list; nothing else in the
 * service worker changes. See ../feature.ts for what a module may contain.
 */
import type { FeatureModule } from '../feature';
import { archiveFeature } from './archive';
import { commandBarFeature, quickKeysFeature } from './command-bar';
import { boostsFeature } from './boosts';
import { browserSourcesFeature } from './browser-sources';
import { diagnosticsFeature, guideFeature } from './guide';
import { handoffFeature } from './handoff';
import { arcImportFeature, backupFeature, otherImportsFeature } from './import-export';
import { mediaFeature } from './media';
import { miniWindowFeature } from './mini-window';
import { multiSelectFeature } from './multi-select';
import { openElsewhereFeature } from './open-elsewhere';
import { pairingFeature } from './pairing';
import { peekFeature } from './peek';
import { recentTabsFeature } from './recent-tabs';
import { routingFeature } from './routing';
import { sidebarFeature } from './sidebar';
import { spacesFeature } from './spaces';
import { splitViewFeature } from './split-view';

export const FEATURES: readonly FeatureModule[] = [
  spacesFeature,
  sidebarFeature,
  archiveFeature,
  routingFeature,
  miniWindowFeature,
  commandBarFeature,
  quickKeysFeature,
  arcImportFeature,
  otherImportsFeature,
  backupFeature,
  peekFeature,
  splitViewFeature,
  boostsFeature,
  mediaFeature,
  pairingFeature,
  // The additions of build document section X.
  recentTabsFeature,
  multiSelectFeature,
  handoffFeature,
  browserSourcesFeature,
  guideFeature,
  diagnosticsFeature,
  openElsewhereFeature,
];
