/**
 * How a document from the paired app is taken in (pairing protocol, "Data").
 * Once paired the app is the source of truth, but an edit made here in the
 * moment before the app's copy arrives must not be lost, so a `data.replace`
 * is merged record by record:
 *
 *   - ids are the only match key;
 *   - on both sides, the copy with the later `updatedAt` wins; equal times
 *     take the app's copy;
 *   - a tombstone later than a record's `updatedAt` deletes it, whichever
 *     side either came from; a deleted Space takes with it only its items not
 *     changed after the deletion, and tombstones them; an item changed after
 *     it brings the Space back (its tombstone goes, its `updatedAt` becomes
 *     that item's), with the folders holding the item; a deleted folder's
 *     contents move up one level;
 *   - a record only this side has, with no tombstone for it, was made here
 *     since the last exchange and is kept;
 *   - settings merge key by key, the later change winning by the stamps in
 *     `settings.settingsUpdatedAt` (an entry of `shortcuts` or `modules` is a
 *     key of its own); a key with no stamp counts as oldest, and equal stamps
 *     take the app's copy;
 *   - the routing fallback is the app's.
 *
 * The first document after pairing is different: the app has just merged the
 * two copies by the full Merge rules, matching by name and address and
 * keeping its own ids, so this side's old ids mean nothing any more.
 * `adoptDocument` takes that document whole and says which old id became
 * which new one, so open tabs keep their Space and their pinned item.
 *
 * One thing is never taken from outside this browser: a Boost's JavaScript
 * does not start running, and running code is not swapped, because another
 * program said so.
 */
import type { BackupFile, Boost, Id, Item, LifeboatDocument, Rule, Settings, Space, Tombstone } from './model';
import { normalizeUrl } from './url';
import { clone, isRecord, timeOrOldest, toTime } from './util';

type Stamped = { id: Id; updatedAt?: string };

export interface PairMergeResult {
  doc: LifeboatDocument;
  /** Spaces this merge removes: their open tabs are archived before the document is written. */
  deletedSpaceIds: Id[];
  /** Boosts whose JavaScript the incoming copy wanted running and this browser kept off. */
  disarmedBoostIds: Id[];
}

function latestTombstones(lists: readonly (readonly Tombstone[])[]): Map<Id, Tombstone> {
  const byId = new Map<Id, Tombstone>();
  for (const list of lists) {
    for (const tombstone of list) {
      const existing = byId.get(tombstone.id);
      if (!existing || timeOrOldest(tombstone.deletedAt) > timeOrOldest(existing.deletedAt)) byId.set(tombstone.id, { ...tombstone });
    }
  }
  return byId;
}

function mergeRecords<T extends Stamped>(local: readonly T[], incoming: readonly T[], tombstones: Map<Id, Tombstone>): T[] {
  const mine = new Map(local.map((record) => [record.id, record]));
  const out: T[] = [];
  const seen = new Set<Id>();
  const alive = (record: T): boolean => {
    const tombstone = tombstones.get(record.id);
    return !tombstone || timeOrOldest(tombstone.deletedAt) <= timeOrOldest(record.updatedAt);
  };
  for (const theirs of incoming) {
    if (seen.has(theirs.id)) continue;
    seen.add(theirs.id);
    const ours = mine.get(theirs.id);
    const winner = ours && timeOrOldest(ours.updatedAt) > timeOrOldest(theirs.updatedAt) ? ours : theirs;
    if (alive(winner)) out.push(winner);
  }
  for (const ours of local) {
    if (seen.has(ours.id)) continue;
    seen.add(ours.id);
    if (alive(ours)) out.push(ours);
  }
  return out;
}

