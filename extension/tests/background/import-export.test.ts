/** Arc import (F2) and the backup file (F9), through the same requests the sidebar sends. */
import { readFileSync } from 'node:fs';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { arcImportResult, parseArcSidebar } from '../../src/core/arc-import';
import { parseBookmarksHtml } from '../../src/core/bookmarks-import';
import { parseSearchSpaces, searchSpacesResult } from '../../src/core/search-spaces-import';
import { pinnedTree, spacesInOrder } from '../../src/core/document';
import { readBackup, validateBackup } from '../../src/core/backup';
import { mergeFromApp } from '../../src/core/pairing-merge';
import { toTime } from '../../src/core/util';
import { ARC_DIR, BACKUP_DIR, BOOKMARKS_DIR, readBytes, readJson, SEARCH_DIR } from '../helpers/fixtures';
import { boot, spaceIds } from '../helpers/worker';

const text = (name: string) => readFileSync(`${BACKUP_DIR}${name}`, 'utf8');

function arcResult(name: string, ticked: Set<string> | null = null) {
  const parsed = parseArcSidebar(readBytes(`${ARC_DIR}${name}.json`));
  if (!parsed.ok) throw new Error(parsed.message);
  return arcImportResult(parsed.parsed, ticked);
}

describe('Arc import', () => {
  it('imports 3 Spaces and 40 pinned tabs, opens no tabs, and shows them as closed items (F2 acceptance 1)', async () => {
    const worker = await boot();
    const tabsBefore = worker.fake.tabs.size;
    const result = arcResult('acceptance-3-spaces-40-pins');
    expect(result.counts).toMatchObject({ spaces: 3, pinnedTabs: 40 });
    const { added } = await worker.ask('arc.apply', { result });
    // A new Lifeboat already has an empty Space called Personal; Arc's Personal becomes that one.
    expect(added).toMatchObject({ spaces: 2, pinnedTabs: 40, folders: 8 });
    expect((await worker.doc()).spaces).toHaveLength(3);
    expect((await worker.doc()).items.filter((i) => i.kind === 'pin')).toHaveLength(40);

    const doc = await worker.doc();
    const expected = readJson<{ spaces: { name: string }[]; items: { space: string | null; kind: string; title: string; folderPath: string[] }[] }>(`${ARC_DIR}acceptance-3-spaces-40-pins.expected.json`);
    const names = spacesInOrder(doc).map((s) => s.name);
    expect(names.slice(-3)).toEqual(expected.spaces.map((s) => s.name));
    for (const space of expected.spaces) {
      const id = spaceIds(doc)[space.name] as string;
      const rows = pinnedTree(doc, id).map((row) => ({ kind: row.item.kind, title: row.item.title, folderPath: row.folderPath }));
      expect(rows).toEqual(expected.items.filter((i) => i.space === space.name).map((i) => ({ kind: i.kind, title: i.title, folderPath: i.folderPath })));
    }
    expect(worker.fake.tabs.size).toBe(tabsBefore);
    expect(Object.values((await worker.live()).tabs).every((t) => t.itemId === null)).toBe(true);
    expect(doc.spaces.filter((s) => expected.spaces.some((e) => e.name === s.name)).every((s) => s.homeBrowser === 'chrome')).toBe(true);
  });

  it('importing again adds only what is new (F2 acceptance 2)', async () => {
    const worker = await boot();
    await worker.ask('arc.apply', { result: arcResult('acceptance-3-spaces-40-pins') });
    const before = (await worker.doc()).items.length;
    const second = await worker.ask('arc.apply', { result: arcResult('acceptance-3-spaces-40-pins-plus-2') });
    expect(second.added).toMatchObject({ spaces: 0, folders: 0, pinnedTabs: 2, favorites: 0 });
    expect((await worker.doc()).items.length).toBe(before + 2);
    const third = await worker.ask('arc.apply', { result: arcResult('acceptance-3-spaces-40-pins-plus-2') });
    expect(third.added).toMatchObject({ spaces: 0, folders: 0, pinnedTabs: 0, favorites: 0 });
  });

  it('imports only the Spaces left ticked', async () => {
    const worker = await boot();
    const parsed = parseArcSidebar(readBytes(`${ARC_DIR}acceptance-3-spaces-40-pins.json`));
    if (!parsed.ok) throw new Error('unexpected');
    const all = arcImportResult(parsed.parsed, null);
    const [keep, leave] = all.spaces.map((s) => s.name).filter((name) => name !== 'Personal') as [string, string];
    const ticked = arcResult('acceptance-3-spaces-40-pins', new Set([keep]));
    expect(ticked.counts.spaces).toBe(1);
    await worker.ask('arc.apply', { result: ticked });
    const doc = await worker.doc();
    expect(doc.spaces.map((s) => s.name)).toContain(keep);
    expect(doc.spaces.map((s) => s.name)).not.toContain(leave);
    expect(doc.items.every((i) => i.spaceId === null || i.spaceId === spaceIds(doc)[keep])).toBe(true);
  });

  it('a damaged file is refused before anything is sent to the worker, and nothing changes (F2 acceptance 3)', async () => {
    const worker = await boot();
    const before = JSON.stringify(await worker.doc());
    for (const name of ['damaged-truncated', 'damaged-wrong-shape', 'damaged-no-spaces']) {
      const parsed = parseArcSidebar(readBytes(`${ARC_DIR}${name}.json`));
      expect(parsed.ok).toBe(false);
      if (!parsed.ok) expect(parsed.message).toMatch(/Nothing was imported\.$/);
    }
    expect(JSON.stringify(await worker.doc())).toBe(before);
  });
});

