/**
 * Media controls (E5) in the service worker: rows from what the browser says
 * about sound, with no access to any page, and richer control once a site's
 * access has been given.
 */
import { describe, expect, it } from 'vitest';
import type { MediaPlayer, MediaState, PageMediaState } from '../../src/core/media';
import { KEYS } from '../../src/storage/keys';
import { fromTab } from '../helpers/messages';
import { boot } from '../helpers/worker';

type Worker = Awaited<ReturnType<typeof boot>>;

async function setUp(options: Parameters<typeof boot>[0] = {}) {
  const worker = await boot({ windows: [['https://start.example.com/', 'https://music.example.com/album', 'https://video.example.org/watch']], ...options });
  const windowId = [...worker.fake.windows.keys()][0] as number;
  const [start, music, video] = worker.fake.tabsIn(windowId).map((tab) => tab.id) as [number, number, number];
  return { worker, windowId, start, music, video };
}

const media = async (worker: Worker): Promise<MediaState> => ((await worker.fake.local.get(KEYS.media))[KEYS.media] as MediaState | undefined) ?? { players: {}, sites: [] };
const players = async (worker: Worker): Promise<MediaPlayer[]> => Object.values((await media(worker)).players).sort((a, b) => a.since - b.since || a.tabId - b.tabId);
const page = (fields: Partial<PageMediaState> = {}): PageMediaState => ({ hasMedia: true, playing: true, title: null, artist: null, hasNext: false, hasPrevious: false, canPictureInPicture: false, inPictureInPicture: false, ...fields });
const allow = (worker: Worker, site: string): void => worker.fake.userGrants('scripting', `*://${site}/*`, `*://www.${site}/*`);

describe('with no access to any page', () => {
  it('a tab that starts playing gets a row with its title, and loses "playing" when it stops (requirement 1)', async () => {
    const { worker, music } = await setUp();
    expect(await players(worker)).toEqual([]);
    worker.fake.userNavigates(music, 'https://music.example.com/album', 'Kind of Blue');
    worker.fake.setAudible(music, true);
    await worker.settle();
    expect(await players(worker)).toMatchObject([{ tabId: music, title: 'Kind of Blue', audible: true, playing: true, muted: false, page: false, hasNext: false, hasPrevious: false }]);
    // No permission was asked for, and nothing was put in the page.
    expect([...worker.fake.granted]).toEqual([]);
    expect(worker.fake.injected).toEqual([]);

    worker.fake.setAudible(music, false);
    await worker.settle();
    // The row stays, paused, so it can be found again.
    expect(await players(worker)).toMatchObject([{ tabId: music, playing: false, audible: false }]);
  });

  it('several tabs each get their own row, in the order they started (requirement 5)', async () => {
    const { worker, music, video } = await setUp();
    worker.fake.setAudible(video, true);
    await worker.settle();
    await new Promise((resolve) => setTimeout(resolve, 3));
    worker.fake.setAudible(music, true);
    await worker.settle();
    expect((await players(worker)).map((p) => p.tabId)).toEqual([video, music]);
  });

  it('mute and unmute work at once, and "go to the tab" brings it forward (requirement 2)', async () => {
    const { worker, windowId, music } = await setUp();
    worker.fake.setAudible(music, true);
    await worker.settle();
    await worker.ask('media.control', { tabId: music, action: 'mute' });
    expect(worker.fake.tabs.get(music)?.muted).toBe(true);
    expect((await players(worker))[0]?.muted).toBe(true);
    await worker.ask('media.control', { tabId: music, action: 'unmute' });
    expect((await players(worker))[0]?.muted).toBe(false);
    expect(worker.fake.activeTab(windowId)?.id).not.toBe(music);
    await worker.ask('media.jump', { tabId: music });
    expect(worker.fake.activeTab(windowId)?.id).toBe(music);
    expect([...worker.fake.granted]).toEqual([]);
  });

  it('play and pause say they need access to that site, and nothing is injected', async () => {
    const { worker, music } = await setUp();
    worker.fake.setAudible(music, true);
    await worker.settle();
    await expect(worker.ask('media.control', { tabId: music, action: 'pause' })).rejects.toThrow('Lifeboat needs access to this site to control its player.');
    await expect(worker.ask('media.control', { tabId: music, action: 'pictureInPicture' })).rejects.toThrow(/needs access/);
    expect(worker.fake.injected).toEqual([]);
  });

  it('the row goes when the tab closes or leaves the site, and private windows never get one', async () => {
    const { worker, music, video } = await setUp();
    worker.fake.setAudible(music, true);
    worker.fake.setAudible(video, true);
    await worker.settle();
    worker.fake.userClosesTab(music);
    await worker.settle();
    expect((await players(worker)).map((p) => p.tabId)).toEqual([video]);
    worker.fake.setAudible(video, false);
    worker.fake.userNavigates(video, 'https://elsewhere.example.net/', 'Elsewhere');
    await worker.settle();
    expect(await players(worker)).toEqual([]);

    // Still called audible for a moment after leaving the site: the row goes all the same.
    worker.fake.setAudible(video, true);
    await worker.settle();
    expect((await players(worker)).map((p) => p.tabId)).toEqual([video]);
    worker.fake.userNavigates(video, 'https://quiet.example.org/', 'Quiet page');
    await worker.settle();
    expect(await players(worker)).toEqual([]);

    const secret = worker.fake.seedWindow(['https://private.example.com/'], { incognito: true });
    worker.fake.setAudible(worker.fake.tabsIn(secret.id)[0]!.id, true);
    await worker.settle();
    expect(await players(worker)).toEqual([]);
  });
});