/** Keeps code from starting, or changing while it runs, on another program's word. */
function guardJavascript(boosts: Boost[], local: readonly Boost[], now: number): Id[] {
  const mine = new Map(local.map((boost) => [boost.id, boost]));
  const disarmed: Id[] = [];
  for (const boost of boosts) {
    if (boost.javascriptEnabled !== true) continue;
    const ours = mine.get(boost.id);
    const sameCode = ours !== undefined && (ours.javascript ?? '') === (boost.javascript ?? '');
    if (sameCode && ours.javascriptEnabled === true) continue;
    boost.javascriptEnabled = false;
    // Stamped, so this decision is the later change and the app's copy follows it. Only the first time: a copy
    // this side already holds switched off is left with its stamp, so two sides that disagree cannot ping-pong.
    if (!sameCode) boost.updatedAt = toTime(now);
    else if (timeOrOldest(ours.updatedAt) > timeOrOldest(boost.updatedAt)) boost.updatedAt = ours.updatedAt;
    disarmed.push(boost.id);
  }
  return disarmed;
}

/**
 * The ids among a Space's items that outlive its deletion: every item changed after
 * `deletedAt`, and the folders holding it (as the Mac's BackupImporter.survivors).
 */
function survivors(items: readonly Item[], deletedAt: number): Set<Id> {
  const byId = new Map(items.map((item) => [item.id, item]));
  const keep = new Set<Id>();
  for (const item of items) {
    if (timeOrOldest(item.updatedAt) <= deletedAt) continue;
    let current: Item | undefined = item;
    while (current && !keep.has(current.id)) {
      keep.add(current.id);
      current = current.parentId != null ? byId.get(current.parentId) : undefined;
    }
  }
  return keep;
}

/**
 * Applies the deletion of every tombstoned Space that is not in the merged document
 * (pairing-protocol.md, Data). Its items changed after the deletion, and the folders holding
 * them, bring it back: restored from the newer of the copies given, stamped with the newest such
 * item's `updatedAt` (never older than its own), its tombstone gone. Its other items go and are
 * tombstoned at the Space's deletion time. Changes `doc` and `tombstones`.
 */
function applySpaceDeletions(doc: LifeboatDocument, copies: readonly (readonly Space[])[], tombstones: Map<Id, Tombstone>): void {
  const present = new Set(doc.spaces.map((space) => space.id));
  const newestCopy = new Map<Id, Space>();
  for (const list of copies) {
    for (const space of list) {
      const known = newestCopy.get(space.id);
      if (!known || timeOrOldest(space.updatedAt) > timeOrOldest(known.updatedAt)) newestCopy.set(space.id, space);
    }
  }
  const orphaned = new Set(doc.items.filter((item) => item.kind !== 'favorite' && item.spaceId != null && !present.has(item.spaceId)).map((item) => item.spaceId as Id));
  for (const spaceId of orphaned) {
    const tombstone = tombstones.get(spaceId);
    if (!tombstone) continue;
    const deletedAt = timeOrOldest(tombstone.deletedAt);
    const children = doc.items.filter((item) => item.kind !== 'favorite' && item.spaceId === spaceId);
    const copy = newestCopy.get(spaceId);
    const keep = copy ? survivors(children, deletedAt) : new Set<Id>();
    if (copy && keep.size > 0) {
      const newest = Math.max(timeOrOldest(copy.updatedAt), ...children.filter((item) => keep.has(item.id)).map((item) => timeOrOldest(item.updatedAt)));
      doc.spaces.push({ ...clone(copy), updatedAt: toTime(newest) });
      tombstones.delete(spaceId);
    }
    const gone = new Set(children.filter((item) => !keep.has(item.id)).map((item) => item.id));
    doc.items = doc.items.filter((item) => !gone.has(item.id));
    for (const id of gone) {
      const existing = tombstones.get(id);
      if (!existing || timeOrOldest(existing.deletedAt) < deletedAt) tombstones.set(id, { id, deletedAt: tombstone.deletedAt });
    }
  }
}

function tidy(doc: LifeboatDocument, tombstones: Map<Id, Tombstone>): void {
  const spaces = new Set(doc.spaces.map((space) => space.id));
  // Items of a Space that is gone go with it.
  doc.items = doc.items.filter((item) => item.spaceId == null || spaces.has(item.spaceId));
  // The contents of a folder that is gone move up to where the folder was.
  const items = new Map(doc.items.map((item) => [item.id, item]));
  for (const item of doc.items) {
    let hops = 0;
    while (item.parentId != null && !items.has(item.parentId) && hops++ < 20) item.parentId = null;
  }
  const living = new Set<Id>([...doc.spaces, ...doc.items, ...doc.rules, ...doc.boosts].map((record) => record.id));
  doc.tombstones = [...tombstones.values()].filter((tombstone) => !living.has(tombstone.id));
}

