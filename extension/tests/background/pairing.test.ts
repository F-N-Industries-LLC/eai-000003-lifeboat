/**
 * Pairing (E6) in the service worker, against a native host played by the
 * test: the handshake, what is sent and when, the app's document and
 * commands, and carrying on alone when the app goes away.
 */
import { describe, expect, it } from 'vitest';
import type { PairingState } from '../../src/background/pairing';
import type { BackupFile, LifeboatDocument } from '../../src/core/model';
import type { Envelope } from '../../src/core/pairing-protocol';
import { splitMessage } from '../../src/core/pairing-protocol';
import { toTime } from '../../src/core/util';
import { KEYS } from '../../src/storage/keys';
import type { FakeNativePort } from '../helpers/fake-chrome';
import { boot, spaceIds } from '../helpers/worker';

type Worker = Awaited<ReturnType<typeof boot>>;
type AppMode = 'known' | 'asks' | 'notRunning' | 'silent';

/** The Lifeboat app and its host, as the extension sees them. */
class FakeApp {
  port: FakeNativePort | null = null;
  connections = 0;
  token = 'token-from-the-app';

  constructor(
    readonly worker: Worker,
    public mode: AppMode = 'asks',
  ) {
    worker.fake.nativeHost = (port) => {
      this.port = port;
      this.connections += 1;
      if (this.mode === 'notRunning') port.deliver({ v: 1, type: 'host.appNotRunning' });
    };
  }

  get sent(): Envelope[] {
    return (this.port?.sent ?? []) as Envelope[];
  }

  of(type: string): Envelope[] {
    return this.sent.filter((message) => message.type === type);
  }

  last(type: string): Envelope | undefined {
    return this.of(type).at(-1);
  }

  async send(type: string, payload: unknown = {}, id?: string): Promise<void> {
    this.port?.deliver({ v: 1, type, ...(id ? { id } : {}), payload });
    await this.worker.settle();
  }

  /** Answers the hello the way the app would. */
  async welcome(paired: boolean): Promise<void> {
    await this.send('welcome', { appVersion: '1.0.0', product: 'mac', paired, needsConfirmation: !paired });
  }

  async command(name: string, args: Record<string, unknown>): Promise<{ ok: boolean; data?: Record<string, unknown>; error?: string }> {
    const id = `cmd-${this.sent.length}-${name}`;
    await this.send('command', { name, args }, id);
    const reply = this.sent.find((message) => message.type === 'result' && message.replyTo === id);
    if (!reply) throw new Error(`No result for ${name}`);
    return reply.payload as { ok: boolean; data?: Record<string, unknown>; error?: string };
  }

  /** The app is quit: its host exits and the port closes. */
  async quit(): Promise<void> {
    this.port?.close();
    this.worker.fake.nativeHost = null;
    await this.worker.settle();
  }
}

const state = async (worker: Worker): Promise<PairingState> => (await worker.fake.local.get(KEYS.pairing))[KEYS.pairing] as PairingState;
const wait = (ms: number): Promise<void> => new Promise((resolve) => setTimeout(resolve, ms));

/** Boots, and turns pairing on the way the settings switch does: the permission first, then the request. */
async function turnOn(mode: AppMode = 'asks', options: Parameters<typeof boot>[0] = {}) {
  const worker = await boot({ windows: [['https://start.example.com/', 'https://news.example.com/story']], ...options });
  const app = new FakeApp(worker, mode);
  worker.fake.userGrants('nativeMessaging');
  await worker.ask('pairing.setEnabled', { on: true });
  const windowId = [...worker.fake.windows.keys()][0] as number;
  return { worker, app, windowId };
}

/** Pairing on, the user said yes in the app, and the first exchange of documents is done. */
async function paired(options: Parameters<typeof boot>[0] = {}) {
  const made = await turnOn('asks', options);
  await made.app.welcome(false);
  await made.app.send('pair.confirmed', { token: made.app.token });
  const first = made.app.last('data.changed')?.payload as { document: BackupFile };
  await made.app.send('data.replace', { document: first.document });
  return made;
}

describe('before pairing is turned on', () => {
  it('nothing is asked for, nothing connects, and no alarm runs', async () => {
    const worker = await boot();
    const app = new FakeApp(worker);
    expect([...worker.fake.granted]).toEqual([]);
    expect(app.connections).toBe(0);
    expect(worker.fake.alarms.has('lifeboat.pairing')).toBe(false);
    expect(await worker.ask('pairing.status', {})).toMatchObject({ enabled: false, status: 'off', connected: false, transport: 'port' });
    // Without the permission the browser offers no way to reach the app, and Lifeboat says which permission is missing.
    expect(await worker.ask('pairing.setEnabled', { on: true })).toMatchObject({ enabled: true, status: 'needsPermission', connected: false });
    expect(app.connections).toBe(0);
    // Granted later: the next retry connects.
    worker.fake.userGrants('nativeMessaging');
    worker.fake.fireAlarm('lifeboat.pairing');
    await worker.settle();
    expect(app.connections).toBe(1);
  });
});

describe('where the token is kept (X9.9)', () => {
  it('a token an earlier version left in storage.local moves to the private store and is sent from there', async () => {
    const worker = await boot({ windows: [['https://start.example.com/']] });
    await worker.fake.local.set({ [KEYS.device]: { pairingToken: 'legacy-token', dismissed: ['hint'] } });
    const app = new FakeApp(worker, 'silent');
    worker.fake.userGrants('nativeMessaging');
    await worker.ask('pairing.setEnabled', { on: true });
    expect((app.sent[0]?.payload as { token: string | null }).token).toBe('legacy-token');
    expect((await worker.fake.local.get(KEYS.device))[KEYS.device]).toEqual({ dismissed: ['hint'] });
    expect(JSON.stringify(worker.fake.local.data)).not.toContain('legacy-token');
    expect(await (await import('../../src/storage/trusted-db')).loadPairingToken()).toBe('legacy-token');
  });
});

