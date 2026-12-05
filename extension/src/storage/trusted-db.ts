/**
 * What a web page must never reach, kept in the extension's own IndexedDB
 * database. A content script runs in the page's origin, so the IndexedDB it
 * sees is the page's, never this one; storage.local, by contrast, is open to
 * content scripts in Chromium unless the browser agrees to restrict it
 * (build document X9.9; see restrictStorageAccess in src/background/runtime.ts).
 *
 * Two things live here:
 *   - the pairing token from the Lifeboat app (E6);
 *   - which Boost JavaScript the user approved on this device (E4), as
 *     Boost id -> SHA-256 of the approved code. The worker registers a Boost's
 *     JavaScript only when its code matches, so code that arrived by sync,
 *     import or a direct storage write stays off until the user approves it
 *     in one of Lifeboat's own pages.
 *
 * Only the service worker writes here, and only from privileged handlers.
 */
import type { Id } from '../core/model';
import { TRUSTED_DB_NAME } from './keys';

const STORE = 'values';
const VERSION = 1;
const TOKEN = 'pairingToken';
const APPROVALS = 'boostApprovals';

let opening: Promise<IDBDatabase> | null = null;

function open(): Promise<IDBDatabase> {
  if (opening) return opening;
  opening = new Promise<IDBDatabase>((resolve, reject) => {
    const request = indexedDB.open(TRUSTED_DB_NAME, VERSION);
    request.onupgradeneeded = () => {
      if (!request.result.objectStoreNames.contains(STORE)) request.result.createObjectStore(STORE);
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
      reject(request.error ?? new Error('Lifeboat’s private store could not be opened.'));
    };
  });
  return opening;
}

async function read<T>(key: string): Promise<T | undefined> {
  const db = await open();
  return new Promise((resolve, reject) => {
    const request = db.transaction(STORE, 'readonly').objectStore(STORE).get(key) as IDBRequest<T | undefined>;
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(request.error ?? new Error('Lifeboat’s private store could not be read.'));
  });
}

/** Reads, changes and writes one value in a single transaction. */
async function update<T>(key: string, mutate: (value: T | undefined) => T | undefined): Promise<void> {
  const db = await open();
  await new Promise<void>((resolve, reject) => {
    const transaction = db.transaction(STORE, 'readwrite');
    const store = transaction.objectStore(STORE);
    const request = store.get(key) as IDBRequest<T | undefined>;
    request.onsuccess = () => {
      const next = mutate(request.result);
      if (next === undefined) store.delete(key);
      else store.put(next, key);
    };
    transaction.oncomplete = () => resolve();
    transaction.onerror = () => reject(transaction.error ?? new Error('Lifeboat’s private store could not be written.'));
    transaction.onabort = () => reject(transaction.error ?? new Error('Lifeboat’s private store could not be written.'));
  });
}

// ───────────────────────────── pairing token ─────────────────────────────

export async function loadPairingToken(): Promise<string | null> {
  const token = await read<string>(TOKEN);
  return typeof token === 'string' && token ? token : null;
}

export async function savePairingToken(token: string | null): Promise<void> {
  await update<string>(TOKEN, () => (token ? token : undefined));
}

// ───────────────────────────── Boost JavaScript approvals ─────────────────────────────

/** SHA-256 of the code, as lowercase hex. */
export async function codeHash(code: string): Promise<string> {
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(code));
  return [...new Uint8Array(digest)].map((byte) => byte.toString(16).padStart(2, '0')).join('');
}

export async function boostApprovals(): Promise<Record<Id, string>> {
  const stored = await read<Record<Id, string>>(APPROVALS);
  return stored && typeof stored === 'object' ? stored : {};
}

/** Records that the user approved exactly this code for this Boost on this device. */
export async function approveBoostScript(id: Id, code: string): Promise<void> {
  const hash = await codeHash(code);
  await update<Record<Id, string>>(APPROVALS, (approvals) => ({ ...(approvals ?? {}), [id]: hash }));
}

/** Forgets the approval: the Boost's JavaScript was switched off here. */
export async function revokeBoostScript(id: Id): Promise<void> {
  await update<Record<Id, string>>(APPROVALS, (approvals) => {
    if (!approvals || !(id in approvals)) return approvals;
    const next = { ...approvals };
    delete next[id];
    return next;
  });
}

/** Whether this Boost's current code is the code the user approved here. */
export async function isApproved(approvals: Record<Id, string>, id: Id, code: string): Promise<boolean> {
  const approved = approvals[id];
  return typeof approved === 'string' && approved === (await codeHash(code));
}

/** Closes the connection; tests use this between cases. */
export async function closeTrusted(): Promise<void> {
  if (!opening) return;
  const db = await opening.catch(() => null);
  db?.close();
  opening = null;
}
