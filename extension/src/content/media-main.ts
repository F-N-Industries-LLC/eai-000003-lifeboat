/**
 * The half of the media controls that has to run in the page's own world
 * (E5 requirements 2 and 3). Only there can it learn that the page has
 * offered "next track" and "previous track" (Media Session action handlers
 * are functions the page hands to the browser, visible to nobody else), and
 * only there can it reach a player the page keeps out of the document.
 *
 * It changes two things in the page, as lightly as it can: it wraps
 * `navigator.mediaSession.setActionHandler` to remember the handlers the page
 * registers, and `HTMLMediaElement.prototype.play` to remember which elements
 * have played. Both call straight through to the browser's own function.
 *
 * It talks only to Lifeboat's isolated script, through two events on the
 * document: it announces state, and takes commands.
 */
type Handler = ((details: { action: string }) => void) | null;

const SLOT = '__lifeboatMediaMain';
const scope = globalThis as unknown as Record<string, boolean | undefined>;

function startMain(): void {
  const handlers = new Map<string, Handler>();
  const elements = new Set<HTMLMediaElement>();
  let latest: HTMLMediaElement | null = null;
  let timer: ReturnType<typeof setTimeout> | undefined;
  let last = '';

  const session = (navigator as Navigator & { mediaSession?: MediaSession }).mediaSession;

  function track(element: HTMLMediaElement): void {
    if (elements.has(element)) return;
    elements.add(element);
    for (const name of ['play', 'playing', 'pause', 'ended', 'emptied', 'volumechange', 'enterpictureinpicture', 'leavepictureinpicture', 'loadedmetadata']) {
      element.addEventListener(name, () => {
        if (name === 'play' || name === 'playing') latest = element;
        announceSoon();
      });
    }
  }

  function scan(): void {
    for (const element of document.querySelectorAll('video, audio')) track(element as HTMLMediaElement);
  }

  const isPlaying = (element: HTMLMediaElement): boolean => !element.paused && !element.ended && element.readyState > 1;
  const hasSound = (element: HTMLMediaElement): boolean => !element.muted && element.volume > 0;
  /** What "pause" stopped, so that "play" starts the same things again. */
  let stopped: HTMLMediaElement[] = [];

  /**
   * The elements the controls are about. A page often has a silent video
   * running beside what the user is listening to (a preview, a background
   * loop): where anything on the page has sound, only those count.
   */
  function pool(): HTMLMediaElement[] {
    scan();
    const all = [...elements];
    const loud = all.filter(hasSound);
    return loud.length > 0 ? loud : all;
  }

  /** The element a command acts on: the one playing, else the one that played last. */
  function current(): HTMLMediaElement | null {
    const candidates = pool();
    const playing = candidates.filter(isPlaying);
    if (latest && playing.includes(latest)) return latest;
    return playing[0] ?? (latest && candidates.includes(latest) ? latest : null) ?? candidates[0] ?? null;
  }

  function state(): Record<string, unknown> {
    const playing = pool().some(isPlaying);
    const metadata = session?.metadata ?? null;
    const pip = (document as Document & { pictureInPictureElement?: Element | null }).pictureInPictureElement ?? null;
    const video = [...elements].find((element) => element instanceof HTMLVideoElement && element.readyState > 0 && element.isConnected && !(element as HTMLVideoElement & { disablePictureInPicture?: boolean }).disablePictureInPicture);
    return {
      hasMedia: [...elements].some((element) => element.readyState > 0 || element.currentSrc !== ''),
      playing: session?.playbackState === 'playing' ? true : session?.playbackState === 'paused' && !playing ? false : playing,
      title: metadata?.title || null,
      artist: metadata?.artist || null,
      hasNext: typeof handlers.get('nexttrack') === 'function',
      hasPrevious: typeof handlers.get('previoustrack') === 'function',
      canPictureInPicture: Boolean(video) && (document as Document & { pictureInPictureEnabled?: boolean }).pictureInPictureEnabled === true,
      inPictureInPicture: pip !== null,
    };
  }

  function announce(force = false): void {
    const detail = JSON.stringify(state());
    if (!force && detail === last) return;
    last = detail;
    document.dispatchEvent(new CustomEvent('lifeboat-media-state', { detail }));
  }

  function announceSoon(): void {
    clearTimeout(timer);
    timer = setTimeout(() => announce(), 60);
  }

  function call(action: string): boolean {
    const handler = handlers.get(action);
    if (typeof handler !== 'function') return false;
    try {
      handler({ action });
      return true;
    } catch {
      return false;
    }
  }

  function run(action: string): void {
    const element = current();
    const playing = element ? isPlaying(element) : session?.playbackState === 'playing';
    const wanted = action === 'toggle' ? (playing ? 'pause' : 'play') : action;
    if (wanted === 'play') {
      // The page's own handler first: a player that manages a queue knows what "play" means.
      if (!call('play')) {
        const again = stopped.filter((item) => item.isConnected && item.paused);
        for (const item of again.length > 0 ? again : element ? [element] : []) void item.play().catch(() => undefined);
      }
      stopped = [];
    } else if (wanted === 'pause') {
      if (!call('pause')) {
        // Everything that is sounding stops, not one element of several.
        stopped = pool().filter(isPlaying);
        for (const item of stopped) item.pause();
      }
    } else if (wanted === 'next') {
      call('nexttrack');
    } else if (wanted === 'previous') {
      call('previoustrack');
    }
    announceSoon();
  }

  if (session && typeof session.setActionHandler === 'function') {
    const original = session.setActionHandler.bind(session);
    try {
      session.setActionHandler = ((action: MediaSessionAction, handler: MediaSessionActionHandler | null) => {
        handlers.set(action, handler as Handler);
        announceSoon();
        return original(action, handler);
      }) as MediaSession['setActionHandler'];
    } catch {
      // A browser that will not let the function be wrapped: next and previous stay unknown.
    }
  }

  const originalPlay = HTMLMediaElement.prototype.play;
  const played = (element: HTMLMediaElement): void => {
    track(element);
    latest = element;
    announceSoon();
  };
  HTMLMediaElement.prototype.play = function play(this: HTMLMediaElement): Promise<void> {
    played(this);
    return originalPlay.apply(this);
  };

  document.addEventListener('lifeboat-media-command', (event) => {
    const action = (event as CustomEvent<unknown>).detail;
    if (action === 'report') announce(true);
    else if (typeof action === 'string') run(action);
  });
  // Elements in the document announce themselves through events that reach the document while it captures.
  for (const name of ['play', 'playing', 'pause', 'ended', 'loadedmetadata']) {
    document.addEventListener(
      name,
      (event) => {
        if (event.target instanceof HTMLMediaElement) {
          track(event.target);
          if (name !== 'pause' && name !== 'ended' && name !== 'loadedmetadata') latest = event.target;
          announceSoon();
        }
      },
      true,
    );
  }
  // The page can change its Media Session metadata without any event: look again now and then while it plays.
  setInterval(() => {
    if (pool().some(isPlaying)) announce();
  }, 2000);
  announceSoon();
}

if (!scope[SLOT]) {
  scope[SLOT] = true;
  startMain();
}
