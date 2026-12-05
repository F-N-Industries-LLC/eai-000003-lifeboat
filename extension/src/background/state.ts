/**
 * What Lifeboat knows about the browser's open tabs, groups and windows: the
 * "live tab" record of the data model (build document section 8). It lives in
 * storage.local under `lifeboat.live`, is read at the start of every event and
 * written back before the handler ends. Nothing is held in memory.
 *
 * Tab, group and window ids change when the browser restarts. `reconcile`
 * (src/background/reconcile.ts) re-keys these records against what the browser
 * restored, so nothing here is trusted across sessions without that step.
 */
import type { Id, LifeboatDocument, Space } from '../core/model';
import { settingValue } from '../core/model';
import { sortedByOrder } from '../core/util';
import type { SpaceLayout } from '../platform/capabilities';
import { capabilities, spaceLayout } from '../platform/capabilities';
import { KEYS } from '../storage/keys';
import { readKey, updateKey } from '../storage/store';

export interface LiveTab {
  id: number;
  windowId: number;
  index: number;
  url: string;
  title: string;
  /** The Space the tab belongs to. Null for a tab pinned in the browser's own tab strip, and in a mini window. */
  spaceId: Id | null;
  /** The favorite or pinned item this tab is the one tab of. */
  itemId: Id | null;
  /** For a split pair's item, which half this tab shows. */
  half?: 1 | 2;
  /** The browser's own Split View this tab is in, when it is in one. */
  splitId?: number;
  /** Milliseconds since the epoch when the tab was last looked at. */
  lastViewed: number;
  /** Routing rules have been applied, or do not apply, to this tab. */
  routed: boolean;
  /** Set while Lifeboat is closing the tab: the archive entry already written for it. */
  closing?: Id;
}

export type WindowKind = 'normal' | 'mini' | 'commandBar' | 'tool' | 'peek';

/** A window Lifeboat opened for itself (the command bar, a Peek preview): the tabs in it are not the user's tabs. */
export function isOwnWindow(kind: WindowKind | undefined): boolean {
  return kind === 'commandBar' || kind === 'tool' || kind === 'peek';
}

export interface LiveWindow {
  id: number;
  kind: WindowKind;
  /** The Space shown in this window. In a window-per-Space layout it never changes. */
  activeSpaceId: Id | null;
  /** Tab ids, most recently used first. */
  mru: number[];
  /** For a mini window: when it was last used, for idle archiving. */
  lastUsed?: number;
  /** For a command bar or tool window: the tab and window it was opened for. */
  origin?: { tabId: number | null; windowId: number | null };
}

/** A tab that disappeared without Lifeboat closing it; kept briefly in case the browser brings it back. */
export interface OrphanTab extends LiveTab {
  since: number;
}

export interface LiveState {
  /** Matches the stamp in storage.session while the browser session lasts. */
  session: string | null;
  tabs: Record<string, LiveTab>;
  /** Tab group id to the Space the group belongs to. */
  groups: Record<string, Id>;
  windows: Record<string, LiveWindow>;
  /** The Space of the window the user last used; new windows start in it. */
  activeSpaceId: Id | null;
  lastFocusedWindowId: number | null;
  orphans: OrphanTab[];
  /**
   * Tabs Lifeboat is about to open, so the "tab created" event can tell them
   * from tabs the user opened: they already have a Space and an item, and
   * routing rules must not move them.
   */
  pending: PendingOpen[];
  /**
   * Set once this browser was seen to answer `tabs.group` for a single tab without making a group
   * (Vivaldi 8.3 and Opera 141 do). Settings then say that a Space's group forms at its second tab.
   */
  noSingleTabGroups?: boolean;
}

export interface PendingOpen {
  url: string;
  spaceId: Id | null;
  itemId: Id | null;
  half?: 1 | 2;
  expires: number;
}

export function emptyLive(): LiveState {
  return { session: null, tabs: {}, groups: {}, windows: {}, activeSpaceId: null, lastFocusedWindowId: null, orphans: [], pending: [] };
}

