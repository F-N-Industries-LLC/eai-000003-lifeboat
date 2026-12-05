// @vitest-environment happy-dom
// @vitest-environment-options {"url": "https://news.example.com/story"}
/**
 * The Boost page script (E4) reads no storage (X9.9): it asks the worker for
 * its own site's compiled Boost and hears later changes pushed by the worker.
 */
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

type Listener = (message: unknown, sender: chrome.runtime.MessageSender) => unknown;
let listeners: Listener[] = [];
let asked: { type: string; payload: unknown }[] = [];
let answer: unknown = null;
const OWN = 'chrome-extension://lifeboat-test-extension-id';

const tick = async (): Promise<void> => {
  for (let i = 0; i < 5; i++) await Promise.resolve();
  await new Promise((resolve) => setTimeout(resolve, 0));
};
/** The style the script under test made: scripts of earlier tests keep theirs (a page's own script cannot be unloaded). */
let earlier = new Set<Element>();
const boostStyle = (): HTMLStyleElement | null => [...document.querySelectorAll<HTMLStyleElement>('style[data-lifeboat-boost]')].filter((style) => !earlier.has(style)).at(-1) ?? null;
const fromWorker = (type: string, payload: unknown): void => {
  for (const listener of listeners) listener({ lifeboat: 1, kind: 'event', type, payload }, { id: 'lifeboat-test-extension-id', url: `${OWN}/service-worker.js`, origin: OWN });
};

beforeEach(() => {
  vi.resetModules();
  listeners = [];
  asked = [];
  delete (globalThis as Record<string, unknown>).__lifeboatBoost;
  const storage = {};
  Object.defineProperty(storage, 'local', { get: () => { throw new Error('A content script must not touch storage.local'); } });
  Object.defineProperty(storage, 'onChanged', { get: () => { throw new Error('A content script must not listen to storage'); } });
  (globalThis as { chrome?: unknown }).chrome = {
    storage,
    runtime: {
      id: 'lifeboat-test-extension-id',
      getURL: (path: string) => `${OWN}/${path}`,
      sendMessage: async (envelope: { type: string; payload: unknown }) => {
        asked.push({ type: envelope.type, payload: envelope.payload });
        return { ok: true, data: envelope.type === 'boosts.compiled' ? answer : null };
      },
      onMessage: { addListener: (listener: Listener) => listeners.push(listener), removeListener: () => undefined },
    },
  };
});

afterEach(() => {
  earlier = new Set(document.querySelectorAll('style'));
});

describe('the Boost page script', () => {
  it('asks the worker for its site’s Boost and applies it, without reading storage', async () => {
    answer = { css: 'body { color: rgb(1, 2, 3) !important; }', scheme: null, invert: false };
    await import('../../src/content/boost');
    await tick();
    expect(asked[0]).toEqual({ type: 'boosts.compiled', payload: {} });
    expect(boostStyle()?.textContent).toBe('body { color: rgb(1, 2, 3) !important; }');
    // The paint hold is gone.
    expect([...document.querySelectorAll('style')].some((style) => !earlier.has(style) && style.textContent?.includes('visibility: hidden'))).toBe(false);
  });

  it('applies a change the worker pushes, and removes the Boost when it is switched off', async () => {
    answer = { css: 'h1 { color: teal }', scheme: null, invert: false };
    await import('../../src/content/boost');
    await tick();
    fromWorker('boost.updated', { site: 'news.example.com', compiled: { css: 'h1 { color: navy }', scheme: null, invert: false } });
    expect(boostStyle()?.textContent).toBe('h1 { color: navy }');
    // Another site's change is not this page's business.
    fromWorker('boost.updated', { site: 'other.example.org', compiled: { css: 'h1 { color: red }', scheme: null, invert: false } });
    expect(boostStyle()?.textContent).toBe('h1 { color: navy }');
    fromWorker('boost.updated', { site: 'news.example.com', compiled: null });
    expect(boostStyle()).toBeNull();
  });

  it('ignores an update that claims to come from a web page', async () => {
    answer = { css: 'h1 { color: teal }', scheme: null, invert: false };
    await import('../../src/content/boost');
    await tick();
    for (const listener of listeners) listener({ lifeboat: 1, kind: 'event', type: 'boost.updated', payload: { site: 'news.example.com', compiled: { css: 'evil', scheme: null, invert: false } } }, { id: 'lifeboat-test-extension-id', url: 'https://news.example.com/story', origin: 'https://news.example.com' });
    expect(boostStyle()?.textContent).toBe('h1 { color: teal }');
  });
});
