/**
 * The backup and transfer file (F9): reading with a verdict, exporting, and
 * importing with Replace or Merge, exactly as shared/schema/README.md and
 * shared/fixtures/backup describe. Pure: the storage layer applies the result.
 */
import schemaJson from '@shared/schema/backup.schema.json';
import { addTombstone, SPACE_PALETTE } from './document';
import type { JsonSchema, SchemaIssue } from './json-schema';
import { SchemaValidator } from './json-schema';
import type { ArchiveEntry, BackupFile, Boost, Id, Item, LifeboatDocument, Rule, Settings, Space, Tombstone } from './model';
import { BACKUP_FORMAT, MAX_FAVORITES, SCHEMA_VERSION } from './model';
import { normalizeUrl } from './url';
import { clone, isRecord, nextOrder, sortedByOrder, timeOrOldest, toTime } from './util';

export const backupSchema = schemaJson as JsonSchema;
const validator = new SchemaValidator(backupSchema);

export const NEWER_VERSION_MESSAGE = 'This file was made by a newer version of Lifeboat. Update Lifeboat and try again.';

export type BackupRefusal = 'notJson' | 'wrongFormat' | 'newerVersion' | 'wrongShape' | 'danglingReference';

export const BACKUP_REFUSAL_MESSAGES: Record<BackupRefusal, string> = {
  notJson: 'This file could not be read: it is not complete JSON. It may have been cut off while copying. Nothing was changed.',
  wrongFormat: 'This is not a Lifeboat backup file. Choose a file whose name ends in .lifeboat.json. Nothing was changed.',
  newerVersion: NEWER_VERSION_MESSAGE,
  wrongShape: 'This backup file is damaged: part of it is missing or has the wrong form. Nothing was changed.',
  danglingReference: 'This backup file is damaged: an item points at a Space or folder that is not in the file. Nothing was changed.',
};

export interface BackupCounts {
  spaces: number;
  favorites: number;
  pins: number;
  folders: number;
  splitPairs: number;
  rules: number;
  boosts: number;
  archive: number;
  tombstones: number;
}

export type BackupReadOutcome =
  | {
      ok: true;
      file: BackupFile;
      counts: BackupCounts;
      /** Sites of Boosts stored with their JavaScript on; an import turns each off. */
      javascriptTurnedOff: string[];
    }
  | { ok: false; reason: BackupRefusal; message: string; issues: SchemaIssue[] };

function refused(reason: BackupRefusal, issues: SchemaIssue[] = []): BackupReadOutcome {
  return { ok: false, reason, message: BACKUP_REFUSAL_MESSAGES[reason], issues };
}

export function countBackup(file: Pick<BackupFile, 'spaces' | 'items' | 'rules' | 'boosts' | 'archive' | 'tombstones'>): BackupCounts {
  const kinds = (kind: string): number => file.items.filter((i) => i.kind === kind).length;
  return {
    spaces: file.spaces.length,
    favorites: kinds('favorite'),
    pins: kinds('pin'),
    folders: kinds('folder'),
    splitPairs: kinds('splitPair'),
    rules: file.rules.length,
    boosts: file.boosts?.length ?? 0,
    archive: file.archive?.length ?? 0,
    tombstones: file.tombstones?.length ?? 0,
  };
}

/** Upgrades an older file in memory. Version 1 is the first, so there is nothing to do yet. */
function upgrade(file: BackupFile): BackupFile {
  // When the schema reaches version 2, add `if (file.version < 2) { … }` here.
  return file;
}

function danglingIssues(file: BackupFile): SchemaIssue[] {
  const issues: SchemaIssue[] = [];
  const spaceIds = new Set(file.spaces.map((s) => s.id));
  const folders = new Map(file.items.filter((i) => i.kind === 'folder').map((i) => [i.id, i]));
  file.items.forEach((item, index) => {
    const spaceId = item.spaceId ?? null;
    if (spaceId !== null && !spaceIds.has(spaceId)) {
      issues.push({ path: `/items/${index}/spaceId`, message: 'names a Space that is not in the file' });
    }
    const parentId = item.parentId ?? null;
    if (parentId !== null) {
      const parent = folders.get(parentId);
      if (!parent || (parent.spaceId ?? null) !== spaceId) {
        issues.push({ path: `/items/${index}/parentId`, message: 'names a folder that is not in the same Space in the file' });
      }
    }
  });
  return issues;
}

