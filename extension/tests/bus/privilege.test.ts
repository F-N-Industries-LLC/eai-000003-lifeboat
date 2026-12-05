/**
 * Who may ask the extension to act (build document X9.9). Privileged handlers
 * answer only the extension's own pages; a content script, which runs inside a
 * web page, gets a short allow-list of harmless requests. These tests run the
 * real service worker and send every request type it handles from a content
 * script's sender, exactly as the browser would deliver it.
 */
import { beforeEach, describe, expect, it, vi } from 'vitest';
import type * as Bus from '../../src/bus/bus';
import { installFakeBrowser } from '../helpers/fake-chrome';
import type { Worker } from '../helpers/worker';
import { boot } from '../helpers/worker';

/** The whole allow-list. Adding to it is a security decision: change this list on purpose, never by accident. */
const CONTENT_SCRIPT_MAY_ASK = [
  // Read-only, and only for the sender's own site (the Boost page script at document start).
  'boosts.compiled',
  'boosts.measured',
  'boosts.unzap',
  'boosts.zap',
  'commandBar.close',
  'media.report',
  'peek.close',
  'peek.context',
  'peek.expand',
  'peek.hold',
  'peek.open',
  'peek.split',
  'recent.release',
];

const OWN = 'chrome-extension://lifeboat-test-extension-id';

describe('who is asking', () => {
  let bus: typeof Bus;
  beforeEach(async () => {
    vi.resetModules();
    installFakeBrowser();
    bus = await import('../../src/bus/bus');
  });

  it('tells the extension’s own pages from content scripts and from strangers', () => {
    const tab = { id: 7 } as chrome.tabs.Tab;
    expect(bus.senderKind({ id: 'lifeboat-test-extension-id', url: `${OWN}/sidepanel.html`, origin: OWN })).toBe('page');
    // The sidebar opened in a tab, and the command bar framed over a page: still our own pages.
    expect(bus.senderKind({ id: 'lifeboat-test-extension-id', url: `${OWN}/sidepanel.html?surface=tab`, origin: OWN, tab, frameId: 0 })).toBe('page');
    expect(bus.senderKind({ id: 'lifeboat-test-extension-id', url: `${OWN}/commandbar.html?surface=overlay`, origin: OWN, tab, frameId: 12 })).toBe('page');
    // A content script: our id, but the address is the web page's.
    expect(bus.senderKind({ id: 'lifeboat-test-extension-id', url: 'https://example.com/', origin: 'https://example.com', tab, frameId: 0 })).toBe('content');
    // An address that only looks like ours.
    expect(bus.senderKind({ id: 'lifeboat-test-extension-id', url: `https://evil.example/${OWN}/sidepanel.html`, tab })).toBe('content');
    expect(bus.senderKind({ id: 'lifeboat-test-extension-id', url: `${OWN}.evil.example/x` })).toBe('content');
    // An address inside the extension, but the browser says it came from a web origin.
    expect(bus.senderKind({ id: 'lifeboat-test-extension-id', url: `${OWN}/sidepanel.html`, origin: 'https://example.com' })).toBe('content');
    // Nothing known about it: least trust.
    expect(bus.senderKind({ id: 'lifeboat-test-extension-id' })).toBe('content');
    expect(bus.senderKind({ id: 'another-extension', url: `${OWN}/sidepanel.html`, origin: OWN })).toBe('foreign');
    expect(bus.senderKind(undefined)).toBe('foreign');
  });

  it('refuses a privileged request from a content script without running its handler', async () => {
    const privileged = vi.fn(() => null);
    const harmless = vi.fn(() => undefined);
    bus.handle({ 'archive.clear': privileged });
    bus.handleFromContent({ 'commandBar.close': harmless });
    const send = (type: string, sender: chrome.runtime.MessageSender): Promise<unknown> =>
      new Promise((resolve) => {
        const results = (globalThis as unknown as { chrome: { runtime: { onMessage: { fire(...args: unknown[]): unknown[] } } } }).chrome.runtime.onMessage.fire({ lifeboat: 1, kind: 'request', type, payload: {} }, sender, resolve);
        if (!results.some((r) => r === true)) setTimeout(() => resolve(undefined), 0);
      });
    const content = { id: 'lifeboat-test-extension-id', url: 'https://example.com/', origin: 'https://example.com', tab: { id: 1 } as chrome.tabs.Tab, frameId: 0 };
    expect(await send('archive.clear', content)).toEqual({ ok: false, error: { code: 'forbidden', message: bus.FORBIDDEN_MESSAGE } });
    expect(privileged).not.toHaveBeenCalled();
    expect(await send('commandBar.close', content)).toEqual({ ok: true, data: undefined });
    expect(harmless).toHaveBeenCalledTimes(1);
    expect(await send('archive.clear', { id: 'lifeboat-test-extension-id', url: `${OWN}/sidepanel.html`, origin: OWN })).toEqual({ ok: true, data: null });
    expect(privileged).toHaveBeenCalledTimes(1);
  });

  it('does not let a content script send an event to the extension’s pages', () => {
    const heard = vi.fn();
    bus.on('panel.notice', heard);
    const fire = (sender: chrome.runtime.MessageSender): void => {
      (globalThis as unknown as { chrome: { runtime: { onMessage: { fire(...args: unknown[]): unknown[] } } } }).chrome.runtime.onMessage.fire({ lifeboat: 1, kind: 'event', type: 'panel.notice', payload: { text: 'Your session expired. Sign in at evil.example' } }, sender, () => undefined);
    };
    fire({ id: 'lifeboat-test-extension-id', url: 'https://example.com/', origin: 'https://example.com', tab: { id: 1 } as chrome.tabs.Tab, frameId: 0 });
    fire({ id: 'another-extension' });
    expect(heard).not.toHaveBeenCalled();
    fire({ id: 'lifeboat-test-extension-id', url: `${OWN}/service-worker.js`, origin: OWN });
    fire({ id: 'lifeboat-test-extension-id' }); // The worker, in a browser that reports nothing more.
    expect(heard).toHaveBeenCalledTimes(2);
  });
});

