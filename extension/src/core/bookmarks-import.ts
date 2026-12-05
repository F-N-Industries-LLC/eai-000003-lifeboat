/**
 * Bookmarks file import (build document X2): the "Netscape bookmark file"
 * every browser exports, into one Space the user chose, as folders and pinned
 * tabs in file order. The rules are shared/fixtures/bookmarks-html/README.md,
 * and every sample there is run against this file by the test suite.
 *
 * The reader is a single left-to-right scan with no HTML parser, so that the
 * Mac app, this extension and the Windows app read every file the same way.
 * It never recurses: a file 300 folders deep costs no stack.
 *
 *   parseBookmarksHtml(bytes)            → the file's tree, or a refusal naming the part
 *   bookmarksResult(parsed)              → what an import into an empty Space would give
 *   bookmarksPlan(parsed, space)         → the plan for `applyImportPlan`, into that Space
 *   previewBookmarksInto(doc, parsed, …) → what it would add to that Space as it is now
 */
import type { ApplyOptions, ImportPlan, PlanNode, PlanRow } from './import-plan';
import { applyImportPlan, byteLength, IMPORT_MAX_BYTES, pluralize, webAddress, zoneRows } from './import-plan';
import type { Id, LifeboatDocument } from './model';
import { clone } from './util';

export type BookmarksFailedPart = 'size' | 'format';

export const BOOKMARKS_PART_MESSAGES: Record<BookmarksFailedPart, string> = {
  size: 'This file is larger than 64 MB, far larger than any bookmarks file, so it was not read. Nothing was imported.',
  format: 'This is not a bookmarks file. In your browser’s bookmark manager, choose Export bookmarks, and pick the HTML file it saves. Nothing was imported.',
};

export interface BookmarksSkipped {
  /** Links whose address was already taken, in the file or in the Space. */
  duplicates: number;
  /** Links whose address is missing or is not http or https. */
  nonWeb: number;
}

export interface BookmarksCounts {
  folders: number;
  pinnedTabs: number;
}

/** A row as the expected files give it: no Space (the user chooses it) and no id (the file has none). */
export type BookmarkRow = Omit<PlanRow, 'space' | 'arcId'>;

export interface BookmarksParsed {
  nodes: PlanNode[];
  /** Links that were not web addresses. */
  nonWeb: number;
}

export type BookmarksParseOutcome = { ok: true; parsed: BookmarksParsed } | { ok: false; part: BookmarksFailedPart; message: string };

export interface BookmarksResult {
  counts: BookmarksCounts;
  skipped: BookmarksSkipped;
  items: BookmarkRow[];
}

// ───────────────────────────── text ─────────────────────────────

/** White space in this format: space, tab, CR, LF, form feed and the no-break space. */
const SPACE_CHARS = new Set([' ', '\t', '\r', '\n', '\f', ' ']);
const isSpace = (c: string | undefined): boolean => c !== undefined && SPACE_CHARS.has(c);

function trimSpace(text: string): string {
  let start = 0;
  let end = text.length;
  while (start < end && isSpace(text[start])) start++;
  while (end > start && isSpace(text[end - 1])) end--;
  return text.slice(start, end);
}

const NAMED: [string, string][] = [
  ['amp', '&'],
  ['lt', '<'],
  ['gt', '>'],
  ['quot', '"'],
  ['apos', "'"],
  ['nbsp', ' '],
];