/**
 * Reads a backup file and gives a verdict. The tests run in the order the
 * fixtures fix, and the first that applies wins: notJson, wrongFormat,
 * newerVersion, wrongShape, danglingReference.
 */
export function readBackup(input: Uint8Array | ArrayBuffer | string): BackupReadOutcome {
  let text: string;
  if (typeof input === 'string') text = input;
  else {
    try {
      text = new TextDecoder('utf-8', { fatal: true }).decode(input);
    } catch {
      return refused('notJson');
    }
  }
  if (text.charCodeAt(0) === 0xfeff) text = text.slice(1);
  let value: unknown;
  try {
    value = JSON.parse(text);
  } catch {
    return refused('notJson');
  }
  if (!isRecord(value) || value.format !== BACKUP_FORMAT) return refused('wrongFormat');
  if (typeof value.version === 'number' && Number.isInteger(value.version) && value.version > SCHEMA_VERSION) {
    return refused('newerVersion');
  }
  const issues = validator.validate(value);
  if (issues.length > 0) return refused('wrongShape', issues);
  const file = upgrade(value as unknown as BackupFile);
  const dangling = danglingIssues(file);
  if (dangling.length > 0) return refused('danglingReference', dangling);
  return {
    ok: true,
    file,
    counts: countBackup(file),
    javascriptTurnedOff: (file.boosts ?? []).filter((b) => b.javascriptEnabled === true).map((b) => b.site),
  };
}

/** Schema problems in a document about to be written; an empty list means it is valid. */
export function validateBackup(file: unknown): SchemaIssue[] {
  return validator.validate(file);
}

// ───────────────────────────── export ─────────────────────────────

export interface ExportOptions {
  now: number;
  appVersion: string;
  /** Written only when the user asked for the archive. */
  archive?: readonly ArchiveEntry[] | null;
}

const DEVICE_ONLY_KEYS = ['exportedAt', 'app', 'archive'] as const;

export function exportBackup(doc: LifeboatDocument, options: ExportOptions): BackupFile {
  const copy = clone(doc) as Record<string, unknown>;
  for (const key of DEVICE_ONLY_KEYS) delete copy[key];
  const { format: _format, version: _version, spaces, items, rules, routingFallback, boosts, settings, tombstones, ...unknown } = copy as unknown as LifeboatDocument;
  const file: BackupFile = {
    format: BACKUP_FORMAT,
    version: SCHEMA_VERSION,
    exportedAt: toTime(options.now),
    app: { product: 'extension', version: options.appVersion },
    ...unknown,
    spaces,
    items,
    rules,
    routingFallback,
    boosts,
    settings,
    tombstones,
  };
  if (options.archive) file.archive = options.archive.map((entry) => ({ ...entry }));
  return file;
}

/** `Lifeboat-YYYY-MM-DD.lifeboat.json`, dated in the user's own time zone. */
export function backupFileName(now: number): string {
  const date = new Date(now);
  const pad = (n: number): string => String(n).padStart(2, '0');
  return `Lifeboat-${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}.lifeboat.json`;
}

export function serializeBackup(file: BackupFile): string {
  return `${JSON.stringify(file, null, 2)}\n`;
}

// ───────────────────────────── import ─────────────────────────────

export interface ImportOutcome {
  doc: LifeboatDocument;
  /** The file's archive entries; the caller adds them, skipping ids already present. */
  archive: ArchiveEntry[];
  /** Ids of device records the import removed, in the order they were removed. */
  deletedIds: Id[];
  /** Device Spaces the import removed. Their open tabs are archived before the result is stored. */
  deletedSpaceIds: Id[];
}

/** A Boost that has just been imported never arrives with its JavaScript running. */
function disarm(boost: Boost): Boost {
  return boost.javascriptEnabled === true ? { ...boost, javascriptEnabled: false } : boost;
}

