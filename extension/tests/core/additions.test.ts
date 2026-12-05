/** The pure parts of the section X additions: the diagnostics log, hand-off patterns, the recent-tab walk, the guide. */
import { describe, expect, it } from 'vitest';
import { appendLog, cleanLog, describeLogEntry, errorCode, logAsText, logEntry, LOG_EVENTS, LOG_LIMIT } from '../../src/core/diagnostics';
import { LifeboatError } from '../../src/core/errors';
import { emptyGuide, guideProgress, guideShown, guideSteps, normalizeGuide } from '../../src/core/guide';
import { cleanHandoffPattern, cleanHandoffPatterns, isHandoffUrl, matchesHandoffPattern } from '../../src/core/handoff';
import { modifiersReleased, PICKER_IDLE_MS, pressMeans, recentTabs, shortcutModifiers, stepIndex, WALK_MS } from '../../src/core/recent';
import type { RecentWalk } from '../../src/core/recent';

const NOW = Date.parse('2026-12-01T10:00:00Z');

describe('the diagnostics log (X9.8)', () => {
  const NASTY = ['https://bank.example.com/account?id=42', 'bank.example.com', 'My secret plans - Google Docs', 'Quarterly numbers', 'a b', '../../etc', '<script>', 'x'.repeat(40)];

  it('cannot hold an address or a title, whichever field they are pushed through', () => {
    for (const text of NASTY) {
      const entry = logEntry(NOW, 'error', 'error.caught', { module: text, code: text, count: text as unknown as number });
      expect(JSON.stringify(entry)).not.toContain(text);
      expect(entry).toEqual({ at: '2026-12-01T10:00:00Z', kind: 'error', event: 'error.caught' });
      // An event name that is not on the list is not written at all.
      expect(logEntry(NOW, 'info', text)).toBeNull();
    }
  });

  it('keeps an event from the closed list, a real module id, a code of letters and digits, and a count', () => {
    expect(logEntry(NOW, 'info', 'archive.auto', { module: 'autoArchive', count: 3.4 })).toEqual({ at: '2026-12-01T10:00:00Z', kind: 'info', event: 'archive.auto', module: 'autoArchive', count: 3 });
    expect(logEntry(NOW, 'error', 'error.caught', { code: 'noSpace', module: 'notAModule' })).toEqual({ at: '2026-12-01T10:00:00Z', kind: 'error', event: 'error.caught', code: 'noSpace' });
    expect(Object.keys(LOG_EVENTS).length).toBeGreaterThan(10);
  });

  it('takes only the kind of an error, never its message', () => {
    expect(errorCode(new LifeboatError('noTab', 'The tab https://bank.example.com/ is no longer open.'))).toBe('noTab');
    expect(errorCode(new TypeError('Failed to fetch https://bank.example.com/'))).toBe('TypeError');
    expect(errorCode({ code: 'https://bank.example.com/', name: 'My secret plans' })).toBe('unknown');
    expect(errorCode('https://bank.example.com/')).toBe('unknown');
    expect(errorCode(null)).toBe('unknown');
  });

  it('rotates at its limit and drops anything malformed read back from storage', () => {
    let entries = Array.from({ length: LOG_LIMIT }, (_, i) => logEntry(NOW + i * 1000, 'info', 'archive.auto', { count: i })!);
    entries = appendLog(entries, logEntry(NOW + 999_000, 'info', 'log.cleared')!);
    expect(entries).toHaveLength(LOG_LIMIT);
    expect(entries[0]?.count).toBe(1);
    expect(entries.at(-1)?.event).toBe('log.cleared');
    const tampered = [...entries.slice(0, 2), { at: '2026-12-01T10:00:00Z', kind: 'info', event: 'archive.auto', url: 'https://bank.example.com/', code: 'bank.example.com' }, { at: 'yesterday', event: 'archive.auto' }, 'https://bank.example.com/', null];
    const clean = cleanLog(tampered);
    expect(clean).toHaveLength(3);
    expect(JSON.stringify(clean)).not.toContain('bank');
    expect(cleanLog('nonsense')).toEqual([]);
  });

  it('reads as plain sentences and as text', () => {
    const entry = logEntry(NOW, 'error', 'error.caught', { module: 'peek', code: 'noTab' })!;
    expect(describeLogEntry(entry)).toBe('Something went wrong and was contained: peek, noTab');
    expect(describeLogEntry(logEntry(NOW, 'info', 'archive.auto', { count: 4 })!)).toBe('Idle tabs were archived (4)');
    expect(logAsText([entry])).toBe('2026-12-01T10:00:00Z  ERROR  error.caught  module=peek  code=noTab');
  });
});