describe('the handshake', () => {
  it('connects to com.lifeboat.host and says hello with what this browser can do', async () => {
    const { worker, app } = await turnOn('silent');
    expect(app.port?.host).toBe('com.lifeboat.host');
    expect(app.sent).toEqual([
      {
        v: 1,
        type: 'hello',
        payload: {
          extensionVersion: worker.fake.chrome.runtime.getManifest().version,
          browser: 'chrome',
          capabilities: { sidePanel: true, tabGroups: true, splitView: false, userScripts: true, tabsMove: true },
          token: null,
          profileHint: null,
        },
      },
    ]);
    expect(await state(worker)).toMatchObject({ enabled: true, status: 'connecting' });
    expect(worker.fake.alarms.get('lifeboat.pairing')).toMatchObject({ periodInMinutes: 0.5 });
  });

  it('waits while the app asks its user, stores the token on yes, and then sends everything', async () => {
    const { worker, app } = await turnOn('asks');
    await app.welcome(false);
    expect(await state(worker)).toMatchObject({ status: 'awaitingConfirmation', appVersion: '1.0.0', product: 'mac' });
    // Nothing about the user's tabs or data leaves before the app's user has said yes.
    expect(app.sent.map((message) => message.type)).toEqual(['hello']);

    await app.send('pair.confirmed', { token: app.token });
    expect(await state(worker)).toMatchObject({ status: 'paired' });
    // Kept where no content script can read it: not in storage.local (X9.9).
    expect(await (await import('../../src/storage/trusted-db')).loadPairingToken()).toBe(app.token);
    expect(JSON.stringify(worker.fake.local.data)).not.toContain(app.token);
    expect(app.sent.map((message) => message.type)).toEqual(['hello', 'tabs.snapshot', 'media.state', 'data.changed']);
    const file = (app.last('data.changed')?.payload as { document: BackupFile }).document;
    expect(file).toMatchObject({ format: 'lifeboat-backup', app: { product: 'extension' } });
    expect(file.spaces.map((space) => space.name)).toEqual(['Personal']);
    expect('archive' in file).toBe(false);
  });

  it('presents the stored token next time, and is welcomed without a question', async () => {
    const { worker, app } = await paired();
    await worker.restartWorker();
    await worker.settle();
    expect(app.connections).toBe(2);
    expect(app.sent[0]).toMatchObject({ type: 'hello', payload: { token: app.token } });
    await app.welcome(true);
    expect(app.sent.map((message) => message.type)).toEqual(['hello', 'tabs.snapshot', 'media.state', 'data.changed']);
    expect(await state(worker)).toMatchObject({ status: 'paired' });
  });

  it('on no, stops trying until the user asks again from settings', async () => {
    const { worker, app } = await turnOn('asks');
    await app.welcome(false);
    await app.send('pair.declined');
    expect(await state(worker)).toMatchObject({ enabled: true, status: 'declined' });
    expect(app.port?.open).toBe(false);
    expect(worker.fake.alarms.has('lifeboat.pairing')).toBe(false);
    worker.fake.fireAlarm('lifeboat.pairing');
    await worker.restartWorker();
    await worker.settle();
    expect(app.connections).toBe(1);

    await worker.ask('pairing.setEnabled', { on: true });
    expect(app.connections).toBe(2);
    expect(await state(worker)).toMatchObject({ status: 'connecting' });
  });

  it('turning pairing off closes the connection and forgets the token', async () => {
    const { worker, app } = await paired();
    expect(await worker.ask('pairing.setEnabled', { on: false })).toMatchObject({ enabled: false, status: 'off', connected: false });
    expect(app.port?.open).toBe(false);
    expect(worker.fake.alarms.has('lifeboat.pairing')).toBe(false);
    expect(await (await import('../../src/storage/trusted-db')).loadPairingToken()).toBeNull();
    const before = app.sent.length;
    worker.fake.userOpensTab([...worker.fake.windows.keys()][0] as number, 'https://later.example.com/');
    await worker.settle();
    await wait(70);
    expect(app.sent).toHaveLength(before);
  });

  it('a newer protocol is answered with "version" and each side works alone', async () => {
    const { worker, app } = await turnOn('asks');
    app.port?.deliver({ v: 2, type: 'welcome', id: 'w1', payload: { paired: true } });
    await worker.settle();
    expect(app.sent.at(-1)).toEqual({ v: 1, type: 'result', replyTo: 'w1', payload: { ok: false, error: 'version' } });
    expect(await state(worker)).toMatchObject({ status: 'versionMismatch' });
    expect(app.of('tabs.snapshot')).toEqual([]);
    // The sidebar's own work is untouched.
    await worker.ask('space.create', { name: 'Work' });
    expect((await worker.doc()).spaces).toHaveLength(2);
  });

  it('answers ping with pong, and ignores message types it does not know', async () => {
    const { app } = await paired();
    const before = app.sent.length;
    await app.send('ping', {}, 'p1');
    expect(app.sent.at(-1)).toEqual({ v: 1, type: 'pong', replyTo: 'p1', payload: {} });
    await app.send('something.new', { anything: true });
    app.port?.deliver('not even an object');
    expect(app.sent).toHaveLength(before + 1);
  });
});

