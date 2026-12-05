/**
 * Automatic daily backups (F9 requirement 4): one copy of the document a day,
 * the last 7 kept. They live beside the data, so they protect against a
 * mistaken import or deletion, not against losing the browser profile; the
 * exported file is what protects against that, and settings say so.
 */
import { backupFileName, exportBackup, serializeBackup } from '../core/backup';
import { LifeboatError } from '../core/errors';
import { KEYS } from '../storage/keys';
import { loadDocument, readKey, updateKey } from '../storage/store';

export const KEPT_BACKUPS = 7;

export interface AutomaticBackup {
  /** The local calendar day, YYYY-MM-DD. */
  date: string;
  fileName: string;
  text: string;
}

function dayOf(now: number): string {
  const d = new Date(now);
  const pad = (n: number): string => String(n).padStart(2, '0');
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
}

/** Takes today's backup if there is none yet. Returns true when one was written. */
export async function runDailyBackup(now = Date.now()): Promise<boolean> {
  const date = dayOf(now);
  const existing = await readKey<AutomaticBackup[]>(KEYS.backups, () => []);
  if (existing.some((backup) => backup.date === date)) return false;
  const doc = await loadDocument();
  // Nothing worth keeping on a device that has only its first, empty Space.
  if (doc.items.length === 0 && doc.rules.length === 0 && doc.spaces.length <= 1) return false;
  const file = exportBackup(doc, { now, appVersion: chrome.runtime.getManifest().version, archive: null });
  const backup: AutomaticBackup = { date, fileName: backupFileName(now), text: serializeBackup(file) };
  return updateKey<AutomaticBackup[], boolean>(KEYS.backups, () => [], (list) => {
    if (list.some((entry) => entry.date === date)) return false;
    list.push(backup);
    list.sort((a, b) => (a.date < b.date ? -1 : 1));
    list.splice(0, Math.max(0, list.length - KEPT_BACKUPS));
    return true;
  });
}

export async function automaticBackup(date: string): Promise<AutomaticBackup> {
  const found = (await readKey<AutomaticBackup[]>(KEYS.backups, () => [])).find((backup) => backup.date === date);
  if (!found) throw new LifeboatError('noBackup', 'That automatic backup is no longer kept.');
  return found;
}
