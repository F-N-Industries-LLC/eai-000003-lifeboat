/** The pairing protocol's wire format and its merge rules (E6), with no browser involved. */
import { describe, expect, it } from 'vitest';
import type { Boost, Item, LifeboatDocument, Settings, Space } from '../../src/core/model';
import { emptyDocument } from '../../src/core/model';
import { LifeboatError } from '../../src/core/errors';
import { adoptDocument, canonical, mergeFromApp, mergeSettingsFromApp, stampSettings } from '../../src/core/pairing-merge';
import type { PendingChunks } from '../../src/core/pairing-protocol';
import { acceptChunk, byteLength, envelope, fingerprint, MAX_MESSAGE_BYTES, readEnvelope, refusal, splitMessage } from '../../src/core/pairing-protocol';
import { toTime } from '../../src/core/util';

const T = Date.UTC(2026, 11, 4, 9, 0, 0);
const at = (seconds: number): string => toTime(T + seconds * 1000);

describe('why a command was not carried out, in the protocol’s words', () => {
  it('names what cannot be done, what is not there, and what was refused; anything else is "failed" with the reason', () => {
    expect(refusal(new LifeboatError('unsupported', 'This browser cannot do that.'))).toEqual({ ok: false, error: 'unsupported' });
    for (const code of ['noTab', 'noWindow', 'noSpace', 'noItem', 'noBoost']) expect(refusal(new LifeboatError(code, 'Gone.')), code).toEqual({ ok: false, error: 'notFound' });
    for (const code of ['needsAccess', 'noAccess', 'pipRefused']) expect(refusal(new LifeboatError(code, 'No.')), code).toEqual({ ok: false, error: 'denied' });
    expect(refusal(new LifeboatError('badArguments', '"url" must be a web address.'))).toEqual({ ok: false, error: 'failed', detail: '"url" must be a web address.' });
    // The browser's own words for a tab or window that is gone.
    expect(refusal(new Error('No tab with id: 12.'))).toEqual({ ok: false, error: 'notFound' });
    expect(refusal(new Error('No window with id: 3.'))).toEqual({ ok: false, error: 'notFound' });
    // A bug says nothing about itself to the other side.
    expect(refusal(new TypeError('x is undefined'))).toEqual({ ok: false, error: 'failed' });
    expect(refusal('text')).toEqual({ ok: false, error: 'failed' });
  });
});

describe('the envelope', () => {
  it('carries v, type, and id, replyTo and payload only when there are any', () => {
    expect(envelope('pong', {})).toEqual({ v: 1, type: 'pong', payload: {} });
    expect(envelope('result', { ok: true, data: {} }, { replyTo: 'abc' })).toEqual({ v: 1, type: 'result', replyTo: 'abc', payload: { ok: true, data: {} } });
    expect(envelope('ping')).toEqual({ v: 1, type: 'ping' });
  });

  it('reads what arrives, and refuses what is not a message', () => {
    expect(readEnvelope({ v: 1, type: 'welcome', payload: { paired: true }, extra: 1 })).toEqual({ v: 1, type: 'welcome', payload: { paired: true } });
    // The host's own lines carry v; a message without one is read as the current version.
    expect(readEnvelope({ type: 'host.appNotRunning' })).toEqual({ v: 1, type: 'host.appNotRunning' });
    expect(readEnvelope({ v: 2, type: 'future' })?.v).toBe(2);
    expect(readEnvelope('hello')).toBeNull();
    expect(readEnvelope({ v: 1 })).toBeNull();
    expect(readEnvelope(null)).toBeNull();
  });
});

