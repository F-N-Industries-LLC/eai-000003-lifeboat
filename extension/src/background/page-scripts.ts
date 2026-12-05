/**
 * Content scripts that Lifeboat registers with the browser, so that they run
 * by themselves on the sites the user has allowed (Peek, Boosts, media
 * controls). Nothing is declared in the manifest: a script is registered only
 * for sites Lifeboat holds access to, and only while its feature is on.
 *
 * The registration lives in the browser (it persists across restarts), so
 * `syncPageScript` is idempotent: it compares what is registered with what is
 * wanted and changes only the difference.
 */
import { hostOf } from '../core/url';

export interface PageScript {
  /** The registration's id. */
  id: string;
  /** Files of the extension, in order. */
  js: string[];
  /** Match patterns. An empty list removes the registration. */
  matches: string[];
  runAt?: 'document_start' | 'document_end' | 'document_idle';
  allFrames?: boolean;
  world?: 'ISOLATED' | 'MAIN';
}

function available(): boolean {
  return typeof chrome.scripting?.registerContentScripts === 'function';
}

function same(a: chrome.scripting.RegisteredContentScript, b: chrome.scripting.RegisteredContentScript): boolean {
  const list = (value: string[] | undefined): string => JSON.stringify([...(value ?? [])].sort());
  return list(a.matches) === list(b.matches) && list(a.js) === list(b.js) && (a.runAt ?? 'document_idle') === (b.runAt ?? 'document_idle') && Boolean(a.allFrames) === Boolean(b.allFrames) && (a.world ?? 'ISOLATED') === (b.world ?? 'ISOLATED');
}

/** Registers, updates or removes one content script. Returns false when the browser would not have it. */
export async function syncPageScript(script: PageScript): Promise<boolean> {
  if (!available()) return false;
  const wanted: chrome.scripting.RegisteredContentScript = {
    id: script.id,
    js: script.js,
    matches: [...new Set(script.matches)],
    runAt: script.runAt ?? 'document_idle',
    allFrames: script.allFrames ?? false,
    persistAcrossSessions: true,
    ...(script.world ? { world: script.world } : {}),
  };
  try {
    const [existing] = await chrome.scripting.getRegisteredContentScripts({ ids: [script.id] });
    if ((wanted.matches ?? []).length === 0) {
      if (existing) await chrome.scripting.unregisterContentScripts({ ids: [script.id] });
      return true;
    }
    if (!existing) await chrome.scripting.registerContentScripts([wanted]);
    else if (!same(existing, wanted)) await chrome.scripting.updateContentScripts([wanted]);
    return true;
  } catch (error) {
    // Two events racing to register the same id, or a browser without one of the options.
    console.warn('[lifeboat] could not register a page script', script.id, error);
    return false;
  }
}

/** The match patterns a script is registered for right now; none when it is not registered. */
export async function registeredMatches(id: string): Promise<string[]> {
  if (!available()) return [];
  try {
    const [existing] = await chrome.scripting.getRegisteredContentScripts({ ids: [id] });
    return existing?.matches ?? [];
  } catch {
    return [];
  }
}

/** The host patterns Lifeboat has been given, as the browser reports them. */
export async function grantedOrigins(): Promise<string[]> {
  try {
    return (await chrome.permissions.getAll()).origins ?? [];
  } catch {
    return [];
  }
}

// Whether a match pattern (one host, a `*.` wildcard host, or every host) covers a host.
export function originCovers(pattern: string, host: string): boolean {
  if (pattern === '<all_urls>') return true;
  const match = /^(\*|https?):\/\/([^/]+)\//.exec(pattern);
  if (!match) return false;
  const wanted = (match[2] as string).toLowerCase();
  if (wanted === '*') return true;
  if (wanted.startsWith('*.')) return host === wanted.slice(2) || host.endsWith(wanted.slice(1));
  return host === wanted;
}

export function coveredBy(origins: readonly string[], url: string | null | undefined): boolean {
  const host = hostOf(url);
  return host !== null && /^https?:/i.test(url ?? '') && origins.some((pattern) => originCovers(pattern, host));
}

/**
 * Runs a registered script in tabs that were already open when access was
 * given, so the feature works there without a reload. The scripts guard
 * against running twice.
 */
/**
 * How long a call into one tab may take before Lifeboat stops waiting for it. A tab the browser
 * has frozen in the background (Edge 158 puts tabs to sleep, `tab.frozen`) answers nothing until
 * it is shown again: the call is left to finish then, and nothing else waits for it.
 */
export const TAB_CALL_MS = 2000;

/** True when the promise settled in time; false when it is still pending. Rejects as the promise does. */
export async function settlesWithin(promise: Promise<unknown>, ms = TAB_CALL_MS): Promise<boolean> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const late = new Promise<false>((resolve) => {
    timer = setTimeout(() => resolve(false), ms);
  });
  promise.catch(() => undefined);
  try {
    return await Promise.race([promise.then(() => true as const), late]);
  } finally {
    clearTimeout(timer);
  }
}

export async function injectIntoOpenTabs(script: PageScript, tabIds?: readonly number[]): Promise<number[]> {
  if (typeof chrome.scripting?.executeScript !== 'function' || script.matches.length === 0) return [];
  const tabs = await chrome.tabs.query({}).catch(() => [] as chrome.tabs.Tab[]);
  const done: number[] = [];
  for (const tab of tabs) {
    if (tab.id === undefined || tab.incognito || !coveredBy(script.matches, tab.url)) continue;
    if (tabIds && !tabIds.includes(tab.id)) continue;
    try {
      const injected = await settlesWithin(
        chrome.scripting.executeScript({
          target: { tabId: tab.id, allFrames: script.allFrames ?? false },
          files: script.js,
          ...(script.world ? { world: script.world } : {}),
        }),
      );
      if (injected) done.push(tab.id);
    } catch {
      // A page the browser protects, or a tab that closed meanwhile.
    }
  }
  return done;
}

/** Sends a message to a tab's top frame and waits for its answer; undefined when nothing there is listening. */
export async function askTab<T = unknown>(tabId: number, type: string, payload: unknown): Promise<T | undefined> {
  try {
    let answer: T | undefined;
    const sent = chrome.tabs.sendMessage(tabId, { lifeboat: 1, kind: 'event', type, payload }, { frameId: 0 }).then((value) => {
      answer = value as T | undefined;
    });
    return (await settlesWithin(sent)) ? answer : undefined;
  } catch {
    return undefined;
  }
}
