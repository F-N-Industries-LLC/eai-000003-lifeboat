/**
 * Writes the diagnostics log (build document X9.8). See src/core/diagnostics.ts
 * for what an entry may hold: no address and no title can get in.
 *
 * Logging never throws and never blocks the work it describes. While the
 * Diagnostics feature is switched off nothing is written.
 */
import type { LogEvent, LogEntry, LogFields, LogKind } from '../core/diagnostics';
import { appendLog, cleanLog, errorCode, logEntry } from '../core/diagnostics';
import { isModuleOn } from '../core/model';
import { KEYS } from '../storage/keys';
import { loadDocument, readKey, updateKey, writeKey } from '../storage/store';

export async function record(event: LogEvent, fields: LogFields = {}, kind: LogKind = 'info', now = Date.now()): Promise<void> {
  try {
    const doc = await loadDocument();
    if (!isModuleOn(doc.settings, 'diagnostics')) return;
    const entry = logEntry(now, kind, event, fields);
    if (!entry) return;
    await updateKey<LogEntry[], void>(KEYS.log, () => [], (entries) => {
      const next = appendLog(cleanLog(entries), entry);
      entries.length = 0;
      entries.push(...next);
    });
  } catch {
    // The log is a convenience. It must never be the reason something else fails.
  }
}

/** Notes an error that was caught and contained: what kind it was, never what it said. */
export function recordError(error: unknown, module?: string): Promise<void> {
  return record('error.caught', { code: errorCode(error), ...(module ? { module } : {}) }, 'error');
}

export async function readLog(): Promise<LogEntry[]> {
  return cleanLog(await readKey<LogEntry[]>(KEYS.log, () => []));
}

export async function clearLog(): Promise<void> {
  await writeKey<LogEntry[]>(KEYS.log, []);
  await record('log.cleared');
}