describe('backup import', () => {
  it('Replace with a file made by the Mac app gives the same Spaces, items and rules (E1 acceptance 1, F9 acceptance 1 and 3)', async () => {
    const worker = await boot({ windows: [['https://open.example.com/']] });
    const file = JSON.parse(text('valid-v1.lifeboat.json'));
    const preview = await worker.ask('backup.preview', { text: text('valid-v1.lifeboat.json'), mode: 'replace' });
    expect(preview).toMatchObject({ mode: 'replace', spaces: { total: 4, added: 4, removed: 1 }, pins: { total: 13 }, favorites: { total: 3 }, rules: { total: 7 }, removedSpaces: ['Personal'] });
    // A preview changes nothing.
    expect((await worker.doc()).spaces.map((s) => s.name)).toEqual(['Personal']);

    await worker.ask('backup.apply', { text: text('valid-v1.lifeboat.json'), mode: 'replace' });
    const doc = await worker.doc();
    expect(spacesInOrder(doc).map((s) => s.name)).toEqual(['Work', 'Home', 'Research', 'Travel']);
    expect(doc.items.map((i) => i.id).sort()).toEqual(file.items.map((i: { id: string }) => i.id).sort());
    expect(doc.rules.map((r) => r.id).sort()).toEqual(file.rules.map((r: { id: string }) => r.id).sort());
    expect(doc.settings.searchEngine).toBe('https://search.example.com/find?q=%s');
    // Imported Boosts never arrive with their JavaScript switched on.
    expect(doc.boosts.every((b) => b.javascriptEnabled === false)).toBe(true);

    // The tab that was open is still open, now in the first Space of the file.
    const live = await worker.live();
    const open = [...worker.fake.tabs.values()].find((t) => t.url === 'https://open.example.com/')!;
    expect(live.tabs[open.id]!.spaceId).toBe(spacesInOrder(doc)[0]!.id);
    expect(await worker.archive()).toHaveLength(0);
    // The menu lists the new Spaces.
    expect(worker.fake.menus.filter((m) => m.parentId === 'lifeboat.openInSpace').map((m) => m.title)).toEqual(['Work', 'Home', 'Research', 'Travel']);
  });

  it('adds the file\'s archive entries to the device\'s archive, skipping ids already there', async () => {
    const worker = await boot();
    await worker.ask('backup.apply', { text: text('valid-v1-with-archive.lifeboat.json'), mode: 'replace' });
    expect(await worker.archive()).toHaveLength(6);
    await worker.ask('backup.apply', { text: text('valid-v1-with-archive.lifeboat.json'), mode: 'merge' });
    expect(await worker.archive()).toHaveLength(6);
  });

  it('Merge follows the shared merge example exactly, and an item on both sides appears once (F9 acceptance 2)', async () => {
    const worker = await boot();
    await worker.ask('backup.apply', { text: text('merge-device.lifeboat.json'), mode: 'replace' });
    await worker.ask('backup.apply', { text: text('merge-incoming.lifeboat.json'), mode: 'merge' });
    const doc = await worker.doc();
    const expected = readJson<{ spaces: { id: string; name: string }[]; items: { id?: string; title: string; kind: string }[]; rules: unknown[]; deletedDeviceIds: string[] }>(`${BACKUP_DIR}merge.expected.json`);
    expect(spacesInOrder(doc).map((s) => s.name)).toEqual(expected.spaces.map((s) => s.name));
    expect(doc.items).toHaveLength(expected.items.length);
    expect(doc.items.map((i) => `${i.kind}:${i.title}`).sort()).toEqual(expected.items.map((i) => `${i.kind}:${i.title}`).sort());
    expect(doc.rules).toHaveLength(expected.rules.length);
    for (const id of expected.deletedDeviceIds) expect(doc.items.some((i) => i.id === id) || doc.spaces.some((s) => s.id === id)).toBe(false);
  });

  it('a Merge that deletes a Space through a tombstone archives that Space\'s open tabs first', async () => {
    const worker = await boot({ windows: [['https://keep.example.com/', 'https://doomed.example.com/']] });
    const windowId = [...worker.fake.windows.keys()][0] as number;
    const doomed = await worker.ask('space.create', { name: 'Doomed' });
    await worker.ask('tab.moveToSpace', { tabId: worker.fake.tabsIn(windowId)[1]!.id, spaceId: doomed.id });
    const exported = JSON.parse((await worker.ask('backup.export', { includeArchive: false })).text);
    exported.spaces = exported.spaces.filter((s: { id: string }) => s.id !== doomed.id);
    exported.tombstones = [{ id: doomed.id, deletedAt: '2099-01-01T00:00:00Z' }];

    const preview = await worker.ask('backup.preview', { text: JSON.stringify(exported), mode: 'merge' });
    expect(preview.removedSpaces).toEqual(['Doomed']);
    await worker.ask('backup.apply', { text: JSON.stringify(exported), mode: 'merge' });
    expect((await worker.doc()).spaces.map((s) => s.name)).toEqual(['Personal']);
    expect([...worker.fake.tabs.values()].some((t) => t.url === 'https://doomed.example.com/')).toBe(false);
    expect((await worker.archive()).map((e) => [e.url, e.reason, e.spaceName])).toEqual([['https://doomed.example.com/', 'spaceDeleted', 'Doomed']]);
    expect(worker.fake.windows.has(windowId)).toBe(true);
  });

  it.each([
    ['newer-version.lifeboat.json', 'backup.newerVersion', 'This file was made by a newer version of Lifeboat. Update Lifeboat and try again.'],
    ['newer-version-other-shape.lifeboat.json', 'backup.newerVersion', 'This file was made by a newer version of Lifeboat. Update Lifeboat and try again.'],
    ['damaged-truncated.lifeboat.json', 'backup.notJson', null],
    ['damaged-wrong-format.lifeboat.json', 'backup.wrongFormat', null],
    ['damaged-wrong-shape.lifeboat.json', 'backup.wrongShape', null],
    ['damaged-dangling-space.lifeboat.json', 'backup.danglingReference', null],
  ])('%s is refused for both modes and changes nothing', async (name, code, message) => {
    const worker = await boot();
    await worker.ask('item.create', { kind: 'favorite', spaceId: null, title: 'Mine', url: 'https://mine.example.com/' });
    const before = JSON.stringify(await worker.doc());
    for (const mode of ['merge', 'replace'] as const) {
      await expect(worker.ask('backup.preview', { text: text(name), mode })).rejects.toMatchObject({ code, ...(message ? { message } : {}) });
      await expect(worker.ask('backup.apply', { text: text(name), mode })).rejects.toMatchObject({ code });
    }
    expect(JSON.stringify(await worker.doc())).toBe(before);
    expect(await worker.archive()).toHaveLength(0);
  });

  /** The document's records without their change stamps, sorted by id, to compare a state before and after. */
  const records = (doc: Awaited<ReturnType<Awaited<ReturnType<typeof boot>>['doc']>>) => {
    const strip = <T extends { id: string; updatedAt?: string }>(list: T[]) => list.map(({ updatedAt: _stamp, ...rest }) => rest).sort((a, b) => a.id.localeCompare(b.id));
    const { settingsUpdatedAt: _stamps, ...settings } = doc.settings as Record<string, unknown>;
    return { spaces: strip(doc.spaces), items: strip(doc.items), rules: strip(doc.rules), boosts: strip(doc.boosts), routingFallback: doc.routingFallback, settings };
  };

  it('a Replace can be undone as one action: Spaces, items, rules, Boosts, settings, tabs and archive go back (constitution 8)', async () => {
    const worker = await boot({ windows: [['https://open.example.com/', 'https://work.example.com/']] });
    const windowId = [...worker.fake.windows.keys()][0] as number;
    const personal = spaceIds(await worker.doc())['Personal'] as string;
    const work = await worker.ask('space.create', { name: 'Errands' });
    const workTab = worker.fake.tabsIn(windowId)[1]!;
    await worker.ask('tab.moveToSpace', { tabId: workTab.id, spaceId: work.id });
    await worker.ask('item.create', { kind: 'favorite', spaceId: null, title: 'Mine', url: 'https://mine.example.com/' });
    await worker.ask('item.create', { kind: 'pin', spaceId: personal, title: 'Notes', url: 'https://notes.example.com/' });
    await worker.ask('rule.create', { matchType: 'hostIs', matchValue: 'zoom.example.com', destinationKind: 'space', destinationValue: work.id });
    await worker.ask('settings.set', { patch: { searchEngine: 'https://mine.example.com/?q=%s' } });
    const before = records(await worker.doc());
    const liveBefore = await worker.live();

    const outcome = await worker.ask('backup.apply', { text: text('valid-v1-with-archive.lifeboat.json'), mode: 'replace' });
    expect(outcome.undo).toMatchObject({ label: 'Replaced everything with the backup' });
    expect((await worker.doc()).spaces.map((s) => s.name)).not.toContain('Errands');
    expect(await worker.archive()).toHaveLength(6);

    expect(await worker.ask('undo.run', { id: outcome.undo!.id })).toBe(true);
    await worker.settle();
    const after = await worker.doc();
    expect(records(after)).toEqual(before);
    // The import's tombstones for the records that came back are gone, and what the import added is tombstoned.
    const living = new Set([...after.spaces, ...after.items, ...after.rules, ...after.boosts].map((r) => r.id));
    expect(after.tombstones.some((t) => living.has(t.id))).toBe(false);
    const file = JSON.parse(text('valid-v1-with-archive.lifeboat.json'));
    for (const item of file.items as { id: string }[]) expect(after.tombstones.some((t) => t.id === item.id)).toBe(true);
    // Restored records carry a fresh stamp, so a later Merge or the paired app does not delete them again.
    expect(after.spaces.find((s) => s.id === work.id)!.updatedAt! > file.exportedAt).toBe(true);
    // The tabs are back in their own Spaces, and the file's archive entries have gone again.
    const live = await worker.live();
    expect(live.tabs[workTab.id]!.spaceId).toBe(work.id);
    expect(live.tabs[workTab.id]!.spaceId).toBe(liveBefore.tabs[workTab.id]!.spaceId);
    expect(await worker.archive()).toHaveLength(0);
  });

  it('a Merge can be undone: the deleted Space comes back and its closed tab reopens in it (constitution 8)', async () => {
    const worker = await boot({ windows: [['https://keep.example.com/', 'https://doomed.example.com/']] });
    const windowId = [...worker.fake.windows.keys()][0] as number;
    const doomed = await worker.ask('space.create', { name: 'Doomed' });
    await worker.ask('tab.moveToSpace', { tabId: worker.fake.tabsIn(windowId)[1]!.id, spaceId: doomed.id });
    await worker.ask('item.create', { kind: 'pin', spaceId: doomed.id, title: 'Plan', url: 'https://plan.example.com/' });
    const exported = JSON.parse((await worker.ask('backup.export', { includeArchive: false })).text);
    exported.spaces = exported.spaces.filter((s: { id: string }) => s.id !== doomed.id);
    exported.items = exported.items.filter((i: { spaceId: string | null }) => i.spaceId !== doomed.id);
    exported.items.push({ id: 'aaaaaaaa-0000-4000-8000-0000000000f1', kind: 'favorite', spaceId: null, parentId: null, title: 'From the file', url: 'https://file.example.com/', customTitle: null, order: 50, updatedAt: '2099-01-01T00:00:00Z' });
    exported.tombstones = [{ id: doomed.id, deletedAt: '2099-01-01T00:00:00Z' }];
    exported.archive = [{ id: 'aaaaaaaa-0000-4000-8000-0000000000a1', title: 'Old', url: 'https://old.example.com/', spaceId: null, spaceName: null, browser: 'chrome', closedAt: '2026-11-30T09:00:00Z', reason: 'auto' }];
    const before = records(await worker.doc());

    const outcome = await worker.ask('backup.apply', { text: JSON.stringify(exported), mode: 'merge' });
    expect(outcome.undo).toMatchObject({ label: 'Merged the backup' });
    expect([...worker.fake.tabs.values()].some((t) => t.url === 'https://doomed.example.com/')).toBe(false);
    expect((await worker.doc()).items.some((i) => i.title === 'From the file')).toBe(true);
    expect(await worker.archive()).toHaveLength(2);

    expect(await worker.ask('undo.run', { id: outcome.undo!.id })).toBe(true);
    await worker.settle();
    expect(records(await worker.doc())).toEqual(before);
    const reopened = [...worker.fake.tabs.values()].find((t) => t.url === 'https://doomed.example.com/');
    expect(reopened).toBeDefined();
    expect((await worker.live()).tabs[reopened!.id]!.spaceId).toBe(doomed.id);
    // Neither the entry for the closed tab nor the file's own entry stays in the archive.
    expect(await worker.archive()).toHaveLength(0);
  });

  it('archive entries that were already on the device stay when an import is undone', async () => {
    const worker = await boot();
    await worker.ask('backup.apply', { text: text('valid-v1-with-archive.lifeboat.json'), mode: 'replace' });
    const second = await worker.ask('backup.apply', { text: text('valid-v1-with-archive.lifeboat.json'), mode: 'merge' });
    expect(await worker.ask('undo.run', { id: second.undo!.id })).toBe(true);
    expect(await worker.archive()).toHaveLength(6);
  });

  it('a Replace that would leave no Space creates one, so the sidebar always has a place for tabs', async () => {
    const worker = await boot();
    const exported = JSON.parse((await worker.ask('backup.export', { includeArchive: false })).text);
    exported.spaces = [];
    exported.items = [];
    exported.rules = [];
    await worker.ask('backup.apply', { text: JSON.stringify(exported), mode: 'replace' });
    expect((await worker.doc()).spaces).toHaveLength(1);
  });
});

