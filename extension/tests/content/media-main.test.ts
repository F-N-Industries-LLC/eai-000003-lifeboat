// @vitest-environment happy-dom
/**
 * The media script that runs in the page's own world (E5): which elements the
 * controls are about, and what play and pause do when a page has several.
 */
import { beforeAll, beforeEach, describe, expect, it } from 'vitest';

interface FakePlayer {
  element: HTMLMediaElement;
  playing: boolean;
  plays: number;
  pauses: number;
  /** The test that made it is over: silent and stopped from here on. */
  retired: boolean;
}

/** The script is loaded once, as in a page, and remembers every element it has seen; earlier tests' players are silenced. */
const players: FakePlayer[] = [];

function player(tag: 'video' | 'audio', options: { muted?: boolean; volume?: number; playing?: boolean } = {}): FakePlayer {
  const element = document.createElement(tag) as HTMLMediaElement;
  const it: FakePlayer = { element, playing: options.playing ?? true, plays: 0, pauses: 0, retired: false };
  players.push(it);
  const define = (name: string, get: () => unknown): void => void Object.defineProperty(element, name, { configurable: true, get });
  define('paused', () => !it.playing);
  define('ended', () => false);
  define('readyState', () => 4);
  define('muted', () => it.retired || (options.muted ?? false));
  define('volume', () => options.volume ?? 1);
  define('currentSrc', () => 'https://media.example.com/clip');
  Object.defineProperty(element, 'pause', {
    configurable: true,
    value: () => {
      it.pauses++;
      it.playing = false;
      element.dispatchEvent(new Event('pause', { bubbles: false }));
    },
  });
  Object.defineProperty(element, 'play', {
    configurable: true,
    value: async () => {
      it.plays++;
      it.playing = true;
      element.dispatchEvent(new Event('play', { bubbles: false }));
    },
  });
  document.body.append(element);
  return it;
}

let states: Record<string, unknown>[] = [];
const command = (action: string): boolean => document.dispatchEvent(new CustomEvent('lifeboat-media-command', { detail: action }));
/** Asks the script what it sees right now. */
function report(): Record<string, unknown> {
  command('report');
  return states.at(-1) as Record<string, unknown>;
}

beforeAll(async () => {
  document.addEventListener('lifeboat-media-state', (event) => states.push(JSON.parse((event as CustomEvent<string>).detail) as Record<string, unknown>));
  delete (globalThis as Record<string, unknown>).__lifeboatMediaMain;
  // The file is a plain script with no imports or exports, so it is loaded by path.
  const script: string = '../../src/content/media-main';
  await import(script);
});

beforeEach(() => {
  for (const earlier of players) {
    earlier.retired = true;
    earlier.playing = false;
  }
  document.body.innerHTML = '';
  states = [];
});

describe('the media script in the page', () => {
  it('a silent video running beside the music does not count as "playing" once the music is paused', () => {
    const background = player('video', { muted: true });
    const music = player('audio');
    expect(report()).toMatchObject({ hasMedia: true, playing: true });

    command('toggle');
    expect(music.pauses).toBe(1);
    // The silent loop is none of the controls' business.
    expect(background.pauses).toBe(0);
    expect(background.playing).toBe(true);
    expect(report()).toMatchObject({ playing: false });

    command('toggle');
    expect(music.plays).toBe(1);
    expect(background.plays).toBe(0);
    expect(report()).toMatchObject({ playing: true });
  });

  it('pause stops everything that is sounding, and play starts the same things again', () => {
    const first = player('audio');
    const second = player('video');
    const idle = player('audio', { playing: false });
    command('pause');
    expect([first.pauses, second.pauses, idle.pauses]).toEqual([1, 1, 0]);
    expect(report()).toMatchObject({ playing: false });
    command('play');
    expect([first.plays, second.plays, idle.plays]).toEqual([1, 1, 0]);
  });

  it('a page whose only media is muted is still controlled', () => {
    const clip = player('video', { muted: true });
    expect(report()).toMatchObject({ playing: true });
    command('toggle');
    expect(clip.pauses).toBe(1);
    expect(report()).toMatchObject({ playing: false });
    command('toggle');
    expect(clip.plays).toBe(1);
  });

  it('volume turned to nothing counts as silent, like muted', () => {
    const quiet = player('video', { volume: 0 });
    const music = player('audio');
    command('pause');
    expect([quiet.pauses, music.pauses]).toEqual([0, 1]);
  });

  it('says there is no next or previous track unless the page has offered them, and ignores those commands then', () => {
    const music = player('audio');
    expect(report()).toMatchObject({ hasNext: false, hasPrevious: false, inPictureInPicture: false });
    command('next');
    command('previous');
    expect([music.plays, music.pauses]).toEqual([0, 0]);
  });

  it('announces a change by itself, without being asked', async () => {
    const music = player('audio');
    report();
    states = [];
    music.element.pause();
    await new Promise((resolve) => setTimeout(resolve, 120));
    expect(states.at(-1)).toMatchObject({ playing: false });
  });
});
