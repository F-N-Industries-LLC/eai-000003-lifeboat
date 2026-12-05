/**
 * Import of the Search browser's `search-spaces` JSON export (build document
 * X2), by the rules in shared/fixtures/search-spaces/README.md; every sample
 * there is run against this file by the test suite.
 *
 * It is an Arc import in miniature: the pins every Space shows become
 * favorites, each Space's squares, folders and rows become its pinned zone,
 * open tabs are counted and left out. The file has no stable ids, so a second
 * import matches by name and address.
 *
 *   parseSearchSpaces(bytes)       → what the file holds, or a refusal naming the part
 *   searchSpacesResult(parsed, …)  → the preview: counts, skipped, Spaces, items
 *   applySearchSpaces(doc, result) → the document change
 */
import type { ApplyOptions, FavoriteSource, PlanCounts, PlanNode, PlanRow, SourceSpace } from './import-plan';
import { applyImportPlan, byteLength, fallbackColor, IMPORT_MAX_BYTES, orderFavorites, planRows, pluralize, uniqueNames, webAddress } from './import-plan';
import type { LifeboatDocument } from './model';
import { isRecord } from './util';

export type SearchSpacesFailedPart = 'size' | 'json' | 'format' | 'version' | 'spaces';

export const SEARCH_SPACES_PART_MESSAGES: Record<SearchSpacesFailedPart, string> = {
  size: 'This file is larger than 64 MB, far larger than any Spaces export, so it was not read. Nothing was imported.',
  json: 'This file could not be read: it is not complete JSON. It may have been cut off while copying. Nothing was imported.',
  format: 'This is not a Search Spaces export. In Search, choose File › Export Spaces… and pick the file it saves. Nothing was imported.',
  version: 'This Spaces export was made by a newer version of Search than Lifeboat can read. Nothing was imported.',
  spaces: 'This Spaces export holds no Spaces, so there is nothing to bring over. Nothing was imported.',
};

export interface SearchSpacesSkipped {
  openTabs: number;
  duplicates: number;
  other: number;
}

export interface SearchSpaceInfo {
  name: string;
  color: string;
  icon: string | null;
  /** The profile the Space was in, for the preview. */
  searchProfile: string;
}

export type SearchRow = Omit<PlanRow, 'arcId'>;

export interface SearchSpacesResult {
  counts: PlanCounts;
  skipped: SearchSpacesSkipped;
  spaces: SearchSpaceInfo[];
  items: SearchRow[];
  parentIndex: (number | null)[];
}

interface ParsedSpace {
  info: SearchSpaceInfo;
  /** Which profile, by position: two profiles may share a name. */
  profileKey: string;
  nodes: PlanNode[];
}

export interface SearchSpacesParsed {
  spaces: ParsedSpace[];
  favorites: FavoriteSource[];
  skipped: SearchSpacesSkipped;
}

export type SearchSpacesParseOutcome = { ok: true; parsed: SearchSpacesParsed } | { ok: false; part: SearchSpacesFailedPart; message: string };

/** Search's palette, indexes 1 to 5, as the README's table gives it (not calculated: 0.90 × 255 is a rounding trap). */
const PALETTE: Record<number, string> = { 1: '#4285F5', 2: '#33A873', 3: '#F59E33', 4: '#E65466', 5: '#9E66E6' };
const HEX = /^#[0-9A-Fa-f]{6}$/;

function refuse(part: SearchSpacesFailedPart): SearchSpacesParseOutcome {
  return { ok: false, part, message: SEARCH_SPACES_PART_MESSAGES[part] };
}

/** `value` trimmed of space, tab, CR and LF, or '' when it is not a string. */
function textOf(value: unknown): string {
  return typeof value === 'string' ? value.replace(/^[ \t\r\n]+|[ \t\r\n]+$/g, '') : '';
}

function objects(value: unknown): Record<string, unknown>[] {
  return Array.isArray(value) ? value.filter(isRecord) : [];
}

