/** Addresses: normalising for matching, reading what was typed, and the two copy formats. */
import { describe, expect, it } from 'vitest';
import { addressFromInput, hostOf, isAddressTitle, isWebAddress, markdownLink, normalizeUrl, sameAddress, searchUrl, siteOf } from '../../src/core/url';
import { countBoostFolders, plural, timeAgo } from '../../src/ui/shared/files';

describe('address normalisation (shared/schema/README.md)', () => {
  it('lowercases scheme and host, drops www., the fragment and a trailing slash, and keeps the query', () => {
    expect(normalizeUrl('HTTPS://WWW.Example.COM/Path/?Q=1#top')).toBe('https://example.com/Path?Q=1');
    expect(normalizeUrl('https://example.com/')).toBe('https://example.com');
    expect(normalizeUrl('https://example.com')).toBe('https://example.com');
    expect(sameAddress('https://www.example.com/a/', 'https://example.com/a#x')).toBe(true);
  });

  it('keeps http and https apart, and paths case-sensitive', () => {
    expect(sameAddress('http://example.com/', 'https://example.com/')).toBe(false);
    expect(sameAddress('https://example.com/A', 'https://example.com/a')).toBe(false);
    expect(sameAddress('https://example.com/?a=1', 'https://example.com/?a=2')).toBe(false);
  });

  it('copes with nothing and with text that is not an address', () => {
    expect(normalizeUrl(null)).toBe('');
    expect(normalizeUrl('')).toBe('');
    expect(typeof normalizeUrl('not an address')).toBe('string');
  });
});

describe('hosts and sites', () => {
  it('reads the host in lower case, without user, password or port; a site is the host without www.', () => {
    expect(hostOf('https://WWW.Mail.Example.com:8443/inbox')).toBe('www.mail.example.com');
    expect(hostOf('https://user:secret@example.com/')).toBe('example.com');
    expect(hostOf('http://[::1]:3000/')).toBe('[::1]');
    expect(hostOf('nonsense')).toBeNull();
    expect(hostOf(null)).toBeNull();
    expect(siteOf('https://www.docs.example.org/a')).toBe('docs.example.org');
    expect(siteOf('https://docs.example.org/a')).toBe('docs.example.org');
  });

  it('knows a web address from a page of the browser', () => {
    expect(isWebAddress('https://example.com/')).toBe(true);
    expect(isWebAddress('http://localhost:3000/')).toBe(true);
    expect(isWebAddress('chrome://settings/')).toBe(false);
    expect(isWebAddress('about:blank')).toBe(false);
    expect(isWebAddress(undefined)).toBe(false);
  });
});

describe('what was typed: an address or a search', () => {
  it('reads addresses with and without a scheme', () => {
    expect(addressFromInput('example.com')).toBe('https://example.com');
    expect(addressFromInput('  docs.example.org/guide?x=1  ')).toBe('https://docs.example.org/guide?x=1');
    expect(addressFromInput('http://example.com/a')).toBe('http://example.com/a');
    expect(addressFromInput('localhost:8080/admin')).toBe('http://localhost:8080/admin');
    expect(addressFromInput('192.168.1.10')).toBe('http://192.168.1.10');
    expect(addressFromInput('chrome://extensions')).toBe('chrome://extensions');
  });

  it('reads everything else as a search', () => {
    expect(addressFromInput('how to row')).toBeNull();
    expect(addressFromInput('lifeboat')).toBeNull();
    expect(addressFromInput('version 2.0')).toBeNull();
    expect(addressFromInput('3.14')).toBeNull();
    expect(addressFromInput('')).toBeNull();
  });

  it('fills the search address', () => {
    expect(searchUrl('https://search.example.com/find?q=%s', ' boats & oars ')).toBe('https://search.example.com/find?q=boats%20%26%20oars');
    expect(searchUrl('https://search.example.com/?q=', 'boats')).toBe('https://search.example.com/?q=boats');
  });
});

describe('copy as a Markdown link (F7 quick keys)', () => {
  it('writes [title](address), escaping what Markdown would misread', () => {
    expect(markdownLink('Q3 budget', 'https://sheets.example.com/q3')).toBe('[Q3 budget](https://sheets.example.com/q3)');
    expect(markdownLink('Notes [draft]', 'https://docs.example.com/a_(b)')).toBe('[Notes \\[draft\\]](https://docs.example.com/a_%28b%29)');
    expect(markdownLink('  ', 'https://example.com/a b')).toBe('[https://example.com/a b](https://example.com/a%20b)');
  });
});

describe('a title that is only the address', () => {
  it('is what the browser shows for a loading or unreachable page', () => {
    const url = 'https://www.tracker.example.com/board?id=4';
    for (const shown of ['', '  ', url, 'tracker.example.com', 'www.tracker.example.com', 'tracker.example.com/board', 'tracker.example.com/board?id=4', 'TRACKER.example.com/']) {
      expect(isAddressTitle(shown, url), shown).toBe(true);
    }
  });

  it('is not a real title, even one that starts like the host', () => {
    const url = 'https://tracker.example.com/board';
    for (const shown of ['Board · Tracker', 'tracker', 'tracker.example.community', 'tracker.example.com/boards', 'Example']) {
      expect(isAddressTitle(shown, url), shown).toBe(false);
    }
    expect(isAddressTitle('Untitled', '')).toBe(false);
  });
});

describe('small helpers of the pages', () => {
  it('counts Arc Boost folders in a picked folder as the fixtures define them', () => {
    expect(
      countBoostFolders([
        'Boosts/one/boost.config.json',
        'Boosts/one/style.css',
        'Boosts/two/manifest.json',
        'Boosts/not-a-boost/readme.txt',
        'Boosts/deep/inner/boost.config.json',
        'Boosts/boost.config.json',
      ]),
    ).toBe(2);
    expect(countBoostFolders([])).toBe(0);
  });

  it('writes counts and times plainly', () => {
    expect(plural(1, 'page')).toBe('1 page');
    expect(plural(3, 'page')).toBe('3 pages');
    expect(plural(2, 'entry', 'entries')).toBe('2 entries');
    const now = Date.UTC(2026, 10, 25, 12);
    expect(timeAgo(now - 20_000, now)).toBe('just now');
    expect(timeAgo(now - 5 * 60_000, now)).toBe('5 min ago');
    expect(timeAgo(now - 3_600_000, now)).toBe('1 hour ago');
    expect(timeAgo(now - 5 * 3_600_000, now)).toBe('5 hours ago');
    expect(timeAgo(now - 26 * 3_600_000, now)).toBe('yesterday');
    expect(timeAgo(now - 4 * 86_400_000, now)).toBe('4 days ago');
    expect(timeAgo(now - 30 * 86_400_000, now)).toMatch(/Oct/);
  });
});