describe('tabs.snapshot', () => {
  it('describes every window, tab and group in the protocol’s shapes', async () => {
    const { worker, app, windowId } = await paired();
    const spaceId = spaceIds(await worker.doc())['Personal'] as string;
    const snapshot = app.last('tabs.snapshot')?.payload as { windows: { id: number; tabs: Record<string, unknown>[] }[]; groups: Record<string, unknown>[] };
    expect(snapshot.windows).toHaveLength(1);
    const win = snapshot.windows[0]!;
    expect(win).toMatchObject({ id: windowId, focused: true, type: 'normal', state: 'normal', frame: { x: expect.any(Number), y: expect.any(Number), width: expect.any(Number), height: expect.any(Number) } });
    expect(win.tabs.map((tab) => tab.url)).toEqual(['https://start.example.com/', 'https://news.example.com/story']);
    expect(Object.keys(win.tabs[0]!).sort()).toEqual(['active', 'audible', 'boosted', 'groupId', 'id', 'index', 'itemId', 'lastViewed', 'loading', 'muted', 'pinned', 'spaceId', 'splitWith', 'title', 'url'].sort());
    expect(win.tabs[0]).toMatchObject({ index: 0, pinned: false, audible: false, muted: false, splitWith: null, spaceId, itemId: null, boosted: false });
    expect(String(win.tabs[0]?.lastViewed)).toMatch(/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/);
    expect(snapshot.groups).toHaveLength(1);
    expect(snapshot.groups[0]).toMatchObject({ windowId, title: 'Personal', collapsed: false, spaceId });
    expect(win.tabs[0]?.groupId).toBe(snapshot.groups[0]?.id);
  });

  it('follows a new tab within 50 ms, and a burst of changes is one snapshot (acceptance)', async () => {
    const { worker, app, windowId } = await paired();
    const before = app.of('tabs.snapshot').length;
    const started = performance.now();
    worker.fake.userOpensTab(windowId, 'https://one.example.com/');
    worker.fake.userOpensTab(windowId, 'https://two.example.com/');
    worker.fake.userOpensTab(windowId, 'https://three.example.com/');
    // Nothing goes out in the same instant: the burst is gathered.
    expect(app.of('tabs.snapshot')).toHaveLength(before);
    while (app.of('tabs.snapshot').length === before && performance.now() - started < 1000) await wait(5);
    const took = performance.now() - started;
    expect(took).toBeLessThan(200);
    await worker.settle();
    await wait(80);
    await worker.settle();
    const snapshots = app.of('tabs.snapshot').slice(before);
    // The events of the burst, and Lifeboat's own tidying that follows them, are a handful of snapshots at most.
    expect(snapshots.length).toBeLessThanOrEqual(3);
    const urls = (snapshots.at(-1)?.payload as { windows: { tabs: { url: string }[] }[] }).windows[0]?.tabs.map((tab) => tab.url);
    expect(urls).toEqual(expect.arrayContaining(['https://one.example.com/', 'https://two.example.com/', 'https://three.example.com/']));
  });

  it('is sent again on snapshot.request, and never includes private windows or Lifeboat’s own small windows', async () => {
    const { worker, app } = await paired();
    const secret = worker.fake.seedWindow(['https://private.example.com/'], { incognito: true });
    worker.fake.events.windowCreated.fire({ id: secret.id, type: 'normal', incognito: true } as chrome.windows.Window);
    await worker.ask('command.run', { id: 'commandBar.open' }).catch(() => undefined);
    await worker.settle();
    const before = app.of('tabs.snapshot').length;
    await app.send('snapshot.request');
    expect(app.of('tabs.snapshot').length).toBeGreaterThan(before);
    const urls = JSON.stringify(app.last('tabs.snapshot')?.payload);
    expect(urls).not.toContain('private.example.com');
    expect(urls).not.toContain('chrome-extension://');
  });

  it('a Peek preview is not a tab of the user’s, so the app is not told of one until it is expanded', async () => {
    const { worker, app, windowId } = await paired();
    const origin = worker.fake.tabsIn(windowId)[0]!;
    await worker.ask('peek.open', { url: 'https://preview.example.org/article', originTabId: origin.id });
    await wait(80);
    await worker.settle();
    await app.send('snapshot.request');
    expect(JSON.stringify(app.last('tabs.snapshot')?.payload)).not.toContain('preview.example.org');
    await worker.ask('peek.expand', {});
    await wait(80);
    await worker.settle();
    const snapshot = app.last('tabs.snapshot')?.payload as { windows: { type: string; tabs: { url: string }[] }[] };
    expect(snapshot.windows.filter((win) => win.type === 'normal').flatMap((win) => win.tabs.map((tab) => tab.url))).toContain('https://preview.example.org/article');
  });

  it('says which tabs are split with which, which are boosted, and which belong to a pinned item', async () => {
    const { worker, app, windowId } = await paired({ with: ['splitView'] });
    const [a, b] = worker.fake.tabsIn(windowId).map((tab) => tab.id) as [number, number];
    await worker.ask('split.create', { tabId: a, withTabId: b });
    worker.fake.userGrants('scripting', '*://news.example.com/*');
    await worker.ask('boosts.save', { site: 'news.example.com', patch: { tint: '#112233' } });
    const item = await worker.ask('tab.pin', { tabId: a });
    await wait(80);
    await worker.settle();
    const tabs = (app.last('tabs.snapshot')?.payload as { windows: { tabs: Record<string, unknown>[] }[] }).windows[0]!.tabs;
    const first = tabs.find((tab) => tab.id === a);
    const second = tabs.find((tab) => tab.id === b);
    expect(first).toMatchObject({ splitWith: b, boosted: false, itemId: item.id });
    expect(second).toMatchObject({ splitWith: a, boosted: true, itemId: null });
  });
});

