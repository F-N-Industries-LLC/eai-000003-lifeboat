/**
 * Arc import (F2, X1). Reads Arc's StorableSidebar.json exactly as
 * shared/fixtures/arc/FORMAT.md (revised 2026-12-05) prescribes, and every
 * sample in that folder is run against this file by the test suite.
 *
 * The rule of the revision: a real sidebar is never refused over one stray
 * item. Only four things are refused (size, json, sidebar, spaces); everything
 * else is imported, skipped and counted, or ignored.
 *
 * Three steps, all pure:
 *   parseArcSidebar(bytes)          → what the file holds, or a refusal naming the part
 *   arcImportResult(parsed, ticked) → the preview: counts, skipped, Spaces, items
 *   applyArcImport(doc, result)     → the document change; every Space and item keeps its
 *                                     Arc id, so a second import matches it exactly
 */
import type { ApplyOptions, ApplyOutcome, FavoriteSource, PlanCounts, PlanNode, PlanRow, SourceSpace } from './import-plan';
import { applyImportPlan, byteLength, fallbackColor, IMPORT_MAX_BYTES, orderFavorites, planRows, pluralize, previewText, uniqueNames, webAddress } from './import-plan';
import type { LifeboatDocument } from './model';
import { isRecord } from './util';

export type ArcFailedPart = 'size' | 'json' | 'sidebar' | 'spaces';

export const ARC_PART_MESSAGES: Record<ArcFailedPart, string> = {
  size: 'This file is larger than 64 MB, far larger than any Arc sidebar, so it was not read. Choose the file named StorableSidebar.json. Nothing was imported.',
  json: 'This file could not be read: it is not complete JSON. It may have been cut off while copying. Nothing was imported.',
  sidebar: 'This is not an Arc sidebar file: the sidebar section is missing. Choose the file named StorableSidebar.json. Nothing was imported.',
  spaces: 'This Arc sidebar has no Spaces in it, so there is nothing to bring over. Nothing was imported.',
};

export type ArcCounts = PlanCounts;

export interface ArcSkipped {
  unpinnedTabs: number;
  easels: number;
  boosts: number;
  splitViews: number;
  duplicates: number;
  orphans: number;
  other: number;
}

export interface ArcSpaceInfo {
  name: string;
  color: string;
  icon: string | null;
  /** The Arc profile the Space is on: `Default`, or the profile's folder name. Shown in the preview. */
  arcProfile: string;
  arcId: string;
  /** `noPinnedSection`: the file does not say where this Space's pinned tabs are, so it comes in empty. */
  note: 'noPinnedSection' | null;
}

export interface ArcRow extends PlanRow {
  arcId: string;
}

export interface ArcImportResult {
  counts: ArcCounts;
  skipped: ArcSkipped;
  spaces: ArcSpaceInfo[];
  items: ArcRow[];
  /** For each row of `items`, the position of the folder it is directly inside, or null at the top level. */
  parentIndex: (number | null)[];
}

interface ArcParsedSpace {
  info: ArcSpaceInfo;
  nodes: PlanNode[];
}

/** What the file holds, before the user unticks anything. */
export interface ArcParsed {
  spaces: ArcParsedSpace[];
  /** Every favorite in the order they are taken, repeats removed; more than 12 is possible here. */
  favorites: FavoriteSource[];
  /** Skipped counts that do not depend on which Spaces are ticked. */
  skipped: ArcSkipped;
}

export type ArcParseOutcome = { ok: true; parsed: ArcParsed } | { ok: false; part: ArcFailedPart; message: string };

const DEFAULT_SPACE_ID = 'thebrowser.company.defaultPersonalSpaceID';
const DEFAULT_PROFILE = 'Default';
/** Folders are followed down to this level, a section's own items being level 1 (FORMAT.md, "Folders"). */
const MAX_WALK_LEVEL = 64;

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

function dig(value: unknown, ...path: string[]): unknown {
  let node = value;
  for (const key of path) {
    if (!isRecord(node)) return undefined;
    node = node[key];
  }
  return node;
}

// ───────────────────────────── Space appearance ─────────────────────────────

