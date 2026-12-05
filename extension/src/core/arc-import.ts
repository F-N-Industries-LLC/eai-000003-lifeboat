/**
 * Arc import (F2). Reads Arc's StorableSidebar.json exactly as
 * shared/fixtures/arc/FORMAT.md prescribes, and every sample in that folder is
 * run against this file by the test suite.
 *
 * Three steps, all pure:
 *   parseArcSidebar(bytes)      → what the file holds, or a refusal naming the part
 *   arcImportResult(parsed, ticked) → the preview: counts, skipped, Spaces, items
 *   applyArcImport(doc, result) → the document change; matches what is already
 *                                 there, so importing twice adds nothing
 */
import { childrenOf, createItem, createSpace, favorites, SPACE_PALETTE, spacesInOrder } from './document';
import type { Id, Item, LifeboatDocument, Space } from './model';
import { MAX_FAVORITES, MAX_FOLDER_DEPTH } from './model';
import { normalizeUrl } from './url';
import { isRecord } from './util';

export type ArcFailedPart = 'json' | 'sidebar' | 'spaces' | 'items';

export const ARC_PART_MESSAGES: Record<ArcFailedPart, string> = {
  json: 'This file could not be read: it is not complete JSON. It may have been cut off while copying. Nothing was imported.',
  sidebar:
    'This is not an Arc sidebar file: the sidebar section is missing. Choose the file named StorableSidebar.json. Nothing was imported.',
  spaces: 'The Spaces in this file could not be read: a Space is missing or does not say where its pinned tabs are. Nothing was imported.',
  items: 'The items in this file could not be read: a tab or folder points at a folder that is not in the file. Nothing was imported.',
};

export interface ArcCounts {
  spaces: number;
  folders: number;
  pinnedTabs: number;
  favorites: number;
}

export interface ArcSkipped {
  unpinnedTabs: number;
  easels: number;
  boosts: number;
  splitViews: number;
  duplicates: number;
  other: number;
}

export interface ArcSpaceInfo {
  name: string;
  color: string;
  icon: string | null;
}

export interface ArcRow {
  space: string | null;
  kind: 'favorite' | 'pin' | 'folder';
  title: string;
  customTitle: string | null;
  url: string | null;
  folderPath: string[];
}

export interface ArcImportResult {
  counts: ArcCounts;
  skipped: ArcSkipped;
  spaces: ArcSpaceInfo[];
  items: ArcRow[];
  /**
   * For each row of `items`, the position in `items` of the folder it is
   * directly inside, or null at the top level. `folderPath` alone cannot tell
   * two folders of the same name apart; this can.
   */
  parentIndex: (number | null)[];
}

interface ArcTab {
  title: string;
  customTitle: string | null;
  url: string;
}

interface ArcNode extends Partial<ArcTab> {
  kind: 'pin' | 'folder';
  title: string;
  children: ArcNode[];
}

interface ArcParsedSpace extends ArcSpaceInfo {
  nodes: ArcNode[];
  /** Pinned tabs dropped because the same address was already pinned in this Space. */
  duplicates: number;
}

/** What the file holds, before the user unticks anything. */
export interface ArcParsed {
  spaces: ArcParsedSpace[];
  /** Every favorite after removing repeats; more than 12 is possible here. */
  favorites: ArcTab[];
  /** Skipped counts that do not depend on which Spaces are ticked. */
  skipped: ArcSkipped;
}

export type ArcParseOutcome = { ok: true; parsed: ArcParsed } | { ok: false; part: ArcFailedPart; message: string };

const DEFAULT_SPACE_ID = 'thebrowser.company.defaultPersonalSpaceID';

function refuse(part: ArcFailedPart): ArcParseOutcome {
  return { ok: false, part, message: ARC_PART_MESSAGES[part] };
}

function decode(input: Uint8Array | ArrayBuffer | string): string | null {
  if (typeof input === 'string') return input;
  try {
    return new TextDecoder('utf-8', { fatal: true, ignoreBOM: false }).decode(input);
  } catch {
    return null;
  }
}

// ───────────────────────────── Space appearance ─────────────────────────────

function isColor(value: unknown): value is { red: number; green: number; blue: number } {
  return isRecord(value) && typeof value.red === 'number' && typeof value.green === 'number' && typeof value.blue === 'number';
}