describe('an import stamps no setting (shared/schema/README.md, Import: Replace)', () => {
  const FILE_STAMPS = { appearance: '2026-06-01T08:00:00Z', searchEngine: '2026-06-02T08:00:00Z', 'shortcuts.commandBar.open': '2026-06-03T08:00:00Z' };

  it('a Replace keeps the file’s settingsUpdatedAt exactly', async () => {
    const worker = await boot();
    await worker.ask('settings.set', { patch: { searchEngine: 'https://mine.example.com/?q=%s' } });
    expect((await worker.doc()).settings.settingsUpdatedAt).toBeDefined();
    const file = JSON.parse(text('valid-v1.lifeboat.json'));
    file.settings.settingsUpdatedAt = { ...FILE_STAMPS };
    await worker.ask('backup.apply', { text: JSON.stringify(file), mode: 'replace' });
    expect((await worker.doc()).settings.settingsUpdatedAt).toEqual(FILE_STAMPS);
  });

  it('a Replace with a file that has no settingsUpdatedAt leaves none', async () => {
    const worker = await boot();
    await worker.ask('settings.set', { patch: { searchEngine: 'https://mine.example.com/?q=%s' } });
    const file = JSON.parse(text('valid-v1.lifeboat.json'));
    expect(file.settings.settingsUpdatedAt).toBeUndefined();
    await worker.ask('backup.apply', { text: JSON.stringify(file), mode: 'replace' });
    const settings = (await worker.doc()).settings;
    expect(settings.searchEngine).toBe(file.settings.searchEngine);
    expect('settingsUpdatedAt' in settings).toBe(false);
  });

  it('a Merge that takes a setting from the file keeps the file’s stamp for it, and the device’s stamps for its own', async () => {
    const worker = await boot();
    await worker.ask('settings.set', { patch: { searchEngine: 'https://mine.example.com/?q=%s' } });
    const mine = (await worker.doc()).settings;
    const myStamp = (mine.settingsUpdatedAt as Record<string, string>)['searchEngine'];
    expect(myStamp).toBeDefined();
    expect('appearance' in mine).toBe(false);
    const file = JSON.parse(text('valid-v1.lifeboat.json'));
    file.settings.settingsUpdatedAt = { ...FILE_STAMPS };
    await worker.ask('backup.apply', { text: JSON.stringify(file), mode: 'merge' });
    const settings = (await worker.doc()).settings;
    const stamps = settings.settingsUpdatedAt as Record<string, string>;
    // Taken from the file: the file's value and the file's stamp.
    expect(settings.appearance).toBe('dark');
    expect(stamps['appearance']).toBe(FILE_STAMPS.appearance);
    // Kept from the device: the device's value and the device's stamp.
    expect(settings.searchEngine).toBe('https://mine.example.com/?q=%s');
    expect(stamps['searchEngine']).toBe(myStamp);
    // Nothing is stamped with the import's time.
    for (const [key, stamp] of Object.entries(stamps)) expect([myStamp, ...Object.values(FILE_STAMPS)], key).toContain(stamp);
  });

  it('undoing a Replace is a new change: what it puts back is stamped now', async () => {
    const worker = await boot();
    await worker.ask('settings.set', { patch: { searchEngine: 'https://mine.example.com/?q=%s' } });
    const file = JSON.parse(text('valid-v1.lifeboat.json'));
    file.settings.settingsUpdatedAt = { ...FILE_STAMPS };
    const outcome = await worker.ask('backup.apply', { text: JSON.stringify(file), mode: 'replace' });
    const undoneAt = toTime(Date.now());
    expect(await worker.ask('undo.run', { id: outcome.undo!.id })).toBe(true);
    await worker.settle();
    const settings = (await worker.doc()).settings;
    const stamps = settings.settingsUpdatedAt as Record<string, string>;
    expect(settings.searchEngine).toBe('https://mine.example.com/?q=%s');
    expect(stamps['searchEngine']! >= undoneAt).toBe(true);
    expect(stamps['appearance']! >= undoneAt).toBe(true);
  });
});

