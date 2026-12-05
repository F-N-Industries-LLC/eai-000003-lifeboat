import { describe, expect, it } from 'vitest';
import type { ArcImportResult, ArcRow } from '../../src/core/arc-import';
import { applyArcImport, arcImportResult, arcPreviewText, arcSkippedLines, parseArcSidebar } from '../../src/core/arc-import';
import { favorites, pinnedTree, spacesInOrder } from '../../src/core/document';
import type { LifeboatDocument } from '../../src/core/model';
import { emptyDocument } from '../../src/core/model';
import { clone } from '../../src/core/util';
import { ARC_DIR, arcSamples, countBoostFolders, readBytes, readJson } from '../helpers/fixtures';

interface Expected {
  boostsFolder?: string | null;
  counts?: ArcImportResult['counts'];
  skipped?: ArcImportResult['skipped'];
  spaces?: ArcImportResult['spaces'];
  items?: ArcRow[];
  error?: { part: string };
}

const NOW = Date.parse('2026-12-04T10:00:00Z');

function importSample(name: string, withBoosts = true): ReturnType<typeof parseArcSidebar> {
  const expected = readJson<Expected>(`${ARC_DIR}${name}.expected.json`);
  const boosts = withBoosts && expected.boostsFolder ? countBoostFolders(`${ARC_DIR}${expected.boostsFolder}`) : 0;
  return parseArcSidebar(readBytes(`${ARC_DIR}${name}.json`), boosts);
}

/** The sidebar as the expected files describe it, read back from a document. */
function sidebarRows(doc: LifeboatDocument): ArcRow[] {
  const rows: ArcRow[] = favorites(doc).map((item) => ({
    space: null,
    kind: 'favorite',
    title: item.title,
    customTitle: item.customTitle ?? null,
    url: item.url ?? null,
    folderPath: [],
  }));
  for (const space of spacesInOrder(doc)) {
    for (const row of pinnedTree(doc, space.id)) {
      rows.push({
        space: space.name,
        kind: row.item.kind as ArcRow['kind'],
        title: row.item.title,
        customTitle: row.item.customTitle ?? null,
        url: row.item.url ?? null,
        folderPath: row.folderPath,
      });
    }
  }
  return rows;
}