/** The six named entities in any case and numbered ones, in one pass from left to right; anything else stays as written. */
export function decodeEntities(text: string): string {
  let out = '';
  let i = 0;
  for (;;) {
    const j = text.indexOf('&', i);
    if (j < 0) return out + text.slice(i);
    out += text.slice(i, j);
    let char: string | null = null;
    let end = j;
    for (const [name, value] of NAMED) {
      if (text.slice(j + 1, j + 2 + name.length).toLowerCase() === `${name};`) {
        char = value;
        end = j + 2 + name.length;
        break;
      }
    }
    if (char === null && text[j + 1] === '#') {
      let k = j + 2;
      let hex = false;
      if (text[k] === 'x' || text[k] === 'X') {
        hex = true;
        k++;
      }
      const start = k;
      const allowed = hex ? /[0-9a-fA-F]/ : /[0-9]/;
      while (k < text.length && allowed.test(text[k] as string)) k++;
      if (k > start && text[k] === ';') {
        const digits = text.slice(start, k);
        // Long digit runs are far past the last character: never a usable number.
        const code = digits.length > 8 ? Infinity : parseInt(digits, hex ? 16 : 10);
        if (code > 0 && code <= 0x10ffff && !(code >= 0xd800 && code <= 0xdfff)) {
          char = String.fromCodePoint(code);
          end = k + 1;
        }
      }
    }
    if (char === null) {
      out += '&';
      i = j + 1;
    } else {
      out += char;
      i = end;
    }
  }
}

/** Markup out, entities decoded, runs of white space made one space, ends trimmed. */
export function cleanText(raw: string): string {
  let stripped = '';
  let i = 0;
  for (;;) {
    const j = raw.indexOf('<', i);
    if (j < 0) {
      stripped += raw.slice(i);
      break;
    }
    stripped += raw.slice(i, j);
    const k = raw.indexOf('>', j);
    if (k < 0) break;
    i = k + 1;
  }
  const words: string[] = [];
  let word = '';
  for (const ch of decodeEntities(stripped)) {
    if (SPACE_CHARS.has(ch)) {
      if (word) words.push(word);
      word = '';
    } else word += ch;
  }
  if (word) words.push(word);
  return words.join(' ');
}

/** The `name=value` pairs of a start tag: names lower-cased, the first of a name counts, values entity-decoded. */
export function tagAttributes(body: string): Record<string, string> {
  const out: Record<string, string> = {};
  const n = body.length;
  let i = 0;
  while (i < n) {
    const before = i;
    while (i < n && (isSpace(body[i]) || body[i] === '/')) i++;
    const start = i;
    while (i < n && !isSpace(body[i]) && body[i] !== '=' && body[i] !== '/') i++;
    const name = body.slice(start, i).toLowerCase();
    while (i < n && isSpace(body[i])) i++;
    let value: string | null = null;
    if (i < n && body[i] === '=') {
      i++;
      while (i < n && isSpace(body[i])) i++;
      if (i < n && (body[i] === '"' || body[i] === "'")) {
        const quote = body[i] as string;
        let close = body.indexOf(quote, i + 1);
        if (close < 0) close = n;
        value = body.slice(i + 1, close);
        i = close + 1;
      } else {
        const valueStart = i;
        while (i < n && !isSpace(body[i])) i++;
        value = body.slice(valueStart, i);
      }
    }
    if (name && !Object.prototype.hasOwnProperty.call(out, name)) out[name] = value === null ? '' : decodeEntities(value);
    if (i === before) i++; // A stray character: step over it.
  }
  return out;
}

// ───────────────────────────── reading ─────────────────────────────

type Token = { type: 'open' } | { type: 'close' } | { type: 'folder' | 'link'; title: string; attrs: Record<string, string> };