describe('hand-off tab patterns (X9.5)', () => {
  it('knows a Zoom join link, and nothing else on Zoom', () => {
    for (const url of ['https://zoom.us/j/1234567890', 'https://us02web.zoom.us/j/1234567890?pwd=abc', 'https://www.zoom.us/j/99/', 'http://acme.zoom.us/j/5#success']) expect(isHandoffUrl(url), url).toBe(true);
    for (const url of ['https://zoom.us/', 'https://zoom.us/j/', 'https://zoom.us/j/abc', 'https://zoom.us/meeting/123', 'https://zoom.us.evil.example/j/123', 'https://notzoom.us/j/123', 'https://example.com/zoom.us/j/123', 'chrome://settings/', 'zoommtg://zoom.us/join?confno=1', '', null, undefined]) {
      expect(isHandoffUrl(url as string), String(url)).toBe(false);
    }
  });

  it('cleans what the user types, and refuses what would match ordinary browsing', () => {
    expect(cleanHandoffPattern('https://www.Teams.Example.com/l/meetup-join/*')).toBe('teams.example.com/l/meetup-join/*');
    expect(cleanHandoffPattern('  *.slack.com/archives/*  ')).toBe('slack.com/archives/*');
    expect(cleanHandoffPattern('example.com/')).toBe('example.com');
    expect(cleanHandoffPattern('example.com/open#fragment')).toBe('example.com/open');
    for (const bad of ['', '*', '/path', 'localhost', 'com', 'https://', 'exa mple.com', 'x'.repeat(250) + '.com']) expect(cleanHandoffPattern(bad), bad).toBeNull();
    expect(cleanHandoffPatterns(['Example.com/a', 'example.com/a', 'nonsense', 7, 'b.example.org'])).toEqual(['example.com/a', 'b.example.org']);
  });

  it('matches the host and its subdomains, with * for anything in the path', () => {
    expect(matchesHandoffPattern('teams.example.com/l/meetup-join/*', 'https://teams.example.com/l/meetup-join/19%3ameeting/0?context=x')).toBe(true);
    expect(matchesHandoffPattern('example.com/open', 'https://app.example.com/open')).toBe(true);
    expect(matchesHandoffPattern('example.com/open', 'https://app.example.com/open/')).toBe(true);
    expect(matchesHandoffPattern('example.com/open', 'https://example.com/open/more')).toBe(false);
    expect(matchesHandoffPattern('example.com/open', 'https://example.org/open')).toBe(false);
    expect(matchesHandoffPattern('example.com', 'https://example.com/anything/at/all')).toBe(true);
    expect(matchesHandoffPattern('example.com/a?x=*', 'https://example.com/a?x=1')).toBe(true);
    expect(matchesHandoffPattern('example.com/a.b', 'https://example.com/aXb')).toBe(false);
    expect(isHandoffUrl('https://meet.example.net/launch/77', ['meet.example.net/launch/*'])).toBe(true);
    expect(isHandoffUrl('https://meet.example.net/calendar', ['meet.example.net/launch/*'])).toBe(false);
  });
});