describe('undoing an import while paired sticks (pairing-protocol.md, Data)', () => {
  afterEach(() => {
    vi.useRealTimers();
  });

  it('the pin the import deleted stays back and the pin it added stays gone after the app’s copy is merged in', async () => {
    vi.useFakeTimers({ toFake: ['Date'] });
    const T0 = Date.parse('2026-12-01T10:00:00Z');
    const at = (seconds: number): number => T0 + seconds * 1000;
    vi.setSystemTime(at(0));
    const worker = await boot();
    const personal = spaceIds(await worker.doc())['Personal'] as string;
    const p1 = await worker.ask('item.create', { kind: 'pin', spaceId: personal, title: 'P1', url: 'https://p1.example.com/' });

    // A file that deletes P1 and adds P2.
    vi.setSystemTime(at(10));
    const file = JSON.parse((await worker.ask('backup.export', { includeArchive: false })).text);
    const p2 = { id: 'aaaaaaaa-0000-4000-8000-0000000000b2', kind: 'pin', spaceId: personal, parentId: null, title: 'P2', url: 'https://p2.example.com/', customTitle: null, order: 99, updatedAt: toTime(at(10)) };
    file.items = file.items.filter((item: { id: string }) => item.id !== p1.id).concat([p2]);
    file.tombstones = [{ id: p1.id, deletedAt: toTime(at(10)) }];

    vi.setSystemTime(at(20));
    const outcome = await worker.ask('backup.apply', { text: JSON.stringify(file), mode: 'merge' });
    const imported = await worker.doc();
    expect(imported.items.map((item) => item.id)).toContain(p2.id);
    expect(imported.items.map((item) => item.id)).not.toContain(p1.id);
    // The paired app is sent this document and keeps it: P1's tombstone and P2.
    const appCopy = structuredClone(imported);

    // Within the Undo offer's 10 seconds.
    vi.setSystemTime(at(25));
    expect(await worker.ask('undo.run', { id: outcome.undo!.id })).toBe(true);
    await worker.settle();
    const undone = await worker.doc();
    expect(undone.items.map((item) => item.id)).toContain(p1.id);
    expect(undone.items.map((item) => item.id)).not.toContain(p2.id);

    // The app's last copy arrives again (data.replace) and is merged in: both changes of the Undo survive.
    const merged = mergeFromApp(undone, appCopy, at(40)).doc;
    expect(merged.items.map((item) => item.id)).toContain(p1.id);
    expect(merged.items.map((item) => item.id)).not.toContain(p2.id);
    expect(merged.tombstones.map((tombstone) => tombstone.id)).toContain(p2.id);
    expect(merged.tombstones.map((tombstone) => tombstone.id)).not.toContain(p1.id);
    // The same id-by-id rules on the app's side, given what this side sends back (data.changed), agree.
    const back = mergeFromApp(appCopy, merged, at(50)).doc;
    expect(back.items.map((item) => item.id)).toContain(p1.id);
    expect(back.items.map((item) => item.id)).not.toContain(p2.id);
  });
});

