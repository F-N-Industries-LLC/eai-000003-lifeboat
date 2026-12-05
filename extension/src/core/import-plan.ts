/**
 * What every import into the sidebar shares (build document F2 and X2): Arc's
 * sidebar file, a bookmarks HTML file and the Search browser's search-spaces
 * file all become an `ImportPlan`, which the preview shows and
 * `applyImportPlan` writes.
 *
 * The rules that are the same for all three live here, once:
 *   - the 64 MB size limit, checked before anything is read;
 *   - which addresses are taken (http and https) and the textual removal of a
 *     user name and password;
 *   - Space names made unique, case ignored;
 *   - folders nest at most 3 deep, deeper ones give up their contents to their
 *     level-3 ancestor, walked without recursion so no file can exhaust the stack;
 *   - one pinned tab per normalised address in a Space;
 *   - favorites taken profile by profile, 12 at most, the rest pinned in the
 *     first imported Space of their own profile;
 *   - importing again adds nothing: matching by Arc id first, then by name and
 *     normalised address (shared/fixtures/arc/FORMAT.md, "Importing again").
 *
 * All pure: no browser APIs, no storage.
 */
import { childrenOf, createItem, createSpace, favorites, findSpace, spacesInOrder, touch } from './document';
import type { Id, Item, LifeboatDocument, Space } from './model';
import { MAX_FAVORITES, MAX_FOLDER_DEPTH } from './model';
import { normalizeUrl } from './url';

/** A file longer than this is refused before it is read (FORMAT.md, "Size"). */
export const IMPORT_MAX_BYTES = 67_108_864;

export const FALLBACK_SPACE_COLORS = ['#3B82F6', '#EF4444', '#F59E0B', '#10B981', '#8B5CF6', '#EC4899', '#14B8A6', '#64748B'] as const;

/** The fallback colour for the Space at `position` (counting from 0) in the file. */
export function fallbackColor(position: number): string {
  return FALLBACK_SPACE_COLORS[((position % 8) + 8) % 8] as string;
}

// ───────────────────────────── addresses ─────────────────────────────

/**
 * Removes a user name and password from an address, by the textual rule all
 * three products share: the authority runs from the end of `://` to the first
 * `/`, `?` or `#`; if it holds an `@`, everything up to and including its last
 * `@` goes. Nothing else changes.
 */
export function stripCredentials(url: string): string {
  const start = url.indexOf('://');
  if (start < 0) return url;
  const from = start + 3;
  let end = url.length;
  for (let i = from; i < url.length; i++) {
    const c = url[i];
    if (c === '/' || c === '?' || c === '#') {
      end = i;
      break;
    }
  }
  const at = url.lastIndexOf('@', end - 1);
  if (at < from) return url;
  return url.slice(0, from) + url.slice(at + 1);
}