describe('data.chunk', () => {
  it('leaves a message that fits alone', () => {
    const message = envelope('tabs.snapshot', { windows: [], groups: [] });
    expect(splitMessage(message)).toEqual([message]);
  });

  it('splits a message over 900 kB into chunks that are each under it, and puts it back together', () => {
    // Quotes, backslashes, accents, CJK and emoji: everything that costs more bytes than characters.
    const title = 'A "quoted" \\ path — naïve café 日本語 🚤🌊';
    const items = Array.from({ length: 30_000 }, (_, i) => ({ id: `item-${i}`, title: `${title} ${i}`, url: `https://example.com/${i}` }));
    const message = envelope('data.changed', { document: { items } }, { id: 'm1' });
    const text = JSON.stringify(message);
    expect(byteLength(text)).toBeGreaterThan(MAX_MESSAGE_BYTES * 2);

    const chunks = splitMessage(message);
    expect(chunks.length).toBeGreaterThan(2);
    const transfer = (chunks[0]?.payload as { transfer: string }).transfer;
    for (const [index, chunk] of chunks.entries()) {
      expect(chunk.type).toBe('data.chunk');
      expect(chunk.payload).toMatchObject({ transfer, index, count: chunks.length });
      expect(byteLength(JSON.stringify(chunk))).toBeLessThanOrEqual(MAX_MESSAGE_BYTES);
    }
    // The slices are slices of the JSON text, in order.
    expect(chunks.map((chunk) => (chunk.payload as { data: string }).data).join('')).toBe(text);

    const pending: PendingChunks = new Map();
    const results = chunks.map((chunk) => acceptChunk(pending, chunk.payload));
    expect(results.slice(0, -1).every((result) => result === null)).toBe(true);
    expect(results[results.length - 1]).toEqual(message);
    expect(pending.size).toBe(0);
  });

  it('never cuts an emoji in half', () => {
    const message = envelope('data.changed', { text: '🚤'.repeat(3000) });
    const chunks = splitMessage(message, 1000);
    expect(chunks.length).toBeGreaterThan(5);
    for (const chunk of chunks) {
      const data = (chunk.payload as { data: string }).data;
      expect(/[\uD800-\uDBFF]$/.test(data), 'ends on a lone high surrogate').toBe(false);
      expect(/^[\uDC00-\uDFFF]/.test(data), 'starts on a lone low surrogate').toBe(false);
      expect(byteLength(JSON.stringify(chunk))).toBeLessThanOrEqual(1000);
    }
  });

  it('puts chunks together whatever order they arrive in, twice over, and ignores nonsense', () => {
    const message = envelope('data.replace', { document: { note: 'x'.repeat(5000) } });
    const chunks = splitMessage(message, 1200);
    const pending: PendingChunks = new Map();
    const shuffled = [...chunks].reverse();
    expect(acceptChunk(pending, { transfer: 't', index: 5, count: 2, data: 'x' })).toBeNull();
    expect(acceptChunk(pending, { transfer: 't', index: 0, count: 0, data: 'x' })).toBeNull();
    expect(acceptChunk(pending, 'nonsense')).toBeNull();
    const results = [];
    for (const [index, chunk] of shuffled.entries()) {
      results.push(acceptChunk(pending, chunk.payload));
      // A chunk that arrives twice does no harm.
      if (index === 0) results.push(acceptChunk(pending, chunk.payload));
    }
    expect(results.filter((result) => result !== null)).toEqual([message]);
  });

  it('fingerprints tell the same text from different text', () => {
    expect(fingerprint('abc')).toBe(fingerprint('abc'));
    expect(fingerprint('abc')).not.toBe(fingerprint('abd'));
    expect(fingerprint('ab')).not.toBe(fingerprint('ba'));
  });
});

const space = (id: string, name: string, seconds: number, extra: Partial<Space> = {}): Space => ({ id, name, color: '#3B82F6', homeBrowser: 'chrome', archivePeriod: '12h', order: 1, updatedAt: at(seconds), ...extra }) as Space;
const pin = (id: string, spaceId: string, title: string, url: string, seconds: number, extra: Partial<Item> = {}): Item => ({ id, kind: 'pin', spaceId, title, url, order: 1, updatedAt: at(seconds), ...extra }) as Item;
const makeDoc = (fields: Partial<LifeboatDocument>): LifeboatDocument => ({ ...emptyDocument(), ...fields });

