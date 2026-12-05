import type { Id, Time } from './model';

/** A lowercase UUID, as the schema requires for every id. */
export function newId(): Id {
  return crypto.randomUUID().toLowerCase();
}

/** ISO 8601 in UTC with a trailing Z and no fractional seconds. */
export function toTime(ms: number): Time {
  return new Date(ms).toISOString().replace(/\.\d{3}Z$/, 'Z');
}

/** Milliseconds since the epoch, or NaN when the string is not a time. */
export function parseTime(time: string | undefined | null): number {
  if (typeof time !== 'string') return Number.NaN;
  return Date.parse(time);
}

/** A missing or unreadable time counts as the oldest possible. */
export function timeOrOldest(time: string | undefined | null): number {
  const ms = parseTime(time);
  return Number.isNaN(ms) ? Number.NEGATIVE_INFINITY : ms;
}

export function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

export function clone<T>(value: T): T {
  return structuredClone(value);
}

export function byOrder<T extends { order: number }>(a: T, b: T): number {
  return a.order - b.order;
}

/** Stable sort by `order`; ties keep their stored position. */
export function sortedByOrder<T extends { order: number }>(records: readonly T[]): T[] {
  return records
    .map((record, index) => ({ record, index }))
    .sort((a, b) => a.record.order - b.record.order || a.index - b.index)
    .map((entry) => entry.record);
}

/** The next whole `order` after every record in the list. */
export function nextOrder(records: readonly { order: number }[]): number {
  let max = 0;
  for (const record of records) if (record.order > max) max = record.order;
  return Math.floor(max) + 1;
}

/**
 * An `order` value that places a record at `index` among `siblings` (already
 * sorted, and not containing the record itself). Fractions are fine: the
 * schema's order is a number.
 */
export function orderForIndex(siblings: readonly { order: number }[], index: number): number {
  const clamped = Math.max(0, Math.min(index, siblings.length));
  const before = siblings[clamped - 1];
  const after = siblings[clamped];
  if (!before && !after) return 1;
  if (!before && after) return after.order - 1;
  if (before && !after) return Math.floor(before.order) + 1;
  return ((before as { order: number }).order + (after as { order: number }).order) / 2;
}

export function groupBy<T, K>(values: Iterable<T>, key: (value: T) => K): Map<K, T[]> {
  const map = new Map<K, T[]>();
  for (const value of values) {
    const k = key(value);
    const list = map.get(k);
    if (list) list.push(value);
    else map.set(k, [value]);
  }
  return map;
}
