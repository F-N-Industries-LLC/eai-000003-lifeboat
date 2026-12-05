/** The pure rules of Peek (E2) and of the media controls (E5). */
import { describe, expect, it } from 'vitest';
import type { MediaPlayer, MediaState } from '../../src/core/media';
import { cleanPageState, mainPlayer, needsPageAccess, playersInOrder } from '../../src/core/media';
import type { LinkClick } from '../../src/core/peek-rules';
import { sameSite, shouldPeek } from '../../src/core/peek-rules';
import { registrableDomain } from '../../src/core/site';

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

  it('a site is the registrable domain: links between subdomains of one site behave normally', () => {
    expect(shouldPeek(click({ page: 'https://mail.google.com/', href: 'https://docs.google.com/x' }), pinned)).toBe(false);
    expect(sameSite('https://a.example.co.uk', 'https://b.example.co.uk')).toBe(true);
    expect(sameSite('https://example.co.uk', 'https://other.co.uk')).toBe(false);
    // The private section of the Public Suffix List keeps tenants of a shared host apart.
    expect(sameSite('https://alice.github.io', 'https://bob.github.io')).toBe(false);
    expect(sameSite('https://alice.github.io/a', 'https://alice.github.io/b')).toBe(true);
    expect(shouldPeek(click({ page: 'https://alice.github.io/', href: 'https://bob.github.io/' }), pinned)).toBe(true);
  });

  it('localhost, single-label hosts and IP addresses compare as the exact host', () => {
    expect(sameSite('http://localhost:3000/a', 'http://localhost:8080/b')).toBe(true);
    expect(sameSite('http://a.localhost/', 'http://b.localhost/')).toBe(false);
    expect(sameSite('http://intranet/a', 'http://wiki/b')).toBe(false);
    expect(sameSite('http://127.0.0.1/a', 'http://127.0.0.2/a')).toBe(false);
    expect(sameSite('http://127.0.0.1:80/a', 'http://127.0.0.1:81/b')).toBe(true);
    expect(sameSite('http://[::1]/a', 'http://[::2]/a')).toBe(false);
    expect(sameSite('http://[::1]:8080/a', 'http://[::1]/b')).toBe(true);
  });

  it('registrableDomain returns the public suffix plus one label, or the host when it is a suffix itself', () => {
    expect(registrableDomain('https://docs.google.com/x')).toBe('google.com');
    expect(registrableDomain('https://www.example.co.uk/')).toBe('example.co.uk');
    expect(registrableDomain('https://co.uk/')).toBe('co.uk');
    expect(registrableDomain('https://alice.github.io/')).toBe('alice.github.io');
    expect(registrableDomain('https://github.io/')).toBe('github.io');
    expect(registrableDomain('https://deep.sub.unknown-tld-zz/')).toBe('sub.unknown-tld-zz');
    expect(registrableDomain('https://EXAMPLE.com./')).toBe('example.com');
    expect(registrableDomain('not an address')).toBeNull();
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
