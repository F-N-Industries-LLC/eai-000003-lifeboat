/**
 * The pairing protocol's wire format (shared/schema/pairing-protocol.md,
 * version 1): the envelope, and `data.chunk` for messages over 900 kB. Pure,
 * so the same code is tested without a browser and reused by the fake app in
 * the end-to-end tests.
 */
import { isLifeboatError } from './errors';
import { isRecord, newId } from './util';

export const PROTOCOL_VERSION = 1;
export const NATIVE_HOST = 'com.lifeboat.host';
/** Senders keep every message under this many bytes of UTF-8 JSON. */
export const MAX_MESSAGE_BYTES = 900_000;
/** Room left in a chunk for its own envelope around the slice. */
const CHUNK_OVERHEAD_BYTES = 400;

export interface Envelope {
  v: number;
  type: string;
  id?: string;
  replyTo?: string;
  payload?: unknown;
}

export function envelope(type: string, payload?: unknown, extra: { id?: string; replyTo?: string } = {}): Envelope {
  return { v: PROTOCOL_VERSION, type, ...(extra.id ? { id: extra.id } : {}), ...(extra.replyTo ? { replyTo: extra.replyTo } : {}), ...(payload !== undefined ? { payload } : {}) };
}

/** Reads what arrived as an envelope, or null when it is not one. */
export function readEnvelope(raw: unknown): Envelope | null {
  if (!isRecord(raw) || typeof raw.type !== 'string') return null;
  const v = typeof raw.v === 'number' ? raw.v : PROTOCOL_VERSION;
  return { v, type: raw.type, ...(typeof raw.id === 'string' ? { id: raw.id } : {}), ...(typeof raw.replyTo === 'string' ? { replyTo: raw.replyTo } : {}), ...('payload' in raw ? { payload: raw.payload } : {}) };
}

const encoder = new TextEncoder();

export function byteLength(text: string): number {
  return encoder.encode(text).length;
}

/** How many bytes one UTF-16 unit of a string adds to its JSON text, in UTF-8. */
function jsonCost(text: string, index: number): { bytes: number; units: number } {
  const code = text.charCodeAt(index);
  if (code === 0x22 || code === 0x5c) return { bytes: 2, units: 1 }; // \" and \\
  if (code < 0x20) return { bytes: 6, units: 1 }; // \u00XX at worst
  if (code < 0x80) return { bytes: 1, units: 1 };
  if (code < 0x800) return { bytes: 2, units: 1 };
  if (code >= 0xd800 && code <= 0xdbff) {
    const next = text.charCodeAt(index + 1);
    if (next >= 0xdc00 && next <= 0xdfff) return { bytes: 4, units: 2 }; // A pair is one character: never split it.
    return { bytes: 6, units: 1 }; // A lone surrogate is written as \uXXXX.
  }
  if (code >= 0xdc00 && code <= 0xdfff) return { bytes: 6, units: 1 };
  return { bytes: 3, units: 1 };
}

/**
 * Splits a message whose JSON is over the limit into `data.chunk` messages,
 * each under it. A message that fits is returned as it is.
 */
export function splitMessage(message: Envelope, limit = MAX_MESSAGE_BYTES): Envelope[] {
  const text = JSON.stringify(message);
  if (byteLength(text) <= limit) return [message];
  const budget = limit - CHUNK_OVERHEAD_BYTES;
  const slices: string[] = [];
  let start = 0;
  let used = 0;
  let index = 0;
  while (index < text.length) {
    const { bytes, units } = jsonCost(text, index);
    if (used + bytes > budget && index > start) {
      slices.push(text.slice(start, index));
      start = index;
      used = 0;
    }
    used += bytes;
    index += units;
  }
  slices.push(text.slice(start));
  const transfer = newId();
  return slices.map((data, i) => envelope('data.chunk', { transfer, index: i, count: slices.length, data }));
}

/** Chunks received so far, by transfer. */
export type PendingChunks = Map<string, { count: number; parts: (string | undefined)[]; received: number }>;

/**
 * Takes one `data.chunk`. Returns the original message once its last slice
 * has arrived, in whatever order they came, and null until then.
 */
export function acceptChunk(pending: PendingChunks, payload: unknown): Envelope | null {
  if (!isRecord(payload)) return null;
  const { transfer, index, count, data } = payload;
  if (typeof transfer !== 'string' || typeof data !== 'string' || !Number.isInteger(index) || !Number.isInteger(count)) return null;
  const total = count as number;
  const at = index as number;
  if (total < 1 || total > 10_000 || at < 0 || at >= total) return null;
  let entry = pending.get(transfer);
  if (!entry || entry.count !== total) {
    entry = { count: total, parts: new Array<string | undefined>(total).fill(undefined), received: 0 };
    pending.set(transfer, entry);
  }
  if (entry.parts[at] === undefined) entry.received++;
  entry.parts[at] = data;
  if (entry.received < total) return null;
  pending.delete(transfer);
  try {
    return readEnvelope(JSON.parse(entry.parts.join('')));
  } catch {
    return null;
  }
}

/** A short fingerprint of a string, to tell "the same as last time" without keeping the text. */
export function fingerprint(text: string): string {
  let a = 0x811c9dc5;
  let b = 0x01000193;
  for (let i = 0; i < text.length; i++) {
    const code = text.charCodeAt(i);
    a = Math.imul(a ^ code, 0x01000193);
    b = Math.imul(b + code, 0x85ebca6b) ^ (b >>> 13);
  }
  return `${text.length.toString(36)}-${(a >>> 0).toString(36)}-${(b >>> 0).toString(36)}`;
}

// ───────────────────────────── refusals ─────────────────────────────

/** The error strings a receiver may rely on ("Loose ends, decided"). */
export type ProtocolError = 'unsupported' | 'unknown' | 'version' | 'notFound' | 'denied' | 'failed';

export interface Refusal {
  ok: false;
  error: ProtocolError;
  /** Human-readable, and only ever beside `failed`. */
  detail?: string;
}

/** The tab, window, Space, item or Boost named does not exist. */
const NOT_FOUND = new Set(['noTab', 'noWindow', 'noSpace', 'noItem', 'noBoost']);
/** The browser or the user refused: no access to the site, or the page said no. */
const DENIED = new Set(['needsAccess', 'noAccess', 'pipRefused']);
/** What the browser itself says when the tab, window or group named is gone. */
const BROWSER_NOT_FOUND = /^No (tab|window|group) with id\b/i;

/** Why a command was not carried out, in the protocol's words. */
export function refusal(error: unknown): Refusal {
  if (isLifeboatError(error)) {
    if (error.code === 'unsupported') return { ok: false, error: 'unsupported' };
    if (NOT_FOUND.has(error.code)) return { ok: false, error: 'notFound' };
    if (DENIED.has(error.code)) return { ok: false, error: 'denied' };
    return { ok: false, error: 'failed', detail: error.message };
  }
  if (error instanceof Error && BROWSER_NOT_FOUND.test(error.message)) return { ok: false, error: 'notFound' };
  return { ok: false, error: 'failed' };
}