function unknownTopLevel(source: Record<string, unknown>): Record<string, unknown> {
  const known = new Set(['format', 'version', 'exportedAt', 'app', 'spaces', 'items', 'rules', 'routingFallback', 'boosts', 'settings', 'archive', 'tombstones']);
  const extra: Record<string, unknown> = {};
  for (const [key, value] of Object.entries(source)) if (!known.has(key)) extra[key] = value;
  return extra;
}

function mergeTombstones(lists: readonly (readonly Tombstone[])[], livingIds: ReadonlySet<Id>): Tombstone[] {
  const byId = new Map<Id, Tombstone>();
  for (const list of lists) {
    for (const tombstone of list) {
      if (livingIds.has(tombstone.id)) continue;
      const existing = byId.get(tombstone.id);
      if (!existing || timeOrOldest(tombstone.deletedAt) > timeOrOldest(existing.deletedAt)) byId.set(tombstone.id, { ...tombstone });
    }
  }
  return [...byId.values()];
}

function livingIds(doc: Pick<LifeboatDocument, 'spaces' | 'items' | 'rules' | 'boosts'>): Set<Id> {
  return new Set([...doc.spaces, ...doc.items, ...doc.rules, ...doc.boosts].map((record) => record.id));
}

/**
 * Replace: the file's Spaces, items, rules, fallback, Boosts and settings
 * replace the device's. The device's archive is kept; the file's entries are
 * added to it by the caller.
 */
export function applyReplace(device: LifeboatDocument, file: BackupFile, now: number): ImportOutcome {
  const incoming = clone(file);
  const doc: LifeboatDocument = {
    ...unknownTopLevel(incoming),
    format: BACKUP_FORMAT,
    version: SCHEMA_VERSION,
    spaces: incoming.spaces,
    items: incoming.items,
    rules: incoming.rules,
    routingFallback: incoming.routingFallback,
    boosts: (incoming.boosts ?? []).map(disarm),
    settings: incoming.settings,
    tombstones: [],
  };
  const living = livingIds(doc);
  const removed = [...device.spaces, ...device.items, ...device.rules, ...device.boosts].filter((record) => !living.has(record.id));
  // Records the Replace removed are remembered as deleted, so a later Merge or
  // a paired app does not bring them back.
  const removedAt = toTime(now);
  doc.tombstones = mergeTombstones(
    [device.tombstones, incoming.tombstones ?? [], removed.map((record) => ({ id: record.id, deletedAt: removedAt }))],
    living,
  );
  return {
    doc,
    archive: incoming.archive ?? [],
    deletedIds: removed.map((record) => record.id),
    deletedSpaceIds: device.spaces.filter((space) => !living.has(space.id)).map((space) => space.id),
  };
}

function later(file: { updatedAt?: string }, device: { updatedAt?: string }): boolean {
  // A missing updatedAt counts as the oldest. A tie leaves the device as it is.
  return timeOrOldest(file.updatedAt) > timeOrOldest(device.updatedAt);
}

function sameText(a: string | null | undefined, b: string | null | undefined): boolean {
  return (a ?? '').trim().toLowerCase() === (b ?? '').trim().toLowerCase();
}

/**
 * Merge, per shared/schema/README.md "Import: Merge". Points the contract
 * leaves open are decided here and listed in the extension's README:
 *  - a matched record keeps the device's id and its place (`order`); every
 *    other field comes from whichever copy has the later `updatedAt`;
 *  - equal or missing times on both sides leave the device's copy as it is;
 *  - a tombstone for a Space removes its items with it; a tombstone for a
 *    folder removes the folder and moves its contents up one level;
 *  - a record the device deleted later than the file's copy was changed stays deleted;
 *  - `shortcuts` and `modules` merge key by key; the device's fallback is kept;
 *  - favorites beyond 12 become pinned tabs at the end of the first Space.
 */
