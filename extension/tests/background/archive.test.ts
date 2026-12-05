/** Auto-archive, the archive store and restoring (F8), plus the "never lose a tab" guarantees. */
import { afterEach, describe, expect, it, vi } from 'vitest';
import { boot, spaceIds } from '../helpers/worker';

const HOUR = 3_600_000;

afterEach(() => {
  vi.useRealTimers();
});

async function setUp(urls: string[]) {
  let now = Date.UTC(2026, 11, 1, 9, 0, 0);
  vi.spyOn(Date, 'now').mockImplementation(() => now);
  const worker = await boot({ windows: [urls], now: () => now });
  const spaceId = spaceIds(await worker.doc())['Personal'] as string;
  const windowId = [...worker.fake.windows.keys()][0] as number;
  return { worker, spaceId, windowId, advance: (ms: number) => (now += ms), time: () => now };
}

describe('the archive check', () => {
  it('closes a tab not viewed for the Space\'s period and puts it at the top of the archive (F8 acceptance 1)', async () => {
    const { worker, windowId, advance } = await setUp(['https://active.example.com/', 'https://old.example.com/article']);
    const old = worker.fake.tabsIn(windowId)[1]!;
    advance(12 * HOUR - 1000);
    await worker.tick();
    expect(worker.fake.tabs.has(old.id)).toBe(true); // One second short of 12 hours.

    advance(1000);
    await worker.tick();
    expect(worker.fake.tabs.has(old.id)).toBe(false);
    const archive = await worker.archive();
    expect(archive[0]).toMatchObject({ url: 'https://old.example.com/article', reason: 'auto', spaceName: 'Personal', browser: 'chrome' });
    expect(archive[0]!.closedAt).toMatch(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/);
  });

  it('leaves pinned items, favorites and the active tab open (F8 acceptance 2)', async () => {
    const { worker, spaceId, windowId, advance } = await setUp(['https://active.example.com/', 'https://old.example.com/']);
    const pin = await worker.ask('item.create', { kind: 'pin', spaceId, title: 'Mail', url: 'https://mail.example.com/' });
    const fav = await worker.ask('item.create', { kind: 'favorite', spaceId: null, title: 'Chat', url: 'https://chat.example.com/' });
    await worker.ask('item.open', { id: pin.id, windowId });
    await worker.ask('item.open', { id: fav.id, windowId });
    worker.fake.userActivates(worker.fake.tabsIn(windowId)[0]!.id);
    await worker.settle();

    advance(48 * HOUR);
    await worker.tick();
    const left = worker.fake.tabsIn(windowId).map((t) => t.url).sort();
    expect(left).toEqual(['https://active.example.com/', 'https://chat.example.com/', 'https://mail.example.com/']);
    expect((await worker.archive()).map((e) => e.url)).toEqual(['https://old.example.com/']);
  });

  it('honours each Space\'s own period, and "never"', async () => {
    const { worker, spaceId, windowId, advance } = await setUp(['https://active.example.com/', 'https://a.example.com/', 'https://b.example.com/']);
    const slow = await worker.ask('space.create', { name: 'Slow', archivePeriod: '7d' });
    const keep = await worker.ask('space.create', { name: 'Keep', archivePeriod: 'never' });
    const [, a, b] = worker.fake.tabsIn(windowId);
    await worker.ask('tab.moveToSpace', { tabId: a!.id, spaceId: slow.id });
    await worker.ask('tab.moveToSpace', { tabId: b!.id, spaceId: keep.id });
    void spaceId;

    advance(24 * HOUR);
    await worker.tick();
    expect(worker.fake.tabs.has(a!.id)).toBe(true);
    advance(6 * 24 * HOUR);
    await worker.tick();
    expect(worker.fake.tabs.has(a!.id)).toBe(false);
    advance(400 * 24 * HOUR);
    await worker.tick();
    expect(worker.fake.tabs.has(b!.id)).toBe(true);
  });

  it('looking at a tab resets its clock', async () => {
    const { worker, windowId, advance } = await setUp(['https://active.example.com/', 'https://b.example.com/']);
    const [first, second] = worker.fake.tabsIn(windowId);
    advance(11 * HOUR);
    worker.fake.userActivates(second!.id);
    await worker.settle();
    worker.fake.userActivates(first!.id);
    await worker.settle();
    advance(2 * HOUR);
    await worker.tick();
    expect(worker.fake.tabs.has(second!.id)).toBe(true);
  });

  it('does nothing while the module is switched off', async () => {
    const { worker, windowId, advance } = await setUp(['https://active.example.com/', 'https://old.example.com/']);
    await worker.ask('settings.setModule', { id: 'autoArchive', on: false });
    advance(30 * 24 * HOUR);
    await worker.tick();
    expect(worker.fake.tabsIn(windowId)).toHaveLength(2);
  });
});

