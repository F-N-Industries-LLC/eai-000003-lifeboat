/**
 * Pairing (E6), for real: the built extension in Chrome for Testing talks
 * over the browser's own native messaging to a host registered in the test
 * profile (e2e/fake-app.mjs), which plays the Lifeboat app by version 1 of
 * shared/schema/pairing-protocol.md.
 *
 * The acceptance scenarios: a tab opened in the browser appears in the app
 * within 200 ms, and with the app quit the side panel still works.
 */
import { readFileSync } from 'node:fs';
import type { Page } from 'puppeteer';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import type { Harness, Received } from './harness';
import { ask, DIST, launch, nativeHostsInProfile, storedDocument, waitFor, WorkerNotStopped } from './harness';

interface SnapshotTab {
  id: number;
  index: number;
  title: string;
  url: string;
  active: boolean;
  loading: boolean;
  pinned: boolean;
  audible: boolean;
  muted: boolean;
  groupId: number;
  splitWith: number | null;
  spaceId: string | null;
  itemId: string | null;
  boosted: boolean;
  lastViewed: string;
}
interface SnapshotWindow {
  id: number;
  focused: boolean;
  type: string;
  state: string;
  frame: { x: number; y: number; width: number; height: number };
  tabs: SnapshotTab[];
}
interface Snapshot {
  windows: SnapshotWindow[];
  groups: { id: number; windowId: number; title: string; color: string; collapsed: boolean; spaceId: string | null }[];
}
interface Player {
  tabId: number;
  title: string;
  artist: string | null;
  playing: boolean;
  muted: boolean;
  hasNext: boolean;
  hasPrevious: boolean;
  canPictureInPicture: boolean;
  inPictureInPicture: boolean;
}
interface DocShape {
  format: string;
  spaces: { id: string; name: string; updatedAt: string; order: number }[];
  items: { id: string; title: string; kind: string; updatedAt: string }[];
  boosts: { id: string; site: string; enabled: boolean; css?: string; updatedAt: string }[];
  tombstones: { id: string; deletedAt: string }[];
  settings: { modules?: Record<string, boolean>; shortcuts?: Record<string, string>; settingsUpdatedAt?: Record<string, string> };
  archive?: unknown[];
}
interface PairingShape {
  enabled: boolean;
  status: string;
  appVersion: string | null;
  product: string | null;
}

const STATUS = '[data-testid="pairing-status"]';
const SWITCH = '[role="switch"][aria-label="Pair with the Lifeboat app"]';

// The fake app can only be registered in the test profile. A browser that does not look there for
// native messaging hosts (Brave 158, Opera 141) cannot run these scenarios: they are skipped, and
// the reason printed, rather than reported as failures of the extension.
const hostsReachable = await nativeHostsInProfile();
if (!hostsReachable) console.warn('pairing.e2e.ts skipped: this browser does not look for native messaging hosts in <user-data-dir>/NativeMessagingHosts, so the fake app cannot be registered without writing into its real per-user folder.');

