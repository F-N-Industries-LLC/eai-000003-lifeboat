/**
 * The commands every Lifeboat product shares (shared/schema/commands.json)
 * that have no other home in the tests: closing, undoing, and the ones that
 * land on a part of the sidebar.
 */
import { afterEach, describe, expect, it, vi } from 'vitest';
import type { Handoff } from '../../src/background/panel';
import { KEYS } from '../../src/storage/keys';
import { boot, spaceIds } from '../helpers/worker';

const HOUR = 60 * 60 * 1000;

afterEach(() => {
  vi.restoreAllMocks();
});

async function setUp(urls = ['https://start.example.com/', 'https://news.example.com/story']) {
  let now = Date.UTC(2026, 11, 1, 9, 0, 0);
  vi.spyOn(Date, 'now').mockImplementation(() => now);
  const worker = await boot({ windows: [urls], now: () => now });
  const windowId = [...worker.fake.windows.keys()][0] as number;
  const spaceId = spaceIds(await worker.doc())['Personal'] as string;
  return { worker, windowId, spaceId, advance: (ms: number) => (now += ms) };
}

type Worker = Awaited<ReturnType<typeof boot>>;
const panel = async (worker: Worker): Promise<Handoff['panel']> => ((await worker.fake.session.get(KEYS.handoff))[KEYS.handoff] as Handoff | undefined)?.panel;
const notices = (worker: Worker): string[] =>
  worker.fake.messages.map((message) => message as { type?: string; payload?: { text?: string } }).filter((message) => message.type === 'panel.notice').map((message) => message.payload?.text ?? '');

describe('commands that land on a part of the sidebar', () => {
  it.each([
    ['routing.open', { view: 'settings', action: 'routing' }],
    ['shortcuts.open', { view: 'settings', action: 'shortcuts' }],
    ['pairing.open', { view: 'settings', action: 'pairing' }],
    ['space.edit', { view: 'sidebar', action: 'editSpace' }],
    ['archive.clear', { view: 'archive', action: 'clear' }],
    ['sidebar.newFolder', { view: 'sidebar', action: 'newFolder' }],
    ['arcImport.start', { view: 'arcImport' }],
    ['import.bookmarks', { view: 'otherImports', action: 'bookmarks' }],
  ])('%s opens the side panel and names where to go', async (id, where) => {
    const { worker, windowId } = await setUp();
    worker.fake.userGrants('nativeMessaging');
    await worker.settle();
    await worker.ask('command.run', { id, windowId });
    expect(await panel(worker)).toMatchObject(where);
    expect(worker.fake.sidePanelOpened).toContain(windowId);
  });

  it('“Clear the archive” only opens the confirmation: nothing is cleared by the command itself', async () => {
    const { worker, windowId } = await setUp();
    worker.fake.userClosesTab(worker.fake.tabsIn(windowId)[1]!.id);
    await worker.settle();
    expect(await worker.archive()).toHaveLength(1);
    await worker.ask('command.run', { id: 'archive.clear', windowId });
    expect(await worker.archive()).toHaveLength(1);
  });
});

describe('closing and undoing', () => {
  it('“Close this tab” archives the tab like any other close', async () => {
    const { worker, windowId } = await setUp();
    const tab = worker.fake.tabsIn(windowId)[1]!;
    await worker.ask('command.run', { id: 'tab.close', tabId: tab.id, windowId });
    expect(worker.fake.tabs.has(tab.id)).toBe(false);
    expect((await worker.archive()).map((entry) => entry.url)).toEqual(['https://news.example.com/story']);
  });

  it('“Undo” undoes the latest thing that can still be undone, then the one before it', async () => {
    const { worker, windowId, spaceId } = await setUp();
    const first = await worker.ask('item.create', { kind: 'pin', spaceId, title: 'Mail', url: 'https://mail.example.com/' });
    const second = await worker.ask('item.create', { kind: 'pin', spaceId, title: 'Wiki', url: 'https://wiki.example.com/' });
    await worker.ask('item.delete', { id: first.id });
    await worker.ask('item.delete', { id: second.id });
    expect((await worker.doc()).items).toEqual([]);

    await worker.ask('command.run', { id: 'edit.undo', windowId });
    expect((await worker.doc()).items.map((item) => item.title)).toEqual(['Wiki']);
    await worker.ask('command.run', { id: 'edit.undo', windowId });
    expect((await worker.doc()).items.map((item) => item.title).sort()).toEqual(['Mail', 'Wiki']);
    expect(notices(worker)).toEqual([]);
  });

  it('“Undo” with nothing to undo, or after the 10 seconds, changes nothing and says so', async () => {
    const { worker, windowId, spaceId, advance } = await setUp();
    await worker.ask('command.run', { id: 'edit.undo', windowId });
    expect(notices(worker)).toEqual(['There is nothing to undo. An action can be undone for 10 seconds.']);

    const item = await worker.ask('item.create', { kind: 'pin', spaceId, title: 'Mail', url: 'https://mail.example.com/' });
    await worker.ask('item.delete', { id: item.id });
    advance(11_000);
    await worker.ask('command.run', { id: 'edit.undo', windowId });
    expect((await worker.doc()).items).toEqual([]);
    expect(notices(worker)).toHaveLength(2);
  });
});

describe('Space and archive commands', () => {
  it('“Delete the current Space” archives its open tabs and can be undone; the only Space is refused', async () => {
    const { worker, windowId } = await setUp();
    await expect(worker.ask('command.run', { id: 'space.delete', windowId })).rejects.toThrow();
    expect((await worker.doc()).spaces).toHaveLength(1);

    const work = await worker.ask('space.create', { name: 'Work' });
    await worker.ask('space.activate', { id: work.id, windowId });
    worker.fake.userOpensTab(windowId, 'https://wiki.example.com/');
    await worker.settle();
    await worker.ask('command.run', { id: 'space.delete', windowId });
    expect((await worker.doc()).spaces.map((space) => space.name)).toEqual(['Personal']);
    expect((await worker.archive()).map((entry) => [entry.url, entry.reason])).toContainEqual(['https://wiki.example.com/', 'spaceDeleted']);

    await worker.ask('command.run', { id: 'edit.undo', windowId });
    expect((await worker.doc()).spaces.map((space) => space.name).sort()).toEqual(['Personal', 'Work']);
  });

  it('“Archive idle tabs now” runs the check at once and says what it did', async () => {
    const { worker, windowId, advance } = await setUp(['https://active.example.com/', 'https://old.example.com/article']);
    await worker.ask('command.run', { id: 'archive.runCheck', windowId });
    expect(notices(worker)).toEqual(['No tab has been idle long enough to archive.']);

    const old = worker.fake.tabsIn(windowId)[1]!;
    advance(13 * HOUR);
    await worker.ask('command.run', { id: 'archive.runCheck', windowId });
    expect(worker.fake.tabs.has(old.id)).toBe(false);
    expect((await worker.archive())[0]).toMatchObject({ url: 'https://old.example.com/article', reason: 'auto' });
    expect(notices(worker).at(-1)).toBe('Archived 1 idle tab. They are in the archive.');
  });
});
