/**
 * The getting-started guide (build document X9.7): four things to try, each
 * ticked the first time the user really does it. Pure; the worker records the
 * ticks (src/background/guide.ts) and the sidebar draws them.
 */
import type { Settings } from './model';
import { isModuleOn } from './model';

export type GuideStepId = 'space' | 'pin' | 'commandBar' | 'arcImport';

export interface GuideStep {
  id: GuideStepId;
  title: string;
  /** One line saying how. */
  hint: string;
  /** The button beside the step: what it says and the command it runs. */
  action: { label: string; command: string };
}

export const GUIDE_STEPS: readonly GuideStep[] = [
  { id: 'space', title: 'Make a Space', hint: 'A Space is a set of tabs for one part of your life: work, home, a project.', action: { label: 'New Space', command: 'space.new' } },
  { id: 'pin', title: 'Pin a tab', hint: 'A pinned tab stays in the sidebar when its page is closed, and never opens twice.', action: { label: 'Pin this tab', command: 'tab.pin' } },
  { id: 'commandBar', title: 'Open the command bar', hint: 'Search your tabs, pinned items and archive, or run any command, from the keyboard.', action: { label: 'Open it', command: 'commandBar.open' } },
  { id: 'arcImport', title: 'Import from Arc', hint: 'Bring your Spaces, pinned tabs and folders over from an Arc sidebar file.', action: { label: 'Import', command: 'arcImport.start' } },
];

export interface GuideState {
  done: Partial<Record<GuideStepId, true>>;
  /** The user closed the guide. It comes back from settings or the command. */
  dismissed: boolean;
}

export function emptyGuide(): GuideState {
  return { done: {}, dismissed: false };
}

export function normalizeGuide(value: unknown): GuideState {
  const raw = (value ?? {}) as Partial<GuideState>;
  const done: GuideState['done'] = {};
  for (const step of GUIDE_STEPS) if (raw.done?.[step.id] === true) done[step.id] = true;
  return { done, dismissed: raw.dismissed === true };
}

/** The steps that apply with the user's features as they are: a step whose feature is off is not asked for. */
export function guideSteps(settings: Settings): GuideStep[] {
  return GUIDE_STEPS.filter((step) => {
    if (step.id === 'space') return isModuleOn(settings, 'spaces');
    if (step.id === 'pin') return isModuleOn(settings, 'sidebar');
    if (step.id === 'commandBar') return isModuleOn(settings, 'commandBar');
    return isModuleOn(settings, 'arcImport');
  });
}

export function guideProgress(state: GuideState, settings: Settings): { done: number; total: number; finished: boolean } {
  const steps = guideSteps(settings);
  const done = steps.filter((step) => state.done[step.id]).length;
  return { done, total: steps.length, finished: steps.length > 0 && done === steps.length };
}

/** Whether the sidebar shows the guide: the feature is on and the user has not closed it. */
export function guideShown(state: GuideState, settings: Settings): boolean {
  return isModuleOn(settings, 'guide') && !state.dismissed && guideSteps(settings).length > 0;
}