function colourOf(space: Record<string, unknown>, position: number): string {
  const gradient = space.gradient;
  if (isRecord(gradient) && Array.isArray(gradient.colours)) {
    const readable = gradient.colours.filter((c): c is string => typeof c === 'string' && HEX.test(c));
    if (readable.length >= 2) return (readable[0] as string).toUpperCase();
  }
  const index = space.colour;
  if (typeof index === 'number' && Number.isInteger(index) && PALETTE[index]) return PALETTE[index] as string;
  return fallbackColor(position);
}

/** A pin or favorite, or null (counted under `other`) when it is not a web address. */
function linkOf(entry: Record<string, unknown>, skipped: SearchSpacesSkipped): { title: string; url: string } | null {
  const url = webAddress(textOf(entry.url));
  if (url === null) {
    skipped.other++;
    return null;
  }
  return { title: textOf(entry.title) || url, url };
}

/** A Space's pinned zone as a tree: the squares, then at each level the folders (each with its contents) and then the rows. */
function pinnedZone(space: Record<string, unknown>, skipped: SearchSpacesSkipped): PlanNode[] {
  const folders = new Map<string, Record<string, unknown>>();
  const live = new Set<string>();
  for (const folder of objects(space.folders)) {
    const id = folder.id;
    if (typeof id !== 'string' || id === '' || folders.has(id) || live.has(id)) continue;
    if (textOf(folder.feed)) {
      live.add(id);
      skipped.other++;
      continue;
    }
    folders.set(id, folder);
  }
  /** The folder a folder is in; null at the top, which is also where a folder on a loop of parents sits. */
  const parentOf = (id: string): string | null => {
    const parent = folders.get(id)?.parent;
    if (typeof parent !== 'string' || !folders.has(parent)) return null;
    let current: string | null = parent;
    for (let steps = 0; current !== null && steps <= folders.size; steps++) {
      if (current === id) return null;
      const next: unknown = folders.get(current)?.parent;
      current = typeof next === 'string' && folders.has(next) ? next : null;
    }
    return parent;
  };

  const nodeOf = new Map<string, PlanNode>();
  for (const [id, folder] of folders) nodeOf.set(id, { kind: 'folder', title: textOf(folder.name) || 'Untitled Folder', customTitle: null, url: null, children: [] });
  const top: PlanNode[] = [];
  const squares: PlanNode[] = [];
  const rowsIn = new Map<string | null, PlanNode[]>();
  for (const pin of objects(space.pins)) {
    const link = linkOf(pin, skipped);
    if (!link) continue;
    const node: PlanNode = { kind: 'pin', title: link.title, customTitle: null, url: link.url, children: [] };
    if (pin.listed === true) {
      const where = typeof pin.folder === 'string' && folders.has(pin.folder) ? pin.folder : null;
      const list = rowsIn.get(where) ?? [];
      list.push(node);
      rowsIn.set(where, list);
    } else squares.push(node);
  }
  // Folders first, in the order of the list, then the rows: how Search draws each level.
  for (const id of folders.keys()) {
    const parent = parentOf(id);
    (parent === null ? top : (nodeOf.get(parent) as PlanNode).children).push(nodeOf.get(id) as PlanNode);
  }
  for (const [id, node] of nodeOf) node.children.push(...(rowsIn.get(id) ?? []));
  return [...squares, ...top, ...(rowsIn.get(null) ?? [])];
}