// ───────────────────────────── settings ─────────────────────────────

const STAMPS = 'settingsUpdatedAt';
/** Settings that are lists of entries, each merged and stamped on its own. */
const PER_ENTRY = ['shortcuts', 'modules'] as const;
/** Whether this browser pairs at all is this browser's own business: never taken from the app. */
const OWN_KEY = 'modules.pairing';

const isPerEntry = (key: string): key is (typeof PER_ENTRY)[number] => (PER_ENTRY as readonly string[]).includes(key);

function stampsOf(settings: Settings): Record<string, string> {
  const stamps = settings[STAMPS];
  return isRecord(stamps) ? (Object.fromEntries(Object.entries(stamps).filter(([, time]) => typeof time === 'string')) as Record<string, string>) : {};
}

/** Every setting under the key its stamp has: `appearance`, `shortcuts.<id>`, `modules.<id>`. */
function flatten(settings: Settings): Map<string, unknown> {
  const flat = new Map<string, unknown>();
  for (const [key, value] of Object.entries(settings)) {
    if (key === STAMPS || value === undefined) continue;
    if (isPerEntry(key) && isRecord(value)) {
      for (const [id, entry] of Object.entries(value)) if (entry !== undefined) flat.set(`${key}.${id}`, entry);
    } else flat.set(key, value);
  }
  return flat;
}

function unflatten(flat: Map<string, unknown>, stamps: Record<string, string>, keep: readonly string[]): Settings {
  const settings: Settings = {};
  // An empty list the app sent stays an empty list, so the two copies can be told to be the same.
  for (const key of keep) settings[key] = {};
  for (const [key, value] of flat) {
    const list = PER_ENTRY.find((name) => key.startsWith(`${name}.`));
    if (list) (settings[list] ??= {})[key.slice(list.length + 1)] = value as never;
    else settings[key] = value;
  }
  if (Object.keys(stamps).length > 0) settings[STAMPS] = stamps;
  return settings;
}

/**
 * Marks what a change made on this device changed: every setting whose value
 * is not what it was is stamped with `now`. Called for every local write of
 * the document (an import's Undo included, which is a new change) except a
 * backup import, which stamps no setting and keeps the file's stamps
 * (shared/schema/README.md, Import: Replace).
 */
export function stampSettings(before: Settings, after: Settings, now: number): void {
  const was = flatten(before);
  const is = flatten(after);
  const stamps = stampsOf(before);
  for (const key of new Set([...was.keys(), ...is.keys()])) {
    if (JSON.stringify(was.get(key)) !== JSON.stringify(is.get(key))) stamps[key] = toTime(now);
  }
  if (Object.keys(stamps).length > 0) after[STAMPS] = stamps;
  else delete after[STAMPS];
}

/**
 * Settings from the app merged into this side's, key by key. A key one side
 * does not have is only a deletion when that side stamped it; otherwise it
 * simply never knew the key, and the other side's value stays.
 */
export function mergeSettingsFromApp(local: Settings, theirs: Settings): Settings {
  const mine = flatten(local);
  const app = flatten(theirs);
  const myStamps = stampsOf(local);
  const appStamps = stampsOf(theirs);
  const flat = new Map<string, unknown>();
  const stamps: Record<string, string> = {};
  for (const key of new Set([...app.keys(), ...mine.keys(), ...Object.keys(appStamps), ...Object.keys(myStamps)])) {
    const myTime = timeOrOldest(myStamps[key]);
    const appTime = timeOrOldest(appStamps[key]);
    let fromHere: boolean;
    if (key === OWN_KEY) fromHere = true;
    else if (mine.has(key) && app.has(key)) fromHere = myTime > appTime;
    else if (mine.has(key)) fromHere = !(appStamps[key] !== undefined && appTime >= myTime);
    else if (app.has(key)) fromHere = myStamps[key] !== undefined && myTime > appTime;
    else fromHere = myTime > appTime;
    const [values, times] = fromHere ? [mine, myStamps] : [app, appStamps];
    if (values.has(key)) flat.set(key, clone(values.get(key)));
    if (times[key] !== undefined) stamps[key] = times[key];
  }
  return unflatten(
    flat,
    stamps,
    PER_ENTRY.filter((name) => isRecord(theirs[name])),
  );
}

