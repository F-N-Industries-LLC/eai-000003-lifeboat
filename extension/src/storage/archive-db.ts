/**
 * The archive (F8), kept in IndexedDB so it can grow without limit
 * (`unlimitedStorage`). One object store of entries shaped exactly like the
 * backup schema's `archiveEntry`, so exporting "with the archive" is a plain
 * copy. The service worker and every extension page open the same database.
 */
import { isExpired } from '../core/archive-policy';
import { fuzzyScore } from '../core/fuzzy';
import type { ArchiveEntry, Id } from '../core/model';
import { parseTime } from '../core/util';
import { ARCHIVE_DB_NAME } from './keys';

const STORE = 'entries';
/**
 * Entries taken out of the archive by a delete or a clear, kept here (not in
 * storage.local) for the 10 seconds Undo is offered: an archive can be large,
 * and a page context must not be able to read it. Records are
 * {id, expiresAt, entries}.
 */
const STASH = 'stash';
const VERSION = 2;

let opening: Promise<IDBDatabase> | null = null;

function open(): Promise<IDBDatabase> {
  // A connection handle is not state: it holds no data and is reopened after a restart.
  if (opening) return opening;
  opening = new Promise<IDBDatabase>((resolve, reject) => {
    const request = indexedDB.open(ARCHIVE_DB_NAME, VERSION);
    request.onupgradeneeded = () => {
      const db = request.result;
      if (!db.objectStoreNames.contains(STORE)) {
        const store = db.createObjectStore(STORE, { keyPath: 'id' });
        store.createIndex('closedAt', 'closedAt');
        store.createIndex('spaceId', 'spaceId');
      }
      if (!db.objectStoreNames.contains(STASH)) db.createObjectStore(STASH, { keyPath: 'id' });
    };
    request.onsuccess = () => {
      const db = request.result;
      db.onversionchange = () => {
        db.close();
        opening = null;
      };
      db.onclose = () => {
        opening = null;
      };
      resolve(db);
    };
    request.onerror = () => {
      opening = null;
      reject(request.error ?? new Error('The archive could not be opened.'));
    };
  });
  return opening;
}

function done(transaction: IDBTransaction): Promise<void> {
  return new Promise((resolve, reject) => {
    transaction.oncomplete = () => resolve();
    transaction.onerror = () => reject(transaction.error ?? new Error('The archive could not be written.'));
    transaction.onabort = () => reject(transaction.error ?? new Error('The archive could not be written.'));
  });
}

function result<T>(request: IDBRequest<T>): Promise<T> {
  return new Promise((resolve, reject) => {
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(request.error ?? new Error('The archive could not be read.'));
  });
}

/** Adds entries. Ids already present are left as they are and not counted. */
export async function addArchiveEntries(entries: readonly ArchiveEntry[]): Promise<number> {
  return (await addNewArchiveEntries(entries)).length;
}

/** Adds entries like addArchiveEntries, and returns the ids of those actually added (not already there). */
export async function addNewArchiveEntries(entries: readonly ArchiveEntry[]): Promise<Id[]> {
  if (entries.length === 0) return [];
  const db = await open();
  const transaction = db.transaction(STORE, 'readwrite');
  const store = transaction.objectStore(STORE);
  const added: Id[] = [];
  for (const entry of entries) {
    const request = store.add(entry);
    request.onsuccess = () => {
      added.push(entry.id);
    };
    request.onerror = (event) => {
      // A repeated id is expected on re-import; keep the transaction alive.
      if (request.error?.name === 'ConstraintError') {
        event.preventDefault();
        event.stopPropagation();
      }
    };
  }
  await done(transaction);
  if (added.length > 0) for (const listener of addedListeners) listener(entries);
  return added;
}

// Who wants to hear about new entries (the pairing module reports them to the
// app). Wiring, not data: listeners are added synchronously at start-up.
const addedListeners: ((entries: readonly ArchiveEntry[]) => void)[] = [];

/** Hears every batch of entries written to the archive on this device. */
export function onArchiveAdded(listener: (entries: readonly ArchiveEntry[]) => void): void {
  addedListeners.push(listener);
}

export async function removeArchiveEntries(ids: readonly Id[]): Promise<void> {
  if (ids.length === 0) return;
  const db = await open();
  const transaction = db.transaction(STORE, 'readwrite');
  for (const id of ids) transaction.objectStore(STORE).delete(id);
  await done(transaction);
}

export async function getArchiveEntry(id: Id): Promise<ArchiveEntry | undefined> {
  const db = await open();
  return result(db.transaction(STORE, 'readonly').objectStore(STORE).get(id) as IDBRequest<ArchiveEntry | undefined>);
}

export async function countArchive(): Promise<number> {
  const db = await open();
  return result(db.transaction(STORE, 'readonly').objectStore(STORE).count());
}

/** Every entry, most recently closed first. */
export async function allArchiveEntries(): Promise<ArchiveEntry[]> {
  const db = await open();
  const entries = await result(db.transaction(STORE, 'readonly').objectStore(STORE).getAll() as IDBRequest<ArchiveEntry[]>);
  return entries.sort((a, b) => (a.closedAt < b.closedAt ? 1 : a.closedAt > b.closedAt ? -1 : 0));
}

export interface ArchiveQuery {
  /** Matched against title and address; empty lists everything. */
  query?: string;
  /** Only entries from this Space. `null` means entries with no Space. */
  spaceId?: Id | null;
  limit?: number;
}