function isColor(value: unknown): value is { red: number; green: number; blue: number } {
  return isRecord(value) && typeof value.red === 'number' && typeof value.green === 'number' && typeof value.blue === 'number';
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
  return fallbackColor(position);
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

/** An Arc profile's name (FORMAT.md, "Profile"): the folder name of a custom profile, `Default` for everything else. */
export function arcProfileName(value: unknown): string {
  if (!isRecord(value) || !('custom' in value)) return DEFAULT_PROFILE;
  const custom = value.custom;
  const inner = isRecord(custom) && isRecord(custom._0) ? custom._0 : custom;
  const name = isRecord(inner) ? inner.directoryBasename : undefined;
  return typeof name === 'string' && name !== '' ? name : DEFAULT_PROFILE;
}

// ───────────────────────────── sections ─────────────────────────────

type SectionLabel = 'pinned' | 'unpinned';

/** Every `label, id` pair in one of a Space's two id lists. A label is the string, or an object keyed by it. */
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

function isContainerObject(value: unknown): value is Record<string, unknown> & { spaces: unknown[]; items: unknown[] } {
  return isRecord(value) && Array.isArray(value.spaces) && Array.isArray(value.items);
}

/** FORMAT.md, "finding the main sidebar": after the `global` marker, else the container object with the most Spaces. */
function mainSidebar(containers: unknown[]): (Record<string, unknown> & { spaces: unknown[]; items: unknown[] }) | null {
  const marker = containers.findIndex((c) => isRecord(c) && 'global' in c);
  if (marker >= 0) {
    const next = containers[marker + 1];
    if (isContainerObject(next)) return next;
  }
  let best: (Record<string, unknown> & { spaces: unknown[]; items: unknown[] }) | null = null;
  let most = -1;
  for (const candidate of containers) {
    if (!isContainerObject(candidate)) continue;
    const count = candidate.spaces.filter(isRecord).length;
    if (count > most) {
      best = candidate;
      most = count;
    }
  }
  return best;
}

// ───────────────────────────── parsing ─────────────────────────────

/**
 * Reads the file. `boostsCount` is the number of Boost folders found beside
 * it (counted by the caller, which is the only one that can see folders).
 */
export function parseArcSidebar(input: Uint8Array | ArrayBuffer | string, boostsCount = 0): ArcParseOutcome {
  if (byteLength(input) > IMPORT_MAX_BYTES) return refuse('size');
  let text = decode(input);
  if (text === null) return refuse('json');
  if (text.charCodeAt(0) === 0xfeff) text = text.slice(1);
  let root: unknown;
  try {
    root = JSON.parse(text);
  } catch {
    return refuse('json');
  }

  const containers = dig(root, 'sidebar', 'containers');
  if (!isRecord(root) || !Array.isArray(containers)) return refuse('sidebar');
  const main = mainSidebar(containers);
  if (!main) return refuse('sidebar');

  const spaceObjects = main.spaces.filter(isRecord);
  if (spaceObjects.length === 0) return refuse('spaces');

  const items = new Map<string, Record<string, unknown>>();
  for (const element of main.items) {
    if (isRecord(element) && typeof element.id === 'string' && !items.has(element.id)) items.set(element.id, element);
  }
  const fileOrder = [...items.values()];

  // Each Space's sections: newContainerIDs first, containerIDs for what it lacks, label by label.
  // Every id that follows a label anywhere is a section id, for the orphan test.
  const sectionIds = new Set<string>();
  const sections = spaceObjects.map((space) => {
    const found: Partial<Record<SectionLabel, string>> = {};
    for (const pair of [...sectionPairs(space.newContainerIDs), ...sectionPairs(space.containerIDs)]) {
      sectionIds.add(pair.id);
      if (found[pair.label] === undefined) found[pair.label] = pair.id;
    }
    return found;
  });

  // Favorites roots, each with the profile written before it.
  const favoriteRoots: { id: string; profile: string }[] = [];
  if (Array.isArray(main.topAppsContainerIDs)) {
    const list = main.topAppsContainerIDs as unknown[];
    list.forEach((element, index) => {
      if (typeof element !== 'string') return;
      sectionIds.add(element);
      if (favoriteRoots.some((root_) => root_.id === element)) return;
      const before = index > 0 ? list[index - 1] : undefined;
      favoriteRoots.push({ id: element, profile: isRecord(before) ? arcProfileName(before) : DEFAULT_PROFILE });
    });
  }

  const skipped: ArcSkipped = { unpinnedTabs: 0, easels: 0, boosts: Math.max(0, Math.floor(boostsCount)), splitViews: 0, duplicates: 0, orphans: 0, other: 0 };

  // Orphans, counted once over the whole list before the walk (FORMAT.md, "Orphans, exactly").
  for (const item of fileOrder) {
    const data = item.data;
    if (!isRecord(data) || !('tab' in data || 'list' in data)) continue;
    const parent = item.parentID;
    if (typeof parent === 'string' && !items.has(parent) && !sectionIds.has(parent)) skipped.orphans++;
  }

  // The children of each parent, worked out once: parentID decides membership, childrenIds the order.
  const byParent = new Map<string, Record<string, unknown>[]>();
  for (const item of fileOrder) {
    if (typeof item.parentID !== 'string') continue;
    const list = byParent.get(item.parentID) ?? [];
    list.push(item);
    byParent.set(item.parentID, list);
  }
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
    for (const item of byParent.get(parentId) ?? []) {
      if (!listed.has(item.id as string)) result.push(item);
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

  interface ArcTab {
    title: string;
    customTitle: string | null;
    url: string;
    arcId: string;
  }
  const readTab = (item: Record<string, unknown>): ArcTab | null => {
    const tab = dig(item, 'data', 'tab');
    const url = webAddress(isRecord(tab) ? tab.savedURL : undefined);
    if (url === null) return null;
    const savedTitle = isRecord(tab) && typeof tab.savedTitle === 'string' ? tab.savedTitle.trim() : '';
    const title = savedTitle || url;
    const own = typeof item.title === 'string' ? item.title.trim() : '';
    return { title, customTitle: own && own !== title ? own : null, url, arcId: item.id as string };
  };

  /** Counts whatever is neither a tab nor an ordinary folder. Returns true when it was one of those. */
  const countSkipped = (kind: Kind): boolean => {
    if (kind === 'splitView') skipped.splitViews++;
    else if (kind === 'easel') skipped.easels++;
    else if (kind === 'liveFolder' || kind === 'other') skipped.other++;
    else return false;
    return true;
  };

  const visited = new Set<string>();
  /** Visits the children of `parentId`, which sit at `level`. Recursion is bounded by MAX_WALK_LEVEL. */
  const walk = (parentId: string, level: number, onTab: (item: Record<string, unknown>) => void, onFolder: (item: Record<string, unknown>, enter: () => void) => void): void => {
    for (const item of childrenOf(parentId)) {
      const id = item.id as string;
      if (visited.has(id)) continue;
      visited.add(id);
      const kind = kindOf(item);
      if (countSkipped(kind)) continue;
      if (kind === 'folder') {
        if (level > MAX_WALK_LEVEL) {
          skipped.other++;
          continue;
        }
        onFolder(item, () => walk(id, level + 1, onTab, onFolder));
        continue;
      }
      onTab(item);
    }
  };

  // Favorites: Default profile first, then each other profile in the order its first root appears.
  const profileOrder: string[] = [DEFAULT_PROFILE];
  for (const root_ of favoriteRoots) if (!profileOrder.includes(root_.profile)) profileOrder.push(root_.profile);
  const rawFavorites: FavoriteSource[] = [];
  for (const profile of profileOrder) {
    for (const root_ of favoriteRoots.filter((entry) => entry.profile === profile)) {
      visited.add(root_.id);
      walk(
        root_.id,
        1,
        (item) => {
          const tab = readTab(item);
          if (tab) rawFavorites.push({ ...tab, profile });
          else skipped.other++;
        },
        (_folder, enter) => enter(), // A folder here gives up its tabs, as if it were not there.
      );
    }
  }
  const ordered = orderFavorites(rawFavorites, DEFAULT_PROFILE);
  skipped.duplicates += ordered.duplicates;

  // Spaces: names, appearance, then the pinned and unpinned sections.
  const nameOf = uniqueNames();
  const spaces: ArcParsedSpace[] = spaceObjects.map((space, position) => {
    let name = typeof space.title === 'string' ? space.title.trim() : '';
    if (!name) name = space.id === DEFAULT_SPACE_ID ? 'Personal' : `Space ${position + 1}`;
    const section = sections[position] as Partial<Record<SectionLabel, string>>;
    const nodes: PlanNode[] = [];
    if (section.pinned !== undefined) {
      visited.add(section.pinned);
      const stack: PlanNode[][] = [nodes];
      walk(
        section.pinned,
        1,
        (item) => {
          const tab = readTab(item);
          if (tab) (stack[stack.length - 1] as PlanNode[]).push({ kind: 'pin', ...tab, children: [] });
          else skipped.other++;
        },
        (item, enter) => {
          const title = typeof item.title === 'string' ? item.title.trim() : '';
          const folder: PlanNode = { kind: 'folder', title: title || 'Untitled Folder', customTitle: null, url: null, arcId: item.id as string, children: [] };
          (stack[stack.length - 1] as PlanNode[]).push(folder);
          stack.push(folder.children);
          enter();
          stack.pop();
        },
      );
    }
    if (section.unpinned !== undefined) {
      visited.add(section.unpinned);
      walk(
        section.unpinned,
        1,
        () => {
          skipped.unpinnedTabs++;
        },
        (_folder, enter) => enter(),
      );
    }
    const info: ArcSpaceInfo = {
      name: nameOf(name),
      color: spaceColor(space, position),
      icon: spaceIcon(space),
      arcProfile: arcProfileName(space.profile),
      arcId: typeof space.id === 'string' ? space.id : '',
      note: section.pinned === undefined ? 'noPinnedSection' : null,
    };
    return { info, nodes };
  });

  return { ok: true, parsed: { spaces, favorites: ordered.favorites, skipped } };
}

// ───────────────────────────── preview ─────────────────────────────

/**
 * The import as the preview shows it (F2 requirement 2). `ticked` holds the
 * names of the Spaces the user left ticked; null means all of them. The first
 * 12 favorites stay favorites; each extra becomes a pinned tab at the end of
 * the first ticked Space of its own Arc profile (or the first ticked Space),
 * unless already pinned there.
 */
export function arcImportResult(parsed: ArcParsed, ticked: ReadonlySet<string> | null = null): ArcImportResult {
  const sources: SourceSpace[] = parsed.spaces.map((space) => ({ info: space.info, profile: space.info.arcProfile, nodes: space.nodes }));
  const { plan, duplicates } = planRows(sources, parsed.favorites, ticked);
  const chosen = parsed.spaces.filter((space) => ticked === null || ticked.has(space.info.name)).map((space) => space.info);
  const items = plan.items as ArcRow[];
  const counts: ArcCounts = { spaces: chosen.length, folders: 0, pinnedTabs: 0, favorites: 0 };
  for (const row of items) {
    if (row.kind === 'folder') counts.folders++;
    else if (row.kind === 'pin') counts.pinnedTabs++;
    else counts.favorites++;
  }
  return {
    counts,
    skipped: { ...parsed.skipped, duplicates: parsed.skipped.duplicates + duplicates },
    spaces: chosen,
    items,
    parentIndex: plan.parentIndex,
  };
}

/** "3 Spaces, 40 pinned tabs", then folders and favorites when there are any. */
export function arcPreviewText(counts: ArcCounts): string {
  return previewText(counts);
}

/** The lines of the summary naming what could not be imported (F2 requirement 8). */
export function arcSkippedLines(skipped: ArcSkipped): string[] {
  const lines: string[] = [];
  const add = (n: number, one: string, many: string): void => {
    if (n > 0) lines.push(pluralize(n, one, many));
  };
  add(skipped.unpinnedTabs, 'unpinned tab', 'unpinned tabs');
  add(skipped.easels, 'Easel', 'Easels');
  add(skipped.boosts, 'Boost', 'Boosts');
  add(skipped.splitViews, 'split view', 'split views');
  add(skipped.duplicates, 'repeat of an address already imported', 'repeats of addresses already imported');
  add(skipped.orphans, 'tab or folder whose folder is missing from the file', 'tabs or folders whose folder is missing from the file');
  add(skipped.other, 'other item (notes, live folders, pages without a web address)', 'other items (notes, live folders, pages without a web address)');
  return lines;
}

// ───────────────────────────── applying ─────────────────────────────

export type ArcApplyOptions = ApplyOptions;

export interface ArcApplyOutcome {
  /** What this import added; everything that matched was left as it is. */
  added: ArcCounts;
  addedRows: ArcRow[];
}

/**
 * Writes an import into the document. Opens no tabs. Matching follows
 * FORMAT.md, "Importing again": the Arc id first, wherever the record now is
 * and whatever it is now called; then a Space by name, a pinned tab by Space
 * and normalised address, a folder by Space, parent and name, a favorite by
 * normalised address. A record matched without its Arc id takes it.
 */
export function applyArcImport(doc: LifeboatDocument, result: ArcImportResult, options: ArcApplyOptions): ArcApplyOutcome {
  const outcome: ApplyOutcome = applyImportPlan(
    doc,
    { spaces: result.spaces.map(({ name, color, icon, arcId }) => ({ name, color, icon, ...(arcId ? { arcId } : {}) })), items: result.items, parentIndex: result.parentIndex },
    options,
  );
  return { added: outcome.added, addedRows: outcome.addedRows as ArcRow[] };
}