describe.skipIf(!hostsReachable)('pairing with the Lifeboat app, in Chrome for Testing', () => {
  let harness: Harness;
  let panel: Page;
  let windowId: number;

  const inWorker = async <T, A extends unknown[]>(work: (...args: A) => T | Promise<T>, ...args: A): Promise<T> => (await harness.worker()).evaluate(work as never, ...(args as unknown as never[])) as Promise<T>;
  /** The token as the worker keeps it: in its own IndexedDB store, out of content scripts' reach (X9.9). */
  const storedToken = (): Promise<string | null> =>
    inWorker(
      () =>
        new Promise<string | null>((resolve, reject) => {
          const open = indexedDB.open('lifeboat-trusted');
          let created = false;
          // Never create the database here: the extension's own (newer) opening would wait on it.
          open.onupgradeneeded = () => {
            created = true;
            open.transaction?.abort();
          };
          open.onerror = () => (created ? resolve(null) : reject(open.error));
          open.onsuccess = () => {
            const db = open.result;
            if (!db.objectStoreNames.contains('values')) {
              db.close();
              resolve(null);
              return;
            }
            const read = db.transaction('values', 'readonly').objectStore('values').get('pairingToken');
            read.onsuccess = () => {
              db.close();
              resolve(typeof read.result === 'string' ? read.result : null);
            };
            read.onerror = () => reject(read.error);
          };
        }),
    );
  const pairing = (): Promise<PairingShape> => inWorker(async () => (await chrome.storage.local.get('lifeboat.pairing'))['lifeboat.pairing'] as PairingShape);
  const snapshots = (): Received[] => harness.app.of('tabs.snapshot');
  const snapshotOf = (entry: Received | undefined): Snapshot => entry?.message.payload as unknown as Snapshot;
  const latest = (): Snapshot => snapshotOf(snapshots().at(-1));
  const tabsOf = (snapshot: Snapshot | undefined): SnapshotTab[] => (snapshot?.windows ?? []).flatMap((win) => win.tabs);
  const appTab = (id: number): SnapshotTab | undefined => tabsOf(latest()).find((tab) => tab.id === id);
  const appDocument = (): DocShape => harness.app.document() as unknown as DocShape;
  /** The app's copy and the extension's copy say the same about what this picks out. */
  const settled = async <T>(pick: (doc: DocShape) => T): Promise<T> => {
    let value: T | undefined;
    await waitFor(async () => {
      const mine = pick((await storedDocument(harness)) as unknown as DocShape);
      const theirs = harness.app.document() ? pick(appDocument()) : undefined;
      value = mine;
      return JSON.stringify(mine) === JSON.stringify(theirs);
    }, 'both sides to hold the same document');
    return value as T;
  };
  /**
   * The time of an edit made "in the app" just now. Times in the document are whole seconds, so each is
   * a clear two seconds after the one before and after anything this browser has stamped.
   */
  let lastStamp = 0;
  const later = (): string => {
    lastStamp = Math.max(Date.now(), lastStamp) + 2000;
    return new Date(lastStamp).toISOString().replace(/\.\d+Z$/, 'Z');
  };
  /** What settings say about pairing, once the page shows the state the worker has stored. */
  const statusText = async (): Promise<string> => {
    const { status } = (await pairing()) ?? { status: 'off' };
    await panel.waitForSelector(`${STATUS}[data-status="${status}"]`);
    return panel.$eval(STATUS, (el) => el.textContent ?? '');
  };
  const waitForStatus = (status: string, timeout = 15_000): Promise<void> => waitFor(async () => (await pairing())?.status === status, `pairing status "${status}"`, timeout);
  const openSettings = async (): Promise<void> => {
    if (await panel.$(SWITCH)) return;
    await panel.click('[aria-label="Settings"]');
    await panel.waitForSelector(SWITCH);
  };
  const command = (name: string, args: Record<string, unknown>): ReturnType<Harness['app']['command']> => harness.app.command(name, args);
  const browserTab = (id: number): Promise<{ url: string; active: boolean; index: number; muted: boolean; windowId: number; split: number } | null> =>
    inWorker(async (tabId) => {
      const tab = await chrome.tabs.get(tabId).catch(() => null);
      return tab ? { url: tab.url ?? tab.pendingUrl ?? '', active: tab.active, index: tab.index, muted: tab.mutedInfo?.muted === true, windowId: tab.windowId, split: (tab as { splitViewId?: number }).splitViewId ?? -1 } : null;
    }, id);

  beforeAll(async () => {
    harness = await launch({ build: 'e2e', sound: true, app: true });
    panel = await harness.sidePanel();
    await panel.waitForSelector('.app');
    windowId = await inWorker(async () => ((await chrome.windows.getAll({ windowTypes: ['normal'] }))[0]?.id as number));
  });

  afterAll(async () => {
    await harness?.close();
  });

  // ───────────────────────────── turning it on ─────────────────────────────

  it('nothing talks to the app until the user turns pairing on, and the store build only asks for native messaging then', async () => {
    // The build people install: native messaging is optional, asked for at the moment of need.
    const manifest = JSON.parse(readFileSync(`${DIST}/manifest.json`, 'utf8')) as { permissions: string[]; optional_permissions: string[] };
    expect(manifest.optional_permissions).toContain('nativeMessaging');
    expect(manifest.permissions).not.toContain('nativeMessaging');

    await openSettings();
    expect(await panel.$eval(SWITCH, (el) => el.getAttribute('aria-checked'))).toBe('false');
    expect(await statusText()).toBe('Not paired. Lifeboat in this browser works by itself.');
    // Give a connection that should not happen the time to happen.
    await new Promise((resolve) => setTimeout(resolve, 700));
    expect(harness.app.starts()).toBe(0);
    expect(harness.app.received()).toEqual([]);
    expect(await inWorker(async () => Boolean(await chrome.alarms.get('lifeboat.pairing')))).toBe(false);
  });

  it('the switch connects to the native host com.lifeboat.host and follows the handshake: hello, welcome, the user’s yes, the token', async () => {
    await openSettings();
    await panel.click(SWITCH);
    await waitForStatus('paired');
    expect(harness.app.starts()).toBe(1);

    const hello = harness.app.of('hello')[0]?.message;
    expect(hello?.v).toBe(1);
    expect(hello?.payload).toEqual({
      extensionVersion: await inWorker(() => chrome.runtime.getManifest().version),
      // Chrome for Testing does not carry the Google Chrome brand, so it says what it is. Another
      // browser (LIFEBOAT_E2E_BROWSER) names itself with one of the schema's ids.
      browser: process.env.LIFEBOAT_E2E_BROWSER ? expect.stringMatching(/^(chrome|chromium|brave|edge|vivaldi|opera)$/) : 'chromium',
      capabilities: {
        sidePanel: true,
        tabGroups: true,
        // What the capability module finds: Chrome for Testing has Split View, Opera 141 has none.
        splitView: await inWorker(() => typeof (chrome.tabs as unknown as { createSplit?: unknown }).createSplit === 'function'),
        userScripts: expect.any(Boolean),
        tabsMove: true,
      },
      token: null,
      profileHint: null,
    });
    // Nothing but the greeting was sent before the app's user said yes.
    const order = harness.app.received().map((entry) => entry.message.type);
    expect(order[0]).toBe('hello');

    // The token the app chose is stored on this device, for the next connection.
    const token = harness.app.token();
    expect(token).toMatch(/^[A-Za-z0-9_-]{43}$/);
    expect(await storedToken()).toBe(token);
    // Not in storage.local, which content scripts could read where the browser does not restrict it.
    expect(await inWorker(async (secret: string) => JSON.stringify(await chrome.storage.local.get(null)).includes(secret), token ?? '')).toBe(false);

    await panel.waitForSelector(`${STATUS}[data-status="paired"]`);
    expect(await statusText()).toBe('Paired with Lifeboat for Mac 1.0.0.');
    expect(await panel.$eval(SWITCH, (el) => el.getAttribute('aria-checked'))).toBe('true');
    await harness.shot(panel, 'pairing-paired');
  });

  it('once paired it sends its whole document (no archive), a snapshot of the tabs and the media state', async () => {
    await waitFor(() => harness.app.of('data.changed').length > 0 && snapshots().length > 0 && harness.app.of('media.state').length > 0, 'the first state messages');
    const sent = harness.app.of('data.changed')[0]?.message.payload?.document as unknown as DocShape;
    const mine = (await storedDocument(harness)) as unknown as DocShape;
    expect(sent.format).toBe('lifeboat-backup');
    expect(sent.spaces.map((space) => space.id)).toEqual(mine.spaces.map((space) => space.id));
    expect(sent.archive ?? []).toEqual([]);

    const snapshot = snapshotOf(snapshots()[0]);
    expect(snapshot.windows).toHaveLength(1);
    const win = snapshot.windows[0] as SnapshotWindow;
    expect(win).toMatchObject({ id: windowId, type: 'normal', state: expect.stringMatching(/^(normal|maximized|fullscreen|minimized)$/) });
    expect(win.frame.width).toBeGreaterThan(0);
    const start = win.tabs.find((tab) => tab.url === harness.site('/start-page')) as SnapshotTab;
    // Every field of the protocol's Tab, with the right kind of value.
    expect(start).toEqual({
      id: expect.any(Number),
      index: expect.any(Number),
      title: 'Start page',
      url: harness.site('/start-page'),
      active: expect.any(Boolean),
      loading: false,
      pinned: false,
      audible: false,
      muted: false,
      groupId: expect.any(Number),
      splitWith: null,
      spaceId: mine.spaces[0]?.id,
      itemId: null,
      boosted: false,
      lastViewed: expect.stringMatching(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?Z$/),
    });
    expect(snapshot.groups.every((group) => group.windowId === windowId && typeof group.title === 'string')).toBe(true);
    expect(harness.app.of('media.state')[0]?.message.payload).toEqual({ players: [] });
  });

  // ───────────────────────────── tabs ─────────────────────────────

  it('a tab opened in the browser appears in the app within 200 ms (acceptance scenario)', async () => {
    const timings: number[] = [];
    for (const name of ['/opened-one', '/opened-two', '/opened-three']) {
      const url = harness.site(name);
      const before = await inWorker(async (address) => {
        const at = Date.now();
        await chrome.tabs.create({ url: address, active: false });
        return at;
      }, url);
      let seen: Received | undefined;
      await waitFor(() => Boolean((seen = snapshots().find((entry) => tabsOf(snapshotOf(entry)).some((tab) => tab.url === url)))), `the app to hear of ${name}`);
      timings.push((seen as Received).at - before);
      await new Promise((resolve) => setTimeout(resolve, 300));
    }
    // From the moment the browser was asked for the tab to the moment the app had read the snapshot holding it.
    console.log(`A tab opened in the browser reached the app in ${timings.map((taken) => `${taken} ms`).join(', ')}`);
    for (const taken of timings) expect(taken).toBeLessThan(200);
    expect(Math.min(...timings)).toBeGreaterThanOrEqual(0);
  });

  it('a burst of changes goes out as a few snapshots, each whole, and a closed tab leaves the app’s list', async () => {
    const before = snapshots().length;
    const urls = [1, 2, 3, 4, 5, 6].map((n) => harness.other(`/burst-${n}`));
    await inWorker(async (list) => {
      await Promise.all(list.map((url) => chrome.tabs.create({ url, active: false })));
    }, urls);
    await waitFor(() => urls.every((url) => tabsOf(latest()).some((tab) => tab.url === url && !tab.loading && tab.title.startsWith('Burst'))), 'the app to see all six tabs loaded');
    await new Promise((resolve) => setTimeout(resolve, 200));
    const burst = snapshots().slice(before);
    // Six tabs make dozens of browser events (created, loading, title, complete …); debounced to one snapshot per 50 ms at most.
    const span = (burst.at(-1) as Received).at - (burst[0] as Received).at;
    expect(burst.length).toBeLessThanOrEqual(Math.ceil(span / 50) + 2);
    // Every snapshot is the full state: the tabs from before the burst are in each of them.
    for (const entry of burst) expect(tabsOf(snapshotOf(entry)).some((tab) => tab.url === harness.site('/start-page'))).toBe(true);

    const ids = tabsOf(latest()).filter((tab) => /\/(burst|opened)-/.test(tab.url)).map((tab) => tab.id);
    expect(ids).toHaveLength(9);
    await inWorker((list) => chrome.tabs.remove(list), ids);
    await waitFor(() => !tabsOf(latest()).some((tab) => /\/(burst|opened)-/.test(tab.url)), 'the app to see the tabs gone');
    // Tabs closed in the browser are reported to the app's archive too.
    await waitFor(() => harness.app.of('archive.added').flatMap((entry) => entry.message.payload?.entries as { url: string }[]).filter((entry) => /\/(burst|opened)-/.test(entry.url)).length === 9, 'the archive entries');
  });

  it('snapshot.request is answered with a fresh snapshot, and ping with pong', async () => {
    const before = snapshots().length;
    harness.app.send('snapshot.request');
    await waitFor(() => snapshots().length > before, 'the requested snapshot');
    harness.app.send('ping', {}, 'ping-1');
    await waitFor(() => harness.app.of('pong').some((entry) => entry.message.replyTo === 'ping-1'), 'pong');
    // A message of a kind this version does not know is ignored when it has no id and answered "unknown"
    // when it has one, and the link stays up.
    const results = harness.app.of('result').length;
    harness.app.send('something.new', { from: 'a later app' });
    harness.app.send('something.new', { from: 'a later app' }, 'new-1');
    harness.app.send('ping', {}, 'ping-2');
    await waitFor(() => harness.app.of('pong').some((entry) => entry.message.replyTo === 'ping-2'), 'pong after an unknown message');
    expect(
      harness.app
        .of('result')
        .slice(results)
        .map((entry) => [entry.message.replyTo, entry.message.payload]),
    ).toEqual([['new-1', { ok: false, error: 'unknown' }]]);
    expect((await pairing()).status).toBe('paired');
  });

  // ───────────────────────────── commands ─────────────────────────────

  describe('every command of the protocol, sent by the app', () => {
    let first: number;
    let second: number;

    it('tabs.open opens a tab in a Space and answers with its ids; tabs.navigate, tabs.focus and tabs.move act on it', async () => {
      const spaceId = ((await storedDocument(harness)).spaces[0] as { id: string }).id;
      const opened = await command('tabs.open', { url: harness.site('/from-the-app'), windowId, active: true, spaceId, itemId: null, newWindow: false });
      expect(opened).toEqual({ ok: true, data: { tabId: expect.any(Number), windowId } });
      first = opened.data?.tabId as number;
      await waitFor(async () => (await browserTab(first))?.url === harness.site('/from-the-app'), 'the tab to load');
      expect((await browserTab(first))?.active).toBe(true);
      await waitFor(() => appTab(first)?.spaceId === spaceId, 'the app to see the tab in its Space');

      const background = await command('tabs.open', { url: harness.other('/second-from-the-app'), windowId: null, active: false, spaceId: null, itemId: null, newWindow: false });
      second = background.data?.tabId as number;
      expect((await browserTab(second))?.active).toBe(false);

      expect(await command('tabs.navigate', { tabId: first, url: harness.site('/navigated') })).toEqual({ ok: true, data: {} });
      await waitFor(() => appTab(first)?.url === harness.site('/navigated') && appTab(first)?.title === 'Navigated', 'the app to see the new address');

      expect(await command('tabs.focus', { tabId: second })).toEqual({ ok: true, data: {} });
      await waitFor(async () => (await browserTab(second))?.active === true, 'the second tab to come forward');
      await waitFor(() => appTab(second)?.active === true && appTab(first)?.active === false, 'the app to see which tab is active');

      const from = (await browserTab(first))?.index as number;
      const to = (await browserTab(second))?.index as number;
      expect(to).toBeGreaterThan(from);
      expect(await command('tabs.move', { tabId: first, windowId, index: to, spaceId: null })).toEqual({ ok: true, data: {} });
      await waitFor(async () => ((await browserTab(first))?.index as number) > ((await browserTab(second))?.index as number), 'the tab to move after the other');
    });

    it('tabs.open with an item opens that pinned item’s one tab, and with newWindow opens a window', async () => {
      const spaceId = ((await storedDocument(harness)).spaces[0] as { id: string }).id;
      const item = (await ask(panel, 'item.create', { kind: 'pin', spaceId, title: 'Pinned by test', url: harness.site('/pinned-from-app') })) as { id: string };
      const opened = await command('tabs.open', { url: harness.site('/pinned-from-app'), windowId, active: true, spaceId, itemId: item.id, newWindow: false });
      expect(opened.ok).toBe(true);
      const pinnedTab = opened.data?.tabId as number;
      await waitFor(() => appTab(pinnedTab)?.itemId === item.id, 'the app to see the tab linked to its item');
      // Asked again, it is the same tab: one tab per item.
      expect((await command('tabs.open', { url: harness.site('/pinned-from-app'), windowId, active: true, spaceId, itemId: item.id, newWindow: false })).data?.tabId).toBe(pinnedTab);

      const windowed = await command('tabs.open', { url: harness.other('/in-a-new-window'), windowId: null, active: true, spaceId: null, itemId: null, newWindow: true });
      expect(windowed.ok).toBe(true);
      const newWindowId = windowed.data?.windowId as number;
      expect(newWindowId).not.toBe(windowId);
      await waitFor(() => latest().windows.some((win) => win.id === newWindowId), 'the app to see the new window');

      // windows.setFrame and windows.focus on that window.
      expect(await command('windows.setFrame', { windowId: newWindowId, frame: { x: 120, y: 90, width: 900, height: 640 } })).toEqual({ ok: true, data: {} });
      await waitFor(async () => {
        const win = await inWorker((id) => chrome.windows.get(id), newWindowId);
        return win.left === 120 && win.top === 90 && win.width === 900 && win.height === 640;
      }, 'the window to take its frame');
      await waitFor(() => {
        const frame = latest().windows.find((win) => win.id === newWindowId)?.frame;
        return frame?.x === 120 && frame.y === 90 && frame.width === 900 && frame.height === 640;
      }, 'the app to see the frame');
      expect(await command('windows.focus', { windowId })).toEqual({ ok: true, data: {} });
      expect(await command('windows.focus', { windowId: newWindowId })).toEqual({ ok: true, data: {} });

      expect(await command('tabs.close', { tabIds: [windowed.data?.tabId as number, pinnedTab] })).toEqual({ ok: true, data: {} });
      await waitFor(() => !latest().windows.some((win) => win.id === newWindowId) && appTab(pinnedTab) === undefined, 'the app to see them closed');
      await ask(panel, 'item.delete', { id: item.id });
    });

    it('spaces.activate switches the Space', async () => {
      const work = (await ask(panel, 'space.create', { name: 'Work' })) as { id: string };
      const home = ((await storedDocument(harness)).spaces[0] as { id: string }).id;
      expect(await command('spaces.activate', { spaceId: work.id })).toEqual({ ok: true, data: {} });
      const active = (): Promise<string | null> => inWorker(async (id) => ((await chrome.storage.local.get('lifeboat.live'))['lifeboat.live'] as { windows: Record<string, { activeSpaceId: string | null }> }).windows[id]?.activeSpaceId ?? null, windowId);
      await waitFor(async () => (await active()) === work.id, 'the Space to be shown');
      expect(await command('spaces.activate', { spaceId: 'no-such-space' })).toEqual({ ok: false, error: 'notFound' });
      expect(await command('spaces.activate', { spaceId: home })).toEqual({ ok: true, data: {} });
      await waitFor(async () => (await active()) === home, 'the first Space to be shown again');
    });

    it('split.create, split.swap and split.remove drive the browser’s own Split View', async () => {
      // The two tabs are not next to each other: the extension moves one beside the other first.
      expect(await command('split.create', { tabId: first, withTabId: second })).toEqual({ ok: true, data: {} });
      await waitFor(async () => ((await browserTab(first))?.split ?? -1) !== -1 && (await browserTab(first))?.split === (await browserTab(second))?.split, 'the two tabs to be split');
      await waitFor(() => appTab(first)?.splitWith === second && appTab(second)?.splitWith === first, 'the app to see the pair');

      const order = async (): Promise<number[]> => [(await browserTab(first))?.index as number, (await browserTab(second))?.index as number];
      const [a, b] = await order();
      expect(await command('split.swap', { tabId: first })).toEqual({ ok: true, data: {} });
      await waitFor(async () => {
        const [x, y] = await order();
        return (a as number) < (b as number) ? (x as number) > (y as number) : (x as number) < (y as number);
      }, 'the sides to swap');
      expect((await browserTab(first))?.split).not.toBe(-1);

      expect(await command('split.remove', { tabId: second })).toEqual({ ok: true, data: {} });
      await waitFor(async () => (await browserTab(first))?.split === -1 && (await browserTab(second))?.split === -1, 'the pair to separate');
      await waitFor(() => appTab(first)?.splitWith === null, 'the app to see them apart');
    });

    it('peek.open previews an address over a tab', async () => {
      expect(await command('tabs.focus', { tabId: first })).toEqual({ ok: true, data: {} });
      expect(await command('peek.open', { tabId: first, url: harness.other('/peeked-from-app') })).toMatchObject({ ok: true });
      const popup = async (): Promise<number | undefined> => inWorker(async () => (await chrome.windows.getAll({ populate: true })).find((win) => win.type === 'popup')?.id);
      await waitFor(async () => (await popup()) !== undefined, 'the preview window');
      // The preview is not one of the user's tabs: the app is not told of a new tab or window.
      await new Promise((resolve) => setTimeout(resolve, 300));
      expect(tabsOf(latest()).some((tab) => tab.url === harness.other('/peeked-from-app'))).toBe(false);
      await ask(panel, 'peek.close', {});
      await waitFor(async () => (await popup()) === undefined, 'the preview to close');
    });

    it('boosts.setEnabled and boosts.setAllEnabled switch Boosts, and the app sees which tabs are boosted', async () => {
      const boost = (await ask(panel, 'boosts.save', { site: harness.site('/navigated'), patch: { css: 'h1 { color: rgb(1, 2, 3) }' } })) as { id: string };
      await waitFor(() => appTab(first)?.boosted === true, 'the app to see the tab boosted');
      const colour = async (): Promise<string> => (await harness.pageAt(harness.site('/navigated'))).evaluate(() => getComputedStyle(document.querySelector('h1') as Element).color);
      await waitFor(async () => (await colour()) === 'rgb(1, 2, 3)', 'the Boost to show');

      expect(await command('boosts.setEnabled', { id: boost.id, enabled: false })).toEqual({ ok: true, data: {} });
      await waitFor(async () => (await colour()) !== 'rgb(1, 2, 3)', 'the Boost to go');
      await waitFor(() => appTab(first)?.boosted === false, 'the app to see the tab no longer boosted');
      expect(await command('boosts.setEnabled', { id: boost.id, enabled: true })).toEqual({ ok: true, data: {} });
      await waitFor(async () => (await colour()) === 'rgb(1, 2, 3)', 'the Boost to come back');

      expect(await command('boosts.setAllEnabled', { enabled: false })).toEqual({ ok: true, data: {} });
      await waitFor(async () => (await colour()) !== 'rgb(1, 2, 3)', 'all Boosts to go');
      await waitFor(() => appTab(first)?.boosted === false, 'the app to see no tab boosted');
      expect(await command('boosts.setAllEnabled', { enabled: true })).toEqual({ ok: true, data: {} });
      await waitFor(async () => (await colour()) === 'rgb(1, 2, 3)', 'all Boosts to come back');
      await ask(panel, 'boosts.delete', { id: boost.id });
    });

    it('media.control plays, pauses and mutes, and media.state tells the app what each tab plays', async () => {
      const opened = await command('tabs.open', { url: harness.site('/player?session=1'), windowId, active: true, spaceId: null, itemId: null, newWindow: false });
      const tabId = opened.data?.tabId as number;
      const players = (): Player[] => (harness.app.of('media.state').at(-1)?.message.payload?.players ?? []) as Player[];
      const mine = (): Player | undefined => players().find((player) => player.tabId === tabId);
      await waitFor(() => mine()?.playing === true, 'the app to hear of the player', 25_000);
      expect(mine()).toMatchObject({ tabId, playing: true, muted: false });
      await waitFor(() => appTab(tabId)?.audible === true, 'the app to see the tab audible', 20_000);

      const page = await harness.pageAt(harness.site('/player?session=1'));
      const paused = (): Promise<boolean> => page.evaluate(() => (document.getElementById('audio') as HTMLAudioElement).paused);
      expect(await command('media.control', { tabId, action: 'pause' })).toEqual({ ok: true, data: {} });
      await waitFor(paused, 'the page to pause');
      await waitFor(() => mine()?.playing === false, 'the app to hear it paused');
      expect(await command('media.control', { tabId, action: 'play' })).toEqual({ ok: true, data: {} });
      await waitFor(async () => !(await paused()), 'the page to play');

      // The page offered "next" and "previous" before Lifeboat was looking; from the next load on they are known.
      await page.reload({ waitUntil: 'load' });
      await waitFor(() => mine()?.playing === true && mine()?.hasNext === true && mine()?.title === 'Track 1', 'the app to hear what the page offers', 25_000);
      expect(mine()).toEqual({ tabId, title: 'Track 1', artist: 'The Test Band', playing: true, muted: false, hasNext: true, hasPrevious: true, canPictureInPicture: expect.any(Boolean), inPictureInPicture: false });
      expect(await command('media.control', { tabId, action: 'toggle' })).toEqual({ ok: true, data: {} });
      await waitFor(paused, 'the page to pause on toggle');
      expect(await command('media.control', { tabId, action: 'toggle' })).toEqual({ ok: true, data: {} });
      await waitFor(() => mine()?.playing === true, 'the app to hear it playing');

      expect(await command('media.control', { tabId, action: 'next' })).toEqual({ ok: true, data: {} });
      await waitFor(() => mine()?.title === 'Track 2', 'the app to hear of the next track');
      expect(await command('media.control', { tabId, action: 'previous' })).toEqual({ ok: true, data: {} });
      await waitFor(() => mine()?.title === 'Track 1', 'the app to hear of the previous track');

      expect(await command('media.control', { tabId, action: 'mute' })).toEqual({ ok: true, data: {} });
      await waitFor(async () => (await browserTab(tabId))?.muted === true, 'the tab to be muted');
      await waitFor(() => mine()?.muted === true && appTab(tabId)?.muted === true, 'the app to hear it muted');
      expect(await command('media.control', { tabId, action: 'unmute' })).toEqual({ ok: true, data: {} });
      await waitFor(async () => (await browserTab(tabId))?.muted === false, 'the tab to be unmuted');

      const pip = await command('media.control', { tabId, action: 'pictureInPicture' });
      // Picture-in-picture needs a click in the page in some states of the browser; either it worked or the reason is given in words.
      expect(pip.ok || typeof pip.error === 'string').toBe(true);
      if (pip.ok) {
        await waitFor(() => page.evaluate(() => document.pictureInPictureElement !== null), 'picture-in-picture to start');
        await page.evaluate(() => document.exitPictureInPicture().catch(() => undefined));
      }

      expect(await command('tabs.close', { tabIds: [tabId] })).toEqual({ ok: true, data: {} });
      await waitFor(() => mine() === undefined, 'the app to hear the player is gone');
    });

    it('what cannot be done is answered in the protocol’s words: notFound, failed with the reason, unsupported', async () => {
      // A tab or window that is not there, whether Lifeboat notices or the browser says so itself.
      expect(await command('tabs.focus', { tabId: 99_999_999 })).toEqual({ ok: false, error: 'notFound' });
      expect(await command('tabs.navigate', { tabId: 99_999_999, url: harness.site('/gone') })).toEqual({ ok: false, error: 'notFound' });
      expect(await command('windows.focus', { windowId: 99_999_999 })).toEqual({ ok: false, error: 'notFound' });
      expect(await command('windows.setFrame', { windowId: 99_999_999, frame: { x: 0, y: 0, width: 800, height: 600 } })).toEqual({ ok: false, error: 'notFound' });
      expect(await command('boosts.setEnabled', { id: 'no-such-boost', enabled: true })).toEqual({ ok: false, error: 'notFound' });
      expect(await command('tabs.navigate', { tabId: first, url: 'javascript:alert(1)' })).toEqual({ ok: false, error: 'failed', detail: '"url" must be a web address.' });
      expect(await command('tabs.open', { url: 'file:///etc/passwd' })).toEqual({ ok: false, error: 'failed', detail: '"url" must be a web address.' });
      expect(await command('teleport.tab', { tabId: first })).toEqual({ ok: false, error: 'unsupported' });
      // The bookmarks and history sources are not part of this extension, so they are never switched on.
      expect(await command('bookmarks.search', { query: 'lifeboat', limit: 20 })).toEqual({ ok: false, error: 'unsupported' });
      expect(await command('history.search', { query: 'lifeboat', limit: 20 })).toEqual({ ok: false, error: 'unsupported' });
      // A feature switched off in the extension is "unsupported" to the app, which then hides its control.
      await ask(panel, 'settings.setModule', { id: 'splitView', on: false });
      await waitFor(async () => (await command('split.create', { tabId: first, withTabId: second })).error === 'unsupported', 'Split View to be reported unsupported');
      await ask(panel, 'settings.setModule', { id: 'splitView', on: true });
      await command('tabs.close', { tabIds: [first, second] });
      await waitFor(() => appTab(first) === undefined && appTab(second) === undefined, 'the test tabs to close');
    });
  });

  // ───────────────────────────── data ─────────────────────────────

  describe('the shared document', () => {
    it('an edit made here reaches the app at once, as the whole document', async () => {
      const before = harness.app.of('data.changed').length;
      const space = (await ask(panel, 'space.create', { name: 'Research' })) as { id: string };
      await waitFor(() => harness.app.of('data.changed').length > before, 'data.changed');
      const names = await settled((doc) => doc.spaces.map((entry) => entry.name).sort());
      expect(names).toContain('Research');
      expect(appDocument().spaces.find((entry) => entry.id === space.id)?.name).toBe('Research');
    });

    it('an edit made in the app (data.replace) shows in the side panel: the later change wins', async () => {
      const doc = appDocument();
      const research = doc.spaces.find((space) => space.name === 'Research') as DocShape['spaces'][number];
      research.name = 'Library';
      research.updatedAt = later();
      harness.app.send('data.replace', { document: doc });
      await waitFor(async () => (await storedDocument(harness)).spaces.some((space) => space.name === 'Library'), 'the app’s edit to arrive');
      await panel.click('[aria-label="Back to the sidebar"]').catch(() => undefined);
      await waitFor(async () => (await panel.$$eval('[role="tablist"] [role="tab"]', (tabs) => tabs.map((tab) => tab.getAttribute('title') ?? ''))).some((title) => title.startsWith('Library')), 'the side panel to show the new name');

      // Record by record: a document that carries an older copy of that Space and a newer copy of another
      // changes only the other. The older copy does not win by arriving later.
      const mixed = structuredClone(doc);
      const old = mixed.spaces.find((space) => space.id === research.id) as DocShape['spaces'][number];
      old.name = 'Stale name';
      old.updatedAt = '2020-01-01T00:00:00Z';
      const work = mixed.spaces.find((space) => space.name === 'Work') as DocShape['spaces'][number];
      work.name = 'Work, renamed in the app';
      work.updatedAt = later();
      harness.app.send('data.replace', { document: mixed });
      await waitFor(async () => (await storedDocument(harness)).spaces.some((space) => space.name === 'Work, renamed in the app'), 'the newer record to arrive');
      expect((await storedDocument(harness)).spaces.find((space) => space.id === research.id)?.name).toBe('Library');
      // The extension does not agree with that document, so it says what it holds, and the two settle.
      await waitFor(() => {
        const sent = harness.app.of('data.changed').at(-1)?.message.payload?.document as unknown as DocShape;
        return sent.spaces.some((space) => space.id === research.id && space.name === 'Library') && sent.spaces.some((space) => space.name === 'Work, renamed in the app');
      }, 'the extension to say what it holds');
      await ask(panel, 'space.update', { id: work.id, patch: { name: 'Work' } });
      await settled((value) => value.spaces.map((space) => space.name).sort());
    });

    it('settings merge key by key by their own stamps: a switch flipped here outlives an older copy from the app, a later change in the app wins', async () => {
      await ask(panel, 'settings.setModule', { id: 'media', on: false });
      await settled((value) => [value.settings.modules?.media, value.settings.settingsUpdatedAt?.['modules.media']]);
      const doc = structuredClone(appDocument());
      const stamp = doc.settings.settingsUpdatedAt?.['modules.media'];
      expect(stamp).toMatch(/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/);
      expect(doc.settings.modules?.media).toBe(false);

      // The app's copy: the media switch as it was long ago, and a shortcut set just now.
      const set = later();
      doc.settings.modules = { ...doc.settings.modules, media: true };
      doc.settings.shortcuts = { ...doc.settings.shortcuts, 'tab.pin': 'Alt+P' };
      doc.settings.settingsUpdatedAt = { ...doc.settings.settingsUpdatedAt, 'modules.media': '2020-01-01T00:00:00Z', 'shortcuts.tab.pin': set };
      harness.app.send('data.replace', { document: doc });
      await waitFor(async () => ((await storedDocument(harness)) as unknown as DocShape).settings.shortcuts?.['tab.pin'] === 'Alt+P', 'the app’s shortcut to arrive');
      const mine = ((await storedDocument(harness)) as unknown as DocShape).settings;
      expect(mine.modules?.media).toBe(false);
      expect(mine.settingsUpdatedAt).toMatchObject({ 'modules.media': stamp, 'shortcuts.tab.pin': set });
      // The extension says what it holds, and the two settle on it.
      expect(await settled((value) => [value.settings.modules?.media, value.settings.shortcuts?.['tab.pin'], value.settings.settingsUpdatedAt])).toEqual([false, 'Alt+P', mine.settingsUpdatedAt]);

      await ask(panel, 'settings.setModule', { id: 'media', on: true });
      await settled((value) => value.settings.modules?.media);
    });

    it('a deletion made in the app arrives as a tombstone, and its open tabs are archived first', async () => {
      await settled((value) => value.spaces.map((space) => [space.id, space.name, space.updatedAt]));
      const library = appDocument().spaces.find((space) => space.name === 'Library') as DocShape['spaces'][number];
      // A tab is open in that Space.
      const opened = await command('tabs.open', { url: harness.site('/in-the-library'), windowId, active: false, spaceId: library.id, itemId: null, newWindow: false });
      await waitFor(() => appTab(opened.data?.tabId as number)?.title === 'In the library', 'the tab to load');
      const next = structuredClone(appDocument());
      next.spaces = next.spaces.filter((space) => space.id !== library.id);
      next.tombstones = [...next.tombstones, { id: library.id, deletedAt: later() }];
      harness.app.send('data.replace', { document: next });
      await waitFor(async () => !(await storedDocument(harness)).spaces.some((space) => space.id === library.id), 'the Space to go');
      await waitFor(async () => (await browserTab(opened.data?.tabId as number)) === null, 'its tab to close');
      await waitFor(
        () =>
          harness.app
            .of('archive.added')
            .flatMap((entry) => entry.message.payload?.entries as { url: string; reason: string }[])
            .some((entry) => entry.url === harness.site('/in-the-library') && entry.reason === 'spaceDeleted'),
        'the archive entry for the tab',
      );
    });

    it('a document over 900 kB travels as data.chunk slices in both directions', async () => {
      const chunksBefore = harness.app.of('data.chunk').length;
      // A Boost with a megabyte of CSS, some of it outside ASCII, makes the document too big for one message.
      const css = `/* ${'é☃𝄞 padding '.repeat(60_000)} */ h1 { color: rgb(9, 8, 7) }`;
      expect(css.length).toBeGreaterThan(700_000);
      const boost = (await ask(panel, 'boosts.save', { site: 'big.example.com', patch: { css } })) as { id: string };
      await waitFor(() => appDocument()?.boosts.some((entry) => entry.id === boost.id), 'the big document to reach the app');
      const chunks = harness.app.of('data.chunk').slice(chunksBefore);
      expect(chunks.length).toBeGreaterThanOrEqual(2);
      for (const chunk of chunks) expect(Buffer.byteLength(JSON.stringify(chunk.message))).toBeLessThanOrEqual(900_000);
      // Put together again, it is the same text to the last character.
      expect(appDocument().boosts.find((entry) => entry.id === boost.id)?.css).toBe(css);

      // And back: the app renames a Space in a document just as big, which it has to send in slices too.
      const doc = structuredClone(appDocument());
      const space = doc.spaces.find((entry) => entry.name === 'Work') as DocShape['spaces'][number];
      space.name = 'Workshop';
      space.updatedAt = later();
      expect(Buffer.byteLength(JSON.stringify(doc))).toBeGreaterThan(900_000);
      harness.app.send('data.replace', { document: doc });
      await waitFor(async () => (await storedDocument(harness)).spaces.some((entry) => entry.name === 'Workshop'), 'the big document to come back');
      expect(((await storedDocument(harness)) as unknown as DocShape).boosts.find((entry) => entry.id === boost.id)?.css).toBe(css);
      await ask(panel, 'boosts.delete', { id: boost.id });
      await settled((value) => value.boosts.length);
    });
  });

  // ───────────────────────────── falling apart gracefully ─────────────────────────────

  describe('without the app', () => {
    it('the app is quit and the side panel still works (acceptance scenario)', async () => {
      const sentBefore = harness.app.received().length;
      harness.app.quit({ stayDown: true });
      await waitForStatus('disconnected');
      await openSettings();
      expect(await statusText()).toContain('Lifeboat carries on by itself with all your data');
      await harness.shot(panel, 'pairing-app-quit');
      await panel.click('[aria-label="Back to the sidebar"]');

      // Everything the side panel does, it still does: a Space, a pinned item, opening it, switching, archive, undo.
      await panel.click('[aria-label="New Space"]');
      await panel.waitForSelector('[role="dialog"] input[type="text"]');
      await panel.type('[role="dialog"] input[type="text"]', 'Alone');
      await panel.evaluate(() => ([...document.querySelectorAll('[role="dialog"] button')].find((button) => button.textContent?.trim() === 'Create Space') as HTMLElement).click());
      await waitFor(async () => (await storedDocument(harness)).spaces.some((space) => space.name === 'Alone'), 'the new Space');
      const alone = (await storedDocument(harness)).spaces.find((space) => space.name === 'Alone') as { id: string };
      const item = (await ask(panel, 'item.create', { kind: 'pin', spaceId: alone.id, title: 'Works alone', url: harness.site('/works-alone') })) as { id: string };
      await panel.waitForSelector('[role="treeitem"][aria-label^="Works alone"]');
      await panel.click('[role="treeitem"][aria-label^="Works alone"]');
      const page = await harness.pageAt(harness.site('/works-alone'));
      expect(await page.title()).toBe('Works alone');
      const tabId = await inWorker(async (url) => (await chrome.tabs.query({ url }))[0]?.id as number, harness.site('/works-alone'));
      await ask(panel, 'tab.close', { tabId });
      await waitFor(async () => (await browserTab(tabId)) === null, 'the tab to close');
      const undo = (await ask(panel, 'item.delete', { id: item.id })) as { id: string };
      expect((await storedDocument(harness)).items.some((entry) => entry.id === item.id)).toBe(false);
      expect(await ask(panel, 'undo.run', { id: undo.id })).toBe(true);
      expect((await storedDocument(harness)).items.some((entry) => entry.id === item.id)).toBe(true);
      // All of the data is still here, and nothing was sent anywhere.
      expect((await storedDocument(harness)).spaces.map((space) => space.name)).toEqual(expect.arrayContaining(['Workshop', 'Alone']));
      expect(harness.app.received().length).toBe(sentBefore);
    });

    it('it looks for the app again through an alarm, says the app is not running, and pairs again by itself when the app is opened', async () => {
      const alarm = await inWorker(() => chrome.alarms.get('lifeboat.pairing'));
      expect(alarm?.periodInMinutes).toBe(0.5);
      const startsBefore = harness.app.starts();
      // Within the alarm's half minute the browser starts the host again; the app behind it is still closed.
      await waitFor(() => harness.app.starts() > startsBefore, 'the alarm to try again', 50_000);
      await waitForStatus('waitingForApp');
      await openSettings();
      expect(await statusText()).toContain('The Lifeboat app is not running.');

      const hellos = harness.app.of('hello').length;
      harness.app.reopen();
      // The next alarm greets again; the app knows the token, so nobody is asked anything.
      await waitForStatus('paired', 50_000);
      const again = harness.app.of('hello').at(-1)?.message.payload;
      expect(harness.app.of('hello').length).toBeGreaterThan(hellos);
      expect(again?.token).toBe(harness.app.token());
      // What was done alone reaches the app now.
      const names = await settled((doc) => doc.spaces.map((space) => space.name).sort());
      expect(names).toContain('Alone');
      expect(appDocument().items.some((item) => item.title === 'Works alone')).toBe(true);
      await waitFor(() => snapshots().at(-1) !== undefined && (snapshots().at(-1) as Received).at > Date.now() - 20_000, 'a fresh snapshot');
    }, 150_000);

    it('an app on a newer protocol is told "version", and both carry on alone', async () => {
      const opened = await command('tabs.open', { url: harness.site('/before-the-future'), windowId, active: false, spaceId: null, itemId: null, newWindow: false });
      const tabId = opened.data?.tabId as number;
      harness.app.sendRaw({ v: 2, type: 'command', id: 'from-the-future', payload: { name: 'tabs.close', args: { tabIds: [tabId] } } });
      await waitFor(() => harness.app.of('result').some((entry) => entry.message.replyTo === 'from-the-future'), 'the answer');
      expect(harness.app.of('result').find((entry) => entry.message.replyTo === 'from-the-future')?.message.payload).toEqual({ ok: false, error: 'version' });
      // The command was not carried out.
      expect(await browserTab(tabId)).not.toBeNull();
      await waitForStatus('versionMismatch');
      await openSettings();
      expect(await statusText()).toContain('The Lifeboat app is newer than this extension');
      // Unpaired from here on: a command in the version it does know is refused, and nothing more is reported.
      expect(await command('tabs.close', { tabIds: [tabId] })).toEqual({ ok: false, error: 'denied' });
      const quiet = snapshots().length;
      await inWorker((id) => chrome.tabs.remove(id), tabId);
      await new Promise((resolve) => setTimeout(resolve, 400));
      expect(snapshots().length).toBe(quiet);
      // The side panel is as it was.
      expect((await storedDocument(harness)).spaces.length).toBeGreaterThan(0);
    });

    it('a "no" in the app stops the extension asking until the user turns pairing on again; turning it off forgets the token', async () => {
      await openSettings();
      await panel.click(SWITCH);
      await waitForStatus('off');
      expect(await storedToken()).toBeNull();
      expect(await inWorker(async () => Boolean(await chrome.alarms.get('lifeboat.pairing')))).toBe(false);

      harness.app.decline(true);
      const hellos = harness.app.of('hello').length;
      await panel.click(SWITCH);
      await waitForStatus('declined');
      expect(harness.app.of('hello').at(-1)?.message.payload?.token).toBeNull();
      expect(harness.app.of('hello').length).toBe(hellos + 1);
      expect(await statusText()).toContain('Pairing was declined in the Lifeboat app.');
      expect(await panel.$eval(SWITCH, (el) => el.getAttribute('aria-checked'))).toBe('false');
      // It does not keep asking.
      expect(await inWorker(async () => Boolean(await chrome.alarms.get('lifeboat.pairing')))).toBe(false);

      harness.app.decline(false);
      await panel.click(SWITCH);
      await waitForStatus('paired');
      expect(await statusText()).toBe('Paired with Lifeboat for Mac 1.0.0.');
    });

    it('with pairing switched off in Features the link is dropped, and everything else is untouched', async () => {
      const startsBefore = harness.app.starts();
      await ask(panel, 'settings.setModule', { id: 'pairing', on: false });
      const received = (): number => harness.app.received().length;
      await new Promise((resolve) => setTimeout(resolve, 600));
      const quiet = received();
      await inWorker((url) => chrome.tabs.create({ url, active: false }), harness.site('/not-reported'));
      await new Promise((resolve) => setTimeout(resolve, 600));
      // The app hears nothing of the new tab.
      expect(received()).toBe(quiet);
      expect((await storedDocument(harness)).spaces.length).toBeGreaterThan(0);
      await ask(panel, 'settings.setModule', { id: 'pairing', on: true });
      await waitFor(() => tabsOf(latest()).some((tab) => tab.url === harness.site('/not-reported')), 'the link to come back with the feature', 50_000);
      expect(harness.app.starts()).toBeGreaterThan(startsBefore);
    });

    // Last, because the automation library cannot reach the worker again once it has been restarted.
    it('a service worker the browser stopped connects again by itself when it next wakes, with the stored token', async (context) => {
      const startsBefore = harness.app.starts();
      const hellos = harness.app.of('hello').length;
      const token = harness.app.token();
      try {
        await harness.stopWorker();
      } catch (error) {
        if (!(error instanceof WorkerNotStopped)) throw error;
        console.warn(`[e2e] skipped: ${error.message}`);
        context.skip(error.message);
      }
      // Its memory is gone, and the line to the app with it. Any event wakes it; a new tab is as good as another.
      const page = await harness.browser.newPage();
      await page.goto(harness.site('/wakes-the-worker'));
      await harness.releaseWorker();
      await waitFor(() => harness.app.of('hello').length > hellos, 'the woken worker to greet the app');
      expect(harness.app.starts()).toBe(startsBefore + 1);
      expect(harness.app.of('hello').at(-1)?.message.payload?.token).toBe(token);
      await waitFor(() => tabsOf(latest()).some((tab) => tab.url === harness.site('/wakes-the-worker')), 'the app to see the tab');
      // The side panel, which was open all along, shows the pairing as it is.
      await openSettings();
      await panel.waitForSelector(`${STATUS}[data-status="paired"]`);
      expect(await panel.$eval(STATUS, (el) => el.textContent)).toBe('Paired with Lifeboat for Mac 1.0.0.');
    });
  });
});
