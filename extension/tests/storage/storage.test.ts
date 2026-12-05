/** The storage layer: the document in storage.local, the archive in IndexedDB. */
import { IDBFactory } from 'fake-indexeddb';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import type { ArchiveEntry } from '../../src/core/model';
import { installFakeBrowser } from '../helpers/fake-chrome';
import type { FakeBrowser } from '../helpers/fake-chrome';
import type * as Documents from '../../src/core/document';
import type * as ArchiveDb from '../../src/storage/archive-db';
import type * as Store from '../../src/storage/store';

let fake: FakeBrowser;
let store: typeof Store;
let db: typeof ArchiveDb;
let documents: typeof Documents;

beforeEach(async () => {
  vi.resetModules();
  (globalThis as { indexedDB?: unknown }).indexedDB = new IDBFactory();
  fake = installFakeBrowser();
  store = await import('../../src/storage/store');
  db = await import('../../src/storage/archive-db');
  documents = await import('../../src/core/document');
});

describe('the document', () => {
  it('is an empty, well-formed document before anything is stored', async () => {
    const doc = await store.loadDocument();
    expect(doc).toMatchObject({ format: 'lifeboat-backup', version: 1, spaces: [], items: [], rules: [], boosts: [], tombstones: [], settings: {}, routingFallback: { kind: 'miniWindow' } });
  });

  it('prepareDocument gives a new install one Space, once', async () => {
    await store.prepareDocument();
    await store.prepareDocument();
    const doc = await store.loadDocument();
    expect(doc.spaces).toHaveLength(1);
    expect(doc.spaces[0]).toMatchObject({ name: 'Personal', archivePeriod: '12h', homeBrowser: 'chrome' });
    expect(doc.spaces[0]!.id).toMatch(/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/);
  });

  it('stamps updatedAt on every change and leaves a tombstone for every deletion', async () => {
    await store.prepareDocument();
    const t0 = Date.UTC(2026, 10, 1, 8, 0, 0);
    const clock = vi.spyOn(Date, 'now').mockReturnValue(t0);
    const space = await store.updateDocument((doc, now) => documents.createSpace(doc, { name: 'Work', homeBrowser: 'chrome' }, now));
    expect(space.updatedAt).toBe('2026-11-01T08:00:00Z');
    const pin = await store.updateDocument((doc, now) => documents.createItem(doc, { kind: 'pin', spaceId: space.id, title: 'Wiki', url: 'https://wiki.example.com/' }, now));

    clock.mockReturnValue(t0 + 60_000);
    await store.updateDocument((doc, now) => documents.renameItem(doc, pin.id, 'The wiki', now));
    let doc = await store.loadDocument();
    expect(doc.items[0]).toMatchObject({ customTitle: 'The wiki', updatedAt: '2026-11-01T08:01:00Z' });
    expect(doc.spaces.find((s) => s.id === space.id)!.updatedAt).toBe('2026-11-01T08:00:00Z'); // Untouched records keep their stamp.

    clock.mockReturnValue(t0 + 120_000);
    await store.updateDocument((draft, now) => documents.deleteItem(draft, pin.id, now));
    doc = await store.loadDocument();
    expect(doc.items).toHaveLength(0);
    expect(doc.tombstones).toEqual([{ id: pin.id, deletedAt: '2026-11-01T08:02:00Z' }]);
  });

  it('drops tombstones after 90 days', async () => {
    const now = Date.UTC(2026, 11, 1);
    vi.spyOn(Date, 'now').mockReturnValue(now);
    await store.writeKey('lifeboat.doc', {
      ...(await store.loadDocument()),
      tombstones: [
        { id: 'aaaaaaaa-0000-4000-8000-000000000001', deletedAt: '2026-11-20T00:00:00Z' },
        { id: 'aaaaaaaa-0000-4000-8000-000000000002', deletedAt: '2026-08-01T00:00:00Z' },
      ],
    });
    const doc = await store.prepareDocument();
    expect(doc.tombstones.map((t) => t.id)).toEqual(['aaaaaaaa-0000-4000-8000-000000000001']);
  });

  it('writes nothing when a change throws, and nothing when nothing changed', async () => {
    await store.prepareDocument();
    const before = JSON.stringify(fake.local.data);
    const set = vi.spyOn(fake.local, 'set');
    await expect(
      store.updateDocument((doc) => {
        doc.spaces.length = 0;
        throw new Error('no');
      }),
    ).rejects.toThrow('no');
    await store.updateDocument(() => undefined);
    expect(set).not.toHaveBeenCalled();
    expect(JSON.stringify(fake.local.data)).toBe(before);
  });

  it('serialises changes that arrive together, so none is lost', async () => {
    await store.prepareDocument();
    await Promise.all(
      Array.from({ length: 25 }, (_, i) => store.updateDocument((doc, now) => documents.createSpace(doc, { name: `Space ${i}`, homeBrowser: 'chrome' }, now))),
    );
    const doc = await store.loadDocument();
    expect(doc.spaces).toHaveLength(26);
    expect(new Set(doc.spaces.map((s) => s.order)).size).toBe(26);
  });

  it('keeps unknown properties, and repairs a damaged stored value instead of failing', async () => {
    await store.writeKey('lifeboat.doc', { spaces: 'nonsense', futureThing: { a: 1 }, settings: null });
    const doc = await store.loadDocument();
    expect(doc.spaces).toEqual([]);
    expect(doc.settings).toEqual({});
    expect((doc as Record<string, unknown>).futureThing).toEqual({ a: 1 });
  });

  it('tells every context when the document changes', async () => {
    const seen: number[] = [];
    const stop = store.onDocumentChanged((doc) => seen.push(doc.spaces.length));
    await store.prepareDocument();
    stop();
    await store.updateDocument((doc, now) => documents.createSpace(doc, { name: 'Work', homeBrowser: 'chrome' }, now));
    expect(seen).toEqual([1]);
  });

  it('keeps device-only state apart from the document, so it never travels in a backup', async () => {
    await store.updateDevice((state) => {
      state.pairingToken = 'secret-token';
    });
    expect((await store.loadDevice()).pairingToken).toBe('secret-token');
    expect(JSON.stringify(await store.loadDocument())).not.toContain('secret-token');
  });

  it('session values last only for the browser session, and are absent where the browser has none', async () => {
    await store.writeSession('lifeboat.handoff', { a: 1 });
    expect(await store.readSession('lifeboat.handoff')).toEqual({ a: 1 });
    await store.removeSession('lifeboat.handoff');
    expect(await store.readSession('lifeboat.handoff')).toBeUndefined();
    installFakeBrowser({ without: ['storage.session'] });
    await store.writeSession('x', 1);
    expect(await store.readSession('x')).toBeUndefined();
  });
});

