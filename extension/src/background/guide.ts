/** Records the getting-started guide's ticks (build document X9.7). See src/core/guide.ts. */
import type { GuideState, GuideStepId } from '../core/guide';
import { emptyGuide, normalizeGuide } from '../core/guide';
import { KEYS } from '../storage/keys';
import { readKey, updateKey } from '../storage/store';

export async function loadGuide(): Promise<GuideState> {
  return normalizeGuide(await readKey<GuideState>(KEYS.guide, emptyGuide));
}

/** Ticks a step the first time the user does it. Cheap when it is already ticked. */
export async function markGuideStep(step: GuideStepId): Promise<void> {
  if ((await loadGuide()).done[step]) return;
  await updateKey<GuideState, void>(KEYS.guide, emptyGuide, (state) => {
    Object.assign(state, normalizeGuide(state));
    state.done[step] = true;
  });
}

export async function setGuideDismissed(dismissed: boolean): Promise<void> {
  await updateKey<GuideState, void>(KEYS.guide, emptyGuide, (state) => {
    Object.assign(state, normalizeGuide(state));
    state.dismissed = dismissed;
  });
}