describe('Arc import: every shared sample (F2)', () => {
  const samples = arcSamples();

  it('finds all 17 samples', () => {
    expect(samples).toHaveLength(17);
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
      expect(result.spaces).toEqual(expected.spaces);
      expect(result.items).toEqual(expected.items);
    });

    if (!expected.error) {
      it(`${name}: applying it gives the same sidebar, and applying it again adds nothing`, () => {
        const outcome = importSample(name);
        if (!outcome.ok) throw new Error('expected a readable sample');
        const result = arcImportResult(outcome.parsed);
        const doc = emptyDocument();
        const first = applyArcImport(doc, result, { now: NOW, homeBrowser: 'chrome' });
        expect(first.added).toEqual(expected.counts);
        expect(sidebarRows(doc)).toEqual(expected.items);
        expect(spacesInOrder(doc).map(({ name: n, color, icon }) => ({ name: n, color, icon: icon ?? null }))).toEqual(expected.spaces);
        expect(doc.spaces.every((s) => s.homeBrowser === 'chrome' && s.archivePeriod === '12h')).toBe(true);

        const before = clone(doc);
        const second = applyArcImport(doc, result, { now: NOW + 1000, homeBrowser: 'chrome' });
        expect(second.added).toEqual({ spaces: 0, folders: 0, pinnedTabs: 0, favorites: 0 });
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
});

describe('Arc import: acceptance scenarios (F2)', () => {
  it('scenario 1: the preview reads "3 Spaces, 40 pinned tabs" and the sidebar shows the same Spaces, nesting and order', () => {
    const outcome = importSample('acceptance-3-spaces-40-pins');
    if (!outcome.ok) throw new Error('expected a readable sample');
    const result = arcImportResult(outcome.parsed);
    expect(arcPreviewText(result.counts)).toMatch(/^3 Spaces, 40 pinned tabs/);
    const doc = emptyDocument();
    applyArcImport(doc, result, { now: NOW, homeBrowser: 'chrome' });
    const expected = readJson<Expected>(`${ARC_DIR}acceptance-3-spaces-40-pins.expected.json`);
    expect(sidebarRows(doc)).toEqual(expected.items);
    expect(spacesInOrder(doc).map((s) => s.name)).toEqual(expected.spaces?.map((s) => s.name));
  });

  it('scenario 2: importing again after 2 more pins adds exactly those 2 and duplicates nothing', () => {
    const reimport = readJson<{
      first: string;
      second: string;
      addedCounts: ArcImportResult['counts'];
      added: ArcRow[];
      afterSecondImport: string;
    }>(`${ARC_DIR}acceptance-reimport.expected.json`);
    const doc = emptyDocument();
    const run = (file: string, at: number) => {
      const outcome = parseArcSidebar(readBytes(`${ARC_DIR}${file}`));
      if (!outcome.ok) throw new Error('expected a readable sample');
      return applyArcImport(doc, arcImportResult(outcome.parsed), { now: at, homeBrowser: 'chrome' });
    };
    run(reimport.first, NOW);
    const second = run(reimport.second, NOW + 60_000);
    expect(second.added).toEqual(reimport.addedCounts);
    expect(second.addedRows).toEqual(reimport.added);
    const after = readJson<Expected>(`${ARC_DIR}${reimport.afterSecondImport}`);
    expect(sidebarRows(doc)).toEqual(after.items);

    const third = run(reimport.second, NOW + 120_000);
    expect(third.added).toEqual({ spaces: 0, folders: 0, pinnedTabs: 0, favorites: 0 });
    expect(sidebarRows(doc)).toEqual(after.items);
  });

  it('scenario 3: a damaged file changes nothing and the message names the part that failed', () => {
    const parts: Record<string, RegExp> = {
      'damaged-truncated': /not complete JSON/,
      'damaged-wrong-shape': /sidebar section is missing/,
      'damaged-no-spaces': /Spaces in this file/,
      'damaged-space-without-sections': /Spaces in this file/,
      'damaged-missing-ids': /items in this file/,
    };
    for (const [name, pattern] of Object.entries(parts)) {
      const outcome = importSample(name);
      expect(outcome.ok, name).toBe(false);
      if (!outcome.ok) expect(outcome.message, name).toMatch(pattern);
    }
  });
});

describe('Arc import: rules without a sample', () => {
  const simple = (): string => new TextDecoder().decode(readBytes(`${ARC_DIR}simple.json`));

  it('passes over a leading byte-order mark', () => {
    const withBom = new Uint8Array([0xef, 0xbb, 0xbf, ...readBytes(`${ARC_DIR}simple.json`)]);
    expect(parseArcSidebar(withBom).ok).toBe(true);
  });

  it('refuses bytes that are not UTF-8 as part json', () => {
    const outcome = parseArcSidebar(new Uint8Array([0xff, 0xfe, 0x00, 0x7b]));
    expect(outcome.ok === false && outcome.part).toBe('json');
  });

  it('unticking a Space leaves it out of the counts and the import', () => {
    const outcome = importSample('acceptance-3-spaces-40-pins');
    if (!outcome.ok) throw new Error('expected a readable sample');
    const all = arcImportResult(outcome.parsed);
    const names = all.spaces.map((s) => s.name);
    const ticked = new Set(names.slice(1));
    const partial = arcImportResult(outcome.parsed, ticked);
    expect(partial.counts.spaces).toBe(2);
    expect(partial.spaces.map((s) => s.name)).toEqual(names.slice(1));
    expect(partial.items.some((row) => row.space === names[0])).toBe(false);
    expect(partial.counts.pinnedTabs).toBe(all.items.filter((row) => row.kind === 'pin' && row.space !== names[0]).length);
  });

  it('extra favorites go to the first Space that is being imported when the first is unticked', () => {
    const base = JSON.parse(simple()) as { sidebar: { containers: unknown[] } };
    const overflow = importSample('favorites-overflow');
    if (!overflow.ok) throw new Error('expected a readable sample');
    expect(base.sidebar.containers.length).toBeGreaterThan(0);
    const parsed = overflow.parsed;
    // Give the sample a second Space to receive the extras.
    parsed.spaces.push({ name: 'Second', color: '#EF4444', icon: null, nodes: [], duplicates: 0 });
    const result = arcImportResult(parsed, new Set(['Second']));
    expect(result.spaces.map((s) => s.name)).toEqual(['Second']);
    const extras = result.items.filter((row) => row.space === 'Second');
    expect(extras).toHaveLength(parsed.favorites.length - 12);
    expect(extras.every((row) => row.kind === 'pin' && row.folderPath.length === 0)).toBe(true);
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
    applyArcImport(doc, result, { now: NOW, homeBrowser: 'chrome' });
    const rows = sidebarRows(doc);
    expect(rows.map((r) => `${r.kind}:${r.title}`)).toEqual(['folder:Docs', 'pin:A', 'folder:Docs', 'pin:B']);
    const again = applyArcImport(doc, result, { now: NOW, homeBrowser: 'chrome' });
    expect(again.added).toEqual({ spaces: 0, folders: 0, pinnedTabs: 0, favorites: 0 });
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

  it('names what could not be imported', () => {
    const outcome = importSample('skipped-kinds');
    if (!outcome.ok) throw new Error('expected a readable sample');
    const lines = arcSkippedLines(arcImportResult(outcome.parsed).skipped);
    expect(lines).toEqual(expect.arrayContaining(['6 unpinned tabs', '4 Easels', '2 Boosts', '3 split views']));
  });
});
