/**
 * The storage layer for everything except the archive. storage.local is the
 * only source of truth: nothing is cached in memory between events, so the
 * service worker can stop at any moment and lose nothing (constitution 9).
 *
 * All writes go through `updateKey`, which reads, changes and writes under a
 * lock, so two events that arrive together cannot overwrite each other.
 */
import { ensureSpace } from '../core/backup';
import { pruneTombstones } from '../core/document';
import type { LifeboatDocument } from '../core/model';
import { BACKUP_FORMAT, emptyDocument, SCHEMA_VERSION } from '../core/model';
import { stampSettings } from '../core/pairing-merge';
import { clone, isRecord } from '../core/util';
import { browserId } from '../platform/browser-id';
import { KEYS } from './keys';

// ───────────────────────────── locking ─────────────────────────────

const chains = new Map<string, Promise<unknown>>();

/**
 * Runs `fn` alone: no other call with the same name runs until it has
 * finished, in this context or any other page of the extension. Uses the Web
 * Locks API where the browser has it, and a queue inside this context
 * otherwise. Not re-entrant: never call `withLock(name)` from inside itself.
 */
export function withLock<T>(name: string, fn: () => Promise<T>): Promise<T> {
  const locks = (globalThis as { navigator?: { locks?: LockManager } }).navigator?.locks;
  if (locks && typeof locks.request === 'function') {
    return locks.request(`lifeboat:${name}`, fn) as Promise<T>;
  }
  const previous = chains.get(name) ?? Promise.resolve();
  const next = previous.then(fn, fn);
  chains.set(
    name,
    next.catch(() => undefined),
  );
  return next;
}

// ───────────────────────────── keys ─────────────────────────────

export async function readKey<T>(key: string, fallback: () => T): Promise<T> {
  const stored = await chrome.storage.local.get(key);
  const value = stored[key] as T | undefined;
  return value === undefined ? fallback() : value;
}

export async function writeKey<T>(key: string, value: T): Promise<void> {
  await chrome.storage.local.set({ [key]: value });
}

/**
 * Reads a key, lets `mutate` change the value, and writes it back if it
 * changed. `mutate` gets a private copy; if it throws, nothing is written.
 */
export function updateKey<T, R>(key: string, fallback: () => T, mutate: (value: T) => R | Promise<R>): Promise<R> {
  return withLock(key, async () => {
    const current = await readKey(key, fallback);
    const before = JSON.stringify(current);
    const draft = clone(current);
    const result = await mutate(draft);
    if (JSON.stringify(draft) !== before) await writeKey(key, draft);
    return result;
  });
}

/** Calls back whenever a key changes, from any context. Returns a function that stops it. */
export function onKeyChanged<T>(key: string, callback: (value: T | undefined) => void): () => void {
  const listener = (changes: Record<string, chrome.storage.StorageChange>, area: string): void => {
    if (area === 'local' && key in changes) callback(changes[key]?.newValue as T | undefined);
  };
  chrome.storage.onChanged.addListener(listener);
  return () => chrome.storage.onChanged.removeListener(listener);
}

// ───────────────────────────── session storage ─────────────────────────────

function sessionArea(): chrome.storage.StorageArea | null {
  return (chrome.storage as { session?: chrome.storage.StorageArea }).session ?? null;
}

/** A value that lasts until the browser restarts; undefined where the browser has no session storage. */
export async function readSession<T>(key: string): Promise<T | undefined> {
  const area = sessionArea();
  if (!area) return undefined;
  const stored = await area.get(key);
  return stored[key] as T | undefined;
}

export async function writeSession<T>(key: string, value: T): Promise<void> {
  await sessionArea()?.set({ [key]: value });
}

export async function removeSession(key: string): Promise<void> {
  await sessionArea()?.remove(key);
}

// ───────────────────────────── the document ─────────────────────────────