/** The tags that matter, in file order (README, "The tags that matter"). */
function* tokens(text: string): Generator<Token> {
  const low = text.toLowerCase();
  const n = text.length;
  const isTag = (at: number, name: string): boolean => {
    if (!low.startsWith(name, at)) return false;
    const after = at + name.length;
    return after >= n || isSpace(low[after]) || low[after] === '>' || low[after] === '/';
  };
  /** The first tag named `name` at or after `from`, before `limit`; -1 if none. */
  const findTag = (name: string, from: number, limit: number): number => {
    let at = low.indexOf(name, from);
    while (at >= 0 && at < limit && !isTag(at, name)) at = low.indexOf(name, at + 1);
    return at >= 0 && at < limit ? at : -1;
  };
  let i = 0;
  for (;;) {
    i = low.indexOf('<', i);
    if (i < 0) return;
    if (low.startsWith('<!--', i)) {
      const end = low.indexOf('-->', i + 4);
      // A comment that never ends is ordinary text.
      i = end >= 0 ? end + 3 : i + 4;
      continue;
    }
    if (isTag(i, '</dl')) yield { type: 'close' };
    else if (isTag(i, '<dl')) yield { type: 'open' };
    else if (isTag(i, '<h3') || isTag(i, '<a')) {
      const name = isTag(i, '<h3') ? 'h3' : 'a';
      const gt = low.indexOf('>', i);
      if (gt < 0) return; // The start tag itself was cut off: nothing more to read.
      const attrs = tagAttributes(text.slice(i + 1 + name.length, gt));
      const closing = findTag(`</${name}`, gt + 1, n);
      let stop = closing >= 0 ? closing : n;
      // An element left open ends where the next entry begins.
      for (const other of ['<dt', '<dl', '</dl', '<h3', '<a']) {
        const at = findTag(other, gt + 1, stop);
        if (at >= 0 && at < stop) stop = at;
      }
      yield { type: name === 'h3' ? 'folder' : 'link', title: cleanText(text.slice(gt + 1, stop)), attrs };
      i = stop;
      if (stop === closing) {
        const after = low.indexOf('>', closing);
        i = after < 0 ? n : after + 1;
      }
      continue;
    }
    i++;
  }
}

function decode(bytes: Uint8Array): string {
  let body = bytes;
  if (body[0] === 0xef && body[1] === 0xbb && body[2] === 0xbf) body = body.subarray(3);
  try {
    return new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(body);
  } catch {
    // An old export: every byte is the character with the same number.
    let text = '';
    for (let i = 0; i < body.length; i += 8192) text += String.fromCharCode(...body.subarray(i, i + 8192));
    return text;
  }
}

function toBytes(input: Uint8Array | ArrayBuffer | string): Uint8Array {
  if (typeof input === 'string') return new TextEncoder().encode(input);
  return input instanceof Uint8Array ? input : new Uint8Array(input);
}

function looksLikeBookmarks(text: string): boolean {
  const low = text.toLowerCase();
  if (low.includes('netscape-bookmark-file-1')) return true;
  let at = low.indexOf('<dl');
  while (at >= 0) {
    const after = low[at + 3];
    if (after === undefined || isSpace(after) || after === '>' || after === '/') return true;
    at = low.indexOf('<dl', at + 1);
  }
  return false;
}

/** Reads a bookmarks file into its tree of folders and links. */
export function parseBookmarksHtml(input: Uint8Array | ArrayBuffer | string): BookmarksParseOutcome {
  if (byteLength(input) > IMPORT_MAX_BYTES) return { ok: false, part: 'size', message: BOOKMARKS_PART_MESSAGES.size };
  const text = decode(toBytes(input));
  if (!looksLikeBookmarks(text)) return { ok: false, part: 'format', message: BOOKMARKS_PART_MESSAGES.format };

  const root: PlanNode[] = [];
  const lists: PlanNode[][] = []; // The open lists, innermost last.
  let pending: { title: string; toolbar: boolean } | null = null;
  let nonWeb = 0;
  const here = (): PlanNode[] => lists[lists.length - 1] ?? root;
  const settle = (): void => {
    // A heading that never got a list is an empty folder; the toolbar's makes nothing.
    if (pending && !pending.toolbar) here().push({ kind: 'folder', title: pending.title, customTitle: null, url: null, children: [] });
    pending = null;
  };

  for (const token of tokens(text)) {
    if (token.type === 'folder') {
      settle();
      pending = { title: token.title || 'Untitled Folder', toolbar: trimSpace(token.attrs.personal_toolbar_folder ?? '').toLowerCase() === 'true' };
    } else if (token.type === 'open') {
      if (pending === null || pending.toolbar) {
        lists.push(here()); // No heading, or the toolbar folder: the list has nothing of its own.
      } else {
        const folder: PlanNode = { kind: 'folder', title: pending.title, customTitle: null, url: null, children: [] };
        here().push(folder);
        lists.push(folder.children);
      }
      pending = null;
    } else if (token.type === 'close') {
      settle();
      lists.pop();
    } else {
      settle();
      const url = webAddress(trimSpace(token.attrs.href ?? ''));
      if (url === null) {
        nonWeb++;
        continue;
      }
      here().push({ kind: 'pin', title: token.title || url, customTitle: null, url, children: [] });
    }
  }
  settle();
  return { ok: true, parsed: { nodes: root, nonWeb } };
}