describe('the archive database', () => {
  const entry = (n: number, patch: Partial<ArchiveEntry> = {}): ArchiveEntry => ({
    id: `bbbbbbbb-0000-4000-8000-${String(n).padStart(12, '0')}`,
    title: `Page ${n}`,
    url: `https://site${n}.example.com/path`,
    spaceId: null,
    spaceName: null,
    browser: 'chrome',
    closedAt: new Date(Date.UTC(2026, 10, 1, 0, n)).toISOString().replace(/\.\d{3}Z$/, 'Z'),
    reason: 'auto',
    ...patch,
  });

  it('lists newest first, and skips ids it already holds', async () => {
    expect(await db.addArchiveEntries([entry(1), entry(3), entry(2)])).toBe(3);
    expect(await db.addArchiveEntries([entry(2, { title: 'Changed' }), entry(4)])).toBe(1);
    expect((await db.allArchiveEntries()).map((e) => e.title)).toEqual(['Page 4', 'Page 3', 'Page 2', 'Page 1']);
    expect(await db.countArchive()).toBe(4);
    expect((await db.getArchiveEntry(entry(3).id))!.title).toBe('Page 3');
  });

  it('searches title and address, and filters by Space', async () => {
    const work = 'cccccccc-0000-4000-8000-000000000001';
    await db.addArchiveEntries([
      entry(1, { title: 'Q3 budget', url: 'https://sheets.example.com/q3', spaceId: work, spaceName: 'Work' }),
      entry(2, { title: 'Holiday ideas', url: 'https://travel.example.org/budget-trips' }),
      entry(3, { title: 'Recipes', url: 'https://food.example.net/', spaceId: work, spaceName: 'Work' }),
    ]);
    expect((await db.searchArchive({ query: 'budget' })).map((e) => e.title)).toEqual(['Q3 budget', 'Holiday ideas']);
    expect((await db.searchArchive({ query: 'budget', spaceId: work })).map((e) => e.title)).toEqual(['Q3 budget']);
    expect((await db.searchArchive({ spaceId: work })).map((e) => e.title)).toEqual(['Recipes', 'Q3 budget']);
    expect((await db.searchArchive({ spaceId: null })).map((e) => e.title)).toEqual(['Holiday ideas']);
    expect((await db.searchArchive({ query: 'food.example' })).map((e) => e.title)).toEqual(['Recipes']);
    expect(await db.searchArchive({ query: 'zzzz' })).toEqual([]);
    expect(await db.searchArchive({ limit: 2 })).toHaveLength(2);
  });

  it('applies the retention period, and keeps everything when it is "forever"', async () => {
    const now = Date.UTC(2026, 11, 15);
    const days = (n: number) => new Date(now - n * 86_400_000).toISOString().replace(/\.\d{3}Z$/, 'Z');
    await db.addArchiveEntries([entry(1, { closedAt: days(1) }), entry(2, { closedAt: days(29) }), entry(3, { closedAt: days(31) })]);
    expect(await db.pruneArchive(null, now)).toBe(0);
    expect(await db.pruneArchive(30, now)).toBe(1);
    expect((await db.allArchiveEntries()).map((e) => e.title)).toEqual(['Page 1', 'Page 2']);
    expect(await db.pruneArchive(7, now)).toBe(1);
  });

  it('removes and clears', async () => {
    await db.addArchiveEntries([entry(1), entry(2)]);
    await db.removeArchiveEntries([entry(1).id, 'not-there']);
    expect(await db.countArchive()).toBe(1);
    await db.clearArchive();
    expect(await db.countArchive()).toBe(0);
  });

  it('searches 10,000 entries within the 50 ms the command bar allows', async () => {
    const many = Array.from({ length: 10_000 }, (_, i) => entry(i, { title: `Document number ${i} about ${i % 7 === 0 ? 'budgets' : 'meetings'}`, url: `https://docs.example.com/d/${i}` }));
    db.filterArchive(many, { query: 'warm up', limit: 20 });
    const started = performance.now();
    const found = db.filterArchive(many, { query: 'q3 bud', limit: 20 });
    const hits = db.filterArchive(many, { query: 'budg 77', limit: 20 });
    const elapsed = (performance.now() - started) / 2;
    expect(found).toEqual([]);
    expect(hits.length).toBeGreaterThan(0);
    expect(elapsed).toBeLessThan(50);
  });
});
