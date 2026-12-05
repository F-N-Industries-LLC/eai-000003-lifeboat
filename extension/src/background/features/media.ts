/**
 * Media controls (E5). A tab gets a player row as soon as the browser says it
 * is making sound, which needs no access to any page. Mute and "go to the
 * tab" work on the row at once. Play, pause, next, previous and
 * picture-in-picture need Lifeboat's page scripts in that tab, so they ask
 * for access to that one site the first time they are used there
 * (constitution 7); from then on the scripts load with the site's pages.
 *
 * The rows live in storage under `lifeboat.media`; the sidebar reads them
 * from there, and the pairing module sends them to the app.
 */
import { emit } from '../../bus/bus';
import { LifeboatError } from '../../core/errors';
import type { MediaAction, MediaPlayer, MediaState, PageMediaState } from '../../core/media';
import { cleanPageState, emptyMedia, mainPlayer, MEDIA_ACTIONS, needsPageAccess, STOPPED_ROW_MS, togglePictureInPictureInPage } from '../../core/media';
import { isModuleOn } from '../../core/model';
import { siteOf } from '../../core/url';
import { canScript, siteOrigins } from '../../platform/permissions';
import { KEYS } from '../../storage/keys';
import { loadDocument, readKey, updateKey } from '../../storage/store';
import { focusTab, getTab, tabUrl } from '../browser';
import type { FeatureModule } from '../feature';
import { guard, quietly } from '../guard';
import { askTab, coveredBy, grantedOrigins, syncPageScript } from '../page-scripts';
import { loadLive } from '../state';

declare module '../../bus/protocol' {
  interface Requests {
    /** From a tab's page script: what its players are doing. */
    'media.report': { req: { state: PageMediaState }; res: void };
    'media.control': { req: { tabId: number; action: MediaAction }; res: void };
    /** The sidebar was given access to a tab's site: load the page scripts there now and from now on. */
    'media.attach': { req: { tabId: number }; res: void };
    'media.jump': { req: { tabId: number }; res: void };
  }
}

const RELAY_SCRIPT = { id: 'lifeboat.media', js: ['content/media.js'], runAt: 'document_start' as const };
const MAIN_SCRIPT = { id: 'lifeboat.media.main', js: ['content/media-main.js'], runAt: 'document_start' as const, world: 'MAIN' as const };

export function loadMedia(): Promise<MediaState> {
  return readKey<MediaState>(KEYS.media, emptyMedia).then((state) => ({ ...emptyMedia(), ...state }));
}

function updateMedia<T>(change: (state: MediaState) => T): Promise<T> {
  return updateKey<MediaState, T>(KEYS.media, emptyMedia, (state) => {
    state.players ??= {};
    state.sites ??= [];
    return change(state);
  });
}

function newPlayer(tab: chrome.tabs.Tab, now: number): MediaPlayer {
  return {
    tabId: tab.id as number,
    windowId: tab.windowId,
    title: tab.title ?? '',
    url: tabUrl(tab),
    audible: tab.audible === true,
    muted: tab.mutedInfo?.muted === true,
    playing: tab.audible === true,
    page: false,
    mediaTitle: null,
    artist: null,
    hasNext: false,
    hasPrevious: false,
    canPictureInPicture: false,
    inPictureInPicture: false,
    since: now,
    stoppedAt: tab.audible === true ? null : now,
  };
}

/** Only tabs in the user's own windows get a row: never a Peek preview's tab twice, never a private window. */
async function listable(tab: chrome.tabs.Tab): Promise<boolean> {
  if (tab.id === undefined || tab.incognito) return false;
  const live = await loadLive();
  const kind = live.windows[tab.windowId]?.kind;
  return kind === undefined || kind === 'normal' || kind === 'mini' || kind === 'peek';
}

// ───────────────────────────── the page scripts ─────────────────────────────

/** Registers the page scripts for the sites where the user has used the page controls. */
export async function syncMediaScripts(): Promise<void> {
  const [doc, media, origins] = await Promise.all([loadDocument(), loadMedia(), grantedOrigins()]);
  const on = isModuleOn(doc.settings, 'media');
  const matches = on ? media.sites.flatMap(siteOrigins).filter((pattern) => coveredBy(origins, pattern.replace('*://', 'https://').replace('/*', '/'))) : [];
  await syncPageScript({ ...RELAY_SCRIPT, matches });
  await syncPageScript({ ...MAIN_SCRIPT, matches });
}