describe('merging the app’s document by id', () => {
  it('the later change to a record wins, whichever side made it', () => {
    const local = makeDoc({ spaces: [space('s1', 'Personal', 10), space('s2', 'Work', 50)] });
    const incoming = makeDoc({ spaces: [space('s1', 'Home', 30), space('s2', 'Office', 20)] });
    const { doc } = mergeFromApp(local, incoming, T);
    expect(doc.spaces.map((s) => [s.id, s.name])).toEqual([['s1', 'Home'], ['s2', 'Work']]);
  });

  it('a record from the app changed after this side’s tombstone for it comes back, and the tombstone goes', () => {
    const local = makeDoc({ spaces: [space('s1', 'Personal', 10)], tombstones: [{ id: 'i1', deletedAt: at(20) }] });
    const incoming = makeDoc({ spaces: [space('s1', 'Personal', 10)], items: [pin('i1', 's1', 'Restored', 'https://restored.example.com/', 30)] });
    const { doc } = mergeFromApp(local, incoming, T);
    expect(doc.items.map((item) => item.id)).toEqual(['i1']);
    expect(doc.tombstones).toEqual([]);
  });

  it('equal times take the app’s copy, and a record with no time is the oldest', () => {
    const local = makeDoc({ spaces: [space('s1', 'Mine', 10), { ...space('s2', 'Untimed', 0), updatedAt: undefined } as Space] });
    const incoming = makeDoc({ spaces: [space('s1', 'Theirs', 10), space('s2', 'Timed', 5)] });
    expect(mergeFromApp(local, incoming, T).doc.spaces.map((s) => s.name)).toEqual(['Theirs', 'Timed']);
  });

  it('a record only one side has is kept: the app’s new ones arrive, and ones made here meanwhile stay', () => {
    const local = makeDoc({ spaces: [space('s1', 'Personal', 10)], items: [pin('i-local', 's1', 'Made here', 'https://here.example.com/', 40)] });
    const incoming = makeDoc({ spaces: [space('s1', 'Personal', 10), space('s9', 'From the app', 20)], items: [pin('i-app', 's9', 'Made there', 'https://there.example.com/', 20)] });
    const { doc, deletedSpaceIds } = mergeFromApp(local, incoming, T);
    expect(doc.spaces.map((s) => s.id)).toEqual(['s1', 's9']);
    expect(doc.items.map((i) => i.id).sort()).toEqual(['i-app', 'i-local']);
    expect(deletedSpaceIds).toEqual([]);
  });

  it('a tombstone later than the record deletes it; a record changed after the tombstone survives it', () => {
    const local = makeDoc({ spaces: [space('s1', 'Personal', 10)], items: [pin('gone', 's1', 'Old', 'https://old.example.com/', 10), pin('kept', 's1', 'Edited later', 'https://kept.example.com/', 90)] });
    const incoming = makeDoc({ spaces: [space('s1', 'Personal', 10)], tombstones: [{ id: 'gone', deletedAt: at(50) }, { id: 'kept', deletedAt: at(50) }] });
    const { doc } = mergeFromApp(local, incoming, T);
    expect(doc.items.map((i) => i.id)).toEqual(['kept']);
    expect(doc.tombstones).toEqual([{ id: 'gone', deletedAt: at(50) }]);
  });

  it('a tombstone made here deletes the app’s older copy too', () => {
    const local = makeDoc({ spaces: [space('s1', 'Personal', 10)], tombstones: [{ id: 'i1', deletedAt: at(60) }] });
    const incoming = makeDoc({ spaces: [space('s1', 'Personal', 10)], items: [pin('i1', 's1', 'Deleted here', 'https://x.example.com/', 20)] });
    expect(mergeFromApp(local, incoming, T).doc.items).toEqual([]);
  });

  it('a deleted Space takes its items with it and is reported, so its open tabs can be archived first', () => {
    const local = makeDoc({ spaces: [space('s1', 'Personal', 10), space('s2', 'Work', 10)], items: [pin('i1', 's2', 'In Work', 'https://w.example.com/', 10), pin('i2', 's1', 'In Personal', 'https://p.example.com/', 10)] });
    const incoming = makeDoc({ spaces: [space('s1', 'Personal', 10)], tombstones: [{ id: 's2', deletedAt: at(30) }] });
    const { doc, deletedSpaceIds } = mergeFromApp(local, incoming, T);
    expect(deletedSpaceIds).toEqual(['s2']);
    expect(doc.items.map((i) => i.id)).toEqual(['i2']);
  });

  it('a deleted folder’s contents move up one level', () => {
    const folder = { ...pin('f1', 's1', 'Reading', '', 10), kind: 'folder' as const, url: null };
    const local = makeDoc({ spaces: [space('s1', 'Personal', 10)], items: [folder as Item, pin('i1', 's1', 'Inside', 'https://in.example.com/', 10, { parentId: 'f1' })] });
    const incoming = makeDoc({ spaces: [space('s1', 'Personal', 10)], tombstones: [{ id: 'f1', deletedAt: at(30) }] });
    const { doc } = mergeFromApp(local, incoming, T);
    expect(doc.items).toHaveLength(1);
    expect(doc.items[0]).toMatchObject({ id: 'i1', parentId: null });
  });

  it('with no stamps on either side settings come from the app, except whether this browser pairs at all', () => {
    const local = makeDoc({ spaces: [space('s1', 'Personal', 10)], settings: { compactSidebar: false, modules: { pairing: true, media: true } } });
    const incoming = makeDoc({ spaces: [space('s1', 'Personal', 10)], settings: { compactSidebar: true, modules: { pairing: false, media: false } }, routingFallback: { kind: 'activeSpace' } });
    const { doc } = mergeFromApp(local, incoming, T);
    expect(doc.settings).toEqual({ compactSidebar: true, modules: { pairing: true, media: false } });
    expect(doc.routingFallback).toEqual({ kind: 'activeSpace' });
  });

  it('settings merge key by key, the later change winning by settingsUpdatedAt; shortcuts and modules entry by entry', () => {
    const local = {
      appearance: 'dark',
      archiveRetentionDays: 7,
      searchEngine: 'https://duckduckgo.com/?q=%s',
      shortcuts: { 'tab.pin': 'Alt+P', 'tab.close': 'Alt+W' },
      modules: { media: false, boosts: false, pairing: true },
      settingsUpdatedAt: { appearance: at(50), archiveRetentionDays: at(10), 'shortcuts.tab.pin': at(50), 'shortcuts.tab.close': at(10), 'modules.media': at(50), 'modules.boosts': at(10), 'modules.pairing': at(5) },
    } as const;
    const theirs = {
      appearance: 'light',
      archiveRetentionDays: 90,
      searchEngine: 'https://www.google.com/search?q=%s',
      shortcuts: { 'tab.pin': 'Alt+1', 'tab.close': 'Alt+2' },
      modules: { media: true, boosts: true, pairing: false },
      settingsUpdatedAt: { appearance: at(20), archiveRetentionDays: at(20), 'shortcuts.tab.pin': at(20), 'shortcuts.tab.close': at(20), 'modules.media': at(20), 'modules.boosts': at(20), 'modules.pairing': at(99) },
    } as const;
    expect(mergeSettingsFromApp(local, theirs)).toEqual({
      appearance: 'dark', // changed here later
      archiveRetentionDays: 90, // changed in the app later
      searchEngine: 'https://www.google.com/search?q=%s', // no stamp on either side: the app's
      shortcuts: { 'tab.pin': 'Alt+P', 'tab.close': 'Alt+2' },
      modules: { media: false, boosts: true, pairing: true }, // pairing is this browser's own, whatever the stamps say
      settingsUpdatedAt: { appearance: at(50), archiveRetentionDays: at(20), 'shortcuts.tab.pin': at(50), 'shortcuts.tab.close': at(20), 'modules.media': at(50), 'modules.boosts': at(20), 'modules.pairing': at(5) },
    });
  });

  it('a key missing from the map counts as oldest, and equal stamps take the app’s copy', () => {
    expect(mergeSettingsFromApp({ appearance: 'dark', settingsUpdatedAt: { appearance: at(1) } }, { appearance: 'light' }).appearance).toBe('dark');
    expect(mergeSettingsFromApp({ appearance: 'dark' }, { appearance: 'light', settingsUpdatedAt: { appearance: at(1) } }).appearance).toBe('light');
    expect(mergeSettingsFromApp({ appearance: 'dark', settingsUpdatedAt: { appearance: at(5) } }, { appearance: 'light', settingsUpdatedAt: { appearance: at(5) } }).appearance).toBe('light');
    // A stamp that is not a time is no stamp.
    expect(mergeSettingsFromApp({ appearance: 'dark', settingsUpdatedAt: { appearance: 'yesterday' } }, { appearance: 'light' }).appearance).toBe('light');
  });

  it('a setting or shortcut one side removed is gone only when that side stamped the removal later', () => {
    // Removed in the app, later than this side's value.
    expect(mergeSettingsFromApp({ shortcuts: { 'tab.pin': 'Alt+P' }, settingsUpdatedAt: { 'shortcuts.tab.pin': at(10) } }, { shortcuts: {}, settingsUpdatedAt: { 'shortcuts.tab.pin': at(20) } })).toEqual({
      shortcuts: {},
      settingsUpdatedAt: { 'shortcuts.tab.pin': at(20) },
    });
    // Removed here, later than the app's value: it stays removed, and the stamp says since when.
    expect(mergeSettingsFromApp({ shortcuts: {}, settingsUpdatedAt: { 'shortcuts.tab.pin': at(30) } }, { shortcuts: { 'tab.pin': 'Alt+1' }, settingsUpdatedAt: { 'shortcuts.tab.pin': at(20) } })).toEqual({
      shortcuts: {},
      settingsUpdatedAt: { 'shortcuts.tab.pin': at(30) },
    });
    // The app never heard of the key and stamped nothing: that is not a removal.
    expect(mergeSettingsFromApp({ shortcuts: { 'tab.pin': 'Alt+P' }, futureSetting: 3 }, {})).toEqual({ shortcuts: { 'tab.pin': 'Alt+P' }, futureSetting: 3 });
    // A key only the app has is taken.
    expect(mergeSettingsFromApp({}, { sidebarTextSize: 'large', shortcuts: { 'help.guide': 'F1' } })).toEqual({ sidebarTextSize: 'large', shortcuts: { 'help.guide': 'F1' } });
  });

  it('a change made here stamps exactly the settings it changed', () => {
    const before = { appearance: 'dark', shortcuts: { 'tab.pin': 'Alt+P', 'tab.close': 'Alt+W' }, modules: { media: true }, settingsUpdatedAt: { appearance: at(1) } } as const;
    const after: Settings = { appearance: 'dark', compactSidebar: true, shortcuts: { 'tab.pin': 'Alt+1' }, modules: { media: true, peek: false }, settingsUpdatedAt: { appearance: at(900), compactSidebar: at(900) } };
    stampSettings(before, after, T + 60_000);
    expect(after.settingsUpdatedAt).toEqual({
      appearance: at(1), // untouched: a stamp brought along from elsewhere (a backup file) is not believed
      compactSidebar: at(60),
      'shortcuts.tab.pin': at(60),
      'shortcuts.tab.close': at(60), // removed, and the stamp says when
      'modules.peek': at(60),
    });
    // Nothing changed: nothing stamped, and no empty map appears.
    const same: Record<string, unknown> = { appearance: 'dark' };
    stampSettings({ appearance: 'dark' }, same, T);
    expect(same).toEqual({ appearance: 'dark' });
  });

  it('the first document after pairing brings the app’s settings whole, stamps included', () => {
    const local = makeDoc({ spaces: [space('s1', 'Personal', 10)], settings: { appearance: 'dark', modules: { pairing: true }, settingsUpdatedAt: { appearance: at(50), 'modules.pairing': at(50) } } });
    const incoming = makeDoc({ spaces: [space('s1', 'Personal', 10)], settings: { appearance: 'light', modules: { pairing: false }, settingsUpdatedAt: { appearance: at(20), 'modules.pairing': at(20) } } });
    const { doc } = adoptDocument(local, incoming, T, null);
    expect(doc.settings).toEqual({ appearance: 'light', modules: { pairing: true }, settingsUpdatedAt: { appearance: at(20), 'modules.pairing': at(50) } });
  });

  it('never starts a Boost’s JavaScript, or swaps code that is running, on the app’s word', () => {
    const b = (id: string, fields: Partial<Boost>, seconds: number): Boost => ({ id, site: `${id}.example.com`, enabled: true, updatedAt: at(seconds), ...fields });
    const local = makeDoc({
      spaces: [space('s1', 'Personal', 10)],
      boosts: [b('same', { javascript: 'a()', javascriptEnabled: true }, 10), b('changed', { javascript: 'a()', javascriptEnabled: true }, 10), b('off', { javascript: 'a()', javascriptEnabled: false }, 10)],
    });
    const incoming = makeDoc({
      spaces: [space('s1', 'Personal', 10)],
      boosts: [b('same', { javascript: 'a()', javascriptEnabled: true, tint: '#112233' }, 20), b('changed', { javascript: 'evil()', javascriptEnabled: true }, 20), b('off', { javascript: 'a()', javascriptEnabled: true }, 20), b('new', { javascript: 'n()', javascriptEnabled: true }, 20)],
    });
    const { doc, disarmedBoostIds } = mergeFromApp(local, incoming, T + 100_000);
    const byId = Object.fromEntries(doc.boosts.map((boost) => [boost.id, boost]));
    // Code that was already running here, unchanged, keeps running; its other fields follow the app.
    expect(byId.same).toMatchObject({ javascriptEnabled: true, tint: '#112233' });
    expect(byId.changed).toMatchObject({ javascript: 'evil()', javascriptEnabled: false });
    expect(byId.off?.javascriptEnabled).toBe(false);
    expect(byId.new?.javascriptEnabled).toBe(false);
    expect(disarmedBoostIds.sort()).toEqual(['changed', 'new', 'off']);
    // Stamped as the later change, so the app's copy follows.
    expect(byId.changed?.updatedAt).toBe(toTime(T + 100_000));
  });

  it('merging is idempotent: taking the same document twice changes nothing more', () => {
    const local = makeDoc({ spaces: [space('s1', 'Personal', 10)], items: [pin('i1', 's1', 'A', 'https://a.example.com/', 10)] });
    const incoming = makeDoc({ spaces: [space('s1', 'Home', 30), space('s2', 'Work', 30)], tombstones: [{ id: 'i1', deletedAt: at(40) }] });
    const once = mergeFromApp(local, incoming, T).doc;
    const twice = mergeFromApp(once, incoming, T).doc;
    expect(canonical(twice)).toBe(canonical(once));
    expect(canonical(once)).toBe(canonical(incoming));
  });
});