describe('once the site’s access is given', () => {
  it('the first use loads the page scripts into that tab, registers them for that site only, and passes the action on', async () => {
    const { worker, music } = await setUp();
    worker.fake.setAudible(music, true);
    await worker.settle();
    allow(worker, 'music.example.com');
    await worker.settle();
    // The page scripts answer once they are in the page.
    const heard: unknown[] = [];
    const original = worker.fake.chrome.scripting.executeScript.bind(worker.fake.chrome.scripting);
    worker.fake.chrome.scripting.executeScript = (async (injection: never) => {
      const result = await original(injection);
      worker.fake.tabScripts.set(music, (message) => {
        heard.push(message);
        return true;
      });
      return result;
    }) as typeof worker.fake.chrome.scripting.executeScript;

    // Other modules put their own scripts in when access arrives; only the player's are counted here.
    const mediaInjections = () => worker.fake.injected.map((i) => i.files ?? []).filter((files) => files.some((file) => file.includes('media')));
    await worker.ask('media.control', { tabId: music, action: 'pause' });
    expect(mediaInjections()).toEqual([['content/media-main.js'], ['content/media.js']]);
    expect(heard).toEqual([{ lifeboat: 1, kind: 'event', type: 'media.command', payload: { action: 'pause' } }]);
    expect((await media(worker)).sites).toEqual(['music.example.com']);
    expect(worker.fake.registered.get('lifeboat.media')).toMatchObject({ js: ['content/media.js'], matches: ['*://music.example.com/*', '*://www.music.example.com/*'], runAt: 'document_start' });
    expect(worker.fake.registered.get('lifeboat.media.main')).toMatchObject({ js: ['content/media-main.js'], world: 'MAIN', runAt: 'document_start' });

    // The second time the scripts are already there: nothing more is injected.
    await worker.ask('media.control', { tabId: music, action: 'play' });
    expect(mediaInjections()).toHaveLength(2);
    expect(heard).toHaveLength(2);
  });

  it('what the page reports fills in the row: what is playing, and next and previous only when the page offers them (requirement 3)', async () => {
    const { worker, music } = await setUp();
    worker.fake.setAudible(music, true);
    await worker.settle();
    await fromTab(worker.fake, music, 'media.report', { state: page({ title: 'So What', artist: 'Miles Davis' }) });
    expect((await players(worker))[0]).toMatchObject({ page: true, playing: true, mediaTitle: 'So What', artist: 'Miles Davis', hasNext: false, hasPrevious: false });
    await fromTab(worker.fake, music, 'media.report', { state: page({ title: 'So What', hasNext: true, hasPrevious: true }) });
    expect((await players(worker))[0]).toMatchObject({ hasNext: true, hasPrevious: true });
    // Paused in the page: the row says so even before the browser notices the silence.
    await fromTab(worker.fake, music, 'media.report', { state: page({ playing: false }) });
    expect((await players(worker))[0]).toMatchObject({ playing: false, audible: true });
  });

  it('a playing video offers picture-in-picture, and the row follows it in and out (requirement 4)', async () => {
    const { worker, video } = await setUp();
    worker.fake.setAudible(video, true);
    await worker.settle();
    await fromTab(worker.fake, video, 'media.report', { state: page({ canPictureInPicture: true }) });
    expect((await players(worker))[0]).toMatchObject({ canPictureInPicture: true, inPictureInPicture: false });
    await fromTab(worker.fake, video, 'media.report', { state: page({ canPictureInPicture: true, inPictureInPicture: true }) });
    expect((await players(worker))[0]?.inPictureInPicture).toBe(true);

    allow(worker, 'video.example.org');
    worker.fake.injectionResult = 'entered';
    await worker.ask('media.control', { tabId: video, action: 'pictureInPicture' });
    expect(worker.fake.injected.at(-1)).toMatchObject({ tabId: video });
    expect(typeof worker.fake.injected.at(-1)?.func).toBe('function');
    worker.fake.injectionResult = 'refused';
    await expect(worker.ask('media.control', { tabId: video, action: 'pictureInPicture' })).rejects.toThrow(/only starts picture-in-picture from a click/);
    worker.fake.injectionResult = 'noVideo';
    await expect(worker.ask('media.control', { tabId: video, action: 'pictureInPicture' })).rejects.toThrow('This tab has no video to put in picture-in-picture.');
  });

  it('a silent page that reports gets no row, and what a page says is cleaned before it is stored', async () => {
    const { worker, start, music } = await setUp();
    await fromTab(worker.fake, start, 'media.report', { state: page({ playing: false }) });
    expect(await players(worker)).toEqual([]);
    await fromTab(worker.fake, music, 'media.report', { state: { ...page(), title: 'x'.repeat(5000), extra: '<img onerror=1>' } as unknown as PageMediaState });
    const [row] = await players(worker);
    expect(row?.mediaTitle).toHaveLength(300);
    expect(JSON.stringify(row)).not.toContain('onerror');
  });
});