/** Filters entries already in memory; the command bar uses this on every keystroke. */
export function filterArchive(entries: readonly ArchiveEntry[], query: ArchiveQuery): ArchiveEntry[] {
  const limit = query.limit ?? Number.POSITIVE_INFINITY;
  const text = query.query?.trim() ?? '';
  const inSpace = (entry: ArchiveEntry): boolean => query.spaceId === undefined || (entry.spaceId ?? null) === query.spaceId;
  if (!text) {
    const out: ArchiveEntry[] = [];
    for (const entry of entries) {
      if (inSpace(entry)) out.push(entry);
      if (out.length >= limit) break;
    }
    return out;
  }
  const hits: { entry: ArchiveEntry; score: number; index: number }[] = [];
  entries.forEach((entry, index) => {
    if (!inSpace(entry)) return;
    const score = fuzzyScore(text, entry);
    if (score >= 0) hits.push({ entry, score, index });
  });
  hits.sort((a, b) => b.score - a.score || a.index - b.index);
  return hits.slice(0, limit).map((hit) => hit.entry);
}

/** Searches the archive by title and address, optionally within one Space. Newest first for an empty query. */
export async function searchArchive(query: ArchiveQuery = {}): Promise<ArchiveEntry[]> {
  return filterArchive(await allArchiveEntries(), query);
}

/** Removes entries older than the retention period. `null` keeps them forever. Returns how many went. */
export async function pruneArchive(retentionDays: number | null, now: number): Promise<number> {
  if (retentionDays === null) return 0;
  const db = await open();
  const transaction = db.transaction(STORE, 'readwrite');
  const store = transaction.objectStore(STORE);
  let removed = 0;
  const request = store.openCursor();
  request.onsuccess = () => {
    const cursor = request.result;
    if (!cursor) return;
    const entry = cursor.value as ArchiveEntry;
    const closedAt = parseTime(entry.closedAt);
    if (!Number.isNaN(closedAt) && isExpired(closedAt, retentionDays, now)) {
      cursor.delete();
      removed++;
    }
    cursor.continue();
  };
  await done(transaction);
  return removed;
}

export async function clearArchive(): Promise<void> {
  const db = await open();
  const transaction = db.transaction(STORE, 'readwrite');
  transaction.objectStore(STORE).clear();
  await done(transaction);
}

interface StashRecord {
  id: string;
  expiresAt: number;
  entries: ArchiveEntry[];
}

/**
 * Takes entries out of the archive and keeps them in the stash under
 * `stashId` until `expiresAt`, in one transaction, so nothing is lost if the
 * worker stops halfway. `ids` null takes every entry (clearing the archive).
 * Returns how many entries were taken; nothing is stashed when none were.
 */
export async function stashArchiveEntries(ids: readonly Id[] | null, stashId: string, expiresAt: number): Promise<number> {
  const db = await open();
  const transaction = db.transaction([STORE, STASH], 'readwrite');
  const store = transaction.objectStore(STORE);
  const stash = transaction.objectStore(STASH);
  let taken: ArchiveEntry[] = [];
  if (ids === null) {
    const all = store.getAll() as IDBRequest<ArchiveEntry[]>;
    all.onsuccess = () => {
      taken = all.result;
      if (taken.length === 0) return;
      store.clear();
      stash.put({ id: stashId, expiresAt, entries: taken } satisfies StashRecord);
    };
  } else {
    let pending = ids.length;
    const finish = (): void => {
      if (--pending > 0 || taken.length === 0) return;
      for (const entry of taken) store.delete(entry.id);
      stash.put({ id: stashId, expiresAt, entries: taken } satisfies StashRecord);
    };
    for (const id of ids) {
      const read = store.get(id) as IDBRequest<ArchiveEntry | undefined>;
      read.onsuccess = () => {
        if (read.result) taken.push(read.result);
        finish();
      };
    }
  }
  await done(transaction);
  return taken.length;
}

/** Puts stashed entries back into the archive and forgets the stash. Returns how many went back. */
export async function unstashArchiveEntries(stashId: string): Promise<number> {
  const db = await open();
  const transaction = db.transaction([STORE, STASH], 'readwrite');
  const store = transaction.objectStore(STORE);
  const stash = transaction.objectStore(STASH);
  let restored = 0;
  const read = stash.get(stashId) as IDBRequest<StashRecord | undefined>;
  read.onsuccess = () => {
    const record = read.result;
    if (!record) return;
    stash.delete(stashId);
    for (const entry of record.entries) {
      // put, not add: an entry the user has since archived again keeps one copy.
      store.put(entry);
      restored++;
    }
  };
  await done(transaction);
  return restored;
}

/** Forgets stashes whose Undo time has passed. */
export async function pruneArchiveStash(now: number): Promise<void> {
  const db = await open();
  const transaction = db.transaction(STASH, 'readwrite');
  const request = transaction.objectStore(STASH).openCursor();
  request.onsuccess = () => {
    const cursor = request.result;
    if (!cursor) return;
    if ((cursor.value as StashRecord).expiresAt <= now) cursor.delete();
    cursor.continue();
  };
  await done(transaction);
}

/** How many stashes are waiting for Undo; for tests and diagnostics. */
export async function stashedArchiveCount(): Promise<number> {
  const db = await open();
  return result(db.transaction(STASH, 'readonly').objectStore(STASH).count());
}

/** Closes the connection; tests use this between cases. */
export async function closeArchive(): Promise<void> {
  if (!opening) return;
  const db = await opening.catch(() => null);
  db?.close();
  opening = null;
}