function dig(value: unknown, ...path: string[]): unknown {
  let node = value;
  for (const key of path) {
    if (!isRecord(node)) return undefined;
    node = node[key];
  }
  return node;
}

function toHex(color: { red: number; green: number; blue: number }): string {
  const byte = (component: number): string => {
    const clamped = Math.min(1, Math.max(0, component));
    return Math.floor(clamped * 255 + 0.5)
      .toString(16)
      .toUpperCase()
      .padStart(2, '0');
  };
  return `#${byte(color.red)}${byte(color.green)}${byte(color.blue)}`;
}

function spaceColor(space: Record<string, unknown>, position: number): string {
  const theme = dig(space, 'customInfo', 'windowTheme');
  const midTone = dig(theme, 'primaryColorPalette', 'midTone');
  if (isColor(midTone)) return toHex(midTone);
  const style = dig(theme, 'background', 'single', '_0', 'style', 'color', '_0');
  const single = dig(style, 'blendedSingleColor', '_0', 'color');
  if (isColor(single)) return toHex(single);
  const gradient = dig(style, 'blendedGradient', '_0', 'baseColors');
  if (Array.isArray(gradient)) {
    const first = gradient.find(isColor);
    if (first) return toHex(first);
  }
  return SPACE_PALETTE[position % SPACE_PALETTE.length] as string;
}

function spaceIcon(space: Record<string, unknown>): string | null {
  const iconType = dig(space, 'customInfo', 'iconType');
  if (!isRecord(iconType)) return null;
  if (typeof iconType.emoji_v2 === 'string' && iconType.emoji_v2 !== '') return iconType.emoji_v2;
  const code = iconType.emoji;
  if (typeof code === 'number' && Number.isInteger(code) && code >= 0 && code <= 0x10ffff && !(code >= 0xd800 && code <= 0xdfff)) {
    return String.fromCodePoint(code);
  }
  if (typeof iconType.icon === 'string' && iconType.icon !== '') return `symbol:${iconType.icon}`;
  return null;
}

// ───────────────────────────── sections ─────────────────────────────

type SectionLabel = 'pinned' | 'unpinned';

/** Every `marker, id` pair in one of a Space's two id arrays. */
function sectionPairs(list: unknown): { label: SectionLabel; id: string }[] {
  if (!Array.isArray(list)) return [];
  const pairs: { label: SectionLabel; id: string }[] = [];
  for (let i = 0; i < list.length - 1; i++) {
    const marker = list[i];
    const next = list[i + 1];
    if (typeof next !== 'string') continue;
    for (const label of ['pinned', 'unpinned'] as const) {
      if (marker === label || (isRecord(marker) && label in marker)) pairs.push({ label, id: next });
    }
  }
  return pairs;
}

// ───────────────────────────── parsing ─────────────────────────────

/**
 * Reads the file. `boostsCount` is the number of Boost folders found beside
 * it; the extension is handed one file and always passes 0.
 */
