/**
 * Arc import against every shared sample in shared/fixtures/arc (F2, X1).
 * Each `<name>.json` is imported and compared with `<name>.expected.json`;
 * the re-import expectations, the size limit and the rules without a sample
 * follow.
 */
import { describe, expect, it } from 'vitest';
import type { ArcImportResult, ArcRow, ArcSpaceInfo } from '../../src/core/arc-import';
import { applyArcImport, arcImportResult, arcPreviewText, arcProfileName, arcSkippedLines, parseArcSidebar } from '../../src/core/arc-import';
import { favorites, findItem, moveItem, pinnedTree, spacesInOrder, updateItem, updateSpace } from '../../src/core/document';
import { stripCredentials, withoutVariationSelector } from '../../src/core/import-plan';
import type { Item, LifeboatDocument } from '../../src/core/model';
import { emptyDocument } from '../../src/core/model';
import { clone } from '../../src/core/util';
import { ARC_DIR, arcSamples, countBoostFolders, readBytes, readJson } from '../helpers/fixtures';

interface Expected {
  boostsFolder?: string | null;
  counts?: ArcImportResult['counts'];
  skipped?: ArcImportResult['skipped'];
  spaces?: ArcSpaceInfo[];
  items?: ArcRow[];
  error?: { part: string };
}

const NOW = Date.parse('2026-12-05T10:00:00Z');
const NONE = { spaces: 0, folders: 0, pinnedTabs: 0, favorites: 0 };

function importSample(name: string, withBoosts = true): ReturnType<typeof parseArcSidebar> {
  const expected = readJson<Expected>(`${ARC_DIR}${name}.expected.json`);
  const boosts = withBoosts && expected.boostsFolder ? countBoostFolders(`${ARC_DIR}${expected.boostsFolder}`) : 0;
  return parseArcSidebar(readBytes(`${ARC_DIR}${name}.json`), boosts);
}

function resultOf(name: string): ArcImportResult {
  const outcome = importSample(name);
  if (!outcome.ok) throw new Error(`expected ${name} to be readable: ${outcome.message}`);
  return arcImportResult(outcome.parsed);
}

/** Spaces as the expected files give them: icons without U+FE0F. */
const comparableSpaces = (spaces: readonly ArcSpaceInfo[]): ArcSpaceInfo[] => spaces.map((space) => ({ ...space, icon: space.icon === null ? null : withoutVariationSelector(space.icon) }));

/** The sidebar as the expected files describe it, read back from a document. */
function sidebarRows(doc: LifeboatDocument): ArcRow[] {
  const arcId = (item: Item): string => (typeof item.arcId === 'string' ? item.arcId : '');
  const rows: ArcRow[] = favorites(doc).map((item) => ({ space: null, kind: 'favorite', title: item.title, customTitle: item.customTitle ?? null, url: item.url ?? null, folderPath: [], arcId: arcId(item) }));
  for (const space of spacesInOrder(doc)) {
    for (const row of pinnedTree(doc, space.id)) {
      rows.push({ space: space.name, kind: row.item.kind as ArcRow['kind'], title: row.item.title, customTitle: row.item.customTitle ?? null, url: row.item.url ?? null, folderPath: row.folderPath, arcId: arcId(row.item) });
    }
  }
  return rows;
}

const apply = (doc: LifeboatDocument, result: ArcImportResult, at = NOW) => applyArcImport(doc, result, { now: at, homeBrowser: 'chrome' });