describe('the archive check: wall-clock time, sound and split pairs (X7)', () => {
  it('counts the hours the browser spent quit', async () => {
    const { worker, advance } = await setUp(['https://active.example.com/', 'https://old.example.com/article']);
    advance(2 * HOUR);
    await worker.tick();
    // Quit for ten hours and a bit: the worker is gone and so is every tab id.
    advance(10 * HOUR + 60_000);
    await worker.restartBrowser();
    const urls = () => [...worker.fake.tabs.values()].map((t) => t.url);
    // The restore itself archived nothing, and the tab's clock did not start again.
    expect(urls()).toContain('https://old.example.com/article');
    const record = Object.values((await worker.live()).tabs).find((t) => t.url === 'https://old.example.com/article')!;
    expect(Date.now() - record.lastViewed).toBeGreaterThanOrEqual(12 * HOUR);

    await worker.tick();
    expect(urls()).not.toContain('https://old.example.com/article');
    expect((await worker.archive())[0]).toMatchObject({ url: 'https://old.example.com/article', reason: 'auto' });
    // The tab that was on screen came back on screen, and stays.
    expect(urls()).toContain('https://active.example.com/');
  });

  it('never archives a tab that is playing sound, and gives it a whole period once the sound stops', async () => {
    const { worker, windowId, advance } = await setUp(['https://active.example.com/', 'https://music.example.com/player', 'https://old.example.com/']);
    const [, music, old] = worker.fake.tabsIn(windowId);
    worker.fake.setAudible(music!.id, true);
    await worker.settle();
    advance(30 * 24 * HOUR);
    await worker.tick();
    expect(worker.fake.tabs.has(music!.id)).toBe(true);
    expect(worker.fake.tabs.has(old!.id)).toBe(false);

    worker.fake.setAudible(music!.id, false);
    await worker.settle();
    advance(11 * HOUR);
    await worker.tick();
    expect(worker.fake.tabs.has(music!.id)).toBe(true);
    advance(HOUR + 60_000);
    await worker.tick();
    expect(worker.fake.tabs.has(music!.id)).toBe(false);
  });

  async function withPair() {
    let now = Date.UTC(2026, 11, 1, 9, 0, 0);
    vi.spyOn(Date, 'now').mockImplementation(() => now);
    const worker = await boot({ windows: [['https://active.example.com/', 'https://left.example.com/', 'https://right.example.com/', 'https://alone.example.com/']], now: () => now, with: ['splitView'] });
    const windowId = [...worker.fake.windows.keys()][0] as number;
    const [active, left, right, alone] = worker.fake.tabsIn(windowId).map((t) => t.id) as [number, number, number, number];
    await worker.ask('split.create', { tabId: left, withTabId: right });
    worker.fake.userActivates(active);
    await worker.settle();
    return { worker, active, left, right, alone, advance: (ms: number) => (now += ms) };
  }

  it('archives a split pair together once both halves are due', async () => {
    const { worker, left, right, alone, advance } = await withPair();
    advance(12 * HOUR + 60_000);
    await worker.tick();
    expect([left, right, alone].map((id) => worker.fake.tabs.has(id))).toEqual([false, false, false]);
    expect((await worker.archive()).map((e) => e.url).sort()).toEqual(['https://alone.example.com/', 'https://left.example.com/', 'https://right.example.com/']);
  });

  it('leaves the whole pair open while one half is on screen, was looked at lately, or is playing', async () => {
    for (const keep of ['active', 'recent', 'audible'] as const) {
      const { worker, active, left, right, alone, advance } = await withPair();
      advance(11 * HOUR);
      if (keep === 'recent') {
        worker.fake.userActivates(right);
        await worker.settle();
        worker.fake.userActivates(active);
        await worker.settle();
      }
      if (keep === 'audible') worker.fake.setAudible(right, true);
      if (keep === 'active') worker.fake.userActivates(right);
      await worker.settle();
      advance(HOUR + 60_000);
      await worker.tick();
      expect([left, right].map((id) => worker.fake.tabs.has(id)), keep).toEqual([true, true]);
      // A tab on its own is still judged on its own.
      expect(worker.fake.tabs.has(alone), keep).toBe(false);
      expect((await worker.archive()).map((e) => e.url), keep).toEqual(['https://alone.example.com/']);
      vi.restoreAllMocks();
    }
  });

  it('leaves the second half open when the first will not close', async () => {
    const { worker, left, right, advance } = await withPair();
    worker.fake.failRemove.add(left);
    advance(12 * HOUR + 60_000);
    await worker.tick();
    expect([left, right].map((id) => worker.fake.tabs.has(id))).toEqual([true, true]);
    expect((await worker.archive()).map((e) => e.url)).toEqual(['https://alone.example.com/']);
    expect(Object.values((await worker.live()).tabs).filter((t) => t.closing !== undefined)).toEqual([]);
  });
});

