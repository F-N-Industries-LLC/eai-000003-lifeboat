/**
 * Auto-archive rules (F8) from shared/schema/README.md, "Archive periods".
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
}

/** A tab is due when `now - lastViewed >= period`. */
export function isDue(candidate: ArchiveCandidate, period: ArchivePeriod, now: number): boolean {
  const seconds = ARCHIVE_PERIOD_SECONDS[period];
  if (seconds === null || seconds === undefined) return false;
  if (candidate.active || candidate.linked) return false;
  return now - candidate.lastViewed >= seconds * 1000;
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