describe('Arc import: every shared sample (F2, X1)', () => {
  const samples = arcSamples();

  it('finds every sample in the folder', () => {
    expect(samples).toHaveLength(24);
    expect(samples).toContain('lenient-missing-parent');
    expect(samples).toContain('no-global-marker');
  });

  for (const name of samples) {
    const expected = readJson<Expected>(`${ARC_DIR}${name}.expected.json`);

    it(`${name}: matches its expected file`, () => {
      const outcome = importSample(name);
      if (expected.error) {
        expect(outcome.ok).toBe(false);
        if (!outcome.ok) {
          expect(outcome.part).toBe(expected.error.part);
          expect(outcome.message).toMatch(/Nothing was imported/);
        }
        return;
      }
      expect(outcome.ok).toBe(true);
      if (!outcome.ok) return;
      const result = arcImportResult(outcome.parsed);
      expect(result.counts).toEqual(expected.counts);
      expect(result.skipped).toEqual(expected.skipped);
      expect(comparableSpaces(result.spaces)).toEqual(expected.spaces);
      expect(result.items).toEqual(expected.items);
    });

    if (!expected.error) {
      it(`${name}: applying it gives the same sidebar with every Arc id kept, and applying it again changes nothing`, () => {
        const result = resultOf(name);
        const doc = emptyDocument();
        const first = apply(doc, result);
        expect(first.added).toEqual(expected.counts);
        expect(sidebarRows(doc)).toEqual(expected.items);
        expect(spacesInOrder(doc).map((s) => ({ name: s.name, color: s.color, icon: s.icon ? withoutVariationSelector(s.icon) : null, arcId: s.arcId }))).toEqual(
          (expected.spaces ?? []).map((s) => ({ name: s.name, color: s.color, icon: s.icon, arcId: s.arcId })),
        );
        expect(doc.spaces.every((s) => s.homeBrowser === 'chrome' && s.archivePeriod === '12h')).toBe(true);

        const before = clone(doc);
        const second = apply(doc, result, NOW + 1000);
        expect(second.added).toEqual(NONE);
        expect(doc).toEqual(before);
      });
    }
  }

  it('skipped-kinds without its Boosts folder differs only in skipped.boosts', () => {
    const expected = readJson<Expected>(`${ARC_DIR}skipped-kinds.expected.json`);
    const outcome = importSample('skipped-kinds', false);
    if (!outcome.ok) throw new Error('expected a readable sample');
    const result = arcImportResult(outcome.parsed);
    expect(result.skipped).toEqual({ ...expected.skipped, boosts: 0 });
    expect(result.items).toEqual(expected.items);
  });

  it('an emoji is kept as Arc wrote it, variation selector included', () => {
    const result = resultOf('space-appearance');
    const heart = result.spaces.find((space) => space.name === 'Heart');
    expect(heart?.icon).toContain('️');
    const doc = emptyDocument();
    apply(doc, result);
    expect(doc.spaces.find((space) => space.name === 'Heart')?.icon).toBe(heart?.icon);
  });
});

describe('Arc import: the size limit (X1 item 7)', () => {
  const expected = readJson<{ limitBytes: number; generate: { from: string; padByte: number; refusedAtBytes: number; acceptedAtBytes: number; acceptedExpected: string } }>(`${ARC_DIR}damaged-too-large.expected.json`);
  const padded = (length: number): Uint8Array => {
    const source = readBytes(`${ARC_DIR}${expected.generate.from}`);
    const bytes = new Uint8Array(length).fill(expected.generate.padByte);
    bytes.set(source, 0);
    return bytes;
  };

  it('a file one byte over 64 MB is refused, part size, before it is read', () => {
    const outcome = parseArcSidebar(padded(expected.generate.refusedAtBytes));
    expect(outcome.ok === false && outcome.part).toBe('size');
    if (!outcome.ok) expect(outcome.message).toMatch(/64 MB.*Nothing was imported/);
  });

  it('a file of exactly 64 MB is read and equals its source', () => {
    const outcome = parseArcSidebar(padded(expected.generate.acceptedAtBytes));
    if (!outcome.ok) throw new Error(outcome.message);
    const want = readJson<Expected>(`${ARC_DIR}${expected.generate.acceptedExpected}`);
    expect(arcImportResult(outcome.parsed).items).toEqual(want.items);
  });
});

