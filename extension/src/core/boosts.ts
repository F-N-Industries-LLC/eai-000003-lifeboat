/**
 * Boosts in the document (E4): one per site, edited only through these
 * functions, each of which stamps `updatedAt` and leaves a tombstone for what
 * it deletes, as the merge rules need (shared/schema/README.md).
 *
 * Also the single-Boost file a user can hand to someone else (requirement 6).
 */
import { clampTextSize, isSafeSelector, isTint } from './boost-css';
import { addTombstone, removeTombstones, touch } from './document';
import type { Boost, Id, LifeboatDocument } from './model';
import { siteOf } from './url';
import { isRecord, newId, toTime } from './util';

/** The fields of a Boost the editor changes. */
export type BoostPatch = Partial<Pick<Boost, 'enabled' | 'tint' | 'colorScheme' | 'font' | 'textSize' | 'hiddenElements' | 'css' | 'javascript' | 'javascriptEnabled'>>;

/** The site a Boost for this address or host name belongs to: lowercase, without `www.`. */
export function boostSite(addressOrHost: string | null | undefined): string | null {
  if (!addressOrHost) return null;
  const raw = addressOrHost.trim().toLowerCase();
  if (/^https?:\/\//.test(raw)) return siteOf(raw);
  if (/^[a-z][a-z0-9+.-]*:/.test(raw) && !/^[^/]+:\d+$/.test(raw)) return null; // chrome://, file:, about:
  const host = raw.replace(/\/.*$/, '').replace(/:\d+$/, '').replace(/^www\./, '');
  return /^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$/.test(host) ? host : null;
}

export function findBoost(doc: LifeboatDocument, site: string | null | undefined): Boost | undefined {
  return site ? doc.boosts.find((boost) => boost.site === site) : undefined;
}

function clean(patch: BoostPatch): BoostPatch {
  const out: BoostPatch = {};
  if (patch.enabled !== undefined) out.enabled = patch.enabled === true;
  if (patch.tint !== undefined) out.tint = isTint(patch.tint) ? patch.tint.toUpperCase() : null;
  if (patch.colorScheme !== undefined) out.colorScheme = patch.colorScheme === 'light' || patch.colorScheme === 'dark' ? patch.colorScheme : null;
  if (patch.font !== undefined) out.font = typeof patch.font === 'string' && patch.font.trim() ? patch.font.trim().slice(0, 80) : null;
  if (patch.textSize !== undefined) out.textSize = clampTextSize(patch.textSize);
  if (patch.hiddenElements !== undefined) out.hiddenElements = [...new Set((Array.isArray(patch.hiddenElements) ? patch.hiddenElements : []).filter(isSafeSelector).map((s) => s.trim()))];
  if (patch.css !== undefined) out.css = typeof patch.css === 'string' ? patch.css : '';
  if (patch.javascript !== undefined) out.javascript = typeof patch.javascript === 'string' ? patch.javascript : '';
  if (patch.javascriptEnabled !== undefined) out.javascriptEnabled = patch.javascriptEnabled === true;
  return out;
}

/** Creates the site's Boost if it has none, then applies the change. */
export function saveBoost(doc: LifeboatDocument, site: string, patch: BoostPatch, now: number): Boost {
  let boost = findBoost(doc, site);
  if (!boost) {
    boost = { id: newId(), site, enabled: true, tint: null, colorScheme: null, font: null, textSize: null, hiddenElements: [], css: '', javascript: '', javascriptEnabled: false };
    doc.boosts.push(boost);
  }
  Object.assign(boost, clean(patch));
  return touch(boost, now);
}

export function deleteBoost(doc: LifeboatDocument, id: Id, now: number): Boost | undefined {
  const boost = doc.boosts.find((b) => b.id === id);
  if (!boost) return undefined;
  doc.boosts = doc.boosts.filter((b) => b.id !== id);
  addTombstone(doc, id, now);
  return boost;
}

/** Puts Boosts back as they were, for Undo: a deleted Boost returns, a changed one gets its earlier fields. */
export function restoreBoosts(doc: LifeboatDocument, earlier: readonly Boost[], now: number): void {
  for (const boost of earlier) {
    doc.boosts = doc.boosts.filter((b) => b.id !== boost.id && b.site !== boost.site);
    doc.boosts.push(touch({ ...boost }, now));
  }
  removeTombstones(doc, earlier.map((boost) => boost.id));
}

/** Zap: hides one more element on the site, now and on every later visit. */
export function hideElement(doc: LifeboatDocument, site: string, selector: string, now: number): Boost | undefined {
  if (!isSafeSelector(selector)) return undefined;
  const existing = findBoost(doc, site);
  const hidden = [...(existing?.hiddenElements ?? [])];
  if (!hidden.includes(selector.trim())) hidden.push(selector.trim());
  return saveBoost(doc, site, { hiddenElements: hidden }, now);
}

/** Undoes a Zap. */
export function showElement(doc: LifeboatDocument, site: string, selector: string, now: number): Boost | undefined {
  const existing = findBoost(doc, site);
  if (!existing) return undefined;
  return saveBoost(doc, site, { hiddenElements: (existing.hiddenElements ?? []).filter((s) => s !== selector) }, now);
}

/** Whether a Boost changes anything at all; an empty one is not worth marking a tab for. */
export function boostHasEffect(boost: Boost): boolean {
  return Boolean(boost.tint || boost.colorScheme || boost.font || clampTextSize(boost.textSize) !== null || (boost.hiddenElements ?? []).length > 0 || boost.css?.trim() || (boost.javascriptEnabled && boost.javascript?.trim()));
}

// ───────────────────────────── the Boost file ─────────────────────────────

export const BOOST_FILE_FORMAT = 'lifeboat-boost';
export const BOOST_FILE_VERSION = 1;
export const BOOST_FILE_SUFFIX = '.lifeboat-boost.json';

export interface BoostFile {
  format: typeof BOOST_FILE_FORMAT;
  version: number;
  exportedAt: string;
  boost: Boost;
}

export function boostFileName(boost: Pick<Boost, 'site'>): string {
  return `${boost.site.replace(/[^a-z0-9.-]/gi, '-')}${BOOST_FILE_SUFFIX}`;
}

export function exportBoostFile(boost: Boost, now: number): string {
  const file: BoostFile = { format: BOOST_FILE_FORMAT, version: BOOST_FILE_VERSION, exportedAt: toTime(now), boost: { ...boost } };
  return `${JSON.stringify(file, null, 2)}\n`;
}

export type BoostFileOutcome = { ok: true; boost: Boost } | { ok: false; message: string };

/** Reads a Boost file. Anything that is not one is refused whole; nothing is half-read. */
export function readBoostFile(text: string): BoostFileOutcome {
  let parsed: unknown;
  try {
    parsed = JSON.parse(text);
  } catch {
    return { ok: false, message: 'This file is not a Lifeboat Boost: it is not valid JSON.' };
  }
  if (!isRecord(parsed) || parsed.format !== BOOST_FILE_FORMAT) return { ok: false, message: 'This file is not a Lifeboat Boost.' };
  if (typeof parsed.version !== 'number' || parsed.version > BOOST_FILE_VERSION) return { ok: false, message: 'This Boost was made by a newer Lifeboat. Update Lifeboat, then import it again.' };
  const raw = parsed.boost;
  if (!isRecord(raw)) return { ok: false, message: 'This Boost file has no Boost in it.' };
  const site = boostSite(typeof raw.site === 'string' ? raw.site : null);
  if (!site) return { ok: false, message: 'This Boost does not say which site it is for.' };
  const fields = clean(raw as BoostPatch);
  const boost: Boost = {
    id: newId(),
    site,
    enabled: raw.enabled !== false,
    tint: fields.tint ?? null,
    colorScheme: fields.colorScheme ?? null,
    font: fields.font ?? null,
    textSize: fields.textSize ?? null,
    hiddenElements: fields.hiddenElements ?? [],
    css: fields.css ?? '',
    javascript: fields.javascript ?? '',
    // Code from someone else never starts running by itself (E4 requirement 6).
    javascriptEnabled: false,
  };
  return { ok: true, boost };
}

export interface BoostImport {
  boost: Boost;
  /** The site already had a Boost, which this one replaced. */
  replaced: boolean;
  /** The file carried JavaScript, which arrived switched off. */
  javascriptOff: boolean;
}

export function importBoost(doc: LifeboatDocument, incoming: Boost, now: number): BoostImport {
  const existing = findBoost(doc, incoming.site);
  const { id: _id, site, ...fields } = incoming;
  const boost = saveBoost(doc, site, { ...(fields as BoostPatch), javascriptEnabled: false }, now);
  return { boost, replaced: Boolean(existing), javascriptOff: Boolean(incoming.javascript?.trim()) };
}