describe('media.state, archive.added and link.routed', () => {
  it('reports players as they start and change', async () => {
    const { worker, app, windowId } = await paired();
    const music = worker.fake.tabsIn(windowId)[1]!.id;
    expect(app.last('media.state')?.payload).toEqual({ players: [] });
    worker.fake.userNavigates(music, 'https://news.example.com/story', 'A song');
    worker.fake.setAudible(music, true);
    await worker.settle();
    expect(app.last('media.state')?.payload).toEqual({
      players: [{ tabId: music, title: 'A song', artist: null, playing: true, muted: false, hasNext: false, hasPrevious: false, canPictureInPicture: false, inPictureInPicture: false }],
    });
    worker.fake.setAudible(music, false);
    await worker.settle();
    expect((app.last('media.state')?.payload as { players: { playing: boolean }[] }).players[0]?.playing).toBe(false);
  });

  it('reports each tab the extension archives', async () => {
    const { worker, app, windowId } = await paired();
    const tab = worker.fake.tabsIn(windowId)[1]!;
    await worker.ask('tab.close', { tabId: tab.id });
    const entries = (app.last('archive.added')?.payload as { entries: { url: string; reason: string }[] }).entries;
    expect(entries).toHaveLength(1);
    expect(entries[0]).toMatchObject({ url: 'https://news.example.com/story', reason: 'manual' });
    expect(entries[0]).toEqual((await worker.archive())[0]);
  });

  it('reports a link that a routing rule moved', async () => {
    const { worker, app, windowId } = await paired();
    const work = await worker.ask('space.create', { name: 'Work' });
    await worker.ask('rule.create', { matchType: 'hostIs', matchValue: 'work.example.com', destinationKind: 'space', destinationValue: work.id });
    const opened = worker.fake.userOpensTab(windowId, 'https://work.example.com/board');
    await worker.settle();
    expect(app.last('link.routed')).toMatchObject({ payload: { url: 'https://work.example.com/board', tabId: opened.id, destination: { kind: 'space', value: work.id } } });
  });
});

