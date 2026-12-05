/**
 * The diagnostics log (build document X9.8): a short, local record of what
 * Lifeboat did and what went wrong, for the user to read or clear in settings.
 * It never leaves the device and is never part of a backup file.
 *
 * It cannot hold an address or a title, by construction: an entry is made of
 * an event name from the closed list below, a module id, an error code of
 * letters and digits only, and a number. There is no free text field. The
 * tests feed it addresses and titles through every argument to prove it.
 */
import type { Time } from './model';
import { MODULE_IDS } from './model';
import { toTime } from './util';

/** Everything that can be written down. Adding an event means adding it here. */
export const LOG_EVENTS = {
  'worker.installed': 'Lifeboat was installed',
  'worker.updated': 'Lifeboat was updated',
  'worker.started': 'The browser started',
  'error.caught': 'Something went wrong and was contained',
  'message.refused': 'A page’s script asked for something only Lifeboat’s own pages may ask for',
  'archive.auto': 'Idle tabs were archived',
  'archive.cleared': 'The archive was cleared',
  'handoff.closed': 'A leftover hand-off tab was archived and closed',
  'import.arc': 'An Arc import was applied',
  'import.bookmarks': 'A bookmarks file was imported',
  'import.searchSpaces': 'A search-spaces file was imported',
  'import.backup': 'A backup file was imported',
  'import.refused': 'A file was refused and nothing was changed',
  'backup.exported': 'A backup file was exported',
  'module.on': 'A feature was switched on',
  'module.off': 'A feature was switched off',
  'pairing.connected': 'The Lifeboat app connected',
  'pairing.disconnected': 'The Lifeboat app disconnected',
  'log.cleared': 'The log was cleared',
  'storage.restricted': 'The browser keeps Lifeboat’s stored data out of reach of web pages’ scripts',
  'storage.unrestricted': 'The browser would not keep Lifeboat’s stored data from web pages’ scripts; the pairing token and approved JavaScript are kept apart anyway',
} as const;

export type LogEvent = keyof typeof LOG_EVENTS;
export type LogKind = 'info' | 'error';

export interface LogEntry {
  at: Time;
  kind: LogKind;
  event: LogEvent;
  /** A feature id, when the event belongs to one. */
  module?: string;
  /** An error code or a short machine name: letters and digits only. */
  code?: string;
  /** How many things the event was about. */
  count?: number;
}

export interface LogFields {
  module?: unknown;
  code?: unknown;
  count?: unknown;
}

/** The log keeps this many entries; the oldest fall off. */
export const LOG_LIMIT = 200;

const CODE = /^[A-Za-z][A-Za-z0-9]{0,31}$/;

/** A code is letters and digits only, so it cannot be an address, a host name or a sentence. */
export function safeCode(value: unknown): string | undefined {
  return typeof value === 'string' && CODE.test(value) ? value : undefined;
}

/** What an error may leave in the log: its Lifeboat code, or failing that the kind of error it is. */
export function errorCode(error: unknown): string {
  const code = safeCode((error as { code?: unknown } | null)?.code);
  if (code) return code;
  return safeCode((error as { name?: unknown } | null)?.name) ?? 'unknown';
}

/** Builds an entry, keeping only what is allowed in one. Returns null for an event that is not on the list. */
export function logEntry(now: number, kind: LogKind, event: string, fields: LogFields = {}): LogEntry | null {
  if (!Object.prototype.hasOwnProperty.call(LOG_EVENTS, event)) return null;
  const entry: LogEntry = { at: toTime(now), kind: kind === 'error' ? 'error' : 'info', event: event as LogEvent };
  if (typeof fields.module === 'string' && (MODULE_IDS as readonly string[]).includes(fields.module)) entry.module = fields.module;
  const code = safeCode(fields.code);
  if (code) entry.code = code;
  if (typeof fields.count === 'number' && Number.isFinite(fields.count)) entry.count = Math.max(0, Math.min(1_000_000, Math.round(fields.count)));
  return entry;
}

/** Adds an entry, dropping the oldest beyond the limit. */
export function appendLog(entries: readonly LogEntry[], entry: LogEntry, limit = LOG_LIMIT): LogEntry[] {
  const next = [...entries, entry];
  return next.length > limit ? next.slice(next.length - limit) : next;
}

/** Reads back what storage holds, discarding anything that is not a well-formed entry. */
export function cleanLog(value: unknown): LogEntry[] {
  if (!Array.isArray(value)) return [];
  const out: LogEntry[] = [];
  for (const raw of value as Partial<LogEntry>[]) {
    if (!raw || typeof raw.at !== 'string' || !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/.test(raw.at)) continue;
    const entry = logEntry(Date.parse(raw.at), raw.kind === 'error' ? 'error' : 'info', String(raw.event), raw);
    if (entry) out.push(entry);
  }
  return out;
}

/** One line of the log as settings shows it, without the time. */
export function describeLogEntry(entry: LogEntry): string {
  const parts: string[] = [LOG_EVENTS[entry.event]];
  if (entry.count !== undefined) parts.push(`(${entry.count})`);
  const detail = [entry.module, entry.code].filter(Boolean).join(', ');
  return detail ? `${parts.join(' ')}: ${detail}` : parts.join(' ');
}

/** The whole log as plain text, newest last, for copying into a bug report. */
export function logAsText(entries: readonly LogEntry[]): string {
  return entries.map((entry) => `${entry.at}  ${entry.kind === 'error' ? 'ERROR' : 'info '}  ${entry.event}${entry.module ? `  module=${entry.module}` : ''}${entry.code ? `  code=${entry.code}` : ''}${entry.count !== undefined ? `  count=${entry.count}` : ''}`).join('\n');
}
