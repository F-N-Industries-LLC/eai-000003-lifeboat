/**
 * Every change to the Lifeboat document goes through the functions here. Each
 * one stamps `updatedAt` on the records it touches and leaves a tombstone for
 * every record it deletes, which is what lets a Merge or a paired app tell an
 * edit from a deletion (shared/schema/README.md, pairing-protocol.md).
 *
 * The functions change the document they are given. The storage layer hands
 * them a private copy and saves it afterwards, so a function that throws
 * changes nothing.
 */
import { LifeboatError } from './errors';
import type { ArchivePeriod, Boost, Id, Item, ItemKind, LifeboatDocument, ModuleId, Rule, Settings, Space, Tombstone } from './model';
import { MAX_FAVORITES, MAX_FOLDER_DEPTH, TOMBSTONE_MAX_AGE_MS } from './model';
import { ruleValueForSaving } from './routing';
import { normalizeUrl } from './url';
import { newId, nextOrder, orderForIndex, parseTime, sortedByOrder, toTime } from './util';

/** Used for Spaces that have no colour of their own, by position modulo 8. */
export const SPACE_PALETTE = ['#3B82F6', '#EF4444', '#F59E0B', '#10B981', '#8B5CF6', '#EC4899', '#14B8A6', '#64748B'] as const;

// ───────────────────────────── stamping ─────────────────────────────

export function touch<T extends { updatedAt?: string }>(record: T, now: number): T {
  record.updatedAt = toTime(now);
  return record;
}

export function addTombstone(doc: LifeboatDocument, id: Id, now: number): void {
  const deletedAt = toTime(now);
  const existing = doc.tombstones.find((t) => t.id === id);
  if (existing) existing.deletedAt = deletedAt;
  else doc.tombstones.push({ id, deletedAt });
}

export function removeTombstones(doc: LifeboatDocument, ids: Iterable<Id>): void {
  const gone = new Set(ids);
  if (gone.size === 0) return;
  doc.tombstones = doc.tombstones.filter((t) => !gone.has(t.id));
}

/** Drops tombstones older than 90 days, as the schema allows. */
export function pruneTombstones(doc: LifeboatDocument, now: number): boolean {
  const before = doc.tombstones.length;
  doc.tombstones = doc.tombstones.filter((t: Tombstone) => {
    const at = parseTime(t.deletedAt);
    return Number.isNaN(at) || now - at <= TOMBSTONE_MAX_AGE_MS;
  });
  return doc.tombstones.length !== before;
}

// ───────────────────────────── reading ─────────────────────────────

export function spacesInOrder(doc: LifeboatDocument): Space[] {
  return sortedByOrder(doc.spaces);
}

export function findSpace(doc: LifeboatDocument, id: Id | null | undefined): Space | undefined {
  return id ? doc.spaces.find((s) => s.id === id) : undefined;
}

export function findItem(doc: LifeboatDocument, id: Id | null | undefined): Item | undefined {
  return id ? doc.items.find((i) => i.id === id) : undefined;
}

export function favorites(doc: LifeboatDocument): Item[] {
  return sortedByOrder(doc.items.filter((i) => i.kind === 'favorite'));
}

/** The items directly inside a folder, or at the top of a Space's pinned zone. */
export function childrenOf(doc: LifeboatDocument, spaceId: Id, parentId: Id | null): Item[] {
  return sortedByOrder(
    doc.items.filter((i) => i.kind !== 'favorite' && i.spaceId === spaceId && (i.parentId ?? null) === parentId),
  );
}

export interface TreeRow {
  item: Item;
  /** 1 for the top level of the pinned zone. */
  level: number;
  /** Titles of the folders the item is inside, outermost first. */
  folderPath: string[];
}