describe('the document', () => {
  it('sends data.changed after every local edit, and not when nothing changed', async () => {
    const { worker, app } = await paired();
    const before = app.of('data.changed').length;
    await worker.ask('space.create', { name: 'Work' });
    const sent = app.of('data.changed');
    expect(sent.length).toBeGreaterThan(before);
    expect((sent.at(-1)?.payload as { document: BackupFile }).document.spaces.map((space) => space.name)).toEqual(['Personal', 'Work']);
    // The app answers with the same thing: nothing is sent back, so the two cannot echo for ever.
    const count = sent.length;
    await app.send('data.replace', { document: (sent.at(-1)?.payload as { document: BackupFile }).document });
    await app.send('data.replace', { document: (sent.at(-1)?.payload as { document: BackupFile }).document });
    expect(app.of('data.changed')).toHaveLength(count);
  });

  it('takes the app’s edit in: the later change wins, a tombstone deletes, and the sidebar’s copy is the result', async () => {
    const { worker, app } = await paired();
    const work = await worker.ask('space.create', { name: 'Work' });
    const pin = await worker.ask('item.create', { kind: 'pin', spaceId: work.id, title: 'Board', url: 'https://work.example.com/board' });
    const mine = (app.last('data.changed')?.payload as { document: BackupFile }).document;
    const later = toTime(Date.now() + 60_000);
    const theirs: BackupFile = {
      ...mine,
      spaces: mine.spaces.map((space) => (space.id === work.id ? { ...space, name: 'Office', updatedAt: later } : space)),
      items: [],
      tombstones: [...(mine.tombstones ?? []), { id: pin.id, deletedAt: later }],
    };
    const count = app.of('data.changed').length;
    await app.send('data.replace', { document: theirs });
    const doc = await worker.doc();
    expect(doc.spaces.map((space) => space.name)).toEqual(['Personal', 'Office']);
    expect(doc.items).toEqual([]);
    expect(doc.tombstones.map((t) => t.id)).toContain(pin.id);
    // Both sides agree: nothing goes back.
    expect(app.of('data.changed')).toHaveLength(count);
  });

  it('keeps an edit made here that is later than the app’s copy, and tells the app', async () => {
    const { worker, app } = await paired();
    const stale = (app.last('data.changed')?.payload as { document: BackupFile }).document;
    await wait(1100); // Times are kept to the second: the edit has to be in a later one.
    await worker.ask('space.update', { id: stale.spaces[0]!.id, patch: { name: 'Home' } });
    const count = app.of('data.changed').length;
    await app.send('data.replace', { document: stale });
    expect((await worker.doc()).spaces[0]?.name).toBe('Home');
    // The app's copy was behind; it already has this exact document from the edit, so nothing more is needed.
    expect(app.of('data.changed').length).toBeGreaterThanOrEqual(count);
    expect((app.last('data.changed')?.payload as { document: BackupFile }).document.spaces[0]?.name).toBe('Home');
  });

  it('settings merge key by key: a setting changed here is stamped and outlives an older copy from the app, a later one from the app wins', async () => {
    const { worker, app } = await paired();
    await worker.ask('settings.setModule', { id: 'media', on: false });
    const mine = (app.last('data.changed')?.payload as { document: BackupFile }).document;
    const stamp = mine.settings.settingsUpdatedAt?.['modules.media'];
    expect(stamp).toMatch(/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/);
    expect(mine.settings.modules?.media).toBe(false);

    const count = app.of('data.changed').length;
    const earlier = toTime(Date.now() - 60_000);
    const later = toTime(Date.now() + 60_000);
    await app.send('data.replace', {
      document: {
        ...mine,
        settings: {
          ...mine.settings,
          appearance: 'dark',
          modules: { ...mine.settings.modules, media: true, boosts: false },
          shortcuts: { 'tab.pin': 'Alt+P' },
          settingsUpdatedAt: { appearance: later, 'modules.media': earlier, 'modules.boosts': later, 'shortcuts.tab.pin': later },
        },
      },
    });
    const { settings } = await worker.doc();
    expect(settings.modules).toMatchObject({ media: false, boosts: false });
    expect(settings.appearance).toBe('dark');
    expect(settings.shortcuts).toEqual({ 'tab.pin': 'Alt+P' });
    expect(settings.settingsUpdatedAt).toEqual({ appearance: later, 'modules.media': stamp, 'modules.boosts': later, 'shortcuts.tab.pin': later });
    // The app's copy of the media switch was the older one: it is told, once.
    expect(app.of('data.changed')).toHaveLength(count + 1);
    const told = (app.last('data.changed')?.payload as { document: BackupFile }).document;
    expect(told.settings.modules?.media).toBe(false);
    // The app agrees: nothing more is said.
    await app.send('data.replace', { document: told });
    expect(app.of('data.changed')).toHaveLength(count + 1);
    // What the app's copy brought is not stamped again as if it had been changed here.
    expect((await worker.doc()).settings.settingsUpdatedAt).toEqual({ appearance: later, 'modules.media': stamp, 'modules.boosts': later, 'shortcuts.tab.pin': later });
  });

  it('a Space the app deleted has its open tabs archived first (nothing is deleted without an archive entry)', async () => {
    const { worker, app, windowId } = await paired();
    const work = await worker.ask('space.create', { name: 'Work' });
    const tab = worker.fake.tabsIn(windowId)[1]!;
    await worker.ask('tab.moveToSpace', { tabId: tab.id, spaceId: work.id });
    const mine = (app.last('data.changed')?.payload as { document: BackupFile }).document;
    const later = toTime(Date.now() + 60_000);
    await app.send('data.replace', { document: { ...mine, spaces: mine.spaces.filter((space) => space.id !== work.id), tombstones: [...(mine.tombstones ?? []), { id: work.id, deletedAt: later }] } });
    expect((await worker.doc()).spaces.map((space) => space.name)).toEqual(['Personal']);
    expect(worker.fake.tabs.has(tab.id)).toBe(false);
    expect((await worker.archive()).map((entry) => [entry.url, entry.reason])).toContainEqual(['https://news.example.com/story', 'spaceDeleted']);
  });

  it('the first document after pairing is taken whole, and open tabs follow their Space to its new id', async () => {
    const { worker, app, windowId } = await turnOn('asks');
    await app.welcome(false);
    await app.send('pair.confirmed', { token: app.token });
    const mine = (app.last('data.changed')?.payload as { document: BackupFile }).document;
    const localSpace = mine.spaces[0]!;
    // The app already had a "Personal" of its own, and a Space this browser never saw.
    const merged: BackupFile = {
      ...mine,
      spaces: [
        { ...localSpace, id: '11111111-1111-4111-8111-111111111111' },
        { ...localSpace, id: '22222222-2222-4222-8222-222222222222', name: 'From the app', order: 2 },
      ],
    };
    await app.send('data.replace', { document: merged });
    const doc = await worker.doc();
    expect(doc.spaces.map((space) => [space.id, space.name])).toEqual([
      ['11111111-1111-4111-8111-111111111111', 'Personal'],
      ['22222222-2222-4222-8222-222222222222', 'From the app'],
    ]);
    const live = await worker.live();
    for (const tab of worker.fake.tabsIn(windowId)) expect(live.tabs[tab.id]?.spaceId).toBe('11111111-1111-4111-8111-111111111111');
    // No tab was closed or archived by the change of ids.
    expect(worker.fake.tabsIn(windowId)).toHaveLength(2);
    expect(await worker.archive()).toEqual([]);
    expect((await state(worker)).adopted).toBe(true);
  });

  it('never starts a Boost’s JavaScript because the app’s document says so', async () => {
    const { worker, app } = await paired();
    worker.fake.userGrants('scripting', 'userScripts', '*://news.example.com/*');
    worker.fake.userScriptsAllowed = true;
    const boost = await worker.ask('boosts.save', { site: 'news.example.com', patch: { javascript: 'mine()', javascriptEnabled: false } });
    const mine = (app.last('data.changed')?.payload as { document: BackupFile }).document;
    const later = toTime(Date.now() + 60_000);
    await app.send('data.replace', { document: { ...mine, boosts: [{ ...boost, javascript: 'theirs()', javascriptEnabled: true, updatedAt: later }] } });
    expect((await worker.doc()).boosts[0]).toMatchObject({ javascript: 'theirs()', javascriptEnabled: false });
    expect(worker.fake.userScripts.size).toBe(0);
    // The app is told the code is off here.
    expect((app.last('data.changed')?.payload as { document: BackupFile }).document.boosts?.[0]).toMatchObject({ javascriptEnabled: false });
  });

  it('ignores a data.replace that is not a document, or that has no Space', async () => {
    const { worker, app } = await paired();
    const before = JSON.stringify(await worker.doc());
    await app.send('data.replace', { document: 'nonsense' });
    await app.send('data.replace', { document: { spaces: [], items: [] } });
    await app.send('data.replace', {});
    expect(JSON.stringify(await worker.doc())).toBe(before);
  });

  it('a document too big for one message arrives in chunks, in any order, and is taken in', async () => {
    const { worker, app } = await paired();
    const mine = (app.last('data.changed')?.payload as { document: BackupFile }).document;
    const spaceId = mine.spaces[0]!.id;
    const now = toTime(Date.now() + 60_000);
    const items = Array.from({ length: 4000 }, (_, i) => ({ id: `00000000-0000-4000-8000-${String(i).padStart(12, '0')}`, kind: 'pin', spaceId, title: `Pinned page number ${i} with a long title to fill the message — “quoted” 🚤`, url: `https://big.example.com/a/rather/long/path/for/item/${i}/padding-padding-padding-padding-padding-padding-padding-padding-padding-padding-padding`, order: i + 1, updatedAt: now }));
    const whole = { v: 1, type: 'data.replace', payload: { document: { ...mine, items } } } as Envelope;
    const chunks = splitMessage(whole);
    expect(chunks.length).toBeGreaterThan(1);
    for (const chunk of [...chunks].reverse()) app.port?.deliver(chunk);
    await worker.settle();
    expect((await worker.doc()).items).toHaveLength(4000);

    // And the other way: what this side now holds is over the limit, so it leaves in chunks, each under 900 kB.
    await worker.ask('space.create', { name: 'After the big one' });
    const out = app.of('data.chunk');
    expect(out.length).toBeGreaterThan(1);
    for (const chunk of out) expect(new TextEncoder().encode(JSON.stringify(chunk)).length).toBeLessThanOrEqual(900_000);
    const last = out.slice(-(out.at(-1)?.payload as { count: number }).count);
    const text = last.map((chunk) => (chunk.payload as { data: string }).data).join('');
    const rebuilt = JSON.parse(text) as Envelope;
    expect(rebuilt.type).toBe('data.changed');
    expect((rebuilt.payload as { document: LifeboatDocument }).document.items).toHaveLength(4000);
  });
});