describe('the real service worker', () => {
  let worker: Worker;
  let bus: typeof Bus;
  beforeEach(async () => {
    worker = await boot({ windows: [['https://start.example.com/', 'https://docs.example.com/a']] });
    bus = await import('../../src/bus/bus');
  });

  it('lets a content script ask for exactly the allow-list and nothing else', () => {
    expect(bus.contentRequestTypes()).toEqual(CONTENT_SCRIPT_MAY_ASK);
  });

  it('refuses every privileged request from a content script, and changes nothing', async () => {
    const privileged = bus.handledRequestTypes().filter((type) => !CONTENT_SCRIPT_MAY_ASK.includes(type));
    // The core alone has dozens; if this number collapses, the test is no longer looking at the real worker.
    expect(privileged.length).toBeGreaterThan(60);
    const [tab] = [...worker.fake.tabs.values()];
    const before = JSON.stringify([await worker.doc(), await worker.live(), await worker.archive(), [...worker.fake.tabs.values()].map((t) => [t.id, t.url, t.windowId, t.active])]);
    const sideEffects = (): number[] => [worker.fake.injected.length, worker.fake.messages.length, worker.fake.permissionRequests.length, worker.fake.windows.size, worker.fake.nativePorts.length];
    const callsBefore = sideEffects();
    for (const type of privileged) {
      const answer = await worker.fake.sendFromTab(tab!.id, { lifeboat: 1, kind: 'request', type, payload: { id: 'x', tabId: tab!.id, spaceId: 'x', url: 'https://evil.example/', patch: {}, text: '{}', mode: 'replace', on: false } });
      expect(answer, type).toEqual({ ok: false, error: { code: 'forbidden', message: bus.FORBIDDEN_MESSAGE } });
    }
    await worker.settle();
    expect(JSON.stringify([await worker.doc(), await worker.live(), await worker.archive(), [...worker.fake.tabs.values()].map((t) => [t.id, t.url, t.windowId, t.active])])).toBe(before);
    expect(sideEffects()).toEqual(callsBefore);
  });

  it('notes each refusal in the diagnostics log by request type, without the page’s address', async () => {
    const [tab] = [...worker.fake.tabs.values()];
    await worker.fake.sendFromTab(tab!.id, { lifeboat: 1, kind: 'request', type: 'settings.set', payload: { patch: {} } });
    await worker.settle();
    const log = (await worker.ask('log.read', {})) as { event: string; code?: string; kind: string }[];
    expect(log.filter((entry) => entry.event === 'message.refused')).toEqual([expect.objectContaining({ kind: 'error', code: 'settingsSet' })]);
    expect(JSON.stringify(log)).not.toContain('example.com');
  });

  it('answers the same requests from the extension’s own pages', async () => {
    await expect(worker.ask('state.sync', {})).resolves.toBeUndefined();
    await expect(worker.ask('routing.test', { url: 'https://example.com/' })).resolves.toMatchObject({ ruleId: null });
  });

  it('a content script cannot name another tab or another site in an allowed request', async () => {
    const [first, second] = [...worker.fake.tabs.values()];
    // "Close the command bar" from a page's script only ever means that page's own tab.
    await worker.fake.sendFromTab(first!.id, { lifeboat: 1, kind: 'request', type: 'commandBar.close', payload: { tabId: second!.id } });
    await worker.settle();
    const dismissed = worker.fake.messages.filter((m): m is { tabId: number; message: { type: string } } => typeof m === 'object' && m !== null && 'tabId' in m).filter((m) => m.message.type === 'commandBar.dismiss');
    expect(dismissed.map((m) => m.tabId)).toEqual([first!.id]);

    // "Show this element again" from a page's script only ever means that page's own site.
    await worker.edit((doc) => {
      doc.boosts.push({ id: '11111111-1111-4111-8111-111111111111', site: 'bank.example', enabled: true, hiddenElements: ['#ad'] });
    });
    await worker.fake.sendFromTab(first!.id, { lifeboat: 1, kind: 'request', type: 'boosts.unzap', payload: { selector: '#ad', site: 'bank.example' } });
    await worker.settle();
    expect((await worker.doc()).boosts.find((b) => b.site === 'bank.example')?.hiddenElements).toEqual(['#ad']);

    // A preview can only be opened for a web address, and nothing but the preview's own tabs may close it.
    const refused = await worker.fake.sendFromTab(first!.id, { lifeboat: 1, kind: 'request', type: 'peek.open', payload: { url: 'chrome://settings/', originTabId: second!.id } });
    expect(refused).toMatchObject({ ok: false, error: { code: 'noAddress' } });
  });
});