export function applyMerge(device: LifeboatDocument, file: BackupFile, now: number): ImportOutcome {
  const doc = clone(device);
  const incoming = clone(file);
  const deletedIds: Id[] = [];
  const deletedSpaceIds: Id[] = [];

  // 1. Tombstones from the file delete device records they are later than.
  const incomingIds = new Set([...incoming.spaces, ...incoming.items, ...incoming.rules, ...(incoming.boosts ?? [])].map((r) => r.id));
  for (const tombstone of incoming.tombstones ?? []) {
    if (incomingIds.has(tombstone.id)) continue; // The file still holds the record: the record wins.
    const deletedAt = timeOrOldest(tombstone.deletedAt);
    const isLater = (record: { updatedAt?: string }): boolean => deletedAt > timeOrOldest(record.updatedAt);

    const space = doc.spaces.find((s) => s.id === tombstone.id);
    if (space && isLater(space) && doc.spaces.length > 1) {
      doc.spaces = doc.spaces.filter((s) => s.id !== space.id);
      deletedIds.push(space.id);
      deletedSpaceIds.push(space.id);
      for (const item of doc.items.filter((i) => i.spaceId === space.id)) {
        deletedIds.push(item.id);
        addTombstone(doc, item.id, now);
      }
      doc.items = doc.items.filter((i) => i.spaceId !== space.id);
      continue;
    }
    const item = doc.items.find((i) => i.id === tombstone.id);
    if (item && isLater(item)) {
      for (const child of doc.items) if (child.parentId === item.id) child.parentId = item.parentId ?? null;
      doc.items = doc.items.filter((i) => i.id !== item.id);
      deletedIds.push(item.id);
      continue;
    }
    const rule = doc.rules.find((r) => r.id === tombstone.id);
    if (rule && isLater(rule)) {
      doc.rules = doc.rules.filter((r) => r.id !== rule.id);
      deletedIds.push(rule.id);
      continue;
    }
    const boost = doc.boosts.find((b) => b.id === tombstone.id);
    if (boost && isLater(boost)) {
      doc.boosts = doc.boosts.filter((b) => b.id !== boost.id);
      deletedIds.push(boost.id);
    }
  }

  /** Whether the device deleted this id later than the file's copy was changed. */
  const deletedOnDevice = (record: { id: Id; updatedAt?: string }): boolean => {
    const tombstone = doc.tombstones.find((t) => t.id === record.id);
    return tombstone !== undefined && timeOrOldest(tombstone.deletedAt) > timeOrOldest(record.updatedAt);
  };

  // 2. Spaces: same id, then same name.
  const spaceMap = new Map<Id, Id>();
  const matchedSpaces = new Set<Id>();
  const droppedSpaces = new Set<Id>();
  for (const theirs of sortedByOrder(incoming.spaces)) {
    let mine = doc.spaces.find((s) => s.id === theirs.id);
    if (!mine) mine = sortedByOrder(doc.spaces).find((s) => !matchedSpaces.has(s.id) && sameText(s.name, theirs.name));
    if (mine) {
      matchedSpaces.add(mine.id);
      spaceMap.set(theirs.id, mine.id);
      if (later(theirs, mine)) Object.assign(mine, { ...theirs, id: mine.id, order: mine.order } satisfies Space);
      continue;
    }
    if (deletedOnDevice(theirs)) {
      droppedSpaces.add(theirs.id);
      continue;
    }
    spaceMap.set(theirs.id, theirs.id);
    matchedSpaces.add(theirs.id);
    doc.spaces.push({ ...theirs, order: nextOrder(doc.spaces) });
  }
  const mapSpace = (id: Id | null | undefined): Id | null => (id ? (spaceMap.get(id) ?? id) : null);

  // 3. Items: same id; folders top-down by Space, parent and title; then
  //    favorites, pins and split pairs by kind, Space and normalised address.
  const itemMap = new Map<Id, Id>();
  const matchedItems = new Set<Id>();
  const theirItems = sortedByOrder(incoming.items).filter((i) => !(i.spaceId && droppedSpaces.has(i.spaceId)));
  const theirById = new Map(theirItems.map((i) => [i.id, i]));
  const pending = new Set<Id>(theirItems.map((i) => i.id));

  for (const theirs of theirItems) {
    const mine = doc.items.find((i) => i.id === theirs.id);
    if (mine) {
      itemMap.set(theirs.id, mine.id);
      matchedItems.add(mine.id);
      pending.delete(theirs.id);
    }
  }

  const depthInFile = (item: Item): number => {
    let depth = 0;
    let parent = item.parentId ? theirById.get(item.parentId) : undefined;
    const seen = new Set<Id>();
    while (parent && !seen.has(parent.id)) {
      seen.add(parent.id);
      depth++;
      parent = parent.parentId ? theirById.get(parent.parentId) : undefined;
    }
    return depth;
  };
  const theirFolders = theirItems.filter((i) => i.kind === 'folder' && pending.has(i.id)).sort((a, b) => depthInFile(a) - depthInFile(b));
  for (const theirs of theirFolders) {
    const spaceId = mapSpace(theirs.spaceId);
    const theirParent = theirs.parentId ?? null;
    // A folder inside a folder that did not match cannot match either.
    if (theirParent !== null && !itemMap.has(theirParent)) continue;
    const parentId = theirParent === null ? null : (itemMap.get(theirParent) as Id);
    const mine = sortedByOrder(doc.items).find(
      (i) => i.kind === 'folder' && !matchedItems.has(i.id) && (i.spaceId ?? null) === spaceId && (i.parentId ?? null) === parentId && sameText(i.title, theirs.title),
    );
    if (mine) {
      itemMap.set(theirs.id, mine.id);
      matchedItems.add(mine.id);
      pending.delete(theirs.id);
    }
  }

  for (const theirs of theirItems) {
    if (!pending.has(theirs.id) || theirs.kind === 'folder') continue;
    const url = normalizeUrl(theirs.url);
    const second = normalizeUrl(theirs.secondUrl);
    const spaceId = mapSpace(theirs.spaceId);
    const mine = sortedByOrder(doc.items).find((i) => {
      if (matchedItems.has(i.id) || i.kind !== theirs.kind || normalizeUrl(i.url) !== url) return false;
      if (theirs.kind === 'favorite') return true;
      if ((i.spaceId ?? null) !== spaceId) return false;
      return theirs.kind !== 'splitPair' || normalizeUrl(i.secondUrl) === second;
    });
    if (mine) {
      itemMap.set(theirs.id, mine.id);
      matchedItems.add(mine.id);
      pending.delete(theirs.id);
    }
  }

  // New items keep the file's id, so a later Merge of the same file matches by id.
  const skippedItems = new Set<Id>();
  for (const theirs of theirItems) {
    if (!pending.has(theirs.id)) continue;
    if (deletedOnDevice(theirs)) skippedItems.add(theirs.id);
    else itemMap.set(theirs.id, theirs.id);
  }
  const mapParent = (id: Id | null | undefined): Id | null => {
    let current = id ?? null;
    const seen = new Set<Id>();
    // An item inside a folder that stays deleted moves up to the nearest folder that exists.
    while (current !== null && skippedItems.has(current) && !seen.has(current)) {
      seen.add(current);
      current = theirById.get(current)?.parentId ?? null;
    }
    return current === null ? null : (itemMap.get(current) ?? null);
  };

  for (const theirs of theirItems) {
    if (pending.has(theirs.id)) continue;
    const mine = doc.items.find((i) => i.id === itemMap.get(theirs.id)) as Item;
    if (later(theirs, mine)) {
      Object.assign(mine, {
        ...theirs,
        id: mine.id,
        order: mine.order,
        spaceId: theirs.kind === 'favorite' ? null : mapSpace(theirs.spaceId),
        parentId: mapParent(theirs.parentId),
      } satisfies Item);
    }
  }

  const favoriteCount = (): number => doc.items.filter((i) => i.kind === 'favorite').length;
  const firstSpace = sortedByOrder(doc.spaces)[0];
  for (const theirs of theirItems) {
    if (!pending.has(theirs.id) || skippedItems.has(theirs.id)) continue;
    let record: Item = {
      ...theirs,
      spaceId: theirs.kind === 'favorite' ? null : mapSpace(theirs.spaceId),
      parentId: mapParent(theirs.parentId),
    };
    if (record.kind === 'favorite' && favoriteCount() >= MAX_FAVORITES) {
      // The grid is full: keep the page as a pinned tab instead of losing it.
      if (!firstSpace) continue;
      const key = normalizeUrl(record.url);
      if (doc.items.some((i) => i.kind === 'pin' && i.spaceId === firstSpace.id && normalizeUrl(i.url) === key)) continue;
      record = { ...record, kind: 'pin', spaceId: firstSpace.id, parentId: null };
    }
    const siblings = doc.items.filter(
      (i) => (record.kind === 'favorite' ? i.kind === 'favorite' : i.kind !== 'favorite' && i.spaceId === record.spaceId && (i.parentId ?? null) === (record.parentId ?? null)),
    );
    record.order = nextOrder(siblings);
    doc.items.push(record);
  }

  // 4. Rules: same id, then the same match, source app and mapped destination.
  const mapDestination = (rule: Rule): string | null =>
    rule.destinationKind === 'space' ? mapSpace(rule.destinationValue) : (rule.destinationValue ?? null);
  const matchedRules = new Set<Id>();
  for (const theirs of sortedByOrder(incoming.rules)) {
    const destinationValue = mapDestination(theirs);
    let mine = doc.rules.find((r) => r.id === theirs.id);
    if (!mine) {
      mine = sortedByOrder(doc.rules).find(
        (r) =>
          !matchedRules.has(r.id) &&
          r.matchType === theirs.matchType &&
          r.matchValue === theirs.matchValue &&
          (r.sourceApp ?? null) === (theirs.sourceApp ?? null) &&
          r.destinationKind === theirs.destinationKind &&
          (r.destinationValue ?? null) === destinationValue,
      );
    }
    if (mine) {
      matchedRules.add(mine.id);
      if (later(theirs, mine)) Object.assign(mine, { ...theirs, id: mine.id, order: mine.order, destinationValue } satisfies Rule);
      continue;
    }
    if (deletedOnDevice(theirs)) continue;
    matchedRules.add(theirs.id);
    doc.rules.push({ ...theirs, destinationValue, order: nextOrder(doc.rules) });
  }

  // 5. Boosts: same id, then same site.
  const matchedBoosts = new Set<Id>();
  for (const theirs of incoming.boosts ?? []) {
    let mine = doc.boosts.find((b) => b.id === theirs.id);
    if (!mine) mine = doc.boosts.find((b) => !matchedBoosts.has(b.id) && sameText(b.site, theirs.site));
    if (mine) {
      matchedBoosts.add(mine.id);
      // The file's script replaces the device's, so it arrives switched off.
      if (later(theirs, mine)) Object.assign(mine, { ...disarm(theirs), id: mine.id } satisfies Boost);
      continue;
    }
    if (deletedOnDevice(theirs)) continue;
    matchedBoosts.add(theirs.id);
    doc.boosts.push(disarm(theirs));
  }

  // 6. Settings: the file wins only for keys the device has never changed,
  //    which are exactly the keys the device's settings do not hold.
  doc.settings = mergeSettings(doc.settings, incoming.settings);

  // 7. Tombstones travel on, minus those whose record is alive after the Merge.
  for (const id of deletedIds) addTombstone(doc, id, now);
  doc.tombstones = mergeTombstones([doc.tombstones, incoming.tombstones ?? []], livingIds(doc));

  for (const [key, value] of Object.entries(unknownTopLevel(incoming))) if (!(key in doc)) doc[key] = value;

  return { doc, archive: incoming.archive ?? [], deletedIds, deletedSpaceIds };
}