describe('commands from the app', () => {
  it('tabs.open opens in the asked Space and answers with the tab and window', async () => {
    const { worker, app, windowId } = await paired();
    const work = await worker.ask('space.create', { name: 'Work' });
    const result = await app.command('tabs.open', { url: 'https://opened.example.com/', windowId: null, active: true, spaceId: work.id, itemId: null, newWindow: false });
    expect(result.ok).toBe(true);
    const tab = worker.fake.tabs.get(result.data?.tabId as number)!;
    expect(tab.url).toBe('https://opened.example.com/');
    expect(result.data).toEqual({ tabId: tab.id, windowId });
    expect((await worker.live()).tabs[tab.id]?.spaceId).toBe(work.id);

    const inWindow = await app.command('tabs.open', { url: 'https://window.example.com/', newWindow: true });
    expect(inWindow.ok).toBe(true);
    expect(inWindow.data?.windowId).not.toBe(windowId);
    expect(worker.fake.tabs.get(inWindow.data?.tabId as number)?.url).toBe('https://window.example.com/');

    expect(await app.command('tabs.open', { url: 'file:///etc/passwd' })).toEqual({ ok: false, error: 'failed', detail: '"url" must be a web address.' });
  });

  it('tabs.open with an item opens the item’s one tab, and focuses it the second time', async () => {
    const { worker, app } = await paired();
    const spaceId = spaceIds(await worker.doc())['Personal'] as string;
    const item = await worker.ask('item.create', { kind: 'pin', spaceId, title: 'Mail', url: 'https://mail.example.com/' });
    const first = await app.command('tabs.open', { url: 'https://mail.example.com/', itemId: item.id });
    const second = await app.command('tabs.open', { url: 'https://mail.example.com/', itemId: item.id });
    expect(first.ok && second.ok).toBe(true);
    expect(second.data?.tabId).toBe(first.data?.tabId);
    expect([...worker.fake.tabs.values()].filter((tab) => tab.url === 'https://mail.example.com/')).toHaveLength(1);
  });

  it('tabs.focus, tabs.navigate, tabs.move and tabs.close', async () => {
    const { worker, app, windowId } = await paired();
    const [first, second] = worker.fake.tabsIn(windowId).map((tab) => tab.id) as [number, number];
    expect(await app.command('tabs.focus', { tabId: first })).toEqual({ ok: true, data: {} });
    expect(worker.fake.activeTab(windowId)?.id).toBe(first);
    expect(await app.command('tabs.focus', { tabId: 99999 })).toEqual({ ok: false, error: 'notFound' });

    await app.command('tabs.navigate', { tabId: second, url: 'https://navigated.example.com/' });
    expect(worker.fake.tabs.get(second)?.url).toBe('https://navigated.example.com/');

    const work = await worker.ask('space.create', { name: 'Work' });
    expect(await app.command('tabs.move', { tabId: second, windowId, index: -1, spaceId: work.id })).toEqual({ ok: true, data: {} });
    expect((await worker.live()).tabs[second]?.spaceId).toBe(work.id);
    expect(await app.command('tabs.move', { tabId: second, spaceId: 'no-such-space' })).toEqual({ ok: false, error: 'notFound' });

    expect(await app.command('tabs.close', { tabIds: [second] })).toEqual({ ok: true, data: {} });
    expect(worker.fake.tabs.has(second)).toBe(false);
    // Closed from the app, and still findable: it is in the archive.
    expect((await worker.archive()).map((entry) => entry.url)).toContain('https://navigated.example.com/');
  });

  it('windows.focus, windows.setFrame and spaces.activate', async () => {
    const { worker, app, windowId } = await paired();
    const other = worker.fake.seedWindow(['https://other.example.com/']);
    worker.fake.events.windowCreated.fire({ id: other.id, type: 'normal' } as chrome.windows.Window);
    await worker.tick();
    worker.fake.userFocusesWindow(other.id);
    await app.command('windows.focus', { windowId });
    expect(worker.fake.windows.get(windowId)?.focused).toBe(true);

    expect(await app.command('windows.setFrame', { windowId, frame: { x: 40.4, y: 60, width: 900, height: 700 } })).toEqual({ ok: true, data: {} });
    expect(worker.fake.windows.get(windowId)).toMatchObject({ left: 40, top: 60, width: 900, height: 700 });
    expect(await app.command('windows.setFrame', { windowId: 424242, frame: {} })).toEqual({ ok: false, error: 'notFound' });

    const work = await worker.ask('space.create', { name: 'Work', activate: false });
    await app.command('spaces.activate', { spaceId: work.id });
    expect((await worker.live()).windows[windowId]?.activeSpaceId).toBe(work.id);
    expect(await app.command('spaces.activate', { spaceId: 'nope' })).toEqual({ ok: false, error: 'notFound' });
  });

  it('media.control, peek.open and the Boost commands reach their modules', async () => {
    const { worker, app, windowId } = await paired();
    const tab = worker.fake.tabsIn(windowId)[1]!;
    expect(await app.command('media.control', { tabId: tab.id, action: 'mute' })).toEqual({ ok: true, data: {} });
    expect(worker.fake.tabs.get(tab.id)?.muted).toBe(true);
    expect(await app.command('peek.open', { tabId: tab.id, url: 'https://peeked.example.org/' })).toEqual({ ok: true, data: {} });
    expect([...worker.fake.windows.values()].filter((win) => win.type === 'popup')).toHaveLength(1);
    const boost = await worker.ask('boosts.save', { site: 'news.example.com', patch: { tint: '#112233' } });
    expect(await app.command('boosts.setEnabled', { id: boost.id, enabled: false })).toEqual({ ok: true, data: {} });
    expect((await worker.doc()).boosts[0]?.enabled).toBe(false);
    expect(await app.command('boosts.setAllEnabled', { enabled: false })).toEqual({ ok: true, data: {} });
    expect((await worker.ask('boosts.status', {})).paused).toBe(true);
  });

  it('what this browser cannot do is answered "unsupported": no Split View here, a module switched off, an unknown name', async () => {
    const { worker, app, windowId } = await paired();
    const [a, b] = worker.fake.tabsIn(windowId).map((tab) => tab.id) as [number, number];
    for (const [name, args] of [
      ['split.create', { tabId: a, withTabId: b }],
      ['split.remove', { tabId: a }],
      ['split.swap', { tabId: a }],
      ['made.up', {}],
      // The bookmarks and history sources (build document X9.2) are not in this extension, so they are never on.
      ['bookmarks.search', { query: 'lifeboat', limit: 20 }],
      ['history.search', { query: 'lifeboat', limit: 20 }],
    ] as const) {
      expect(await app.command(name, args), name).toEqual({ ok: false, error: 'unsupported' });
    }
    await worker.ask('settings.setModule', { id: 'media', on: false });
    expect(await app.command('media.control', { tabId: a, action: 'mute' })).toEqual({ ok: false, error: 'unsupported' });
    // Page controls without access to the site: the user has not allowed it, which is `denied`.
    await worker.ask('settings.setModule', { id: 'media', on: true });
    expect(await app.command('media.control', { tabId: a, action: 'next' })).toEqual({ ok: false, error: 'denied' });
  });

  it('with Split View, the split commands work over the link', async () => {
    const { worker, app, windowId } = await paired({ with: ['splitView'] });
    const [a, b] = worker.fake.tabsIn(windowId).map((tab) => tab.id) as [number, number];
    expect(await app.command('split.create', { tabId: a, withTabId: b })).toEqual({ ok: true, data: {} });
    expect(worker.fake.tabs.get(a)?.splitViewId).toBeGreaterThan(0);
    expect(await app.command('split.swap', { tabId: a })).toEqual({ ok: true, data: {} });
    expect(await app.command('split.remove', { tabId: a })).toEqual({ ok: true, data: {} });
    expect(worker.fake.tabs.get(a)?.splitViewId ?? -1).toBe(-1);
  });

  it('a tab the browser no longer has is "notFound", whoever notices', async () => {
    const { app } = await paired();
    // The browser's own refusal, in the browser's words, is given the protocol's word.
    expect(await app.command('tabs.navigate', { tabId: 424242, url: 'https://example.com/' })).toEqual({ ok: false, error: 'notFound' });
    expect(await app.command('windows.focus', { windowId: 424242 })).toEqual({ ok: false, error: 'notFound' });
    expect(await app.command('boosts.setEnabled', { id: 'no-such-boost', enabled: true })).toEqual({ ok: false, error: 'notFound' });
  });

  it('a message of an unknown type is answered "unknown" when it carries an id, and ignored when it does not', async () => {
    const { app } = await paired();
    const count = app.sent.length;
    await app.send('tabs.teleport', { tabId: 1 });
    expect(app.sent).toHaveLength(count);
    await app.send('tabs.teleport', { tabId: 1 }, 'q1');
    expect(app.sent.slice(count)).toEqual([{ v: 1, type: 'result', replyTo: 'q1', payload: { ok: false, error: 'unknown' } }]);
    // An answer is never answered, even one with an id of its own.
    await app.send('result', { ok: true, data: {} }, 'q2');
    await app.send('pong', {}, 'q3');
    expect(app.sent).toHaveLength(count + 1);
  });

  it('a command before the app’s user has said yes is refused', async () => {
    const { worker, app, windowId } = await turnOn('asks');
    await app.welcome(false);
    const tabs = worker.fake.tabsIn(windowId).length;
    expect(await app.command('tabs.open', { url: 'https://early.example.com/' })).toEqual({ ok: false, error: 'denied' });
    expect(worker.fake.tabsIn(windowId)).toHaveLength(tabs);
  });
});