/** A Space's pinned zone, depth-first, each folder followed at once by its contents. */
export function pinnedTree(doc: LifeboatDocument, spaceId: Id): TreeRow[] {
  const byParent = new Map<Id | null, Item[]>();
  for (const item of doc.items) {
    if (item.kind === 'favorite' || item.spaceId !== spaceId) continue;
    const key = item.parentId ?? null;
    const list = byParent.get(key);
    if (list) list.push(item);
    else byParent.set(key, [item]);
  }
  const rows: TreeRow[] = [];
  const seen = new Set<Id>();
  const walk = (parentId: Id | null, level: number, path: string[]): void => {
    for (const item of sortedByOrder(byParent.get(parentId) ?? [])) {
      if (seen.has(item.id)) continue;
      seen.add(item.id);
      rows.push({ item, level, folderPath: path });
      if (item.kind === 'folder') walk(item.id, level + 1, [...path, item.title]);
    }
  };
  walk(null, 1, []);
  return rows;
}

/** 1 for a top-level item, 2 inside one folder, and so on. */
export function levelOf(doc: LifeboatDocument, item: Item): number {
  let level = 1;
  let parentId = item.parentId ?? null;
  const seen = new Set<Id>();
  while (parentId && !seen.has(parentId)) {
    seen.add(parentId);
    const parent = findItem(doc, parentId);
    if (!parent) break;
    level++;
    parentId = parent.parentId ?? null;
  }
  return level;
}

/** How many folder levels an item's subtree spans: 0 for a tab, 1 for a folder with no folders inside. */
export function folderHeight(doc: LifeboatDocument, item: Item): number {
  if (item.kind !== 'folder') return 0;
  let deepest = 0;
  for (const child of doc.items) {
    if (child.parentId === item.id && child.id !== item.id) deepest = Math.max(deepest, folderHeight(doc, child));
  }
  return deepest + 1;
}

export function descendantsOf(doc: LifeboatDocument, id: Id): Item[] {
  const result: Item[] = [];
  const queue = [id];
  const seen = new Set<Id>([id]);
  while (queue.length > 0) {
    const parent = queue.shift() as Id;
    for (const item of doc.items) {
      if (item.parentId === parent && !seen.has(item.id)) {
        seen.add(item.id);
        result.push(item);
        queue.push(item.id);
      }
    }
  }
  return result;
}

// ───────────────────────────── Spaces ─────────────────────────────

function cleanName(name: string, what: string): string {
  const trimmed = name.trim();
  if (!trimmed) throw new LifeboatError('emptyName', `${what} needs a name.`);
  return trimmed;
}