const SETTINGS_STAMPS = 'settingsUpdatedAt';

function stampMap(settings: Settings): Record<string, string> {
  const stamps = settings[SETTINGS_STAMPS];
  return isRecord(stamps) ? (Object.fromEntries(Object.entries(stamps).filter(([, time]) => typeof time === 'string')) as Record<string, string>) : {};
}

/**
 * Settings in the file win only for keys the device does not have; `shortcuts`
 * and `modules` merge entry by entry. The stamps in `settingsUpdatedAt` follow
 * the values: the device keeps its own, and a setting taken from the file keeps
 * the file's stamp (shared/schema/README.md, Import: Replace).
 */
export function mergeSettings(device: Settings, file: Settings): Settings {
  const merged: Settings = { ...device };
  const stamps = stampMap(device);
  const fileStamps = stampMap(file);
  const taken = (stampKey: string): void => {
    if (fileStamps[stampKey] !== undefined) stamps[stampKey] = fileStamps[stampKey];
  };
  for (const [key, value] of Object.entries(file)) {
    if (key === SETTINGS_STAMPS) continue;
    if (key === 'shortcuts' || key === 'modules') {
      if (!isRecord(value)) continue;
      const mine = isRecord(device[key]) ? (device[key] as Record<string, never>) : {};
      merged[key] = { ...(value as Record<string, never>), ...mine };
      for (const entry of Object.keys(value)) if (!(entry in mine)) taken(`${key}.${entry}`);
    } else if (!(key in device)) {
      merged[key] = value;
      taken(key);
    }
  }
  if (Object.keys(stamps).length > 0) merged[SETTINGS_STAMPS] = stamps;
  else delete merged[SETTINGS_STAMPS];
  return merged;
}