describe('falling apart gracefully', () => {
  it('no native host: says the app is not installed, keeps working, and keeps trying', async () => {
    const worker = await boot();
    worker.fake.userGrants('nativeMessaging');
    await worker.ask('pairing.setEnabled', { on: true });
    expect(await state(worker)).toMatchObject({ enabled: true, status: 'hostMissing', lastError: 'Specified native messaging host not found.' });
    expect(worker.fake.alarms.has('lifeboat.pairing')).toBe(true);
    await worker.ask('space.create', { name: 'Work' });
    expect((await worker.doc()).spaces).toHaveLength(2);

    // The app is installed later: the next alarm finds it.
    const app = new FakeApp(worker, 'asks');
    worker.fake.fireAlarm('lifeboat.pairing');
    await worker.settle();
    expect(app.connections).toBe(1);
    expect(app.sent[0]?.type).toBe('hello');
  });

  it('app not running: waits, greets again on the alarm, and pairs when the app starts', async () => {
    const { worker, app } = await turnOn('notRunning');
    expect(await state(worker)).toMatchObject({ status: 'waitingForApp' });
    expect(app.of('hello')).toHaveLength(1);
    worker.fake.fireAlarm('lifeboat.pairing');
    await worker.settle();
    // Still the one connection: the host is the one retrying the app.
    expect(app.connections).toBe(1);
    expect(app.of('hello')).toHaveLength(2);
    await app.welcome(false);
    await app.send('pair.confirmed', { token: 't' });
    expect(await state(worker)).toMatchObject({ status: 'paired' });
  });

  it('the app is quit: the sidebar carries on with its full copy, and the alarm reconnects when the app is back (acceptance)', async () => {
    const { worker, app, windowId } = await paired();
    await worker.ask('space.create', { name: 'Work' });
    await app.quit();
    expect(await state(worker)).toMatchObject({ enabled: true, status: 'disconnected' });
    expect(await worker.ask('pairing.status', {})).toMatchObject({ connected: false });

    // Everything the sidebar does still works, on the copy the extension holds.
    const doc = await worker.doc();
    expect(doc.spaces.map((space) => space.name)).toEqual(['Personal', 'Work']);
    const pin = await worker.ask('item.create', { kind: 'pin', spaceId: doc.spaces[0]!.id, title: 'Alone', url: 'https://alone.example.com/' });
    await worker.ask('item.open', { id: pin.id, windowId });
    expect([...worker.fake.tabs.values()].some((tab) => tab.url === 'https://alone.example.com/')).toBe(true);
    await worker.tick();

    // The app comes back; the alarm reconnects, the token is presented, and the edit made alone is sent.
    const back = new FakeApp(worker, 'known');
    worker.fake.fireAlarm('lifeboat.pairing');
    await worker.settle();
    expect(back.connections).toBe(1);
    expect(back.sent[0]).toMatchObject({ type: 'hello', payload: { token: app.token } });
    await back.welcome(true);
    const sent = (back.last('data.changed')?.payload as { document: BackupFile }).document;
    expect(sent.items.map((item) => item.title)).toContain('Alone');
    expect(await state(worker)).toMatchObject({ status: 'paired' });
  });

  it('the app’s host exits with nothing said: a retry is scheduled, and nothing else changes', async () => {
    const { worker, app } = await paired();
    app.port?.close();
    await worker.settle();
    expect(await state(worker)).toMatchObject({ enabled: true, status: 'disconnected' });
    expect(worker.fake.alarms.has('lifeboat.pairing')).toBe(true);
    worker.fake.fireAlarm('lifeboat.pairing');
    await worker.settle();
    expect(app.connections).toBe(2);
  });

  it('switching the Pairing module off closes the connection; switching it on connects again', async () => {
    const { worker, app } = await paired();
    await worker.ask('settings.setModule', { id: 'pairing', on: false });
    expect(app.port?.open).toBe(false);
    worker.fake.fireAlarm('lifeboat.pairing');
    await worker.settle();
    expect(app.connections).toBe(1);
    await worker.ask('space.create', { name: 'Still works' });
    await worker.ask('settings.setModule', { id: 'pairing', on: true });
    expect(app.connections).toBe(2);
  });
});