describe('Arc import: acceptance scenarios (F2)', () => {
  it('scenario 1: the preview reads "3 Spaces, 40 pinned tabs" and the sidebar shows the same Spaces, nesting and order', () => {
    const result = resultOf('acceptance-3-spaces-40-pins');
    expect(arcPreviewText(result.counts)).toMatch(/^3 Spaces, 40 pinned tabs/);
    const doc = emptyDocument();
    apply(doc, result);
    const expected = readJson<Expected>(`${ARC_DIR}acceptance-3-spaces-40-pins.expected.json`);
    expect(sidebarRows(doc)).toEqual(expected.items);
    expect(spacesInOrder(doc).map((s) => s.name)).toEqual(expected.spaces?.map((s) => s.name));
  });

  it('scenario 2: importing again after 2 more pins adds exactly those 2 and duplicates nothing', () => {
    const reimport = readJson<{ first: string; second: string; addedCounts: ArcImportResult['counts']; added: ArcRow[]; afterSecondImport: string }>(`${ARC_DIR}acceptance-reimport.expected.json`);
    const doc = emptyDocument();
    const run = (file: string, at: number) => {
      const outcome = parseArcSidebar(readBytes(`${ARC_DIR}${file}`));
      if (!outcome.ok) throw new Error('expected a readable sample');
      return apply(doc, arcImportResult(outcome.parsed), at);
    };
    run(reimport.first, NOW);
    const second = run(reimport.second, NOW + 60_000);
    expect(second.added).toEqual(reimport.addedCounts);
    expect(second.addedRows).toEqual(reimport.added);
    const after = readJson<Expected>(`${ARC_DIR}${reimport.afterSecondImport}`);
    expect(sidebarRows(doc)).toEqual(after.items);

    const third = run(reimport.second, NOW + 120_000);
    expect(third.added).toEqual(NONE);
    expect(sidebarRows(doc)).toEqual(after.items);
  });

  it('scenario 2 without Arc ids (a file from before X1): matching by name and address still adds exactly 2', () => {
    const reimport = readJson<{ first: string; second: string; addedCounts: ArcImportResult['counts'] }>(`${ARC_DIR}acceptance-reimport.expected.json`);
    const doc = emptyDocument();
    apply(doc, resultOf(reimport.first.replace(/\.json$/, '')));
    for (const record of [...doc.spaces, ...doc.items]) delete record.arcId;
    const second = apply(doc, resultOf(reimport.second.replace(/\.json$/, '')), NOW + 60_000);
    expect(second.added).toEqual(reimport.addedCounts);
    // Everything matched by name or address took its Arc id.
    expect(doc.items.every((item) => typeof item.arcId === 'string')).toBe(true);
    expect(doc.spaces.every((space) => typeof space.arcId === 'string')).toBe(true);
  });

  it('scenario 3: a damaged file changes nothing and the message names the part that failed', () => {
    const parts: Record<string, RegExp> = {
      'damaged-truncated': /not complete JSON/,
      'damaged-wrong-shape': /sidebar section is missing/,
      'damaged-no-spaces': /no Spaces in it/,
    };
    for (const [name, pattern] of Object.entries(parts)) {
      const outcome = importSample(name);
      expect(outcome.ok, name).toBe(false);
      if (!outcome.ok) expect(outcome.message, name).toMatch(pattern);
    }
  });
});

describe('Arc import: importing again after edits in Lifeboat (X1 item 9)', () => {
  interface Edit {
    what: 'space' | 'item';
    arcId: string;
    set?: { name?: string; title?: string; url?: string; customTitle?: string };
    moveTo?: { space: string; folderPath: string[] };
  }
  const spec = readJson<{ first: string; second: string; edits: Edit[]; addedCounts: ArcImportResult['counts']; added: ArcRow[] }>(`${ARC_DIR}reimport-after-edits.expected.json`);

  it('matches every record by its Arc id, adds exactly the 2 new pins, and every edit still holds', () => {
    const doc = emptyDocument();
    apply(doc, resultOf(spec.first.replace(/\.json$/, '')));
    let at = NOW + 1000;
    for (const edit of spec.edits) {
      at += 1000;
      if (edit.what === 'space') {
        const space = doc.spaces.find((s) => s.arcId === edit.arcId);
        if (!space) throw new Error(`no Space ${edit.arcId}`);
        updateSpace(doc, space.id, { name: edit.set?.name as string }, at);
        continue;
      }
      const item = doc.items.find((i) => i.arcId === edit.arcId);
      if (!item) throw new Error(`no item ${edit.arcId}`);
      if (edit.set) updateItem(doc, item.id, edit.set, at);
      if (edit.moveTo) {
        const target = doc.spaces.find((s) => s.name === edit.moveTo?.space);
        if (!target) throw new Error('no target Space');
        let parentId: string | null = null;
        for (const name of edit.moveTo.folderPath) parentId = doc.items.find((i) => i.kind === 'folder' && i.spaceId === target.id && (i.parentId ?? null) === parentId && i.title === name)?.id ?? null;
        moveItem(doc, item.id, { spaceId: target.id, parentId }, at);
      }
    }
    const edited = clone(doc);

    const second = apply(doc, resultOf(spec.second.replace(/\.json$/, '')), at + 60_000);
    expect(second.added).toEqual(spec.addedCounts);
    expect(second.addedRows.map((row) => row.arcId)).toEqual(spec.added.map((row) => row.arcId));
    // The added rows land where the edited sidebar now has their Space and folder.
    const rows = sidebarRows(doc);
    for (const row of spec.added) expect(rows).toContainEqual(row);
    // Every record that was there before is exactly as the edits left it.
    for (const before of edited.items) expect(findItem(doc, before.id)).toEqual(before);
    for (const before of edited.spaces) expect(doc.spaces.find((s) => s.id === before.id)).toEqual(before);
    expect(doc.spaces).toHaveLength(edited.spaces.length);
  });
});