describe('the recent-tab walk (X9.1)', () => {
  const live = {
    windows: {
      1: { id: 1, kind: 'normal', mru: [11, 12, 13] },
      2: { id: 2, kind: 'normal', mru: [21] },
      3: { id: 3, kind: 'commandBar', mru: [31] },
      4: { id: 4, kind: 'mini', mru: [41] },
    },
    tabs: {
      11: { id: 11, windowId: 1, title: 'Now', url: 'https://a.example.com/', spaceId: 's1', lastViewed: 500 },
      12: { id: 12, windowId: 1, title: 'Before', url: 'https://b.example.com/', spaceId: 's1', lastViewed: 500 },
      13: { id: 13, windowId: 1, title: 'Long ago', url: 'https://c.example.com/', spaceId: 's2', lastViewed: 100 },
      21: { id: 21, windowId: 2, title: 'Other window', url: 'https://d.example.com/', spaceId: 's2', lastViewed: 300 },
      31: { id: 31, windowId: 3, title: 'The bar itself', url: 'chrome-extension://x/commandbar.html', spaceId: null, lastViewed: 600 },
      41: { id: 41, windowId: 4, title: 'Mini', url: 'https://e.example.com/', spaceId: null, lastViewed: 200 },
      14: { id: 14, windowId: 1, title: 'Closing', url: 'https://f.example.com/', spaceId: 's1', lastViewed: 550, closing: 'x' },
    },
  };

  it('lists the tabs of every window and Space, most recently used first, the starting tab on top', () => {
    expect(recentTabs(live, 11).map((tab) => tab.title)).toEqual(['Now', 'Before', 'Other window', 'Mini', 'Long ago']);
    // Started from another tab: that one leads, the rest keep their order.
    expect(recentTabs(live, 21).map((tab) => tab.id)).toEqual([21, 11, 12, 41, 13]);
    // Started from somewhere that is not a tab of the user's.
    expect(recentTabs(live, null).map((tab) => tab.id)).toEqual([11, 12, 21, 41, 13]);
  });

  const walk = (over: Partial<RecentWalk> = {}): RecentWalk => ({ tabIds: [11, 12, 21], index: 1, originTabId: 11, originWindowId: 1, pressedAt: 1000, surface: 'none', byKey: true, ...over });

  it('tells a tap from a walk by time alone, because a release is never reported', () => {
    expect(pressMeans(null, 1000)).toBe('tap');
    expect(pressMeans(walk(), 1000 + WALK_MS)).toBe('openPicker');
    expect(pressMeans(walk(), 1000 + WALK_MS + 1)).toBe('tap');
    expect(pressMeans(walk({ byKey: false }), 1100)).toBe('tap');
    expect(pressMeans(walk({ surface: 'overlay' }), 1000 + 5000)).toBe('step');
    expect(pressMeans(walk({ surface: 'window' }), 1000 + PICKER_IDLE_MS + 1)).toBe('tap');
  });

  it('steps round the list in both directions', () => {
    expect([0, 1, 2].map((index) => stepIndex(3, index, 1))).toEqual([1, 2, 0]);
    expect([0, 1, 2].map((index) => stepIndex(3, index, -1))).toEqual([2, 0, 1]);
    expect(stepIndex(0, 0, 1)).toBe(0);
  });

  it('reads the modifiers of a shortcut as each platform writes it, and knows when they are let go', () => {
    expect(shortcutModifiers('Alt+Q')).toEqual({ alt: true, ctrl: false, meta: false, shift: false });
    expect(shortcutModifiers('Ctrl+Shift+2')).toEqual({ alt: false, ctrl: true, meta: false, shift: true });
    expect(shortcutModifiers('⌥Q')).toEqual({ alt: true, ctrl: false, meta: false, shift: false });
    expect(shortcutModifiers('⌃⇧2')).toEqual({ alt: false, ctrl: true, meta: false, shift: true });
    expect(shortcutModifiers('Command+Shift+K').meta).toBe(true);
    expect(shortcutModifiers('')).toEqual({ alt: false, ctrl: false, meta: false, shift: false });

    expect(modifiersReleased('Alt+Q', { altKey: false, ctrlKey: false, metaKey: false })).toBe(true);
    expect(modifiersReleased('Alt+Q', { altKey: true, ctrlKey: false, metaKey: false })).toBe(false);
    expect(modifiersReleased('⌃⇧2', { altKey: false, ctrlKey: false, metaKey: false })).toBe(true);
    // The shortcut is not known: letting go of the last modifier held is the release, and no other key is.
    expect(modifiersReleased('', { altKey: false, ctrlKey: false, metaKey: false, key: 'Alt' })).toBe(true);
    expect(modifiersReleased('', { altKey: false, ctrlKey: true, metaKey: false, key: 'Alt' })).toBe(false);
    expect(modifiersReleased('', { altKey: false, ctrlKey: false, metaKey: false, key: 'q' })).toBe(false);
    expect(modifiersReleased('', { altKey: false, ctrlKey: false, metaKey: false, key: 'Shift' })).toBe(false);
  });
});

describe('the getting-started guide (X9.7)', () => {
  it('has the four steps, leaves out a step whose feature is off, and knows when it is finished', () => {
    expect(guideSteps({}).map((step) => step.id)).toEqual(['space', 'pin', 'commandBar', 'arcImport']);
    expect(guideSteps({ modules: { arcImport: false } }).map((step) => step.id)).toEqual(['space', 'pin', 'commandBar']);
    const state = normalizeGuide({ done: { space: true, pin: true, commandBar: true, bogus: true }, dismissed: 'yes' });
    expect(state).toEqual({ done: { space: true, pin: true, commandBar: true }, dismissed: false });
    expect(guideProgress(state, {})).toEqual({ done: 3, total: 4, finished: false });
    expect(guideProgress(state, { modules: { arcImport: false } })).toEqual({ done: 3, total: 3, finished: true });
  });

  it('shows until dismissed, and not at all while the feature is off', () => {
    expect(guideShown(emptyGuide(), {})).toBe(true);
    expect(guideShown({ done: {}, dismissed: true }, {})).toBe(false);
    expect(guideShown(emptyGuide(), { modules: { guide: false } })).toBe(false);
  });
});