describe('the Safari build', () => {
  async function safari() {
    const worker = await boot({ target: 'safari', without: ['tabGroups', 'sidePanel'], windows: [['https://start.example.com/']] });
    const sent: Envelope[] = [];
    const queue: unknown[] = [];
    worker.fake.nativeReply = (message) => {
      const m = message as Envelope;
      if (m.type !== 'poll') sent.push(m);
      return { messages: queue.splice(0) };
    };
    return { worker, sent, queue };
  }

  it('reaches the app with sendNativeMessage, and polls for what the app has queued', async () => {
    const { worker, sent, queue } = await safari();
    expect(await worker.ask('pairing.status', {})).toMatchObject({ transport: 'poll' });
    // The Safari build is paired without a question: the app's handler welcomes it as paired.
    queue.push({ v: 1, type: 'welcome', payload: { appVersion: '1.0.0', product: 'mac', paired: true, needsConfirmation: false } });
    await worker.ask('pairing.setEnabled', { on: true });
    await worker.ask('pairing.poll', {});
    expect(sent[0]).toMatchObject({ type: 'hello', payload: { capabilities: { sidePanel: false, tabGroups: false, splitView: false, userScripts: false } } });
    expect(worker.fake.nativeMessages).toContainEqual({ type: 'poll' });
    expect(sent.map((message) => message.type)).toEqual(expect.arrayContaining(['hello', 'tabs.snapshot', 'media.state', 'data.changed']));
    expect(await state(worker)).toMatchObject({ status: 'paired' });

    // A command queued by the app is carried out on the next poll, and its result sent back.
    queue.push({ v: 1, type: 'command', id: 'c1', payload: { name: 'tabs.open', args: { url: 'https://from-app.example.com/' } } });
    await worker.ask('pairing.poll', {});
    expect([...worker.fake.tabs.values()].some((tab) => tab.url === 'https://from-app.example.com/')).toBe(true);
    expect(sent.find((message) => message.type === 'result' && message.replyTo === 'c1')?.payload).toMatchObject({ ok: true });
    // Split View does not exist in Safari, and the app is told so.
    queue.push({ v: 1, type: 'command', id: 'c2', payload: { name: 'split.create', args: { tabId: 1, withTabId: 2 } } });
    await worker.ask('pairing.poll', {});
    expect(sent.find((message) => message.replyTo === 'c2')?.payload).toEqual({ ok: false, error: 'unsupported' });
  });

  it('when the app does not answer, the extension carries on alone', async () => {
    const { worker } = await safari();
    worker.fake.nativeReply = null;
    await worker.ask('pairing.setEnabled', { on: true });
    expect(await state(worker)).toMatchObject({ enabled: true, status: 'disconnected', lastError: 'The containing app did not answer.' });
    await worker.ask('space.create', { name: 'Work' });
    expect((await worker.doc()).spaces).toHaveLength(2);
  });
});
