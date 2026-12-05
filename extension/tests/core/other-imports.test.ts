/**
 * The other ways in (build document X2): a bookmarks HTML file into a chosen
 * Space, and the Search browser's search-spaces export. Every shared sample in
 * shared/fixtures/bookmarks-html and shared/fixtures/search-spaces is imported
 * and compared with its expected file; then the preview, no-duplicates and
 * nothing-changes-on-failure rules they share with Arc import.
 */
import { describe, expect, it } from 'vitest';
import type { BookmarkRow } from '../../src/core/bookmarks-import';
import { applyBookmarks, bookmarksPreviewText, bookmarksResult, bookmarksSkippedLines, cleanText, decodeEntities, parseBookmarksHtml, previewBookmarksInto, tagAttributes } from '../../src/core/bookmarks-import';
import { createItem, createSpace, favorites, pinnedTree, spacesInOrder } from '../../src/core/document';
import type { LifeboatDocument } from '../../src/core/model';
import { emptyDocument } from '../../src/core/model';
import type { SearchRow, SearchSpaceInfo } from '../../src/core/search-spaces-import';
import { applySearchSpaces, parseSearchSpaces, searchSpacesResult, searchSpacesSkippedLines } from '../../src/core/search-spaces-import';
import { clone } from '../../src/core/util';
import { BOOKMARKS_DIR, readBytes, readJson, samplesIn, SEARCH_DIR } from '../helpers/fixtures';

const NOW = Date.parse('2026-12-05T10:00:00Z');
const options = (at = NOW) => ({ now: at, homeBrowser: 'chrome' });

function docWithSpace(name = 'Reading'): { doc: LifeboatDocument; spaceId: string } {
  const doc = emptyDocument();
  const space = createSpace(doc, { name, homeBrowser: 'chrome' }, NOW);
  return { doc, spaceId: space.id };
}

function zone(doc: LifeboatDocument, spaceId: string): BookmarkRow[] {
  return pinnedTree(doc, spaceId).map((row) => ({ kind: row.item.kind as BookmarkRow['kind'], title: row.item.title, customTitle: row.item.customTitle ?? null, url: row.item.url ?? null, folderPath: row.folderPath }));
}

function padded(bytes: Uint8Array, length: number): Uint8Array {
  const out = new Uint8Array(length).fill(32);
  out.set(bytes, 0);
  return out;
}

// ───────────────────────────── bookmarks ─────────────────────────────

interface BookmarksExpected {
  counts?: { folders: number; pinnedTabs: number };
  skipped?: { duplicates: number; nonWeb: number };
  items?: BookmarkRow[];
  error?: { part: string };
}