describe('Arc import: rules without a sample', () => {
  it('passes over a leading byte-order mark', () => {
    const withBom = new Uint8Array([0xef, 0xbb, 0xbf, ...readBytes(`${ARC_DIR}simple.json`)]);
    expect(parseArcSidebar(withBom).ok).toBe(true);
  });

  it('refuses bytes that are not UTF-8 as part json', () => {
    const outcome = parseArcSidebar(new Uint8Array([0xff, 0xfe, 0x00, 0x7b]));
    expect(outcome.ok === false && outcome.part).toBe('json');
  });

  it('refuses a containers list with no container object as part sidebar', () => {
    for (const file of [{ sidebar: { containers: [{ global: {} }, { spaces: [] }] } }, { sidebar: {} }, [1, 2]]) {
      const outcome = parseArcSidebar(JSON.stringify(file));
      expect(outcome.ok === false && outcome.part).toBe('sidebar');
    }
  });

  it('removes credentials textually and leaves everything else as written', () => {
    expect(stripCredentials('https://sam:hunter2@intranet.example.com/wiki')).toBe('https://intranet.example.com/wiki');
    expect(stripCredentials('HTTPS://a@b@Host.example.com:8443/p@th?q=@#f')).toBe('HTTPS://Host.example.com:8443/p@th?q=@#f');
    expect(stripCredentials('https://example.com/path@x')).toBe('https://example.com/path@x');
    expect(stripCredentials('https://example.com?q=a@b')).toBe('https://example.com?q=a@b');
  });

  it('reads every way a profile is written', () => {
    expect(arcProfileName(undefined)).toBe('Default');
    expect(arcProfileName({ default: true })).toBe('Default');
    expect(arcProfileName({ custom: { _0: { directoryBasename: 'Profile 1', machineID: 'x' } } })).toBe('Profile 1');
    expect(arcProfileName({ custom: { directoryBasename: 'Profile 2' } })).toBe('Profile 2');
    expect(arcProfileName({ custom: { _0: { directoryBasename: '' } } })).toBe('Default');
    expect(arcProfileName({ custom: { _0: { directoryBasename: 7 } } })).toBe('Default');
  });

  it('unticking a Space leaves it out of the counts and the import', () => {
    const outcome = importSample('acceptance-3-spaces-40-pins');
    if (!outcome.ok) throw new Error('expected a readable sample');
    const all = arcImportResult(outcome.parsed);
    const names = all.spaces.map((s) => s.name);
    const partial = arcImportResult(outcome.parsed, new Set(names.slice(1)));
    expect(partial.counts.spaces).toBe(2);
    expect(partial.spaces.map((s) => s.name)).toEqual(names.slice(1));
    expect(partial.items.some((row) => row.space === names[0])).toBe(false);
    expect(partial.counts.pinnedTabs).toBe(all.items.filter((row) => row.kind === 'pin' && row.space !== names[0]).length);
  });

  it('extra favorites go to the first ticked Space of their profile, or the first ticked Space', () => {
    const outcome = importSample('favorites-overflow');
    if (!outcome.ok) throw new Error('expected a readable sample');
    const all = arcImportResult(outcome.parsed);
    const work = all.spaces.find((space) => space.name === 'Work');
    expect(work).toBeDefined();
    // With Work unticked, its profile has no ticked Space, so its extras go to the first ticked Space.
    const others = all.spaces.filter((space) => space.name !== 'Work').map((space) => space.name);
    const partial = arcImportResult(outcome.parsed, new Set(others));
    const first = others[0] as string;
    const extras = partial.items.filter((row) => row.kind === 'pin' && row.space === first && !all.items.some((a) => a.space === first && a.arcId === row.arcId));
    expect(extras.length).toBeGreaterThan(0);
    expect(extras.every((row) => row.folderPath.length === 0)).toBe(true);
    expect(partial.counts.favorites).toBe(12);
  });

  it('two folders with the same name beside each other stay two folders', () => {
    const file = {
      sidebar: {
        containers: [
          { global: {} },
          {
            spaces: ['s', { id: 's', title: 'One', containerIDs: ['pinned', 'p', 'unpinned', 'u'] }],
            items: [
              'p', { id: 'p', parentID: null, childrenIds: ['f1', 'f2'], data: { itemContainer: {} } },
              'f1', { id: 'f1', parentID: 'p', childrenIds: ['a'], title: 'Docs', data: { list: {} } },
              'f2', { id: 'f2', parentID: 'p', childrenIds: ['b'], title: 'Docs', data: { list: {} } },
              'a', { id: 'a', parentID: 'f1', data: { tab: { savedURL: 'https://a.example.com/', savedTitle: 'A' } } },
              'b', { id: 'b', parentID: 'f2', data: { tab: { savedURL: 'https://b.example.com/', savedTitle: 'B' } } },
            ],
            topAppsContainerIDs: [],
          },
        ],
      },
    };
    const outcome = parseArcSidebar(JSON.stringify(file));
    if (!outcome.ok) throw new Error('expected a readable file');
    const result = arcImportResult(outcome.parsed);
    const doc = emptyDocument();
    apply(doc, result);
    expect(sidebarRows(doc).map((r) => `${r.kind}:${r.title}`)).toEqual(['folder:Docs', 'pin:A', 'folder:Docs', 'pin:B']);
    expect(apply(doc, result).added).toEqual(NONE);
  });

  it('two items with the same id: the first one is used', () => {
    const file = {
      sidebar: {
        containers: [
          { global: {} },
          {
            spaces: ['s', { id: 's', title: 'One', containerIDs: ['pinned', 'p'] }],
            items: [
              'a', { id: 'a', parentID: 'p', data: { tab: { savedURL: 'https://first.example.com/', savedTitle: 'First' } } },
              'a', { id: 'a', parentID: 'p', data: { tab: { savedURL: 'https://second.example.com/', savedTitle: 'Second' } } },
            ],
          },
        ],
      },
    };
    const outcome = parseArcSidebar(JSON.stringify(file));
    if (!outcome.ok) throw new Error('expected a readable file');
    expect(arcImportResult(outcome.parsed).items.map((r) => r.title)).toEqual(['First']);
  });

  it('a file whose folders point at each other cannot make the reader loop', () => {
    const file = {
      sidebar: {
        containers: [
          { global: {} },
          {
            spaces: ['s', { id: 's', title: 'One', containerIDs: ['pinned', 'p'] }],
            items: [
              'f1', { id: 'f1', parentID: 'p', childrenIds: ['f2'], title: 'A', data: { list: {} } },
              'f2', { id: 'f2', parentID: 'f1', childrenIds: ['f1'], title: 'B', data: { list: {} } },
              't', { id: 't', parentID: 'f2', data: { tab: { savedURL: 'https://t.example.com/', savedTitle: 'T' } } },
            ],
          },
        ],
      },
    };
    const outcome = parseArcSidebar(JSON.stringify(file));
    if (!outcome.ok) throw new Error('expected a readable file');
    expect(arcImportResult(outcome.parsed).items.map((r) => `${r.kind}:${r.title}`)).toEqual(['folder:A', 'folder:B', 'pin:T']);
  });

  it('names what could not be imported, orphans included', () => {
    expect(arcSkippedLines(resultOf('skipped-kinds').skipped)).toEqual(expect.arrayContaining(['6 unpinned tabs', '4 Easels', '2 Boosts', '3 split views']));
    expect(arcSkippedLines(resultOf('lenient-missing-parent').skipped)).toEqual(expect.arrayContaining(['3 tabs or folders whose folder is missing from the file']));
  });
});
