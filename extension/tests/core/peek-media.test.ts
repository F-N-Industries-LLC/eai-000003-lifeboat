/** The pure rules of Peek (E2) and of the media controls (E5). */
import { describe, expect, it } from 'vitest';
import type { MediaPlayer, MediaState } from '../../src/core/media';
import { cleanPageState, mainPlayer, needsPageAccess, playersInOrder } from '../../src/core/media';
import type { LinkClick } from '../../src/core/peek-rules';
import { sameSite, shouldPeek } from '../../src/core/peek-rules';

const click = (fields: Partial<LinkClick> = {}): LinkClick => ({ href: 'https://other.example.org/page', page: 'https://mail.example.com/inbox', button: 0, shiftKey: false, ctrlKey: false, metaKey: false, altKey: false, download: false, ...fields });
const pinned = { enabled: true, pinned: true, inPeek: false };
const ordinary = { enabled: true, pinned: false, inPeek: false };

describe('when a click becomes a Peek', () => {
  it('a plain click in a favorite or pinned tab on a link to another site peeks (requirement 1)', () => {
    expect(shouldPeek(click(), pinned)).toBe(true);
  });

  it('a link to the same site behaves normally, www or not (requirement 6)', () => {
    expect(sameSite('https://www.example.com/a', 'https://example.com/b')).toBe(true);
    expect(shouldPeek(click({ href: 'https://mail.example.com/compose' }), pinned)).toBe(false);
    expect(shouldPeek(click({ href: 'https://www.mail.example.com/compose' }), pinned)).toBe(false);
  });

  it('a plain click in an ordinary tab behaves normally', () => {
    expect(shouldPeek(click(), ordinary)).toBe(false);
  });

  it('Shift+click peeks at any link in any tab, same site included (requirement 2)', () => {
    expect(shouldPeek(click({ shiftKey: true }), ordinary)).toBe(true);
    expect(shouldPeek(click({ shiftKey: true, href: 'https://mail.example.com/compose' }), ordinary)).toBe(true);
  });

  it('leaves alone what already means something else: other buttons, Ctrl or Command, downloads, non-web links', () => {
    expect(shouldPeek(click({ button: 1 }), pinned)).toBe(false);
    expect(shouldPeek(click({ metaKey: true }), pinned)).toBe(false);
    expect(shouldPeek(click({ ctrlKey: true, shiftKey: true }), ordinary)).toBe(false);
    expect(shouldPeek(click({ altKey: true }), pinned)).toBe(false);
    expect(shouldPeek(click({ download: true }), pinned)).toBe(false);
    expect(shouldPeek(click({ href: 'mailto:someone@example.com' }), pinned)).toBe(false);
    expect(shouldPeek(click({ href: 'javascript:void(0)', shiftKey: true }), ordinary)).toBe(false);
  });

  it('does nothing while Peek is off, or inside a preview', () => {
    expect(shouldPeek(click(), { enabled: false, pinned: true, inPeek: false })).toBe(false);
    expect(shouldPeek(click({ shiftKey: true }), { enabled: true, pinned: false, inPeek: true })).toBe(false);
  });
});

const player = (tabId: number, fields: Partial<MediaPlayer> = {}): MediaPlayer => ({
  tabId, windowId: 1, title: `Tab ${tabId}`, url: 'https://music.example.com/', audible: true, muted: false, playing: true, page: false, mediaTitle: null, artist: null,
  hasNext: false, hasPrevious: false, canPictureInPicture: false, inPictureInPicture: false, since: tabId, stoppedAt: null, ...fields,
});

describe('media rules', () => {
  it('keeps rows in the order they appeared and picks the newest playing one for commands', () => {
    const state: MediaState = { players: { 9: player(9, { since: 3, playing: false }), 4: player(4, { since: 1 }), 7: player(7, { since: 2 }) }, sites: [] };
    expect(playersInOrder(state).map((p) => p.tabId)).toEqual([4, 7, 9]);
    expect(mainPlayer(state)?.tabId).toBe(7);
    expect(mainPlayer({ players: { 9: player(9, { playing: false }) }, sites: [] })?.tabId).toBe(9);
    expect(mainPlayer({ players: {}, sites: [] })).toBeUndefined();
  });

  it('mute needs no access to the page; everything else does', () => {
    expect(needsPageAccess('mute')).toBe(false);
    expect(needsPageAccess('unmute')).toBe(false);
    for (const action of ['play', 'pause', 'toggle', 'next', 'previous', 'pictureInPicture'] as const) expect(needsPageAccess(action)).toBe(true);
  });

  it('takes only known fields of bounded size from what a page reports', () => {
    const clean = cleanPageState({ hasMedia: true, playing: 'yes', title: `  ${'x'.repeat(1000)}`, artist: 42, hasNext: true, evil: '<script>' });
    expect(clean).toEqual({ hasMedia: true, playing: false, title: 'x'.repeat(300), artist: null, hasNext: true, hasPrevious: false, canPictureInPicture: false, inPictureInPicture: false });
    expect(cleanPageState(null).hasMedia).toBe(false);
  });
});
