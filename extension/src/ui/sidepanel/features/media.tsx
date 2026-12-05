/**
 * Media controls in the sidebar (E5): one row per tab that is playing, in the
 * slot between the tab list and the Space switcher.
 */
import { useLayoutEffect, useRef } from 'preact/hooks';
import { request } from '../../../bus/bus';
import type { MediaAction, MediaPlayer, MediaState } from '../../../core/media';
import { emptyMedia, playersInOrder, togglePictureInPictureInPage } from '../../../core/media';
import { hostOf, siteOf } from '../../../core/url';
import { requestSites } from '../../../platform/permissions';
import { KEYS } from '../../../storage/keys';
import { SiteIcon } from '../../shared/site-icon';
import type { PanelContext } from '../slots';
import { contribute, registerModuleInfo } from '../slots';
import { hostAllowed, MutedIcon, NextIcon, PauseIcon, PipIcon, PlayIcon, PreviousIcon, SoundIcon, useKey, useOrigins } from './shared';

function PlayerRow({ player, allowed, context }: { player: MediaPlayer; allowed: boolean; context: PanelContext }) {
  const name = player.mediaTitle ?? player.title ?? hostOf(player.url) ?? 'A tab';
  const site = siteOf(player.url);

  /** A page control. The first use on a site asks for access to that site, and only that site. */
  const page = (action: MediaAction): void => {
    const asking = allowed || !site ? Promise.resolve(true) : requestSites([site]);
    void context.run(async () => {
      if (!(await asking)) {
        context.notify(`Lifeboat needs access to ${site ?? 'this site'} to control its player. Mute and “go to tab” work without it.`);
        return;
      }
      if (!player.page) await request('media.attach', { tabId: player.tabId });
      await request('media.control', { tabId: player.tabId, action });
    });
  };

  /** Picture-in-picture is started from here, in the click itself, because the browser only allows it from one. */
  const pictureInPicture = (): void => {
    const asking = allowed || !site ? Promise.resolve(true) : requestSites([site]);
    void context.run(async () => {
      if (!(await asking)) return;
      const [outcome] = await chrome.scripting.executeScript({ target: { tabId: player.tabId }, func: togglePictureInPictureInPage });
      if (outcome?.result === 'noVideo') context.notify('This tab has no video to put in picture-in-picture.');
      else if (outcome?.result === 'refused') context.notify('The browser would not start picture-in-picture. Click the video once, then try again.');
      if (!player.page) await request('media.attach', { tabId: player.tabId });
    });
  };

  return (
    <div class={`player${player.playing ? ' playing' : ''}`} role="group" aria-label={`Player: ${name}`} data-player-tab={player.tabId}>
      <button type="button" class="player-title" title={`${name}\nGo to this tab`} aria-label={`Go to the tab playing ${name}`} onClick={() => void context.run(() => request('media.jump', { tabId: player.tabId }))}>
        <SiteIcon url={player.url} title={player.title} />
        <span class="player-text">
          <span class="player-name">{name}</span>
          {player.artist ? <span class="player-artist">{player.artist}</span> : null}
        </span>
      </button>
      <span class="player-buttons">
        {player.hasPrevious ? (
          <button type="button" class="icon-btn" aria-label="Previous track" title="Previous" onClick={() => page('previous')}>
            <PreviousIcon />
          </button>
        ) : null}
        <button type="button" class="icon-btn" aria-label={player.playing ? `Pause ${name}` : `Play ${name}`} title={player.playing ? 'Pause' : 'Play'} data-action="toggle" onClick={() => page(player.playing ? 'pause' : 'play')}>
          {player.playing ? <PauseIcon /> : <PlayIcon />}
        </button>
        {player.hasNext ? (
          <button type="button" class="icon-btn" aria-label="Next track" title="Next" onClick={() => page('next')}>
            <NextIcon />
          </button>
        ) : null}
        {player.canPictureInPicture || player.inPictureInPicture ? (
          <button type="button" class="icon-btn" aria-label={player.inPictureInPicture ? 'Leave picture-in-picture' : 'Picture-in-picture'} aria-pressed={player.inPictureInPicture ? 'true' : 'false'} title="Picture-in-picture" data-action="pip" onClick={pictureInPicture}>
            <PipIcon />
          </button>
        ) : null}
        <button
          type="button"
          class="icon-btn"
          aria-label={player.muted ? `Unmute ${name}` : `Mute ${name}`}
          aria-pressed={player.muted ? 'true' : 'false'}
          title={player.muted ? 'Unmute' : 'Mute'}
          data-action="mute"
          onClick={() => void context.run(() => request('media.control', { tabId: player.tabId, action: player.muted ? 'unmute' : 'mute' }))}
        >
          {player.muted ? <MutedIcon /> : <SoundIcon />}
        </button>
      </span>
    </div>
  );
}

function MediaControls({ context }: { context: PanelContext }) {
  const media = useKey<MediaState>(KEYS.media, emptyMedia);
  const origins = useOrigins();
  const players = playersInOrder({ ...emptyMedia(), ...media });
  // Notices rise above the players instead of covering them.
  const region = useRef<HTMLDivElement>(null);
  useLayoutEffect(() => {
    const root = document.documentElement;
    root.style.setProperty('--bottom-slot-height', `${region.current?.offsetHeight ?? 0}px`);
    return () => root.style.removeProperty('--bottom-slot-height');
  }, [players.length]);
  if (players.length === 0) return null;
  return (
    <div class="players" role="region" aria-label="Playing now" ref={region}>
      {players.map((player) => (
        <PlayerRow key={player.tabId} player={player} allowed={hostAllowed(origins, hostOf(player.url))} context={context} />
      ))}
    </div>
  );
}

export function registerMedia(): void {
  registerModuleInfo({
    id: 'media',
    title: 'Media controls',
    description: 'A small player in the sidebar for every tab that is playing sound or video.',
    limit: () =>
      'A tab gets a row as soon as the browser says it is making sound, and mute and “go to tab” work at once. Play, pause, next, previous and picture-in-picture need access to that one site, asked for the first time you use them there. Next and previous appear only on pages that offer them. The browser starts picture-in-picture only from a click, so that works from the button here and not from a keyboard shortcut.',
  });
  contribute({ id: 'media.controls', module: 'media', slot: 'sidebar.bottom', render: ({ context }) => <MediaControls context={context} /> });
}