/** Makes whatever is stored into a well-formed document, without dropping unknown properties. */
export function normalizeDocument(value: unknown): LifeboatDocument {
  const base = emptyDocument();
  if (!isRecord(value)) return base;
  const doc = { ...base, ...value } as LifeboatDocument;
  doc.format = BACKUP_FORMAT;
  doc.version = SCHEMA_VERSION;
  for (const key of ['spaces', 'items', 'rules', 'boosts', 'tombstones'] as const) {
    if (!Array.isArray(doc[key])) (doc[key] as unknown[]) = [];
  }
  if (!isRecord(doc.settings)) doc.settings = {};
  if (!isRecord(doc.routingFallback) || (doc.routingFallback.kind !== 'miniWindow' && doc.routingFallback.kind !== 'activeSpace')) {
    doc.routingFallback = { kind: 'miniWindow' };
  }
  return doc;
}

export async function loadDocument(): Promise<LifeboatDocument> {
  return normalizeDocument(await readKey<unknown>(KEYS.doc, () => undefined));
}

export interface UpdateDocumentOptions {
  /**
   * Whether every setting `mutate` changes is stamped with the current time in
   * `settings.settingsUpdatedAt` (the default). A backup import passes false: it
   * stamps no setting and keeps the file's stamps (shared/schema/README.md,
   * Import: Replace).
   */
  stampSettings?: boolean;
}

/**
 * Changes the document. `mutate` receives a private copy and the current time;
 * use the functions in src/core/document.ts, which stamp `updatedAt` and leave
 * tombstones. If `mutate` throws, the stored document is untouched.
 */
export function updateDocument<R>(mutate: (doc: LifeboatDocument, now: number) => R | Promise<R>, options: UpdateDocumentOptions = {}): Promise<R> {
  return withLock(KEYS.doc, async () => {
    const stored = await readKey<unknown>(KEYS.doc, () => undefined);
    const doc = normalizeDocument(clone(stored));
    const before = JSON.stringify(stored);
    const settings = clone(doc.settings);
    const now = Date.now();
    const result = await mutate(doc, now);
    // A setting changed here is stamped, so the paired app can tell the later change (pairing protocol).
    if (options.stampSettings !== false) stampSettings(settings, doc.settings, now);
    if (JSON.stringify(doc) !== before) await writeKey(KEYS.doc, doc);
    return result;
  });
}

/** Replaces the whole document, as an import does. */
export function replaceDocument(doc: LifeboatDocument): Promise<void> {
  return withLock(KEYS.doc, () => writeKey(KEYS.doc, normalizeDocument(doc)));
}

export function onDocumentChanged(callback: (doc: LifeboatDocument) => void): () => void {
  return onKeyChanged<unknown>(KEYS.doc, (value) => callback(normalizeDocument(value)));
}

/**
 * Run when the extension is installed, updated or started: makes sure there is
 * a document with at least one Space, and drops tombstones past 90 days.
 */
export function prepareDocument(): Promise<LifeboatDocument> {
  return updateDocument((doc, now) => {
    ensureSpace(doc, browserId(), now);
    pruneTombstones(doc, now);
    return clone(doc);
  });
}

// ───────────────────────────── device-only state ─────────────────────────────

/** Things that belong to this device and never travel in a backup file. */
export interface DeviceState {
  /**
   * Where earlier versions kept the pairing token. It now lives in
   * src/storage/trusted-db.ts, out of content scripts' reach; a token found
   * here is moved there and removed (pairingToken() in src/background/pairing.ts).
   */
  pairingToken?: string | null;
  /** Hints the user has dismissed, by id. */
  dismissed?: string[];
  /** When the archive was last trimmed to the retention period. */
  lastArchivePrune?: number;
  [key: string]: unknown;
}

export function loadDevice(): Promise<DeviceState> {
  return readKey<DeviceState>(KEYS.device, () => ({}));
}

export function updateDevice<R>(mutate: (state: DeviceState) => R): Promise<R> {
  return updateKey<DeviceState, R>(KEYS.device, () => ({}), mutate);
}