/** Loads the page scripts into a tab now. Returns false when Lifeboat has no access to its site. */
async function attach(tabId: number): Promise<boolean> {
  const tab = await getTab(tabId);
  if (!tab || !(await canScript(tabUrl(tab)))) return false;
  try {
    await chrome.scripting.executeScript({ target: { tabId }, files: MAIN_SCRIPT.js, world: 'MAIN' });
    await chrome.scripting.executeScript({ target: { tabId }, files: RELAY_SCRIPT.js });
  } catch {
    return false; // A page the browser protects.
  }
  const site = siteOf(tabUrl(tab));
  if (site) {
    const added = await updateMedia((state) => {
      if (state.sites.includes(site)) return false;
      state.sites.push(site);
      return true;
    });
    if (added) await syncMediaScripts();
  }
  return true;
}

// ───────────────────────────── what the browser tells us ─────────────────────────────

async function tabChanged(tabId: number, change: chrome.tabs.OnUpdatedInfo, tab: chrome.tabs.Tab): Promise<void> {
  const relevant = change.audible !== undefined || change.mutedInfo !== undefined || change.title !== undefined || change.url !== undefined;
  if (!relevant) return;
  const now = Date.now();
  const canList = change.audible === true ? await listable(tab) : false;
  const started = await updateMedia((state) => {
    const existing = state.players[tabId];
    if (!existing) {
      if (!canList) return false;
      state.players[tabId] = newPlayer(tab, now);
      return true;
    }
    existing.windowId = tab.windowId;
    if (change.title !== undefined) existing.title = change.title;
    if (change.mutedInfo !== undefined) existing.muted = change.mutedInfo.muted === true;
    if (change.audible !== undefined) {
      existing.audible = change.audible;
      // Without a page script the browser's word is all there is: sound means playing.
      if (!existing.page) existing.playing = change.audible;
      if (change.audible) existing.stoppedAt = null;
      else if (!existing.playing) existing.stoppedAt ??= now;
    }
    if (change.url !== undefined && siteOf(change.url) !== siteOf(existing.url)) {
      // The tab went somewhere else: whatever was playing is gone with the page that played it. The browser
      // goes on calling the tab audible for a moment after it leaves, so that is no sign the new page plays;
      // if it does, it gets a row of its own when it reports or when the tab becomes audible again.
      delete state.players[tabId];
    } else if (change.url !== undefined) {
      existing.url = change.url;
    }
    return change.audible === true;
  });
  // Where Lifeboat already has the site's access, the full controls appear by themselves.
  if (started) await attach(tabId);
}

async function report(tabId: number, tab: chrome.tabs.Tab | undefined, raw: PageMediaState): Promise<void> {
  const page = cleanPageState(raw);
  const now = Date.now();
  const canList = tab ? await listable(tab) : false;
  await updateMedia((state) => {
    let player = state.players[tabId];
    if (!player) {
      // A page that only reports silence gets no row: a row is for something that plays.
      if (!tab || !canList || !page.playing) return;
      player = state.players[tabId] = newPlayer(tab, now);
    }
    player.page = true;
    player.playing = page.playing;
    player.mediaTitle = page.title;
    player.artist = page.artist;
    player.hasNext = page.hasNext;
    player.hasPrevious = page.hasPrevious;
    player.canPictureInPicture = page.canPictureInPicture;
    player.inPictureInPicture = page.inPictureInPicture;
    player.stoppedAt = page.playing ? null : (player.stoppedAt ?? now);
    if (!page.hasMedia && !player.audible) delete state.players[tabId];
  });
}

/** Rebuilds the rows against the tabs that exist: after a restart ids are new, and closed tabs are gone. */
async function refresh(now = Date.now()): Promise<void> {
  const tabs = await chrome.tabs.query({}).catch(() => [] as chrome.tabs.Tab[]);
  const byId = new Map(tabs.filter((tab) => tab.id !== undefined).map((tab) => [tab.id as number, tab]));
  const fresh: chrome.tabs.Tab[] = [];
  for (const tab of tabs) if (tab.audible && (await listable(tab))) fresh.push(tab);
  await updateMedia((state) => {
    for (const [id, player] of Object.entries(state.players)) {
      const tab = byId.get(Number(id));
      if (!tab) delete state.players[id];
      else if (!tab.audible && !player.playing && player.stoppedAt !== null && now - player.stoppedAt > STOPPED_ROW_MS) delete state.players[id];
      else if (!player.page && !tab.audible && player.playing) Object.assign(player, { playing: false, audible: false, stoppedAt: player.stoppedAt ?? now });
    }
    for (const tab of fresh) state.players[tab.id as number] ??= newPlayer(tab, now);
  });
}

// ───────────────────────────── control ─────────────────────────────