describe('backup export', () => {
  it('writes a file that passes the shared schema and reads back as the same data', async () => {
    const worker = await boot();
    await worker.ask('backup.apply', { text: text('valid-v1.lifeboat.json'), mode: 'replace' });
    const { fileName, text: exported } = await worker.ask('backup.export', { includeArchive: false });
    expect(fileName).toMatch(/^Lifeboat-\d{4}-\d{2}-\d{2}\.lifeboat\.json$/);
    expect(exported.charCodeAt(0)).not.toBe(0xfeff);
    const file = JSON.parse(exported);
    expect(validateBackup(file)).toEqual([]);
    expect(file.app).toMatchObject({ product: 'extension', version: '1.0.0' });
    expect('archive' in file).toBe(false);
    const outcome = readBackup(exported);
    expect(outcome.ok).toBe(true);
    const original = JSON.parse(text('valid-v1.lifeboat.json'));
    expect(file.spaces).toEqual(original.spaces);
    expect(file.items.map((i: { id: string }) => i.id).sort()).toEqual(original.items.map((i: { id: string }) => i.id).sort());
    expect(file.rules).toEqual(expect.arrayContaining(original.rules));
  });

  it('includes the archive only when asked (F9 requirement 1)', async () => {
    const worker = await boot({ windows: [['https://a.example.com/', 'https://b.example.com/']] });
    const windowId = [...worker.fake.windows.keys()][0] as number;
    await worker.ask('tab.close', { tabId: worker.fake.tabsIn(windowId)[1]!.id });
    const withArchive = JSON.parse((await worker.ask('backup.export', { includeArchive: true })).text);
    expect(withArchive.archive.map((e: { url: string }) => e.url)).toEqual(['https://b.example.com/']);
    expect(validateBackup(withArchive)).toEqual([]);
    const without = JSON.parse((await worker.ask('backup.export', { includeArchive: false })).text);
    expect('archive' in without).toBe(false);
  });

  it('round-trips unknown properties', async () => {
    const worker = await boot();
    await worker.ask('backup.apply', { text: text('valid-v1-unknown-properties.lifeboat.json'), mode: 'replace' });
    const original = JSON.parse(text('valid-v1-unknown-properties.lifeboat.json'));
    const exported = JSON.parse((await worker.ask('backup.export', { includeArchive: false })).text);
    expect(exported.spaces).toEqual(original.spaces);
    const unknownTop = Object.keys(original).filter((k) => !['format', 'version', 'exportedAt', 'app', 'spaces', 'items', 'rules', 'routingFallback', 'boosts', 'settings', 'archive', 'tombstones'].includes(k));
    expect(unknownTop.length).toBeGreaterThan(0);
    for (const key of unknownTop) expect(exported[key]).toEqual(original[key]);
  });
});