/** The app's settings whole, as at first pairing, except whether this browser pairs at all. */
function takeSettings(theirs: Settings, local: Settings): Settings {
  const flat = flatten(theirs);
  const stamps = stampsOf(theirs);
  flat.delete(OWN_KEY);
  delete stamps[OWN_KEY];
  const pairing = flatten(local).get(OWN_KEY);
  if (pairing !== undefined) flat.set(OWN_KEY, pairing);
  const stamped = stampsOf(local)[OWN_KEY];
  if (stamped !== undefined) stamps[OWN_KEY] = stamped;
  return unflatten(
    clone(flat),
    stamps,
    PER_ENTRY.filter((name) => isRecord(theirs[name])),
  );
}

/** Merges the app's document into this one by id. Neither argument is changed. */
export function mergeFromApp(local: LifeboatDocument, incoming: BackupFile | LifeboatDocument, now: number): PairMergeResult {
  const theirs = clone(incoming) as Partial<LifeboatDocument>;
  const doc = clone(local);
  const tombstones = latestTombstones([local.tombstones ?? [], theirs.tombstones ?? []]);

  doc.spaces = mergeRecords<Space>(local.spaces, theirs.spaces ?? [], tombstones).map((space) => clone(space));
  doc.items = mergeRecords<Item>(local.items, theirs.items ?? [], tombstones).map((item) => clone(item));
  doc.rules = mergeRecords<Rule>(local.rules, theirs.rules ?? [], tombstones).map((rule) => clone(rule));
  doc.boosts = mergeRecords<Boost>(local.boosts, theirs.boosts ?? [], tombstones).map((boost) => clone(boost));
  const disarmedBoostIds = guardJavascript(doc.boosts, local.boosts, now);

  if (theirs.settings) doc.settings = mergeSettingsFromApp(local.settings, theirs.settings);
  if (theirs.routingFallback) doc.routingFallback = clone(theirs.routingFallback);
  applySpaceDeletions(doc, [local.spaces, theirs.spaces ?? []], tombstones);
  tidy(doc, tombstones);

  const kept = new Set(doc.spaces.map((space) => space.id));
  return { doc, deletedSpaceIds: local.spaces.filter((space) => !kept.has(space.id)).map((space) => space.id), disarmedBoostIds };
}

export interface AdoptResult extends PairMergeResult {
  /** This side's old Space and item ids, to the ids they have in the adopted document. */
  idMap: Record<Id, Id>;
}

const sameName = (a: string | null | undefined, b: string | null | undefined): boolean => (a ?? '').trim().toLowerCase() === (b ?? '').trim().toLowerCase();

/**
 * Takes the app's first document after pairing whole. Records this side
 * changed after `sentAt` (when it last told the app what it had) and that the
 * app's document does not mention are kept, so nothing done in that moment is
 * lost.
 */