/** The address to store, or null when it is not an http or https address. Trimmed, credentials removed, otherwise as written. */
export function webAddress(raw: unknown): string | null {
  if (typeof raw !== 'string') return null;
  const trimmed = raw.trim();
  if (!/^https?:\/\//i.test(trimmed)) return null;
  return stripCredentials(trimmed);
}

/** Removes every U+FE0F (variation selector 16): emoji are compared without it (FORMAT.md, "The variation selector"). */
export function withoutVariationSelector(text: string): string {
  return text.replace(/️/g, '');
}

// ───────────────────────────── names ─────────────────────────────

/**
 * Gives each Space a name no earlier one has, case ignored: a repeat gets " 2",
 * " 3" and so on, the smallest number that makes it differ.
 */
export function uniqueNames(): (name: string) => string {
  const taken = new Set<string>();
  return (name) => {
    let result = name;
    if (taken.has(result.toLowerCase())) {
      let n = 2;
      while (taken.has(`${name} ${n}`.toLowerCase())) n++;
      result = `${name} ${n}`;
    }
    taken.add(result.toLowerCase());
    return result;
  };
}

// ───────────────────────────── the plan ─────────────────────────────

export type PlanKind = 'favorite' | 'pin' | 'folder';

/** One row of an import, in the shape every expected-result file uses. */
export interface PlanRow {
  space: string | null;
  kind: PlanKind;
  title: string;
  customTitle: string | null;
  url: string | null;
  folderPath: string[];
  /** Arc's own id for it, kept on the item (Arc import only). */
  arcId?: string;
}

export interface PlanSpace {
  name: string;
  color: string;
  icon: string | null;
  /** Arc's own id for the Space (Arc import only). */
  arcId?: string;
  /** An existing Space the user chose to import into (bookmarks import). */
  targetId?: Id;
}

export interface PlanCounts {
  spaces: number;
  folders: number;
  pinnedTabs: number;
  favorites: number;
}

export interface ImportPlan {
  spaces: PlanSpace[];
  items: PlanRow[];
  /** For each row of `items`, the position of the folder it is directly inside, or null at the top level. */
  parentIndex: (number | null)[];
}

/** A node of a Space's pinned zone as a file describes it, before the depth limit is applied. */
export interface PlanNode {
  kind: 'pin' | 'folder';
  title: string;
  customTitle: string | null;
  url: string | null;
  arcId?: string;
  children: PlanNode[];
}

export function countRows(spaces: number, items: readonly PlanRow[]): PlanCounts {
  let folders = 0;
  let pinnedTabs = 0;
  let favoriteCount = 0;
  for (const row of items) {
    if (row.kind === 'folder') folders++;
    else if (row.kind === 'pin') pinnedTabs++;
    else favoriteCount++;
  }
  return { spaces, folders, pinnedTabs, favorites: favoriteCount };
}

/**
 * A Space's pinned zone as rows: each folder followed at once by its contents,
 * folders that would be deeper than level 3 dissolved into their level-3
 * ancestor, and a later pin with an address already pinned in the Space
 * dropped. Walks with an explicit stack, so depth costs no stack.
 */
export function zoneRows(space: string | null, nodes: readonly PlanNode[], pinned: Set<string>): { rows: PlanRow[]; parents: (number | null)[]; duplicates: number } {
  const rows: PlanRow[] = [];
  const parents: (number | null)[] = [];
  let duplicates = 0;
  interface Frame {
    node: PlanNode;
    /** The level a folder created from this node would have. */
    level: number;
    path: string[];
    parent: number | null;
  }
  const stack: Frame[] = [];
  const pushAll = (list: readonly PlanNode[], level: number, path: string[], parent: number | null): void => {
    for (let i = list.length - 1; i >= 0; i--) stack.push({ node: list[i] as PlanNode, level, path, parent });
  };
  pushAll(nodes, 1, [], null);
  while (stack.length > 0) {
    const { node, level, path, parent } = stack.pop() as Frame;
    if (node.kind === 'folder') {
      if (level > MAX_FOLDER_DEPTH) {
        // Too deep to exist: its contents take its place, in order.
        pushAll(node.children, level, path, parent);
        continue;
      }
      rows.push({ space, kind: 'folder', title: node.title, customTitle: null, url: null, folderPath: path, ...(node.arcId !== undefined ? { arcId: node.arcId } : {}) });
      parents.push(parent);
      pushAll(node.children, level + 1, [...path, node.title], rows.length - 1);
      continue;
    }
    const key = normalizeUrl(node.url as string);
    if (pinned.has(key)) {
      duplicates++;
      continue;
    }
    pinned.add(key);
    rows.push({ space, kind: 'pin', title: node.title, customTitle: node.customTitle, url: node.url, folderPath: path, ...(node.arcId !== undefined ? { arcId: node.arcId } : {}) });
    parents.push(parent);
  }
  return { rows, parents, duplicates };
}

/** A favorite as a file gives it, with the profile it belongs to. */
export interface FavoriteSource {
  title: string;
  customTitle: string | null;
  url: string;
  profile: string;
  arcId?: string;
}

/** A Space of a file, ready to be turned into rows. */
export interface SourceSpace {
  info: PlanSpace;
  /** The profile the Space is on, for placing extra favorites. */
  profile: string;
  nodes: PlanNode[];
}

/**
 * Favorites in the order they are taken: profile by profile, `firstProfile`
 * first, then the others in the order they first appear; a repeated address
 * (normalised) is dropped and counted.
 */
export function orderFavorites(all: readonly FavoriteSource[], firstProfile: string | null): { favorites: FavoriteSource[]; duplicates: number } {
  const profiles: string[] = firstProfile !== null ? [firstProfile] : [];
  for (const favorite of all) if (!profiles.includes(favorite.profile)) profiles.push(favorite.profile);
  const seen = new Set<string>();
  const kept: FavoriteSource[] = [];
  let duplicates = 0;
  for (const profile of profiles) {
    for (const favorite of all) {
      if (favorite.profile !== profile) continue;
      const key = normalizeUrl(favorite.url);
      if (seen.has(key)) {
        duplicates++;
        continue;
      }
      seen.add(key);
      kept.push(favorite);
    }
  }
  return { favorites: kept, duplicates };
}

/**
 * The rows of an import with the Spaces the user left ticked (`ticked` holds
 * their names; null is all of them). The first 12 favorites stay favorites;
 * each one after that becomes a pinned tab at the end of the first ticked
 * Space of its own profile, or of the first ticked Space when its profile has
 * none, unless that Space already pins its address.
 */
export function planRows(spaces: readonly SourceSpace[], favoriteList: readonly FavoriteSource[], ticked: ReadonlySet<string> | null): { plan: ImportPlan; duplicates: number } {
  const chosen = spaces.filter((space) => ticked === null || ticked.has(space.info.name));
  const items: PlanRow[] = [];
  const parentIndex: (number | null)[] = [];
  let duplicates = 0;

  for (const favorite of favoriteList.slice(0, MAX_FAVORITES)) {
    items.push({ space: null, kind: 'favorite', title: favorite.title, customTitle: favorite.customTitle, url: favorite.url, folderPath: [], ...(favorite.arcId !== undefined ? { arcId: favorite.arcId } : {}) });
    parentIndex.push(null);
  }

  // Where each extra favorite goes.
  const extrasFor = new Map<SourceSpace, FavoriteSource[]>();
  for (const extra of favoriteList.slice(MAX_FAVORITES)) {
    const home = chosen.find((space) => space.profile === extra.profile) ?? chosen[0];
    if (!home) continue;
    const list = extrasFor.get(home) ?? [];
    list.push(extra);
    extrasFor.set(home, list);
  }

  for (const space of chosen) {
    const pinned = new Set<string>();
    const zone = zoneRows(space.info.name, space.nodes, pinned);
    duplicates += zone.duplicates;
    const base = items.length;
    zone.rows.forEach((row, index) => {
      items.push(row);
      const parent = zone.parents[index];
      parentIndex.push(parent === null || parent === undefined ? null : parent + base);
    });
    for (const extra of extrasFor.get(space) ?? []) {
      const key = normalizeUrl(extra.url);
      if (pinned.has(key)) {
        duplicates++;
        continue;
      }
      pinned.add(key);
      items.push({ space: space.info.name, kind: 'pin', title: extra.title, customTitle: extra.customTitle, url: extra.url, folderPath: [], ...(extra.arcId !== undefined ? { arcId: extra.arcId } : {}) });
      parentIndex.push(null);
    }
  }
  return { plan: { spaces: chosen.map((space) => space.info), items, parentIndex }, duplicates };
}

// ───────────────────────────── applying ─────────────────────────────

export interface ApplyOptions {
  now: number;
  /** Home browser for Spaces the import creates (F2 requirement 4). */
  homeBrowser: string;
  /** A different home browser for individual Spaces, by Space name. */
  homeBrowserBySpace?: Record<string, string>;
}

export interface ApplyOutcome {
  /** What this import added; everything that matched was left as it is. */
  added: PlanCounts;
  addedRows: PlanRow[];
  /** Pinned tabs and favorites not added because the same address was already there. */
  alreadyThere: number;
}

function arcIdOf(record: object): string | null {
  const value = (record as { arcId?: unknown }).arcId;
  return typeof value === 'string' && value !== '' ? value : null;
}

/** Gives a record the Arc id it was matched with, if it has none yet. Nothing else about it changes. */
function adopt<T extends { updatedAt?: string }>(record: T, arcId: string | undefined, now: number): void {
  if (arcId === undefined || arcIdOf(record) !== null) return;
  (record as { arcId?: string }).arcId = arcId;
  touch(record, now);
}

/**
 * Writes an import into the document. Opens no tabs. What matches is left as
 * it is (an import never undoes an edit made in Lifeboat); what does not is
 * added after the existing items in its place. Matching, first hit wins:
 *   a Space: the Space chosen for it, else the same Arc id, else the same name (case ignored);
 *   an item: the same Arc id wherever it now is; else a pin in the matched Space with the same
 *   normalised address, whatever folder; a folder in the matched Space with the same matched
 *   parent and name (case ignored); a favorite with the same normalised address.
 */
export function applyImportPlan(doc: LifeboatDocument, plan: ImportPlan, options: ApplyOptions): ApplyOutcome {
  const { now } = options;
  const added: PlanCounts = { spaces: 0, folders: 0, pinnedTabs: 0, favorites: 0 };
  const addedRows: PlanRow[] = [];
  let alreadyThere = 0;

  // Spaces.
  const spaceFor = new Map<string, Space>();
  for (const info of plan.spaces) {
    let space = info.targetId !== undefined ? findSpace(doc, info.targetId) : undefined;
    if (!space && info.arcId !== undefined) space = doc.spaces.find((candidate) => arcIdOf(candidate) === info.arcId);
    if (!space) {
      const key = info.name.trim().toLowerCase();
      space = spacesInOrder(doc).find((candidate) => candidate.name.trim().toLowerCase() === key);
    }
    if (space) {
      adopt(space, info.arcId, now);
    } else {
      space = createSpace(doc, { name: info.name, color: info.color, icon: info.icon, homeBrowser: options.homeBrowserBySpace?.[info.name] ?? options.homeBrowser }, now);
      if (info.arcId !== undefined) space.arcId = info.arcId;
      added.spaces++;
    }
    spaceFor.set(info.name, space);
  }

  const byArcId = new Map<string, Item>();
  for (const item of doc.items) {
    const id = arcIdOf(item);
    if (id !== null && !byArcId.has(id)) byArcId.set(id, item);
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
  const addPin = (space: Space, parentId: Id | null, row: PlanRow): void => {
    const keys = pinsOf(space.id);
    const key = normalizeUrl(row.url);
    if (keys.has(key)) {
      const existing = doc.items.find((i) => i.kind === 'pin' && i.spaceId === space.id && normalizeUrl(i.url) === key);
      if (existing) adopt(existing, row.arcId, now);
      alreadyThere++;
      return;
    }
    keys.add(key);
    const item = createItem(doc, { kind: 'pin', spaceId: space.id, parentId, title: row.title, customTitle: row.customTitle, url: row.url }, now);
    if (row.arcId !== undefined) item.arcId = row.arcId;
    added.pinnedTabs++;
    addedRows.push(row);
  };

  // Favorites first. When the grid is full, a new favorite becomes a pinned tab in the first Space of the import.
  const favoriteByKey = new Map(favorites(doc).map((i) => [normalizeUrl(i.url), i]));
  const firstSpace = plan.spaces[0] ? spaceFor.get(plan.spaces[0].name) : undefined;
  for (const row of plan.items) {
    if (row.kind !== 'favorite') continue;
    if (row.arcId !== undefined && byArcId.has(row.arcId)) continue;
    const key = normalizeUrl(row.url);
    const existing = favoriteByKey.get(key);
    if (existing) {
      adopt(existing, row.arcId, now);
      alreadyThere++;
      continue;
    }
    if (favoriteByKey.size < MAX_FAVORITES) {
      const item = createItem(doc, { kind: 'favorite', spaceId: null, title: row.title, customTitle: row.customTitle, url: row.url }, now);
      if (row.arcId !== undefined) item.arcId = row.arcId;
      favoriteByKey.set(key, item);
      added.favorites++;
      addedRows.push(row);
    } else if (firstSpace) {
      addPin(firstSpace, null, { ...row, kind: 'pin', space: firstSpace.name });
    }
  }

  // Pinned zones, in order, so a folder always exists before its contents.
  // `folderIds` maps a row of the plan to the folder standing for it.
  const folderIds = new Map<number, Id>();
  const claimed = new Set<Id>();
  plan.items.forEach((row, index) => {
    if (row.kind === 'favorite' || row.space === null) return;
    const space = spaceFor.get(row.space);
    if (!space) return;
    const parentRow = plan.parentIndex[index] ?? null;
    const parentId = parentRow === null ? null : (folderIds.get(parentRow) ?? null);
    const byId = row.arcId !== undefined ? byArcId.get(row.arcId) : undefined;
    if (row.kind === 'folder') {
      if (byId) {
        folderIds.set(index, byId.id);
        claimed.add(byId.id);
        return;
      }
      const wanted = row.title.trim().toLowerCase();
      const existing = childrenOf(doc, space.id, parentId).find((i: Item) => i.kind === 'folder' && !claimed.has(i.id) && i.title.trim().toLowerCase() === wanted);
      if (existing) {
        adopt(existing, row.arcId, now);
        folderIds.set(index, existing.id);
        claimed.add(existing.id);
        return;
      }
      const folder = createItem(doc, { kind: 'folder', spaceId: space.id, parentId, title: row.title }, now);
      if (row.arcId !== undefined) folder.arcId = row.arcId;
      folderIds.set(index, folder.id);
      claimed.add(folder.id);
      added.folders++;
      addedRows.push(row);
      return;
    }
    if (byId) return; // Wherever it now is and whatever it is now called, it is the same pin.
    addPin(space, parentId, row);
  });

  return { added, addedRows, alreadyThere };
}

// ───────────────────────────── words for the preview ─────────────────────────────

export function pluralize(n: number, one: string, many: string): string {
  return `${n} ${n === 1 ? one : many}`;
}

/** "3 Spaces, 40 pinned tabs", then folders and favorites when there are any. Spaces are left out when `withSpaces` is false. */
export function previewText(counts: PlanCounts, withSpaces = true): string {
  const parts = withSpaces ? [pluralize(counts.spaces, 'Space', 'Spaces')] : [];
  parts.push(pluralize(counts.pinnedTabs, 'pinned tab', 'pinned tabs'));
  if (counts.folders > 0) parts.push(pluralize(counts.folders, 'folder', 'folders'));
  if (counts.favorites > 0) parts.push(pluralize(counts.favorites, 'favorite', 'favorites'));
  return parts.join(', ');
}

/** The length of what was handed in, in bytes. */
export function byteLength(input: Uint8Array | ArrayBuffer | string): number {
  if (typeof input === 'string') return new TextEncoder().encode(input).length;
  return input.byteLength;
}