describe('automatic daily backups (F9 requirement 4)', () => {
  it('keeps one copy a day and the last 7', async () => {
    const { vi } = await import('vitest');
    let now = new Date(2026, 10, 1, 9, 0, 0).getTime();
    vi.spyOn(Date, 'now').mockImplementation(() => now);
    const worker = await boot();
    await worker.tick();
    // A device with only its first, empty Space has nothing to back up yet.
    expect(worker.fake.local.data['lifeboat.backups']).toBeUndefined();

    await worker.ask('item.create', { kind: 'favorite', spaceId: null, title: 'Mail', url: 'https://mail.example.com/' });
    for (let day = 0; day < 10; day++) {
      await worker.tick();
      await worker.tick(); // A second check on the same day adds nothing.
      now += 86_400_000;
    }
    const backups = worker.fake.local.data['lifeboat.backups'] as { date: string; fileName: string; text: string }[];
    expect(backups).toHaveLength(7);
    expect(backups.map((b) => b.date)).toEqual(['2026-11-04', '2026-11-05', '2026-11-06', '2026-11-07', '2026-11-08', '2026-11-09', '2026-11-10']);
    const { text: latest, fileName } = await worker.ask('backup.automatic', { date: '2026-11-10' });
    expect(fileName).toMatch(/^Lifeboat-2026-11-\d\d\.lifeboat\.json$/);
    expect(readBackup(latest).ok).toBe(true);
    await expect(worker.ask('backup.automatic', { date: '2026-11-01' })).rejects.toMatchObject({ code: 'noBackup' });

    // Restoring one is an ordinary Replace import of its text.
    await worker.ask('item.delete', { id: (await worker.doc()).items[0]!.id });
    await worker.ask('backup.apply', { text: latest, mode: 'replace' });
    expect((await worker.doc()).items.map((i) => i.title)).toEqual(['Mail']);
  });
});