export function loadLive(): Promise<LiveState> {
  return readKey<LiveState>(KEYS.live, emptyLive).then(normalizeLive);
}

export function normalizeLive(value: Partial<LiveState> | undefined): LiveState {
  return { ...emptyLive(), ...(value ?? {}) };
}

/** Atomically changes the live state. */
export function updateLive<R>(mutate: (live: LiveState) => R | Promise<R>): Promise<R> {
  return updateKey<LiveState, R>(KEYS.live, emptyLive, (value) => {
    Object.assign(value, normalizeLive(value));
    return mutate(value);
  });
}

// ───────────────────────────── reading ─────────────────────────────

export function layoutOf(doc: LifeboatDocument): SpaceLayout {
  return spaceLayout(settingValue(doc.settings, 'spacePerWindow'), capabilities());
}

export function firstSpace(doc: LifeboatDocument): Space | undefined {
  return sortedByOrder(doc.spaces)[0];
}

export function validSpaceId(doc: LifeboatDocument, id: Id | null | undefined): Id | null {
  return id && doc.spaces.some((s) => s.id === id) ? id : null;
}

/** The Space a window is showing, falling back to the last used Space and then the first. */
export function activeSpaceOf(live: LiveState, doc: LifeboatDocument, windowId: number | null | undefined): Id | null {
  const own = windowId != null ? live.windows[windowId]?.activeSpaceId : null;
  return validSpaceId(doc, own) ?? validSpaceId(doc, live.activeSpaceId) ?? firstSpace(doc)?.id ?? null;
}

export function tabsOfSpace(live: LiveState, spaceId: Id): LiveTab[] {
  return Object.values(live.tabs).filter((tab) => tab.spaceId === spaceId);
}

export function tabForItem(live: LiveState, itemId: Id, half: 1 | 2 = 1): LiveTab | undefined {
  return Object.values(live.tabs).find((tab) => tab.itemId === itemId && (tab.half ?? 1) === half && !tab.closing);
}

export function normalWindowIds(live: LiveState): number[] {
  return Object.values(live.windows)
    .filter((w) => w.kind === 'normal')
    .map((w) => w.id);
}

/** The text a Space's own tab group carries, which is also how the group is found again after a restart. */
export function groupTitle(space: Pick<Space, 'name' | 'icon'>): string {
  const icon = space.icon && !space.icon.startsWith('symbol:') ? `${space.icon} ` : '';
  return `${icon}${space.name}`;
}

/** A tab-group colour, by the name the browser uses for it. */
export type GroupColor = `${chrome.tabGroups.Color}`;

const GROUP_COLORS: [GroupColor, number, number, number][] = [
  ['grey', 0x5f, 0x63, 0x68],
  ['blue', 0x1a, 0x73, 0xe8],
  ['red', 0xd9, 0x30, 0x25],
  ['yellow', 0xf9, 0xab, 0x00],
  ['green', 0x18, 0x80, 0x38],
  ['pink', 0xd0, 0x18, 0x84],
  ['purple', 0xa1, 0x42, 0xf4],
  ['cyan', 0x00, 0x7b, 0x83],
  ['orange', 0xfa, 0x90, 0x3e],
];

/** The browser's tab-group colour closest to a Space's own colour. */
export function groupColor(hex: string): GroupColor {
  const match = /^#?([0-9a-f]{2})([0-9a-f]{2})([0-9a-f]{2})$/i.exec(hex);
  if (!match) return 'grey';
  const [r, g, b] = [match[1], match[2], match[3]].map((part) => Number.parseInt(part as string, 16)) as [number, number, number];
  let best: GroupColor = 'grey';
  let distance = Number.POSITIVE_INFINITY;
  for (const [name, cr, cg, cb] of GROUP_COLORS) {
    // Weighted so that hue differences count for more than brightness.
    const d = 2 * (r - cr) ** 2 + 4 * (g - cg) ** 2 + 3 * (b - cb) ** 2;
    if (d < distance) {
      distance = d;
      best = name;
    }
  }
  return best;
}