/** Reads a search-spaces file. */
export function parseSearchSpaces(input: Uint8Array | ArrayBuffer | string): SearchSpacesParseOutcome {
  if (byteLength(input) > IMPORT_MAX_BYTES) return refuse('size');
  let text: string;
  if (typeof input === 'string') text = input;
  else {
    try {
      text = new TextDecoder('utf-8', { fatal: true, ignoreBOM: false }).decode(input);
    } catch {
      return refuse('json');
    }
  }
  if (text.charCodeAt(0) === 0xfeff) text = text.slice(1);
  let root: unknown;
  try {
    root = JSON.parse(text);
  } catch {
    return refuse('json');
  }
  if (!isRecord(root) || root.format !== 'search-spaces') return refuse('format');
  if (typeof root.version === 'number' && root.version > 1) return refuse('version');
  if (!Array.isArray(root.profiles)) return refuse('format');
  const profiles = objects(root.profiles);

  const skipped: SearchSpacesSkipped = { openTabs: 0, duplicates: 0, other: 0 };
  const found: { profile: number; space: Record<string, unknown> }[] = [];
  const profileNames = profiles.map((profile, n) => textOf(profile.name) || `Profile ${n + 1}`);
  profiles.forEach((profile, n) => {
    for (const space of objects(profile.spaces)) found.push({ profile: n, space });
  });
  if (found.length === 0) return refuse('spaces');

  const rawFavorites: FavoriteSource[] = [];
  profiles.forEach((profile, n) => {
    for (const entry of objects(profile.everySpace)) {
      const link = linkOf(entry, skipped);
      if (link) rawFavorites.push({ ...link, customTitle: null, profile: `#${n}` });
    }
  });

  const nameOf = uniqueNames();
  const spaces: ParsedSpace[] = found.map(({ profile, space }, position) => {
    const icon = textOf(space.icon);
    const info: SearchSpaceInfo = {
      name: nameOf(textOf(space.name) || `Space ${position + 1}`),
      color: colourOf(space, position),
      icon: icon ? `symbol:${icon}` : null,
      searchProfile: profileNames[profile] as string,
    };
    const nodes = pinnedZone(space, skipped);
    skipped.openTabs += objects(space.tabs).length;
    return { info, profileKey: `#${profile}`, nodes };
  });

  const ordered = orderFavorites(rawFavorites, null);
  skipped.duplicates += ordered.duplicates;
  return { ok: true, parsed: { spaces, favorites: ordered.favorites, skipped } };
}

/** The import as the preview shows it, with the Spaces whose names are in `ticked` (null: all). */
export function searchSpacesResult(parsed: SearchSpacesParsed, ticked: ReadonlySet<string> | null = null): SearchSpacesResult {
  const sources: SourceSpace[] = parsed.spaces.map((space) => ({ info: { name: space.info.name, color: space.info.color, icon: space.info.icon }, profile: space.profileKey, nodes: space.nodes }));
  const { plan, duplicates } = planRows(sources, parsed.favorites, ticked);
  const chosen = parsed.spaces.filter((space) => ticked === null || ticked.has(space.info.name)).map((space) => space.info);
  const items = plan.items.map(({ arcId: _arcId, ...row }) => row);
  return {
    counts: {
      spaces: chosen.length,
      folders: items.filter((row) => row.kind === 'folder').length,
      pinnedTabs: items.filter((row) => row.kind === 'pin').length,
      favorites: items.filter((row) => row.kind === 'favorite').length,
    },
    skipped: { ...parsed.skipped, duplicates: parsed.skipped.duplicates + duplicates },
    spaces: chosen,
    items,
    parentIndex: plan.parentIndex,
  };
}

/** Writes the import. Matching is by name and address: a second import of the same file adds nothing. */
export function applySearchSpaces(doc: LifeboatDocument, result: SearchSpacesResult, options: ApplyOptions): { added: PlanCounts; addedRows: SearchRow[] } {
  const outcome = applyImportPlan(doc, { spaces: result.spaces.map(({ name, color, icon }) => ({ name, color, icon })), items: result.items, parentIndex: result.parentIndex }, options);
  return { added: outcome.added, addedRows: outcome.addedRows };
}

/** The lines of the summary naming what was not imported. */
export function searchSpacesSkippedLines(skipped: SearchSpacesSkipped): string[] {
  const lines: string[] = [];
  if (skipped.openTabs > 0) lines.push(pluralize(skipped.openTabs, 'open tab', 'open tabs'));
  if (skipped.duplicates > 0) lines.push(pluralize(skipped.duplicates, 'repeat of an address already imported', 'repeats of addresses already imported'));
  if (skipped.other > 0) lines.push(pluralize(skipped.other, 'other item (live folders, pins without a web address)', 'other items (live folders, pins without a web address)'));
  return lines;
}