describe('bookmarks file: every shared sample (X2)', () => {
  const samples = samplesIn(BOOKMARKS_DIR, '.html');

  it('finds every sample', () => {
    expect(samples).toHaveLength(16);
  });

  for (const name of samples) {
    const expected = readJson<BookmarksExpected>(`${BOOKMARKS_DIR}${name}.expected.json`);
    it(`${name}: matches its expected file`, () => {
      const outcome = parseBookmarksHtml(readBytes(`${BOOKMARKS_DIR}${name}.html`));
      if (expected.error) {
        expect(outcome.ok).toBe(false);
        if (!outcome.ok) {
          expect(outcome.part).toBe(expected.error.part);
          expect(outcome.message).toMatch(/Nothing was imported/);
        }
        return;
      }
      if (!outcome.ok) throw new Error(outcome.message);
      const result = bookmarksResult(outcome.parsed);
      expect(result.counts).toEqual(expected.counts);
      expect(result.skipped).toEqual(expected.skipped);
      expect(result.items).toEqual(expected.items);
    });

    if (!expected.error) {
      it(`${name}: imported into an empty Space gives the same rows, and a second import adds nothing`, () => {
        const outcome = parseBookmarksHtml(readBytes(`${BOOKMARKS_DIR}${name}.html`));
        if (!outcome.ok) throw new Error(outcome.message);
        const { doc, spaceId } = docWithSpace();
        const first = applyBookmarks(doc, outcome.parsed, spaceId, options());
        expect(first?.added).toEqual(expected.counts);
        expect(zone(doc, spaceId)).toEqual(expected.items);
        const before = clone(doc);
        const second = applyBookmarks(doc, outcome.parsed, spaceId, options(NOW + 1000));
        expect(second?.added).toEqual({ folders: 0, pinnedTabs: 0 });
        expect(doc).toEqual(before);
        // Favorites and other Spaces are never touched.
        expect(favorites(doc)).toEqual([]);
        expect(doc.spaces).toHaveLength(1);
      });
    }
  }

  it('into a Space that already has items: duplicates skipped, the folder reused, nothing already there changed', () => {
    const spec = readJson<{ sample: string; existing: BookmarkRow[]; addedCounts: { folders: number; pinnedTabs: number }; added: BookmarkRow[]; skipped: { duplicates: number; nonWeb: number } }>(`${BOOKMARKS_DIR}into-existing-space.expected.json`);
    const { doc, spaceId } = docWithSpace();
    const folderIds = new Map<string, string>();
    for (const row of spec.existing) {
      const parentId = row.folderPath.length > 0 ? (folderIds.get(row.folderPath.join('/')) ?? null) : null;
      const item = createItem(doc, { kind: row.kind as 'pin' | 'folder', spaceId, parentId, title: row.title, url: row.url }, NOW);
      if (row.kind === 'folder') folderIds.set([...row.folderPath, row.title].join('/'), item.id);
    }
    const existing = clone(doc.items);
    const outcome = parseBookmarksHtml(readBytes(`${BOOKMARKS_DIR}${spec.sample}`));
    if (!outcome.ok) throw new Error(outcome.message);

    // The preview says it first, and changes nothing.
    const untouched = clone(doc);
    const preview = previewBookmarksInto(doc, outcome.parsed, spaceId, options());
    expect(doc).toEqual(untouched);
    expect(preview?.added).toEqual(spec.addedCounts);
    expect(preview?.skipped).toEqual(spec.skipped);
    expect(preview?.addedRows).toEqual(spec.added);

    const applied = applyBookmarks(doc, outcome.parsed, spaceId, options());
    expect(applied).toEqual(preview);
    for (const item of existing) expect(doc.items.find((i) => i.id === item.id)).toEqual(item);
    // The file's "Work" went into the existing "work".
    expect(doc.items.filter((i) => i.kind === 'folder' && i.title.toLowerCase() === 'work')).toHaveLength(1);
    expect(applyBookmarks(doc, outcome.parsed, spaceId, options())?.added).toEqual({ folders: 0, pinnedTabs: 0 });
  });

  it('a file over 64 MB is refused, part size; exactly 64 MB is read', () => {
    const chrome = readBytes(`${BOOKMARKS_DIR}chrome.html`);
    const refused = parseBookmarksHtml(padded(chrome, 67_108_865));
    expect(refused.ok === false && refused.part).toBe('size');
    const read = parseBookmarksHtml(padded(chrome, 67_108_864));
    if (!read.ok) throw new Error(read.message);
    expect(bookmarksResult(read.parsed).items).toEqual(readJson<BookmarksExpected>(`${BOOKMARKS_DIR}chrome.expected.json`).items);
  });

  it('a refused file changes nothing', () => {
    const { doc } = docWithSpace();
    const before = clone(doc);
    for (const name of ['damaged-empty', 'damaged-chrome-json', 'damaged-not-a-bookmarks-file']) expect(parseBookmarksHtml(readBytes(`${BOOKMARKS_DIR}${name}.html`)).ok).toBe(false);
    expect(doc).toEqual(before);
  });

  it('decodes entities in one pass, and only the ones the rules name', () => {
    expect(decodeEntities('&amp;lt; &LT; &#38; &#x26; &eacute; &#0; &#xD800; &amp & &#1114112;')).toBe('&lt; < & & &eacute; &#0; &#xD800; &amp & &#1114112;');
    expect(cleanText('  <b>Bold</b>&nbsp;and\n\t more  ')).toBe('Bold and more');
    expect(tagAttributes(` HREF = 'https://a.example.com/?x="1"' href="second" FOLDED data-x=y&amp;z`)).toEqual({ href: 'https://a.example.com/?x="1"', folded: '', 'data-x': 'y&z' });
  });

  it('words the preview and the summary', () => {
    expect(bookmarksPreviewText({ folders: 3, pinnedTabs: 12 })).toBe('12 pinned tabs, 3 folders');
    expect(bookmarksSkippedLines({ duplicates: 1, nonWeb: 2 })).toHaveLength(2);
  });
});

// ───────────────────────────── search-spaces ─────────────────────────────

