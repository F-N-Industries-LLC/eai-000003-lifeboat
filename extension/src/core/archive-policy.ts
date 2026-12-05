/**
 * Auto-archive rules (F8, X7) from shared/schema/README.md, "Archive periods".
 * Every time here is wall-clock milliseconds since the epoch, kept in storage,
 * so the idle clock keeps running while the browser is quit.
 * Pure decisions; the browser work is in src/background/archive.ts.
 */
import type { ArchivePeriod } from './model';

export const ARCHIVE_PERIOD_SECONDS: Record<ArchivePeriod, number | null> = {
  '12h': 43_200,
  '24h': 86_400,
  '7d': 604_800,
  '30d': 2_592_000,
  never: null,
};

export const ARCHIVE_PERIOD_LABELS: Record<ArchivePeriod, string> = {
  '12h': '12 hours',
  '24h': '24 hours',
  '7d': '7 days',
  '30d': '30 days',
  never: 'Never',
};

export interface ArchiveCandidate {
  /** Milliseconds since the epoch when the tab was last looked at. */
  lastViewed: number;
  /** The tab is the active tab of its window. */
  active: boolean;
  /** The tab belongs to a favorite or a pinned item. */
  linked: boolean;
  /** The tab is known to be playing audio right now (build document X7). */
  audible?: boolean;
}

/** A tab is due when `now - lastViewed >= period`. */
export function isDue(candidate: ArchiveCandidate, period: ArchivePeriod, now: number): boolean {
  const seconds = ARCHIVE_PERIOD_SECONDS[period];
  if (seconds === null || seconds === undefined) return false;
  if (candidate.active || candidate.linked || candidate.audible) return false;
  return now - candidate.lastViewed >= seconds * 1000;
}

export interface TabCandidate extends ArchiveCandidate {
  id: number;
  period: ArchivePeriod;
  /** Names the browser's Split View the tab is in; the two tabs of a pair share it. */
  splitKey?: string | null;
}

/**
 * Which tabs the auto-archive check closes, in groups that go together
 * (shared/schema/README.md, "Archive periods", with the X7 additions): a tab
 * alone when it is due, and the two tabs of a split pair only when both are
 * due. A pair with one half that is active, pinned, playing or simply not idle
 * long enough stays open as a whole.
 */
export function dueGroups(candidates: readonly TabCandidate[], now: number): number[][] {
  const pairs = new Map<string, TabCandidate[]>();
  const groups: number[][] = [];
  for (const candidate of candidates) {
    if (candidate.splitKey) {
      const pair = pairs.get(candidate.splitKey);
      if (pair) pair.push(candidate);
      else pairs.set(candidate.splitKey, [candidate]);
      continue;
    }
    if (isDue(candidate, candidate.period, now)) groups.push([candidate.id]);
  }
  for (const pair of pairs.values()) {
    if (pair.every((half) => isDue(half, half.period, now))) groups.push(pair.map((half) => half.id));
  }
  return groups;
}

/** Whether an archive entry closed at `closedAt` has outlived the retention. */
export function isExpired(closedAtMs: number, retentionDays: number | null, now: number): boolean {
  if (retentionDays === null) return false;
  return now - closedAtMs > retentionDays * 86_400_000;
}

/** A mini window is idle once it has not been used for the configured hours. */
export function isMiniWindowIdle(lastUsed: number, idleHours: number, now: number): boolean {
  if (!(idleHours > 0)) return false;
  return now - lastUsed >= idleHours * 3_600_000;
}
