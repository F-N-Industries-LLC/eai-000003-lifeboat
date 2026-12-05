/**
 * Media controls (E5): the shapes shared by the service worker, the page
 * scripts and the sidebar, and the small pure rules about them.
 */

/** What a page script reports about the page's players. Everything in it came from a web page: treat as text, never as markup. */
export interface PageMediaState {
  /** The page has at least one audio or video element that has played. */
  hasMedia: boolean;
  playing: boolean;
  /** From the page's Media Session metadata, when it sets any. */
  title: string | null;
  artist: string | null;
  /** The page registered a handler for "next track" / "previous track". */
  hasNext: boolean;
  hasPrevious: boolean;
  /** A video is showing that the browser would put in picture-in-picture. */
  canPictureInPicture: boolean;
  inPictureInPicture: boolean;
}

export type MediaAction = 'play' | 'pause' | 'toggle' | 'mute' | 'unmute' | 'next' | 'previous' | 'pictureInPicture';

export const MEDIA_ACTIONS: readonly MediaAction[] = ['play', 'pause', 'toggle', 'mute', 'unmute', 'next', 'previous', 'pictureInPicture'];

/** Actions the browser carries out on a tab by itself, with no access to the page. */
export function needsPageAccess(action: MediaAction): boolean {
  return action !== 'mute' && action !== 'unmute';
}

/** One row of the player list. */
export interface MediaPlayer {
  tabId: number;
  windowId: number;
  /** The tab's title. */
  title: string;
  url: string;
  /** The browser says the tab is making sound. Known with no access to the page. */
  audible: boolean;
  muted: boolean;
  playing: boolean;
  /** A page script is reporting from this tab, so play, pause, next, previous and picture-in-picture work. */
  page: boolean;
  mediaTitle: string | null;
  artist: string | null;
  hasNext: boolean;
  hasPrevious: boolean;
  canPictureInPicture: boolean;
  inPictureInPicture: boolean;
  /** When the row appeared; rows keep this order. */
  since: number;
  /** When it last stopped playing, or null while it plays. A row that stays stopped is dropped after a while. */
  stoppedAt: number | null;
}

export interface MediaState {
  players: Record<string, MediaPlayer>;
  /** Sites where the user has used the page controls: their page scripts load with the page from then on. */
  sites: string[];
}

export const emptyMedia = (): MediaState => ({ players: {}, sites: [] });

/** A stopped player's row stays this long, so it can be started again from the sidebar. */
export const STOPPED_ROW_MS = 30 * 60_000;

export function playersInOrder(state: MediaState): MediaPlayer[] {
  return Object.values(state.players).sort((a, b) => a.since - b.since || a.tabId - b.tabId);
}

/** The player a command with no tab named acts on: the one playing most recently started, else the newest row. */
export function mainPlayer(state: MediaState): MediaPlayer | undefined {
  const players = playersInOrder(state);
  return [...players].reverse().find((player) => player.playing) ?? players[players.length - 1];
}

function text(value: unknown): string | null {
  return typeof value === 'string' && value.trim() ? value.trim().slice(0, 300) : null;
}

/** Makes what a page reported safe to store: known fields only, of the right types, of bounded length. */
export function cleanPageState(raw: unknown): PageMediaState {
  const source = (typeof raw === 'object' && raw !== null ? raw : {}) as Record<string, unknown>;
  return {
    hasMedia: source.hasMedia === true,
    playing: source.playing === true,
    title: text(source.title),
    artist: text(source.artist),
    hasNext: source.hasNext === true,
    hasPrevious: source.hasPrevious === true,
    canPictureInPicture: source.canPictureInPicture === true,
    inPictureInPicture: source.inPictureInPicture === true,
  };
}

/**
 * Puts the page's playing video in picture-in-picture, or takes it out. Runs
 * inside the page, injected by itself, so it must not use anything outside
 * its own body. Returns what happened.
 */
export function togglePictureInPictureInPage(): Promise<'entered' | 'left' | 'noVideo' | 'refused'> {
  const pip = document as Document & { pictureInPictureElement?: Element | null; exitPictureInPicture?: () => Promise<void> };
  if (pip.pictureInPictureElement && pip.exitPictureInPicture) {
    return pip.exitPictureInPicture().then(
      () => 'left' as const,
      () => 'refused' as const,
    );
  }
  const videos = [...document.querySelectorAll('video')].filter((video) => video.readyState > 0 && !(video as HTMLVideoElement & { disablePictureInPicture?: boolean }).disablePictureInPicture);
  const area = (video: HTMLVideoElement): number => video.clientWidth * video.clientHeight;
  const video = videos.filter((v) => !v.paused).sort((a, b) => area(b) - area(a))[0] ?? videos.sort((a, b) => area(b) - area(a))[0];
  const request = (video as (HTMLVideoElement & { requestPictureInPicture?: () => Promise<unknown> }) | undefined)?.requestPictureInPicture;
  if (!video || typeof request !== 'function') return Promise.resolve('noVideo');
  return request.call(video).then(
    () => 'entered' as const,
    () => 'refused' as const,
  );
}