const withoutSpace = ({ space: _space, arcId: _arcId, ...row }: PlanRow): BookmarkRow => row;

/** What importing the file into an empty Space gives: the preview's counts and rows. */
export function bookmarksResult(parsed: BookmarksParsed): BookmarksResult {
  const zone = zoneRows(null, parsed.nodes, new Set());
  const items = zone.rows.map(withoutSpace);
  return {
    counts: { folders: items.filter((row) => row.kind === 'folder').length, pinnedTabs: items.filter((row) => row.kind === 'pin').length },
    skipped: { duplicates: zone.duplicates, nonWeb: parsed.nonWeb },
    items,
  };
}

/** The plan that puts the file into the Space `spaceId` (named `spaceName`). */
export function bookmarksPlan(parsed: BookmarksParsed, space: { id: Id; name: string; color: string; icon?: string | null }): { plan: ImportPlan; duplicates: number } {
  const zone = zoneRows(space.name, parsed.nodes, new Set());
  return {
    plan: { spaces: [{ name: space.name, color: space.color, icon: space.icon ?? null, targetId: space.id }], items: zone.rows, parentIndex: zone.parents },
    duplicates: zone.duplicates,
  };
}

export interface BookmarksPreview {
  /** What the import adds to the Space as it is now. */
  added: BookmarksCounts;
  addedRows: BookmarkRow[];
  skipped: BookmarksSkipped;
}

/** What importing into the Space would add, worked out on a copy of the document: nothing is changed. */
export function previewBookmarksInto(doc: LifeboatDocument, parsed: BookmarksParsed, spaceId: Id, options: ApplyOptions): BookmarksPreview | null {
  const copy = clone(doc);
  return applyBookmarks(copy, parsed, spaceId, options);
}

/** Puts the file into the Space. Returns null when the Space no longer exists. */
export function applyBookmarks(doc: LifeboatDocument, parsed: BookmarksParsed, spaceId: Id, options: ApplyOptions): BookmarksPreview | null {
  const space = doc.spaces.find((candidate) => candidate.id === spaceId);
  if (!space) return null;
  const { plan, duplicates } = bookmarksPlan(parsed, space);
  const outcome = applyImportPlan(doc, plan, options);
  return {
    added: { folders: outcome.added.folders, pinnedTabs: outcome.added.pinnedTabs },
    addedRows: outcome.addedRows.map(withoutSpace),
    skipped: { duplicates: duplicates + outcome.alreadyThere, nonWeb: parsed.nonWeb },
  };
}

/** "12 pinned tabs, 3 folders". */
export function bookmarksPreviewText(counts: BookmarksCounts): string {
  const parts = [pluralize(counts.pinnedTabs, 'pinned tab', 'pinned tabs')];
  if (counts.folders > 0) parts.push(pluralize(counts.folders, 'folder', 'folders'));
  return parts.join(', ');
}

/** The lines of the summary naming what was not imported. */
export function bookmarksSkippedLines(skipped: BookmarksSkipped): string[] {
  const lines: string[] = [];
  if (skipped.duplicates > 0) lines.push(pluralize(skipped.duplicates, 'link already pinned in this Space or repeated in the file', 'links already pinned in this Space or repeated in the file'));
  if (skipped.nonWeb > 0) lines.push(pluralize(skipped.nonWeb, 'link that is not a web address (bookmarklets, files, browser pages)', 'links that are not web addresses (bookmarklets, files, browser pages)'));
  return lines;
}