function assertColor(color: string): string {
  if (!/^#[0-9A-Fa-f]{6}$/.test(color)) throw new LifeboatError('badColor', 'A colour is written as #RRGGBB.');
  return color.toUpperCase();
}

/** `name`, or `name 2`, `name 3` and so on, so no two Spaces share a name. */
export function uniqueSpaceName(doc: LifeboatDocument, name: string, exceptId?: Id): string {
  const taken = new Set(doc.spaces.filter((s) => s.id !== exceptId).map((s) => s.name.trim().toLowerCase()));
  if (!taken.has(name.toLowerCase())) return name;
  for (let n = 2; ; n++) {
    const candidate = `${name} ${n}`;
    if (!taken.has(candidate.toLowerCase())) return candidate;
  }
}

export interface NewSpace {
  name: string;
  color?: string;
  icon?: string | null;
  archivePeriod?: ArchivePeriod;
  homeBrowser: string;
}

export function createSpace(doc: LifeboatDocument, input: NewSpace, now: number): Space {
  const space: Space = {
    id: newId(),
    name: uniqueSpaceName(doc, cleanName(input.name, 'A Space')),
    color: assertColor(input.color ?? (SPACE_PALETTE[doc.spaces.length % SPACE_PALETTE.length] as string)),
    icon: input.icon ?? null,
    homeBrowser: input.homeBrowser,
    profile: null,
    profileName: null,
    archivePeriod: input.archivePeriod ?? '12h',
    order: nextOrder(doc.spaces),
    updatedAt: toTime(now),
  };
  doc.spaces.push(space);
  return space;
}

export type SpacePatch = Partial<Pick<Space, 'name' | 'color' | 'icon' | 'archivePeriod'>>;

export function updateSpace(doc: LifeboatDocument, id: Id, patch: SpacePatch, now: number): Space {
  const space = findSpace(doc, id);
  if (!space) throw new LifeboatError('noSpace', 'That Space no longer exists.');
  if (patch.name !== undefined) space.name = uniqueSpaceName(doc, cleanName(patch.name, 'A Space'), id);
  if (patch.color !== undefined) space.color = assertColor(patch.color);
  if (patch.icon !== undefined) space.icon = patch.icon?.trim() ? patch.icon.trim() : null;
  if (patch.archivePeriod !== undefined) space.archivePeriod = patch.archivePeriod;
  return touch(space, now);
}

/** Moves a Space to `index` in the switcher (0 is first). */
export function reorderSpace(doc: LifeboatDocument, id: Id, index: number, now: number): void {
  const space = findSpace(doc, id);
  if (!space) throw new LifeboatError('noSpace', 'That Space no longer exists.');
  const others = spacesInOrder(doc).filter((s) => s.id !== id);
  space.order = orderForIndex(others, index);
  touch(space, now);
}

export interface RemovedRecords {
  spaces: Space[];
  items: Item[];
  rules: Rule[];
}

/**
 * Deletes a Space with everything pinned in it. The caller archives and closes
 * the Space's open tabs first (F3 requirement 8). Returns what was removed, so
 * the deletion can be undone.
 */
export function deleteSpace(doc: LifeboatDocument, id: Id, now: number): RemovedRecords {
  const space = findSpace(doc, id);
  if (!space) throw new LifeboatError('noSpace', 'That Space no longer exists.');
  if (doc.spaces.length <= 1) {
    throw new LifeboatError('lastSpace', 'This is your only Space. Create another one before deleting it.');
  }
  const items = doc.items.filter((i) => i.spaceId === id);
  doc.spaces = doc.spaces.filter((s) => s.id !== id);
  doc.items = doc.items.filter((i) => i.spaceId !== id);
  addTombstone(doc, id, now);
  for (const item of items) addTombstone(doc, item.id, now);
  // Rules that pointed at the Space are kept: routing skips a rule whose Space
  // is gone, and they work again if the deletion is undone.
  return { spaces: [space], items, rules: [] };
}

/** Puts back records removed by a delete, for Undo. Ids already present are left alone. */
export function restoreRecords(doc: LifeboatDocument, removed: Partial<RemovedRecords>, now: number): void {
  const restored: Id[] = [];
  for (const space of removed.spaces ?? []) {
    if (doc.spaces.some((s) => s.id === space.id)) continue;
    doc.spaces.push(touch({ ...space, name: uniqueSpaceName(doc, space.name) }, now));
    restored.push(space.id);
  }
  for (const item of removed.items ?? []) {
    if (doc.items.some((i) => i.id === item.id)) continue;
    const copy = { ...item };
    if (copy.spaceId && !findSpace(doc, copy.spaceId)) continue;
    if (copy.parentId && !doc.items.some((i) => i.id === copy.parentId) && !(removed.items ?? []).some((i) => i.id === copy.parentId)) {
      copy.parentId = null;
    }
    doc.items.push(touch(copy, now));
    restored.push(item.id);
  }
  for (const rule of removed.rules ?? []) {
    if (doc.rules.some((r) => r.id === rule.id)) continue;
    doc.rules.push(touch({ ...rule }, now));
    restored.push(rule.id);
  }
  removeTombstones(doc, restored);
}

// ───────────────────────────── items ─────────────────────────────

export interface NewItem {
  kind: ItemKind;
  /** Null for a favorite. */
  spaceId: Id | null;
  parentId?: Id | null;
  title: string;
  customTitle?: string | null;
  url?: string | null;
  secondUrl?: string | null;
  secondTitle?: string | null;
  /** Position among its new siblings; the end when left out. */
  index?: number;
}

function siblingsOf(doc: LifeboatDocument, kind: ItemKind, spaceId: Id | null, parentId: Id | null, exceptId?: Id): Item[] {
  if (kind === 'favorite') return favorites(doc).filter((i) => i.id !== exceptId);
  return childrenOf(doc, spaceId as Id, parentId).filter((i) => i.id !== exceptId);
}

function assertParent(doc: LifeboatDocument, spaceId: Id, parentId: Id | null, moving?: Item): void {
  if (parentId === null) return;
  const parent = findItem(doc, parentId);
  if (!parent || parent.kind !== 'folder' || parent.spaceId !== spaceId) {
    throw new LifeboatError('noFolder', 'That folder no longer exists.');
  }
  if (moving && (moving.id === parentId || descendantsOf(doc, moving.id).some((d) => d.id === parentId))) {
    throw new LifeboatError('cycle', 'A folder cannot be moved into itself.');
  }
  const parentLevel = levelOf(doc, parent);
  const height = moving ? folderHeight(doc, moving) : 0;
  // A folder at level N puts its contents at level N+1; folders may sit at levels 1 to 3.
  if (parentLevel + height > MAX_FOLDER_DEPTH) {
    throw new LifeboatError('tooDeep', `Folders nest at most ${MAX_FOLDER_DEPTH} levels deep.`);
  }
}

export function createItem(doc: LifeboatDocument, input: NewItem, now: number): Item {
  const isFavorite = input.kind === 'favorite';
  const spaceId = isFavorite ? null : input.spaceId;
  const parentId = isFavorite ? null : (input.parentId ?? null);
  if (isFavorite) {
    if (favorites(doc).length >= MAX_FAVORITES) {
      throw new LifeboatError('favoritesFull', `Favorites holds up to ${MAX_FAVORITES}. Remove one to add another.`);
    }
  } else {
    if (!spaceId || !findSpace(doc, spaceId)) throw new LifeboatError('noSpace', 'That Space no longer exists.');
    assertParent(doc, spaceId, parentId, input.kind === 'folder' ? ({ kind: 'folder', id: '' } as Item) : undefined);
  }
  if (input.kind !== 'folder' && !input.url) throw new LifeboatError('noAddress', 'There is no address to save.');
  if (input.kind === 'folder') cleanName(input.title, 'A folder');

  const siblings = siblingsOf(doc, input.kind, spaceId, parentId);
  const item: Item = {
    id: newId(),
    spaceId,
    parentId,
    kind: input.kind,
    title: input.kind === 'folder' ? input.title.trim() : input.title || (input.url as string),
    customTitle: input.customTitle?.trim() ? input.customTitle.trim() : null,
    url: input.kind === 'folder' ? null : (input.url as string),
    order: input.index === undefined ? nextOrder(siblings) : orderForIndex(siblings, input.index),
    updatedAt: toTime(now),
  };
  if (input.kind === 'splitPair') {
    item.secondUrl = input.secondUrl ?? null;
    item.secondTitle = input.secondTitle ?? null;
  }
  if (input.kind === 'folder') item.collapsed = false;
  doc.items.push(item);
  return item;
}

export type ItemPatch = Partial<Pick<Item, 'title' | 'customTitle' | 'url' | 'secondUrl' | 'secondTitle' | 'icon' | 'collapsed' | 'peekDisabled'>>;

export function updateItem(doc: LifeboatDocument, id: Id, patch: ItemPatch, now: number): Item {
  const item = findItem(doc, id);
  if (!item) throw new LifeboatError('noItem', 'That item no longer exists.');
  if (patch.title !== undefined) {
    item.title = item.kind === 'folder' ? cleanName(patch.title, 'A folder') : patch.title;
  }
  if (patch.customTitle !== undefined) {
    const custom = patch.customTitle?.trim();
    item.customTitle = custom && custom !== item.title ? custom : null;
  }
  if (patch.url !== undefined && item.kind !== 'folder') {
    if (!patch.url) throw new LifeboatError('noAddress', 'There is no address to save.');
    item.url = patch.url;
  }
  if (patch.secondUrl !== undefined) item.secondUrl = patch.secondUrl;
  if (patch.secondTitle !== undefined) item.secondTitle = patch.secondTitle;
  if (patch.icon !== undefined) item.icon = patch.icon?.trim() ? patch.icon.trim() : null;
  if (patch.collapsed !== undefined) item.collapsed = patch.collapsed;
  if (patch.peekDisabled !== undefined) item.peekDisabled = patch.peekDisabled;
  return touch(item, now);
}

/**
 * Renames an item. A folder's name is its title. For anything else the name is
 * a custom title, which wins over the page title and survives page title
 * changes (F4 requirement 7). An empty name removes the custom title.
 */
export function renameItem(doc: LifeboatDocument, id: Id, name: string, now: number): Item {
  const item = findItem(doc, id);
  if (!item) throw new LifeboatError('noItem', 'That item no longer exists.');
  return item.kind === 'folder' ? updateItem(doc, id, { title: name }, now) : updateItem(doc, id, { customTitle: name }, now);
}

/** Records the page title last seen for an item's tab. Never touches a custom title. */
export function recordPageTitle(doc: LifeboatDocument, id: Id, title: string): boolean {
  const item = findItem(doc, id);
  if (!item || item.kind === 'folder' || !title || item.title === title) return false;
  // Deliberately not stamped: a page retitling itself is not an edit by the
  // user, and must not make this copy "later" than a rename made elsewhere.
  item.title = title;
  return true;
}

export interface MoveTarget {
  /** Destination Space; ignored for a favorite. */
  spaceId?: Id | null;
  parentId?: Id | null;
  /** Position among the destination's items; the end when left out. */
  index?: number;
  /** Turns a pin into a favorite or a favorite into a pin. */
  kind?: 'favorite' | 'pin';
}

/** Reorders an item, files it into a folder, or moves it to another Space or zone. */
export function moveItem(doc: LifeboatDocument, id: Id, target: MoveTarget, now: number): Item {
  const item = findItem(doc, id);
  if (!item) throw new LifeboatError('noItem', 'That item no longer exists.');
  const kind: ItemKind = target.kind && item.kind !== 'folder' && item.kind !== 'splitPair' ? target.kind : item.kind;

  if (kind === 'favorite') {
    if (item.kind !== 'favorite' && favorites(doc).length >= MAX_FAVORITES) {
      throw new LifeboatError('favoritesFull', `Favorites holds up to ${MAX_FAVORITES}. Remove one to add another.`);
    }
    const siblings = siblingsOf(doc, 'favorite', null, null, id);
    item.kind = 'favorite';
    item.spaceId = null;
    item.parentId = null;
    item.order = target.index === undefined ? nextOrder(siblings) : orderForIndex(siblings, target.index);
    return touch(item, now);
  }

  const spaceId = target.spaceId ?? item.spaceId ?? null;
  if (!spaceId || !findSpace(doc, spaceId)) throw new LifeboatError('noSpace', 'That Space no longer exists.');
  const parentId = target.parentId === undefined ? (target.spaceId && target.spaceId !== item.spaceId ? null : (item.parentId ?? null)) : target.parentId;
  assertParent(doc, spaceId, parentId, item);

  const siblings = siblingsOf(doc, kind, spaceId, parentId, id);
  const movedSpace = item.spaceId !== spaceId;
  item.kind = kind;
  item.spaceId = spaceId;
  item.parentId = parentId;
  item.order = target.index === undefined ? nextOrder(siblings) : orderForIndex(siblings, target.index);
  touch(item, now);
  if (movedSpace) {
    for (const child of descendantsOf(doc, id)) {
      child.spaceId = spaceId;
      touch(child, now);
    }
  }
  return item;
}

/** Deletes an item; a folder goes with everything inside it. Returns what was removed. */
export function deleteItem(doc: LifeboatDocument, id: Id, now: number): RemovedRecords {
  const item = findItem(doc, id);
  if (!item) throw new LifeboatError('noItem', 'That item no longer exists.');
  const removed = [item, ...descendantsOf(doc, id)];
  const gone = new Set(removed.map((i) => i.id));
  doc.items = doc.items.filter((i) => !gone.has(i.id));
  for (const each of removed) addTombstone(doc, each.id, now);
  return { spaces: [], items: removed, rules: [] };
}

/**
 * Deletes a folder and keeps what was in it (build document X5.5): its items
 * move up into the folder's place, in their order. Returns the folder that was
 * removed and the moved items as they were, which is what Undo needs.
 */
export function dissolveFolder(doc: LifeboatDocument, id: Id, now: number): { removed: RemovedRecords; before: Item[] } {
  const folder = findItem(doc, id);
  if (!folder) throw new LifeboatError('noItem', 'That item no longer exists.');
  if (folder.kind !== 'folder' || !folder.spaceId) return { removed: deleteItem(doc, id, now), before: [] };
  const parentId = folder.parentId ?? null;
  const children = childrenOf(doc, folder.spaceId, folder.id);
  const before = children.map((child) => ({ ...child }));
  const at = childrenOf(doc, folder.spaceId, parentId).findIndex((sibling) => sibling.id === folder.id);
  children.forEach((child, offset) => {
    moveItem(doc, child.id, { parentId, index: at + 1 + offset }, now);
  });
  return { removed: deleteItem(doc, id, now), before };
}

/** Puts items back where they were before a folder was dissolved, for Undo. Items that are gone are skipped. */
export function restorePlacement(doc: LifeboatDocument, before: readonly Item[], now: number): void {
  for (const was of before) {
    const item = findItem(doc, was.id);
    if (!item) continue;
    if (was.parentId && !findItem(doc, was.parentId)) continue;
    item.parentId = was.parentId ?? null;
    item.order = was.order;
    touch(item, now);
  }
}

/** The favorite or pin in `spaceId` (or any favorite) saved at this address. */
export function itemForAddress(doc: LifeboatDocument, url: string, spaceId: Id | null): Item | undefined {
  const wanted = normalizeUrl(url);
  if (!wanted) return undefined;
  return (
    doc.items.find((i) => i.kind === 'pin' && i.spaceId === spaceId && normalizeUrl(i.url) === wanted) ??
    doc.items.find((i) => i.kind === 'favorite' && normalizeUrl(i.url) === wanted)
  );
}

// ───────────────────────────── rules ─────────────────────────────

export type NewRule = Pick<Rule, 'matchType' | 'matchValue' | 'destinationKind'> & Partial<Pick<Rule, 'destinationValue' | 'enabled' | 'sourceApp'>>;

function assertRule(doc: LifeboatDocument, rule: Pick<Rule, 'matchValue' | 'sourceApp' | 'destinationKind' | 'destinationValue'>): void {
  if (rule.matchValue === '' && !rule.sourceApp) throw new LifeboatError('emptyRule', 'A rule needs something to match.');
  if (rule.destinationKind === 'space' && !findSpace(doc, rule.destinationValue)) {
    throw new LifeboatError('noSpace', 'Choose a Space for this rule.');
  }
}

export function createRule(doc: LifeboatDocument, input: NewRule, now: number): Rule {
  const rule: Rule = {
    id: newId(),
    matchType: input.matchType,
    // A host typed as an address, or with `www.` or `*.`, is saved as the bare host (X8).
    matchValue: ruleValueForSaving(input.matchType, input.matchValue),
    sourceApp: input.sourceApp ?? null,
    destinationKind: input.destinationKind,
    destinationValue: input.destinationKind === 'miniWindow' ? null : (input.destinationValue ?? null),
    enabled: input.enabled ?? true,
    order: nextOrder(doc.rules),
    updatedAt: toTime(now),
  };
  assertRule(doc, rule);
  doc.rules.push(rule);
  return rule;
}

export type RulePatch = Partial<Pick<Rule, 'matchType' | 'matchValue' | 'destinationKind' | 'destinationValue' | 'enabled'>>;

export function updateRule(doc: LifeboatDocument, id: Id, patch: RulePatch, now: number): Rule {
  const rule = doc.rules.find((r) => r.id === id);
  if (!rule) throw new LifeboatError('noRule', 'That rule no longer exists.');
  const next = { ...rule, ...patch };
  if (patch.matchValue !== undefined || patch.matchType !== undefined) next.matchValue = ruleValueForSaving(next.matchType, next.matchValue);
  if (next.destinationKind === 'miniWindow') next.destinationValue = null;
  // Switching a rule on or off is always allowed, even when its Space is gone.
  if (Object.keys(patch).some((key) => key !== 'enabled')) assertRule(doc, next);
  Object.assign(rule, next);
  return touch(rule, now);
}

export function reorderRule(doc: LifeboatDocument, id: Id, index: number, now: number): void {
  const rule = doc.rules.find((r) => r.id === id);
  if (!rule) throw new LifeboatError('noRule', 'That rule no longer exists.');
  rule.order = orderForIndex(sortedByOrder(doc.rules.filter((r) => r.id !== id)), index);
  touch(rule, now);
}

export function deleteRule(doc: LifeboatDocument, id: Id, now: number): RemovedRecords {
  const rule = doc.rules.find((r) => r.id === id);
  if (!rule) throw new LifeboatError('noRule', 'That rule no longer exists.');
  doc.rules = doc.rules.filter((r) => r.id !== id);
  addTombstone(doc, id, now);
  return { spaces: [], items: [], rules: [rule] };
}

// ───────────────────────────── Boosts ─────────────────────────────

/** Stamps a Boost after a change. The Boosts feature module owns the rest. */
export function touchBoost(doc: LifeboatDocument, id: Id, now: number): Boost | undefined {
  const boost = doc.boosts.find((b) => b.id === id);
  return boost ? touch(boost, now) : undefined;
}

// ───────────────────────────── settings ─────────────────────────────

/**
 * Sets one setting. The settings object only ever holds keys the user has set,
 * so "a key the device has never changed from the default" (the Merge rule) is
 * simply a key that is absent.
 */
export function setSetting<K extends keyof Settings & string>(doc: LifeboatDocument, key: K, value: Settings[K]): void {
  doc.settings[key] = value;
}

export function setModule(doc: LifeboatDocument, id: ModuleId, on: boolean): void {
  doc.settings.modules = { ...(doc.settings.modules ?? {}), [id]: on };
}

export function setShortcut(doc: LifeboatDocument, commandId: string, shortcut: string): void {
  doc.settings.shortcuts = { ...(doc.settings.shortcuts ?? {}), [commandId]: shortcut };
}

// ───────────────────────────── whole-document undo ─────────────────────────────

/**
 * Puts the document back to `snapshot`, as Undo of an import does (constitution
 * 8). It is a change made here and now, so the paired app and a later Merge
 * must see it as the latest word:
 *  - a record that differs from what is there now (or is missing) comes back
 *    with `updatedAt` set to now;
 *  - a record that is there now but not in the snapshot (the import added it)
 *    is deleted and leaves a tombstone;
 *  - tombstones for records that live again are dropped.
 * Settings and the routing fallback are taken from the snapshot; the storage
 * layer stamps the settings that changed.
 */
export function restoreDocumentSnapshot(doc: LifeboatDocument, snapshot: LifeboatDocument, now: number): void {
  const stamp = toTime(now);
  const current = new Map<Id, unknown>([...doc.spaces, ...doc.items, ...doc.rules, ...doc.boosts].map((record) => [record.id, record]));
  const back = <T extends { id: Id; updatedAt?: string }>(list: readonly T[]): T[] =>
    list.map((record) => {
      const copy = structuredClone(record);
      const present = current.get(record.id);
      if (present === undefined || JSON.stringify(present) !== JSON.stringify(record)) copy.updatedAt = stamp;
      return copy;
    });
  const spaces = back(snapshot.spaces);
  const items = back(snapshot.items);
  const rules = back(snapshot.rules);
  const boosts = back(snapshot.boosts);
  const living = new Set<Id>([...spaces, ...items, ...rules, ...boosts].map((record) => record.id));
  const removed = [...current.keys()].filter((id) => !living.has(id));

  for (const key of Object.keys(doc)) delete doc[key];
  Object.assign(doc, structuredClone(snapshot), { spaces, items, rules, boosts });
  doc.tombstones = doc.tombstones.filter((tombstone) => !living.has(tombstone.id));
  for (const id of removed) addTombstone(doc, id, now);
}