describe('the first document after pairing', () => {
  it('is taken whole, and says which of this side’s ids became which', () => {
    const local = makeDoc({
      spaces: [space('L-personal', 'Personal', 10), space('L-side', 'Side project', 10)],
      items: [pin('L-mail', 'L-personal', 'Mail', 'https://mail.example.com/inbox', 10), pin('L-only', 'L-side', 'Only here before', 'https://only.example.com/', 10)],
    });
    // The app merged by name and address and kept its own ids.
    const incoming = makeDoc({
      spaces: [space('A-personal', 'personal', 20), space('A-work', 'Work', 20), space('A-side', 'Side project', 20)],
      items: [pin('A-mail', 'A-personal', 'Mail', 'https://mail.example.com/inbox/', 20), pin('A-only', 'A-side', 'Only here before', 'https://only.example.com/', 20), pin('A-cal', 'A-work', 'Calendar', 'https://cal.example.com/', 20)],
    });
    const { doc, idMap, deletedSpaceIds } = adoptDocument(local, incoming, T, T);
    expect(doc.spaces.map((s) => s.id)).toEqual(['A-personal', 'A-work', 'A-side']);
    expect(doc.items.map((i) => i.id)).toEqual(['A-mail', 'A-only', 'A-cal']);
    expect(idMap).toEqual({ 'L-personal': 'A-personal', 'L-side': 'A-side', 'L-mail': 'A-mail', 'L-only': 'A-only' });
    expect(deletedSpaceIds).toEqual([]);
    expect(doc.tombstones).toEqual([]);
  });

  it('keeps what was made here after the app was last told, under the ids its Space now has', () => {
    const sentAt = T + 10_000;
    const local = makeDoc({
      spaces: [space('L-personal', 'Personal', 0)],
      items: [pin('L-new', 'L-personal', 'Pinned a second ago', 'https://new.example.com/', 15), pin('L-old', 'L-personal', 'Dropped by the app', 'https://old.example.com/', 0)],
    });
    const incoming = makeDoc({ spaces: [space('A-personal', 'Personal', 5)] });
    const { doc } = adoptDocument(local, incoming, T, sentAt);
    expect(doc.items.map((i) => [i.id, i.spaceId])).toEqual([['L-new', 'A-personal']]);
  });

  it('reports a Space the app’s document has under no name, so its tabs are archived and not lost', () => {
    const local = makeDoc({ spaces: [space('L-personal', 'Personal', 0), space('L-gone', 'Gone', 0)] });
    const incoming = makeDoc({ spaces: [space('A-personal', 'Personal', 5)] });
    expect(adoptDocument(local, incoming, T, T + 1000).deletedSpaceIds).toEqual(['L-gone']);
  });
});