export function adoptDocument(local: LifeboatDocument, incoming: BackupFile | LifeboatDocument, now: number, sentAt: number | null): AdoptResult {
  const theirs = clone(incoming) as Partial<LifeboatDocument>;
  const idMap: Record<Id, Id> = {};
  const spaces = theirs.spaces ?? [];
  const items = theirs.items ?? [];

  for (const space of local.spaces) {
    const match = spaces.find((s) => s.id === space.id) ?? spaces.find((s) => sameName(s.name, space.name));
    if (match) idMap[space.id] = match.id;
  }
  for (const item of local.items) {
    const spaceId = item.spaceId != null ? (idMap[item.spaceId] ?? null) : null;
    const match =
      items.find((i) => i.id === item.id) ??
      items.find((i) => i.kind === item.kind && (i.spaceId ?? null) === spaceId && (item.kind === 'folder' ? sameName(i.title, item.title) : normalizeUrl(i.url) === normalizeUrl(item.url) && normalizeUrl(i.secondUrl) === normalizeUrl(item.secondUrl)));
    if (match) idMap[item.id] = match.id;
  }

  const tombstones = latestTombstones([theirs.tombstones ?? []]);
  // A tombstone from the app later than the record's last change still deletes it.
  const deleted = (record: Stamped): boolean => {
    const tombstone = tombstones.get(record.id);
    return tombstone !== undefined && timeOrOldest(tombstone.deletedAt) > timeOrOldest(record.updatedAt);
  };
  // What was made here after the app was last told, and that the app does not have under any id.
  const fresh = <T extends Stamped>(records: readonly T[]): T[] => (sentAt === null ? [] : records.filter((record) => idMap[record.id] === undefined && timeOrOldest(record.updatedAt) > sentAt && !deleted(record)));
  const known = <T extends Stamped>(theirList: readonly T[] | undefined, mine: readonly T[]): T[] => {
    const ids = new Set((theirList ?? []).map((record) => record.id));
    return [...(theirList ?? []), ...fresh(mine).filter((record) => !ids.has(record.id))];
  };

  const merged: LifeboatDocument = {
    ...clone(local),
    spaces: known<Space>(theirs.spaces, local.spaces),
    items: known<Item>(theirs.items, local.items).map((item) => {
      // A fresh local item keeps its place under the ids its Space and folder now have.
      const copy = clone(item);
      if (copy.spaceId != null && idMap[copy.spaceId]) copy.spaceId = idMap[copy.spaceId] as Id;
      if (copy.parentId != null && idMap[copy.parentId]) copy.parentId = idMap[copy.parentId] as Id;
      return copy;
    }),
    rules: known<Rule>(theirs.rules, local.rules),
    boosts: known<Boost>(theirs.boosts, local.boosts.filter((boost) => !(theirs.boosts ?? []).some((b) => b.site === boost.site))),
    tombstones: [],
  };
  const disarmedBoostIds = guardJavascript(merged.boosts, local.boosts, now);
  if (theirs.settings) merged.settings = takeSettings(theirs.settings, local.settings);
  if (theirs.routingFallback) merged.routingFallback = clone(theirs.routingFallback);
  applySpaceDeletions(merged, [local.spaces, theirs.spaces ?? []], tombstones);
  tidy(merged, tombstones);

  const kept = new Set(merged.spaces.map((space) => space.id));
  const deletedSpaceIds = local.spaces.filter((space) => !kept.has(space.id) && idMap[space.id] === undefined).map((space) => space.id);
  return { doc: merged, deletedSpaceIds, disarmedBoostIds, idMap };
}

/** The part of a document both sides hold, in a fixed order, to tell whether two copies say the same. */
export function canonical(doc: Partial<LifeboatDocument> | BackupFile): string {
  const byId = <T extends { id: Id }>(records: readonly T[] | undefined): T[] => [...(records ?? [])].sort((a, b) => (a.id < b.id ? -1 : a.id > b.id ? 1 : 0));
  const stable = (value: unknown): unknown => {
    if (Array.isArray(value)) return value.map(stable);
    if (value && typeof value === 'object') {
      const source = value as Record<string, unknown>;
      return Object.fromEntries(
        Object.keys(source)
          .sort()
          .filter((key) => source[key] !== undefined)
          .map((key) => [key, stable(source[key])]),
      );
    }
    return value;
  };
  const source = doc as Partial<LifeboatDocument>;
  return JSON.stringify(
    stable({
      spaces: byId(source.spaces),
      items: byId(source.items),
      rules: byId(source.rules),
      boosts: byId(source.boosts),
      routingFallback: source.routingFallback ?? null,
      settings: source.settings ?? {},
      tombstones: byId(source.tombstones),
    }),
  );
}