interface SearchExpected {
  counts?: { spaces: number; folders: number; pinnedTabs: number; favorites: number };
  skipped?: { openTabs: number; duplicates: number; other: number };
  spaces?: SearchSpaceInfo[];
  items?: SearchRow[];
  error?: { part: string };
}

function sidebar(doc: LifeboatDocument): SearchRow[] {
  const rows: SearchRow[] = favorites(doc).map((item) => ({ space: null, kind: 'favorite', title: item.title, customTitle: item.customTitle ?? null, url: item.url ?? null, folderPath: [] }));
  for (const space of spacesInOrder(doc)) {
    for (const row of pinnedTree(doc, space.id)) rows.push({ space: space.name, kind: row.item.kind as SearchRow['kind'], title: row.item.title, customTitle: row.item.customTitle ?? null, url: row.item.url ?? null, folderPath: row.folderPath });
  }
  return rows;
}

describe('search-spaces file: every shared sample (X2)', () => {
  const samples = samplesIn(SEARCH_DIR, '.json');

  it('finds every sample', () => {
    expect(samples).toHaveLength(12);
  });

  for (const name of samples) {
    const expected = readJson<SearchExpected>(`${SEARCH_DIR}${name}.expected.json`);
    it(`${name}: matches its expected file`, () => {
      const outcome = parseSearchSpaces(readBytes(`${SEARCH_DIR}${name}.json`));
      if (expected.error) {
        expect(outcome.ok).toBe(false);
        if (!outcome.ok) {
          expect(outcome.part).toBe(expected.error.part);
          expect(outcome.message).toMatch(/Nothing was imported/);
        }
        return;
      }
      if (!outcome.ok) throw new Error(outcome.message);
      const result = searchSpacesResult(outcome.parsed);
      expect(result.counts).toEqual(expected.counts);
      expect(result.skipped).toEqual(expected.skipped);
      expect(result.spaces).toEqual(expected.spaces);
      expect(result.items).toEqual(expected.items);
    });

    if (!expected.error) {
      it(`${name}: applying it gives the same sidebar, and applying it again changes nothing`, () => {
        const outcome = parseSearchSpaces(readBytes(`${SEARCH_DIR}${name}.json`));
        if (!outcome.ok) throw new Error(outcome.message);
        const result = searchSpacesResult(outcome.parsed);
        const doc = emptyDocument();
        expect(applySearchSpaces(doc, result, options()).added).toEqual(expected.counts);
        expect(sidebar(doc)).toEqual(expected.items);
        expect(spacesInOrder(doc).map(({ name: n, color, icon }) => ({ name: n, color, icon: icon ?? null }))).toEqual((expected.spaces ?? []).map(({ name: n, color, icon }) => ({ name: n, color, icon })));
        const before = clone(doc);
        expect(applySearchSpaces(doc, result, options(NOW + 1000)).added).toEqual({ spaces: 0, folders: 0, pinnedTabs: 0, favorites: 0 });
        expect(doc).toEqual(before);
      });
    }
  }

  it('a file over 64 MB is refused, part size; exactly 64 MB is read', () => {
    const simple = readBytes(`${SEARCH_DIR}simple.json`);
    const refused = parseSearchSpaces(padded(simple, 67_108_865));
    expect(refused.ok === false && refused.part).toBe('size');
    const read = parseSearchSpaces(padded(simple, 67_108_864));
    if (!read.ok) throw new Error(read.message);
    expect(searchSpacesResult(read.parsed).items).toEqual(readJson<SearchExpected>(`${SEARCH_DIR}simple.expected.json`).items);
  });

  it('unticking a Space leaves it out, and its profile’s extra favorites go to the first ticked Space', () => {
    const outcome = parseSearchSpaces(readBytes(`${SEARCH_DIR}two-profiles.json`));
    if (!outcome.ok) throw new Error(outcome.message);
    const all = searchSpacesResult(outcome.parsed);
    const kept = all.spaces.slice(1).map((space) => space.name);
    const partial = searchSpacesResult(outcome.parsed, new Set(kept));
    expect(partial.spaces.map((space) => space.name)).toEqual(kept);
    expect(partial.items.some((row) => row.space === all.spaces[0]?.name)).toBe(false);
    expect(partial.counts.favorites).toBe(all.counts.favorites);
  });

  it('names what was not imported', () => {
    expect(searchSpacesSkippedLines({ openTabs: 2, duplicates: 0, other: 1 })).toEqual(['2 open tabs', '1 other item (live folders, pins without a web address)']);
  });
});