// ───────────────────────────── preview ─────────────────────────────

export interface KindDelta {
  /** Records after the import. */
  total: number;
  added: number;
  changed: number;
  removed: number;
}

export interface ImportPreview {
  mode: 'merge' | 'replace';
  spaces: KindDelta;
  favorites: KindDelta;
  pins: KindDelta;
  folders: KindDelta;
  splitPairs: KindDelta;
  rules: KindDelta;
  boosts: KindDelta;
  /** Archive entries in the file that would be added to this device's archive. */
  archiveEntries: number;
  /** Sites whose Boost arrives with its JavaScript switched off. */
  javascriptTurnedOff: string[];
  /** Names of device Spaces the import removes; their open tabs are archived first. */
  removedSpaces: string[];
}

function delta<T extends { id: Id }>(before: readonly T[], after: readonly T[]): KindDelta {
  const old = new Map(before.map((record) => [record.id, record]));
  const next = new Set(after.map((record) => record.id));
  let added = 0;
  let changed = 0;
  for (const record of after) {
    const previous = old.get(record.id);
    if (!previous) added++;
    else if (JSON.stringify(previous) !== JSON.stringify(record)) changed++;
  }
  return { total: after.length, added, changed, removed: before.filter((record) => !next.has(record.id)).length };
}