export function parseArcSidebar(input: Uint8Array | ArrayBuffer | string, boostsCount = 0): ArcParseOutcome {
  let text = decode(input);
  if (text === null) return refuse('json');
  if (text.charCodeAt(0) === 0xfeff) text = text.slice(1);
  let root: unknown;
  try {
    root = JSON.parse(text);
  } catch {
    return refuse('json');
  }

  // The main sidebar: the element right after the first `global` marker.
  const containers = dig(root, 'sidebar', 'containers');
  if (!isRecord(root) || !Array.isArray(containers)) return refuse('sidebar');
  const marker = containers.findIndex((c) => isRecord(c) && 'global' in c);
  const main: unknown = marker >= 0 ? containers[marker + 1] : undefined;
  if (!isRecord(main) || !Array.isArray(main.spaces) || !Array.isArray(main.items)) return refuse('sidebar');

  const spaceObjects = main.spaces.filter(isRecord);
  if (spaceObjects.length === 0) return refuse('spaces');

  const items = new Map<string, Record<string, unknown>>();
  for (const element of main.items) {
    if (isRecord(element) && typeof element.id === 'string' && !items.has(element.id)) items.set(element.id, element);
  }
  const fileOrder = [...items.values()];

  // Sections of every Space; the first id found for each label wins.
  const knownSectionIds = new Set<string>();
  const sections: { pinned: string; unpinned: string | null }[] = [];
  for (const space of spaceObjects) {
    const pairs = [...sectionPairs(space.containerIDs), ...sectionPairs(space.newContainerIDs)];
    for (const pair of pairs) knownSectionIds.add(pair.id);
    const pinned = pairs.find((p) => p.label === 'pinned')?.id;
    if (pinned === undefined) return refuse('spaces');
    sections.push({ pinned, unpinned: pairs.find((p) => p.label === 'unpinned')?.id ?? null });
  }

  const favoriteRoots: string[] = [];
  if (Array.isArray(main.topAppsContainerIDs)) {
    for (const element of main.topAppsContainerIDs) {
      if (typeof element === 'string') {
        knownSectionIds.add(element);
        if (!favoriteRoots.includes(element)) favoriteRoots.push(element);
      }
    }
  }

  // A tab or folder whose parent names nothing would be silently lost: refuse.
  for (const item of fileOrder) {
    const data = item.data;
    if (!isRecord(data) || !('tab' in data || 'list' in data)) continue;
    const parent = item.parentID;
    if (typeof parent === 'string' && !items.has(parent) && !knownSectionIds.has(parent)) return refuse('items');
  }

  const skipped: ArcSkipped = { unpinnedTabs: 0, easels: 0, boosts: Math.max(0, Math.floor(boostsCount)), splitViews: 0, duplicates: 0, other: 0 };
  const visited = new Set<string>();

  /** FORMAT.md, "The tree": parentID decides membership, childrenIds decides order. */
  const childrenOf = (parentId: string): Record<string, unknown>[] => {
    const result: Record<string, unknown>[] = [];
    const listed = new Set<string>();
    const parent = items.get(parentId);
    if (parent && Array.isArray(parent.childrenIds)) {
      for (const id of parent.childrenIds) {
        if (typeof id !== 'string' || listed.has(id)) continue;
        const child = items.get(id);
        if (!child) continue;
        if (child.parentID === parentId || child.parentID === null || child.parentID === undefined) {
          listed.add(id);
          result.push(child);
        }
      }
    }
    for (const item of fileOrder) {
      if (item.parentID === parentId && !listed.has(item.id as string)) result.push(item);
    }
    return result;
  };

  type Kind = 'tab' | 'folder' | 'liveFolder' | 'splitView' | 'easel' | 'other';
  const kindOf = (item: Record<string, unknown>): Kind => {
    const data = item.data;
    if (!isRecord(data)) return 'other';
    if ('tab' in data) return 'tab';
    if ('list' in data) return isRecord(data.list) && 'automaticLiveFolderData' in data.list ? 'liveFolder' : 'folder';
    if ('splitView' in data) return 'splitView';
    if ('easel' in data) return 'easel';
    return 'other';
  };

  const readTab = (item: Record<string, unknown>): ArcTab | null => {
    const tab = dig(item, 'data', 'tab');
    const savedURL = isRecord(tab) && typeof tab.savedURL === 'string' ? tab.savedURL.trim() : '';
    if (!/^https?:\/\//i.test(savedURL)) return null;
    const savedTitle = isRecord(tab) && typeof tab.savedTitle === 'string' ? tab.savedTitle.trim() : '';
    const title = savedTitle || savedURL;
    const own = typeof item.title === 'string' ? item.title.trim() : '';
    return { title, customTitle: own && own !== title ? own : null, url: savedURL };
  };

  /** Counts whatever is not a tab or an ordinary folder. Returns true when it was handled. */
  const countSkipped = (kind: Kind): boolean => {
    if (kind === 'splitView') skipped.splitViews++;
    else if (kind === 'easel') skipped.easels++;
    else if (kind === 'liveFolder' || kind === 'other') skipped.other++;
    else return false;
    return true;
  };

  const walkFavorites = (parentId: string, out: ArcTab[]): void => {
    for (const item of childrenOf(parentId)) {
      const id = item.id as string;
      if (visited.has(id)) continue;
      visited.add(id);
      const kind = kindOf(item);
      if (countSkipped(kind)) continue;
      if (kind === 'folder') {
        walkFavorites(id, out);
        continue;
      }
      const tab = readTab(item);
      if (tab) out.push(tab);
      else skipped.other++;
    }
  };

  /** `level` is the level a folder created here would have (1 at the top of the zone). */
  const walkPinned = (parentId: string, level: number, out: ArcNode[]): void => {
    for (const item of childrenOf(parentId)) {
      const id = item.id as string;
      if (visited.has(id)) continue;
      visited.add(id);
      const kind = kindOf(item);
      if (countSkipped(kind)) continue;
      if (kind === 'folder') {
        if (level > MAX_FOLDER_DEPTH) {
          // Too deep to exist: its contents take its place, in order.
          walkPinned(id, level, out);
          continue;
        }
        const name = typeof item.title === 'string' ? item.title.trim() : '';
        const folder: ArcNode = { kind: 'folder', title: name || 'Untitled Folder', children: [] };
        out.push(folder);
        walkPinned(id, level + 1, folder.children);
        continue;
      }
      const tab = readTab(item);
      if (tab) out.push({ kind: 'pin', ...tab, children: [] });
      else skipped.other++;
    }
  };

  const walkUnpinned = (parentId: string): void => {
    for (const item of childrenOf(parentId)) {
      const id = item.id as string;
      if (visited.has(id)) continue;
      visited.add(id);
      const kind = kindOf(item);
      if (countSkipped(kind)) continue;
      if (kind === 'folder') walkUnpinned(id);
      else skipped.unpinnedTabs++;
    }
  };

  // Favorites: every root in order, repeats by normalised address dropped.
  const rawFavorites: ArcTab[] = [];
  for (const root of favoriteRoots) {
    visited.add(root);
    walkFavorites(root, rawFavorites);
  }
  const favoriteList: ArcTab[] = [];
  const seenFavorites = new Set<string>();
  for (const favorite of rawFavorites) {
    const key = normalizeUrl(favorite.url);
    if (seenFavorites.has(key)) {
      skipped.duplicates++;
      continue;
    }
    seenFavorites.add(key);
    favoriteList.push(favorite);
  }

  // Spaces: names, appearance, then the pinned and unpinned sections.
  const takenNames = new Set<string>();
  const spaces: ArcParsedSpace[] = spaceObjects.map((space, position) => {
    let name = typeof space.title === 'string' ? space.title.trim() : '';
    if (!name) name = space.id === DEFAULT_SPACE_ID ? 'Personal' : `Space ${position + 1}`;
    if (takenNames.has(name.toLowerCase())) {
      let n = 2;
      while (takenNames.has(`${name} ${n}`.toLowerCase())) n++;
      name = `${name} ${n}`;
    }
    takenNames.add(name.toLowerCase());

    const section = sections[position] as { pinned: string; unpinned: string | null };
    const nodes: ArcNode[] = [];
    visited.add(section.pinned);
    walkPinned(section.pinned, 1, nodes);
    if (section.unpinned !== null) {
      visited.add(section.unpinned);
      walkUnpinned(section.unpinned);
    }

    // Within one Space a later pin with the same normalised address is dropped.
    let duplicates = 0;
    const seenPins = new Set<string>();
    const dedupe = (list: ArcNode[]): ArcNode[] =>
      list.filter((node) => {
        if (node.kind === 'folder') {
          node.children = dedupe(node.children);
          return true;
        }
        const key = normalizeUrl(node.url);
        if (seenPins.has(key)) {
          duplicates++;
          return false;
        }
        seenPins.add(key);
        return true;
      });
    const kept = dedupe(nodes);
    return { name, color: spaceColor(space, position), icon: spaceIcon(space), nodes: kept, duplicates };
  });

  return { ok: true, parsed: { spaces, favorites: favoriteList, skipped } };
}

// ───────────────────────────── preview ─────────────────────────────

interface RowSink {
  rows: ArcRow[];
  parents: (number | null)[];
}

function flatten(space: string, nodes: readonly ArcNode[], path: string[], parent: number | null, base: number, out: RowSink): void {
  for (const node of nodes) {
    if (node.kind === 'folder') {
      out.rows.push({ space, kind: 'folder', title: node.title, customTitle: null, url: null, folderPath: path });
      out.parents.push(parent);
      flatten(space, node.children, [...path, node.title], base + out.rows.length - 1, base, out);
    } else {
      out.rows.push({ space, kind: 'pin', title: node.title, customTitle: node.customTitle ?? null, url: node.url as string, folderPath: path });
      out.parents.push(parent);
    }
  }
}

/**
 * The import as the preview shows it (F2 requirement 2). `ticked` holds the
 * names of the Spaces the user left ticked; null means all of them. The first
 * 12 favorites stay favorites; the rest become pinned tabs at the end of the
 * first ticked Space, unless already pinned there.
 */
export function arcImportResult(parsed: ArcParsed, ticked: ReadonlySet<string> | null = null): ArcImportResult {
  const chosen = parsed.spaces.filter((space) => ticked === null || ticked.has(space.name));
  const skipped: ArcSkipped = { ...parsed.skipped };
  const items: ArcRow[] = [];
  const parentIndex: (number | null)[] = [];

  for (const favorite of parsed.favorites.slice(0, MAX_FAVORITES)) {
    items.push({ space: null, kind: 'favorite', title: favorite.title, customTitle: favorite.customTitle, url: favorite.url, folderPath: [] });
    parentIndex.push(null);
  }
  const extras = parsed.favorites.slice(MAX_FAVORITES);

  chosen.forEach((space, index) => {
    skipped.duplicates += space.duplicates;
    const sink: RowSink = { rows: [], parents: [] };
    flatten(space.name, space.nodes, [], null, items.length, sink);
    if (index === 0) {
      const pinned = new Set(sink.rows.filter((row) => row.kind === 'pin').map((row) => normalizeUrl(row.url)));
      for (const extra of extras) {
        const key = normalizeUrl(extra.url);
        if (pinned.has(key)) {
          skipped.duplicates++;
          continue;
        }
        pinned.add(key);
        sink.rows.push({ space: space.name, kind: 'pin', title: extra.title, customTitle: extra.customTitle, url: extra.url, folderPath: [] });
        sink.parents.push(null);
      }
    }
    items.push(...sink.rows);
    parentIndex.push(...sink.parents);
  });

  return {
    counts: {
      spaces: chosen.length,
      folders: items.filter((row) => row.kind === 'folder').length,
      pinnedTabs: items.filter((row) => row.kind === 'pin').length,
      favorites: items.filter((row) => row.kind === 'favorite').length,
    },
    skipped,
    spaces: chosen.map(({ name, color, icon }) => ({ name, color, icon })),
    items,
    parentIndex,
  };
}

/** "3 Spaces, 40 pinned tabs", then folders and favorites when there are any. */
export function arcPreviewText(counts: ArcCounts): string {
  const plural = (n: number, one: string, many: string): string => `${n} ${n === 1 ? one : many}`;
  const parts = [plural(counts.spaces, 'Space', 'Spaces'), plural(counts.pinnedTabs, 'pinned tab', 'pinned tabs')];
  if (counts.folders > 0) parts.push(plural(counts.folders, 'folder', 'folders'));
  if (counts.favorites > 0) parts.push(plural(counts.favorites, 'favorite', 'favorites'));
  return parts.join(', ');
}

/** The lines of the summary naming what could not be imported (F2 requirement 8). */
export function arcSkippedLines(skipped: ArcSkipped): string[] {
  const lines: string[] = [];
  const add = (n: number, one: string, many: string): void => {
    if (n > 0) lines.push(`${n} ${n === 1 ? one : many}`);
  };
  add(skipped.unpinnedTabs, 'unpinned tab', 'unpinned tabs');
  add(skipped.easels, 'Easel', 'Easels');
  add(skipped.boosts, 'Boost', 'Boosts');
  add(skipped.splitViews, 'split view', 'split views');
  add(skipped.duplicates, 'repeat of an address already imported', 'repeats of addresses already imported');
  add(skipped.other, 'other item (notes, live folders, pages without a web address)', 'other items (notes, live folders, pages without a web address)');
  return lines;
}

// ───────────────────────────── applying ─────────────────────────────

export interface ArcApplyOptions {
  now: number;
  /** Home browser for Spaces the import creates (F2 requirement 4). */
  homeBrowser: string;
  /** A different home browser for individual Spaces, by Space name. */
  homeBrowserBySpace?: Record<string, string>;
}

export interface ArcApplyOutcome {
  /** What this import added; everything that matched was left as it is. */
  added: ArcCounts;
  addedRows: ArcRow[];
}

/**
 * Writes an import into the document. Opens no tabs. Matching follows
 * FORMAT.md, "Importing again": a Space by name, a pinned tab by Space and
 * normalised address whatever folder it is in, a folder by Space, parent and
 * name, a favorite by normalised address.
 */
export function applyArcImport(doc: LifeboatDocument, result: ArcImportResult, options: ArcApplyOptions): ArcApplyOutcome {
  const { now } = options;
  const added: ArcCounts = { spaces: 0, folders: 0, pinnedTabs: 0, favorites: 0 };
  const addedRows: ArcRow[] = [];

  const spaceByName = new Map<string, Space>();
  for (const space of spacesInOrder(doc)) {
    const key = space.name.trim().toLowerCase();
    if (!spaceByName.has(key)) spaceByName.set(key, space);
  }
  const targetSpaces: Space[] = [];
  for (const info of result.spaces) {
    const key = info.name.trim().toLowerCase();
    let space = spaceByName.get(key);
    if (!space) {
      space = createSpace(
        doc,
        { name: info.name, color: info.color, icon: info.icon, homeBrowser: options.homeBrowserBySpace?.[info.name] ?? options.homeBrowser },
        now,
      );
      spaceByName.set(key, space);
      added.spaces++;
    }
    targetSpaces.push(space);
  }

  const pinKeys = new Map<Id, Set<string>>();
  const pinsOf = (spaceId: Id): Set<string> => {
    let keys = pinKeys.get(spaceId);
    if (!keys) {
      keys = new Set(doc.items.filter((i) => i.kind === 'pin' && i.spaceId === spaceId).map((i) => normalizeUrl(i.url)));
      pinKeys.set(spaceId, keys);
    }
    return keys;
  };

  const addPin = (space: Space, parentId: Id | null, row: ArcRow): void => {
    const keys = pinsOf(space.id);
    const key = normalizeUrl(row.url);
    if (keys.has(key)) return;
    keys.add(key);
    createItem(doc, { kind: 'pin', spaceId: space.id, parentId, title: row.title, customTitle: row.customTitle, url: row.url }, now);
    added.pinnedTabs++;
    addedRows.push(row);
  };

  // Favorites first. When the grid is full, a new favorite becomes a pinned
  // tab in the first imported Space, the same rule the file's own extras follow.
  const favoriteKeys = new Set(favorites(doc).map((i) => normalizeUrl(i.url)));
  for (const row of result.items) {
    if (row.kind !== 'favorite') continue;
    const key = normalizeUrl(row.url);
    if (favoriteKeys.has(key)) continue;
    if (favoriteKeys.size < MAX_FAVORITES) {
      favoriteKeys.add(key);
      createItem(doc, { kind: 'favorite', spaceId: null, title: row.title, customTitle: row.customTitle, url: row.url }, now);
      added.favorites++;
      addedRows.push(row);
    } else if (targetSpaces[0]) {
      addPin(targetSpaces[0], null, { ...row, kind: 'pin', space: targetSpaces[0].name });
    }
  }

  // Pinned zones, in file order, so a folder always exists before its contents.
  // `folderIds[i]` is the device folder standing for row i of the import.
  const folderIds = new Map<number, Id>();
  const claimed = new Set<Id>();

  result.items.forEach((row, index) => {
    if (row.kind === 'favorite' || row.space === null) return;
    const space = spaceByName.get(row.space.trim().toLowerCase());
    if (!space) return;
    const parentRow = result.parentIndex[index] ?? null;
    const parentId = parentRow === null ? null : (folderIds.get(parentRow) ?? null);
    if (row.kind === 'folder') {
      const wanted = row.title.trim().toLowerCase();
      const existing = childrenOf(doc, space.id, parentId).find(
        (i: Item) => i.kind === 'folder' && !claimed.has(i.id) && i.title.trim().toLowerCase() === wanted,
      );
      if (existing) {
        folderIds.set(index, existing.id);
        claimed.add(existing.id);
      } else {
        const folder = createItem(doc, { kind: 'folder', spaceId: space.id, parentId, title: row.title }, now);
        folderIds.set(index, folder.id);
        claimed.add(folder.id);
        added.folders++;
        addedRows.push(row);
      }
    } else {
      addPin(space, parentId, row);
    }
  });

  return { added, addedRows };
}