describe('commands, restarts and switching off', () => {
  it('the commands act on what is playing, and say so when nothing is', async () => {
    const { worker, windowId, music } = await setUp();
    await worker.ask('command.run', { id: 'media.jump' });
    worker.fake.setAudible(music, true);
    await worker.settle();
    await worker.ask('command.run', { id: 'media.mute' });
    expect(worker.fake.tabs.get(music)?.muted).toBe(true);
    await worker.ask('command.run', { id: 'media.mute' });
    expect(worker.fake.tabs.get(music)?.muted).toBe(false);
    await worker.ask('command.run', { id: 'media.jump' });
    expect(worker.fake.activeTab(windowId)?.id).toBe(music);
    // No access yet: the command explains instead of failing.
    await worker.ask('command.run', { id: 'media.playPause' });
    expect(worker.fake.injected).toEqual([]);
  });

  it('rows are rebuilt after the browser restarts, when every tab has a new id', async () => {
    const { worker, music } = await setUp();
    worker.fake.setAudible(music, true);
    await worker.settle();
    await worker.restartBrowser();
    const rows = await players(worker);
    // The old id means nothing now; whatever is audible after the restart has a row, and nothing else does.
    const audible = [...worker.fake.tabs.values()].filter((tab) => tab.audible).map((tab) => tab.id);
    expect(rows.map((p) => p.tabId).sort()).toEqual(audible.sort());
    expect(rows.every((p) => worker.fake.tabs.has(p.tabId))).toBe(true);
  });

  it('a row that stays stopped is dropped after half an hour', async () => {
    let now = Date.UTC(2026, 11, 4, 9, 0, 0);
    const { worker, music } = await setUp({ now: () => now });
    const realNow = Date.now;
    Date.now = () => now;
    try {
      worker.fake.setAudible(music, true);
      await worker.settle();
      worker.fake.setAudible(music, false);
      await worker.settle();
      now += 29 * 60_000;
      await worker.tick();
      expect(await players(worker)).toHaveLength(1);
      now += 2 * 60_000;
      await worker.tick();
      expect(await players(worker)).toEqual([]);
    } finally {
      Date.now = realNow;
    }
  });

  it('switched off, there are no rows, no page scripts and no commands; the rest is untouched', async () => {
    const { worker, music } = await setUp();
    allow(worker, 'music.example.com');
    worker.fake.setAudible(music, true);
    await worker.settle();
    expect(worker.fake.registered.has('lifeboat.media')).toBe(true);
    await worker.ask('settings.setModule', { id: 'media', on: false });
    expect(await players(worker)).toEqual([]);
    expect(worker.fake.registered.has('lifeboat.media')).toBe(false);
    expect(worker.fake.registered.has('lifeboat.media.main')).toBe(false);
    worker.fake.setAudible(music, false);
    worker.fake.setAudible(music, true);
    await worker.settle();
    expect(await players(worker)).toEqual([]);
    await expect(worker.ask('command.run', { id: 'media.playPause' })).rejects.toThrow(/switched off/);
    expect((await worker.live()).tabs[music]).toBeDefined();
  });

  it('the app’s media command is carried out, and refused where the page controls have no access to the site', async () => {
    const { worker, music } = await setUp();
    worker.fake.setAudible(music, true);
    await worker.settle();
    const { runRemoteCommand } = await import('../../src/background/runtime');
    expect(await runRemoteCommand('media.control', { tabId: music, action: 'mute' })).toEqual({});
    expect(worker.fake.tabs.get(music)?.muted).toBe(true);
    await expect(runRemoteCommand('media.control', { tabId: music, action: 'next' })).rejects.toMatchObject({ code: 'needsAccess' });
    await expect(runRemoteCommand('media.control', { tabId: music, action: 'explode' })).rejects.toThrow('That is not a media action.');
  });
});