/** What an import would do, worked out without changing anything (F9 requirement 2). */
export function previewImport(device: LifeboatDocument, file: BackupFile, mode: 'merge' | 'replace', now: number): ImportPreview {
  const outcome = mode === 'merge' ? applyMerge(device, file, now) : applyReplace(device, file, now);
  const ofKind = (doc: LifeboatDocument, kind: string): Item[] => doc.items.filter((i) => i.kind === kind);
  const removed = new Set(outcome.deletedSpaceIds);
  return {
    mode,
    spaces: delta(device.spaces, outcome.doc.spaces),
    favorites: delta(ofKind(device, 'favorite'), ofKind(outcome.doc, 'favorite')),
    pins: delta(ofKind(device, 'pin'), ofKind(outcome.doc, 'pin')),
    folders: delta(ofKind(device, 'folder'), ofKind(outcome.doc, 'folder')),
    splitPairs: delta(ofKind(device, 'splitPair'), ofKind(outcome.doc, 'splitPair')),
    rules: delta(device.rules, outcome.doc.rules),
    boosts: delta(device.boosts, outcome.doc.boosts),
    archiveEntries: outcome.archive.length,
    javascriptTurnedOff: (file.boosts ?? []).filter((b) => b.javascriptEnabled === true).map((b) => b.site),
    removedSpaces: device.spaces.filter((s) => removed.has(s.id)).map((s) => s.name),
  };
}

/** A Space for a device that has none, so the sidebar always has somewhere to put tabs. */
export function ensureSpace(doc: LifeboatDocument, homeBrowser: string, now: number): boolean {
  if (doc.spaces.length > 0) return false;
  doc.spaces.push({
    id: crypto.randomUUID().toLowerCase(),
    name: 'Personal',
    color: SPACE_PALETTE[0],
    icon: null,
    homeBrowser,
    profile: null,
    profileName: null,
    archivePeriod: '12h',
    order: 1,
    updatedAt: toTime(now),
  });
  return true;
}
