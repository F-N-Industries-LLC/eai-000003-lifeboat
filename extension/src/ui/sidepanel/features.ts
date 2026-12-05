/**
 * The sidebar's feature UI. Each feature that adds something to the sidebar
 * (a control, a row action, a settings section, a whole view) does so from a
 * file of its own, through src/ui/sidepanel/slots.ts, and that file is
 * imported here once. Nothing else in the sidebar changes when a feature is
 * added or removed.
 */
import { registerCoreModules } from './core-modules';
import { registerAdditions } from './features/additions';
import { registerBoosts } from './features/boosts';
import { registerMedia } from './features/media';
import { registerPairing } from './features/pairing';
import { registerPeekAndSplit } from './features/peek-split';

export function registerFeatures(): void {
  registerCoreModules();
  registerPeekAndSplit();
  registerBoosts();
  registerMedia();
  registerPairing();
  registerAdditions();
}
