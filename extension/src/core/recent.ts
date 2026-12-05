/**
 * The recent-tab picker's list and its walk (build document X9.1). Pure.
 *
 * The list holds every open tab of the user's, from every window and Space,
 * most recently used first, with the tab the walk started on at the top.
 */
import type { Id } from './model';

export interface RecentSource {
  tabs: Record<string, { id: number; windowId: number; title: string; url: string; spaceId: Id | null; lastViewed: number; closing?: string }>;
  windows: Record<string, { id: number; kind: string; mru: number[] }>;
}

export interface RecentTab {
  id: number;
  windowId: number;
  title: string;
  url: string;
  spaceId: Id | null;
}

/** Every tab of the user's, most recently used first; `originTabId`, when it is among them, comes first. */
export function recentTabs(live: RecentSource, originTabId: number | null): RecentTab[] {
  const rank = new Map<number, number>();
  const userWindows = new Set<number>();
  for (const win of Object.values(live.windows)) {
    if (win.kind !== 'normal' && win.kind !== 'mini') continue;
    userWindows.add(win.id);
    win.mru.forEach((tabId, index) => rank.set(tabId, index));
  }
  const tabs = Object.values(live.tabs).filter((tab) => userWindows.has(tab.windowId) && tab.closing === undefined);
  // Two tabs can carry the same moment (the one just left and the one just shown): each window's own order settles it.
  tabs.sort((a, b) => b.lastViewed - a.lastViewed || (rank.get(a.id) ?? 9999) - (rank.get(b.id) ?? 9999) || a.id - b.id);
  const at = originTabId === null ? -1 : tabs.findIndex((tab) => tab.id === originTabId);
  if (at > 0) tabs.unshift(...tabs.splice(at, 1));
  return tabs.map(({ id, windowId, title, url, spaceId }) => ({ id, windowId, title, url, spaceId }));
}

/** A walk through the list: which tabs, where the walk stands, and how it is shown. */
export interface RecentWalk {
  /** Tab ids, in the order of the list when the walk began. */
  tabIds: number[];
  /** The position chosen so far. 0 is the tab the walk began on. */
  index: number;
  /** The tab and window the walk began on. */
  originTabId: number | null;
  originWindowId: number | null;
  /** When the shortcut was last pressed. */
  pressedAt: number;
  /** Whether the picker is showing, and how. */
  surface: 'none' | 'overlay' | 'window';
  /** The tab the overlay was drawn in, or the picker's own window. */
  surfaceTabId?: number;
  surfaceWindowId?: number;
  /** Whether the walk was begun by the shortcut, so letting go of its modifier ends it. */
  byKey: boolean;
}

/**
 * A second press this soon after the last one, with the picker not yet
 * showing, means "keep walking": the modifier is still held. Later than this
 * it is a new tap. The browser reports presses only, never the release, so
 * time is all there is to tell the two apart.
 */
export const WALK_MS = 700;
/** A picker left open and untouched this long closes itself. */
export const PICKER_IDLE_MS = 30_000;

export function stepIndex(length: number, index: number, direction: 1 | -1): number {
  if (length <= 0) return 0;
  return (((index + direction) % length) + length) % length;
}

/** What a press of the shortcut means, given the walk in progress, if any. */
export function pressMeans(walk: RecentWalk | null | undefined, now: number): 'tap' | 'openPicker' | 'step' {
  if (!walk) return 'tap';
  if (walk.surface !== 'none') return now - walk.pressedAt <= PICKER_IDLE_MS ? 'step' : 'tap';
  return walk.byKey && now - walk.pressedAt <= WALK_MS ? 'openPicker' : 'tap';
}

/**
 * The modifier keys of a shortcut as the browser writes it: "Alt+Q",
 * "Ctrl+Shift+2", or on macOS symbols run together, "⌥Q", "⌃⇧2".
 */
export function shortcutModifiers(shortcut: string | null | undefined): { alt: boolean; ctrl: boolean; meta: boolean; shift: boolean } {
  const text = shortcut ?? '';
  const words = text.split('+').map((part) => part.trim().toLowerCase());
  return {
    alt: text.includes('⌥') || words.includes('alt') || words.includes('option'),
    ctrl: text.includes('⌃') || words.includes('ctrl') || words.includes('macctrl') || words.includes('control'),
    meta: text.includes('⌘') || words.includes('command') || words.includes('cmd') || words.includes('meta') || words.includes('search'),
    shift: text.includes('⇧') || words.includes('shift'),
  };
}

const MODIFIER_KEYS = ['Alt', 'AltGraph', 'Control', 'Meta', 'OS'];

/**
 * Whether a key-up event shows the shortcut's modifiers have been let go.
 * Shift is not counted on its own: it may be held to walk backwards. When the
 * browser does not say what the shortcut is (or writes it in a way this does
 * not read), letting go of the last modifier held is taken as the release.
 */
export function modifiersReleased(shortcut: string | null | undefined, event: { altKey: boolean; ctrlKey: boolean; metaKey: boolean; key?: string }): boolean {
  const wanted = shortcutModifiers(shortcut);
  if (!wanted.alt && !wanted.ctrl && !wanted.meta) return MODIFIER_KEYS.includes(event.key ?? '') && !event.altKey && !event.ctrlKey && !event.metaKey;
  return !((wanted.alt && event.altKey) || (wanted.ctrl && event.ctrlKey) || (wanted.meta && event.metaKey));
}