describe('never lose a tab', () => {
  it('writes the archive entry before the tab is closed (F8 requirement 4)', async () => {
    const { worker, windowId, advance } = await setUp(['https://active.example.com/', 'https://old.example.com/']);
    const old = worker.fake.tabsIn(windowId)[1]!;
    const seen: string[][] = [];
    const remove = worker.fake.chrome.tabs.remove.bind(worker.fake.chrome.tabs);
    (worker.fake.chrome.tabs as { remove: unknown }).remove = async (ids: number | number[]) => {
      seen.push((await worker.archive()).map((e) => e.url)); // What the archive holds at the moment of closing.
      return remove(ids as number);
    };
    advance(13 * HOUR);
    await worker.tick();
    expect(seen).toEqual([['https://old.example.com/']]);
    expect(worker.fake.tabs.has(old.id)).toBe(false);
  });

  it('removes the entry again when the tab will not close', async () => {
    const { worker, windowId, advance } = await setUp(['https://active.example.com/', 'https://stuck.example.com/', 'https://old.example.com/']);
    const [, stuck, old] = worker.fake.tabsIn(windowId);
    worker.fake.failRemove.add(stuck!.id);
    advance(13 * HOUR);
    await worker.tick();
    expect(worker.fake.tabs.has(stuck!.id)).toBe(true);
    expect(worker.fake.tabs.has(old!.id)).toBe(false);
    expect((await worker.archive()).map((e) => e.url)).toEqual(['https://old.example.com/']);
    expect((await worker.live()).tabs[stuck!.id]!.closing).toBeUndefined();
    // The next check tries again, and this time it works.
    worker.fake.failRemove.clear();
    await worker.tick();
    expect(worker.fake.tabs.has(stuck!.id)).toBe(false);
    expect((await worker.archive()).map((e) => e.url).sort()).toEqual(['https://old.example.com/', 'https://stuck.example.com/']);
  });

  it('recovers when the worker stops between writing the entry and closing the tab', async () => {
    const { worker, spaceId, windowId } = await setUp(['https://active.example.com/', 'https://half.example.com/']);
    const half = worker.fake.tabsIn(windowId)[1]!;
    // Exactly the state a crash would leave: an entry, and a tab marked as closing that is still open.
    const { addArchiveEntries } = await import('../../src/storage/archive-db');
    const { updateLive } = await import('../../src/background/state');
    const id = '6f1c2f0e-5a0b-4c58-9d0c-3a2b1c0d9e8f';
    await addArchiveEntries([{ id, title: 'Half', url: half.url, spaceId, spaceName: 'Personal', browser: 'chrome', closedAt: '2026-12-01T09:00:00Z', reason: 'auto' }]);
    await updateLive((state) => {
      state.tabs[half.id]!.closing = id;
    });
    await worker.restartWorker();
    await worker.tick();
    expect(worker.fake.tabs.has(half.id)).toBe(true);
    expect(await worker.archive()).toHaveLength(0);
    expect((await worker.live()).tabs[half.id]!.closing).toBeUndefined();
  });

  it('a tab the user closes by hand enters the archive (F8 requirement 5)', async () => {
    const { worker, windowId } = await setUp(['https://active.example.com/', 'https://gone.example.com/page']);
    const gone = worker.fake.tabsIn(windowId)[1]!;
    worker.fake.userNavigates(gone.id, 'https://gone.example.com/page', 'A page');
    worker.fake.userClosesTab(gone.id);
    await worker.settle();
    expect((await worker.archive()).map((e) => [e.title, e.url, e.reason])).toEqual([['A page', 'https://gone.example.com/page', 'manual']]);
  });

  it('a browser page or an empty tab closed by hand is not archived', async () => {
    const { worker, windowId } = await setUp(['https://active.example.com/', 'chrome://settings/']);
    worker.fake.userClosesTab(worker.fake.tabsIn(windowId)[1]!.id);
    await worker.settle();
    expect(await worker.archive()).toHaveLength(0);
  });

  it('tabs of a window that is closed are archived after a grace period, unless the browser brings them back', async () => {
    const { worker, advance } = await setUp(['https://keep.example.com/']);
    const second = worker.fake.seedWindow(['https://lost.example.com/', 'https://back.example.com/'], { focused: false });
    await worker.ask('state.sync', {});
    worker.fake.userClosesWindow(second.id);
    await worker.settle();
    expect(await worker.archive()).toHaveLength(0);
    expect((await worker.live()).orphans.map((o) => o.url).sort()).toEqual(['https://back.example.com/', 'https://lost.example.com/']);

    // One of them is reopened (Reopen closed tab).
    const first = [...worker.fake.windows.keys()][0] as number;
    worker.fake.userOpensTab(first, 'https://back.example.com/');
    await worker.settle();
    advance(61_000);
    await worker.tick();
    expect((await worker.archive()).map((e) => e.url)).toEqual(['https://lost.example.com/']);
    expect((await worker.live()).orphans).toHaveLength(0);
  });
});