/** Carries out one action on one player. Refuses with `needsAccess` when the page controls have no access yet. */
export async function controlMedia(tabId: number, action: MediaAction): Promise<void> {
  if (!MEDIA_ACTIONS.includes(action)) throw new LifeboatError('badArguments', 'That is not a media action.');
  const tab = await getTab(tabId);
  if (!tab) throw new LifeboatError('noTab', 'That tab is no longer open.');
  if (!needsPageAccess(action)) {
    await chrome.tabs.update(tabId, { muted: action === 'mute' });
    return;
  }
  if (action === 'pictureInPicture') {
    if (!(await canScript(tabUrl(tab)))) throw new LifeboatError('needsAccess', 'Lifeboat needs access to this site to control its player.');
    const [outcome] = await chrome.scripting.executeScript({ target: { tabId }, func: togglePictureInPictureInPage }).catch(() => []);
    if (outcome?.result === 'noVideo') throw new LifeboatError('noVideo', 'This tab has no video to put in picture-in-picture.');
    if (outcome?.result !== 'entered' && outcome?.result !== 'left') {
      throw new LifeboatError('pipRefused', 'The browser only starts picture-in-picture from a click. Use the button in the Lifeboat sidebar, or click the page once and try again.');
    }
    return;
  }
  // The scripts may be in the page already; if not, put them there.
  if ((await askTab<boolean>(tabId, 'media.command', { action })) === true) return;
  if (!(await attach(tabId))) throw new LifeboatError('needsAccess', 'Lifeboat needs access to this site to control its player.');
  if ((await askTab<boolean>(tabId, 'media.command', { action })) !== true) throw new LifeboatError('noPlayer', 'The page did not answer. Reload it and try again.');
}

async function commandOnMain(action: MediaAction | 'jump'): Promise<void> {
  const player = mainPlayer(await loadMedia());
  if (!player) {
    emit('panel.notice', { text: 'Nothing is playing in this browser.', tone: 'info' });
    return;
  }
  if (action === 'jump') {
    await focusTab(player.tabId);
    return;
  }
  const real: MediaAction = action === 'mute' ? (player.muted ? 'unmute' : 'mute') : action;
  try {
    await controlMedia(player.tabId, real);
  } catch (error) {
    if (error instanceof LifeboatError && error.code === 'needsAccess') {
      emit('panel.notice', { text: 'Allow Lifeboat to control this site’s player first: press play or pause on its row in the sidebar.', tone: 'info' });
      return;
    }
    throw error;
  }
}

export const mediaFeature: FeatureModule = {
  id: 'media',

  register() {
    chrome.tabs.onUpdated.addListener(guard('media', tabChanged));
    chrome.tabs.onRemoved.addListener((tabId) => {
      void quietly('media tab closed', () =>
        updateMedia((state) => {
          delete state.players[tabId];
        }),
      );
    });
    if (chrome.permissions?.onAdded) {
      chrome.permissions.onAdded.addListener(() => void quietly('media access', syncMediaScripts));
      chrome.permissions.onRemoved.addListener(() => void quietly('media access', syncMediaScripts));
    }
  },

  // The page's own script says what its own tab is playing. It cannot speak for another tab.
  contentHandlers: {
    'media.report': async ({ state }, sender) => {
      const doc = await loadDocument();
      if (sender.tab?.id === undefined || !isModuleOn(doc.settings, 'media')) return;
      await report(sender.tab.id, sender.tab, state);
    },
  },

  handlers: {
    'media.control': ({ tabId, action }) => controlMedia(tabId, action),
    'media.attach': async ({ tabId }) => {
      if (!(await attach(tabId))) throw new LifeboatError('needsAccess', 'Lifeboat needs access to this site to control its player.');
    },
    'media.jump': async ({ tabId }) => {
      await focusTab(tabId);
    },
  },

  commands: {
    'media.playPause': () => commandOnMain('toggle'),
    'media.mute': () => commandOnMain('mute'),
    'media.next': () => commandOnMain('next'),
    'media.previous': () => commandOnMain('previous'),
    'media.jump': () => commandOnMain('jump'),
    'media.pictureInPicture': () => commandOnMain('pictureInPicture'),
  },

  remote: {
    'media.control': async (args) => {
      if (typeof args.tabId !== 'number' || typeof args.action !== 'string') throw new LifeboatError('badArguments', '"tabId" and "action" are required.');
      // No access to the site, or the page saying no, reaches the app as `denied`; a tab that is gone as `notFound`.
      await controlMedia(args.tabId, args.action as MediaAction);
      return {};
    },
  },

  onStart: async () => {
    await refresh();
    await syncMediaScripts();
  },
  onTick: (now) => refresh(now),
  onSwitch: async (on) => {
    await syncMediaScripts();
    if (on) await refresh();
    else
      await updateMedia((state) => {
        state.players = {};
      });
  },
};