describe('the other ways in (X2), through the requests the sidebar sends', () => {
  it('a bookmarks file goes into the chosen Space only, opens no tab, and a second import adds nothing', async () => {
    const worker = await boot();
    const tabsBefore = worker.fake.tabs.size;
    const parsed = parseBookmarksHtml(readBytes(`${BOOKMARKS_DIR}chrome.html`));
    if (!parsed.ok) throw new Error(parsed.message);
    const other = await worker.ask('space.create', { name: 'Elsewhere' });
    const spaceId = spaceIds(await worker.doc())['Personal'] as string;
    const first = await worker.ask('bookmarks.apply', { parsed: parsed.parsed, spaceId });
    expect(first.added).toEqual({ folders: 3, pinnedTabs: 12 });
    const doc = await worker.doc();
    expect(doc.items.filter((i) => i.spaceId === spaceId)).toHaveLength(15);
    expect(doc.items.filter((i) => i.spaceId === other.id || i.kind === 'favorite')).toEqual([]);
    expect(worker.fake.tabs.size).toBe(tabsBefore);
    const second = await worker.ask('bookmarks.apply', { parsed: parsed.parsed, spaceId });
    expect(second.added).toEqual({ folders: 0, pinnedTabs: 0 });
    expect(second.skipped.duplicates).toBe(12);
    const log = (await worker.ask('log.read', {})) as { event: string; count?: number }[];
    expect(log.filter((entry) => entry.event === 'import.bookmarks').map((entry) => entry.count)).toEqual([12, 0]);
  });

  it('a bookmarks file for a Space that has gone is refused and changes nothing', async () => {
    const worker = await boot();
    const parsed = parseBookmarksHtml(readBytes(`${BOOKMARKS_DIR}chrome.html`));
    if (!parsed.ok) throw new Error(parsed.message);
    const before = JSON.stringify(await worker.doc());
    await expect(worker.ask('bookmarks.apply', { parsed: parsed.parsed, spaceId: 'gone' })).rejects.toMatchObject({ code: 'noSpace' });
    expect(JSON.stringify(await worker.doc())).toBe(before);
  });

  it('a Search spaces file brings its Spaces and favorites, and importing again adds nothing', async () => {
    const worker = await boot();
    const parsed = parseSearchSpaces(readBytes(`${SEARCH_DIR}two-profiles.json`));
    if (!parsed.ok) throw new Error(parsed.message);
    const result = searchSpacesResult(parsed.parsed);
    const { added } = await worker.ask('searchSpaces.apply', { result });
    expect(added).toEqual(result.counts);
    const again = await worker.ask('searchSpaces.apply', { result });
    expect(again.added).toEqual({ spaces: 0, folders: 0, pinnedTabs: 0, favorites: 0 });
  });
});