describe('the archive view', () => {
  it('restores an entry as an open tab in its original Space (F8 acceptance 3)', async () => {
    const { worker, spaceId, windowId } = await setUp(['https://active.example.com/', 'https://page.example.com/']);
    const work = await worker.ask('space.create', { name: 'Work', activate: true, windowId });
    const page = worker.fake.tabsIn(windowId).find((t) => t.url === 'https://page.example.com/')!;
    await worker.ask('tab.close', { tabId: page.id });
    const [entry] = await worker.archive();
    expect(entry!.spaceId).toBe(spaceId);

    await worker.ask('archive.restore', { id: entry!.id, windowId });
    const tab = [...worker.fake.tabs.values()].find((t) => t.url === 'https://page.example.com/')!;
    const live = await worker.live();
    expect(live.tabs[tab.id]).toMatchObject({ spaceId, itemId: null });
    expect(live.windows[windowId]!.activeSpaceId).toBe(spaceId);
    expect(await worker.archive()).toHaveLength(0);
    void work;
  });

  it('restoring is subject to routing rules (F8 requirement 8)', async () => {
    const { worker, windowId } = await setUp(['https://active.example.com/', 'https://zoom.example.com/j/1']);
    const work = await worker.ask('space.create', { name: 'Work' });
    await worker.ask('tab.close', { tabId: worker.fake.tabsIn(windowId)[1]!.id });
    await worker.ask('rule.create', { matchType: 'hostIs', matchValue: 'zoom.example.com', destinationKind: 'space', destinationValue: work.id });
    const [entry] = await worker.archive();
    await worker.ask('archive.restore', { id: entry!.id, windowId });
    const tab = [...worker.fake.tabs.values()].find((t) => t.url === 'https://zoom.example.com/j/1')!;
    expect((await worker.live()).tabs[tab.id]!.spaceId).toBe(work.id);
  });

  it('restores into the Space being shown when the entry\'s Space is gone', async () => {
    const { worker, spaceId, windowId } = await setUp(['https://active.example.com/']);
    const { addArchiveEntries } = await import('../../src/storage/archive-db');
    await addArchiveEntries([{ id: 'aaaaaaaa-0000-4000-8000-000000000001', title: 'Old', url: 'https://old.example.com/', spaceId: 'aaaaaaaa-0000-4000-8000-00000000dead', spaceName: 'Gone', browser: 'safari', closedAt: '2026-11-30T09:00:00Z', reason: 'auto' }]);
    await worker.ask('archive.restore', { id: 'aaaaaaaa-0000-4000-8000-000000000001', windowId });
    const tab = [...worker.fake.tabs.values()].find((t) => t.url === 'https://old.example.com/')!;
    expect((await worker.live()).tabs[tab.id]!.spaceId).toBe(spaceId);
  });

  it('deletes one entry, clears all, and trims to the retention period', async () => {
    const { worker, advance, time } = await setUp(['https://active.example.com/']);
    const { addArchiveEntries } = await import('../../src/storage/archive-db');
    const { toTime } = await import('../../src/core/util');
    const entry = (n: number, daysAgo: number) => ({ id: `aaaaaaaa-0000-4000-8000-00000000000${n}`, title: `E${n}`, url: `https://e${n}.example.com/`, spaceId: null, spaceName: null, browser: 'chrome', closedAt: toTime(time() - daysAgo * 24 * HOUR), reason: 'manual' as const });
    await addArchiveEntries([entry(1, 1), entry(2, 29), entry(3, 31), entry(4, 400)]);
    advance(2 * HOUR);
    await worker.tick();
    expect((await worker.archive()).map((e) => e.title)).toEqual(['E1', 'E2']);

    await worker.ask('archive.delete', { id: entry(1, 1).id });
    expect((await worker.archive()).map((e) => e.title)).toEqual(['E2']);
    await worker.ask('archive.clear', {});
    expect(await worker.archive()).toHaveLength(0);
  });

  it('deleting one entry and clearing the archive can both be undone (constitution 8)', async () => {
    const { worker, time } = await setUp(['https://active.example.com/']);
    const { addArchiveEntries } = await import('../../src/storage/archive-db');
    const { toTime } = await import('../../src/core/util');
    const { pendingUndo } = await import('../../src/background/undo');
    const entry = (n: number) => ({ id: `aaaaaaaa-0000-4000-8000-00000000010${n}`, title: `E${n}`, url: `https://e${n}.example.com/`, spaceId: null, spaceName: null, browser: 'chrome', closedAt: toTime(time() - n * HOUR), reason: 'manual' as const });
    await addArchiveEntries([entry(1), entry(2), entry(3)]);

    const deleted = await worker.ask('archive.delete', { id: entry(1).id });
    expect(deleted).toMatchObject({ label: 'Deleted archived page' });
    expect((await worker.archive()).map((e) => e.title)).toEqual(['E2', 'E3']);
    expect(await worker.ask('undo.run', { id: deleted!.id })).toBe(true);
    expect((await worker.archive()).map((e) => e.title)).toEqual(['E1', 'E2', 'E3']);
    expect(await worker.archive()).toContainEqual(entry(1));

    const cleared = await worker.ask('archive.clear', {});
    expect(cleared).toMatchObject({ label: 'Cleared the archive' });
    expect(await worker.archive()).toHaveLength(0);
    expect((await pendingUndo()).map((u) => u.id)).toContain(cleared!.id);
    expect(await worker.ask('undo.run', { id: cleared!.id })).toBe(true);
    expect((await worker.archive()).map((e) => e.title)).toEqual(['E1', 'E2', 'E3']);
    // A second Undo is a no-op.
    expect(await worker.ask('undo.run', { id: cleared!.id })).toBe(false);
    expect(await worker.archive()).toHaveLength(3);

    // The removed entries are not copied into storage.local (only a reference is).
    const stored = JSON.stringify(worker.fake.local.data);
    expect(stored).not.toContain('https://e2.example.com/');
  });

  it('clearing with nothing in the archive offers no Undo, and an expired clear is purged', async () => {
    const { worker, time, advance } = await setUp(['https://active.example.com/']);
    expect(await worker.ask('archive.clear', {})).toBeNull();
    const { addArchiveEntries, stashedArchiveCount } = await import('../../src/storage/archive-db');
    const { toTime } = await import('../../src/core/util');
    await addArchiveEntries([{ id: 'aaaaaaaa-0000-4000-8000-000000000201', title: 'X', url: 'https://x.example.com/', spaceId: null, spaceName: null, browser: 'chrome', closedAt: toTime(time()), reason: 'manual' }]);
    const cleared = await worker.ask('archive.clear', {});
    expect(await stashedArchiveCount()).toBe(1);
    advance(11_000);
    await worker.tick();
    expect(await stashedArchiveCount()).toBe(0);
    expect(await worker.ask('undo.run', { id: cleared!.id })).toBe(false);
    expect(await worker.archive()).toHaveLength(0);
  });

  it('keeps entries forever when retention is set to forever', async () => {
    const { worker, advance, time } = await setUp(['https://active.example.com/']);
    await worker.ask('settings.set', { patch: { archiveRetentionDays: null } });
    const { addArchiveEntries } = await import('../../src/storage/archive-db');
    const { toTime } = await import('../../src/core/util');
    await addArchiveEntries([{ id: 'aaaaaaaa-0000-4000-8000-000000000009', title: 'Ancient', url: 'https://ancient.example.com/', spaceId: null, spaceName: null, browser: 'chrome', closedAt: toTime(time() - 4000 * 24 * HOUR), reason: 'auto' }]);
    advance(2 * HOUR);
    await worker.tick();
    expect(await worker.archive()).toHaveLength(1);
  });
});
