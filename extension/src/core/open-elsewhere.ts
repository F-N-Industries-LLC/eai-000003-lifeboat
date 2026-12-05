/**
 * "Open in another browser" (build document X3) from the extension.
 *
 * An extension cannot start another browser, and version 1 of the pairing
 * protocol has no extension-to-app request for it. But both apps register the
 * `lifeboat://` scheme (X4) and accept `lifeboat://open?url=…&browser=…&profile=…`
 * from anywhere, because opening destroys nothing. So while paired, the
 * extension hands such a link to the operating system, which gives it to the
 * Lifeboat app; the app opens the address in the browser (and profile) named.
 * The browser asks once before handing a link to an outside app, and offers to
 * always allow it.
 *
 * The choices are the browsers the app has connected (settings.connectedBrowsers,
 * which the app keeps in the shared document), or every browser id in the
 * schema when that list is empty, plus each Chromium profile the document
 * knows of (Spaces' home profiles and routing rules' profile destinations).
 * Pure: the page and the worker share it.
 */
import type { LifeboatDocument } from './model';
import { isWebAddress } from './url';

/** Every browser id in shared/schema/backup.schema.json, in the schema's order. */
export const BROWSER_IDS = ['chrome', 'chrome-beta', 'chrome-dev', 'chrome-canary', 'chromium', 'brave', 'edge', 'vivaldi', 'opera', 'safari', 'safari-technology-preview'] as const;

const SAFARIS = new Set(['safari', 'safari-technology-preview']);

export function isBrowserId(value: unknown): value is (typeof BROWSER_IDS)[number] {
  return typeof value === 'string' && (BROWSER_IDS as readonly string[]).includes(value);
}

/** Where to open: a browser, optionally one of its profiles (by directory). */
export interface Elsewhere {
  browser: string;
  profile: string | null;
}

export interface ElsewhereChoice extends Elsewhere {
  /** The profile's name as the browser shows it, when known; else the directory. */
  profileName: string | null;
}

/**
 * The `lifeboat://open` link for an address, exactly as shared/schema/README.md
 * fixes it. Every value is percent-encoded (a space is %20, never +). Null for
 * an address that is not http or https, which the apps would refuse anyway, or
 * an unknown browser id.
 */
export function openElsewhereLink(url: string, where: Elsewhere): string | null {
  const address = url.trim();
  if (!isWebAddress(address) || !isBrowserId(where.browser)) return null;
  const parts = [`url=${encodeURIComponent(address)}`, `browser=${encodeURIComponent(where.browser)}`];
  if (where.profile && !SAFARIS.has(where.browser)) parts.push(`profile=${encodeURIComponent(where.profile)}`);
  return `lifeboat://open?${parts.join('&')}`;
}

/**
 * What the extension offers, in order: each browser, each followed by its
 * known profiles. The browser the extension runs in is offered only through
 * its profiles (opening "in this browser" needs no app). Safari has no profiles.
 */
export function elsewhereChoices(doc: LifeboatDocument, currentBrowser: string): ElsewhereChoice[] {
  const connected = (Array.isArray(doc.settings.connectedBrowsers) ? doc.settings.connectedBrowsers : []).filter(isBrowserId);
  const profiles = new Map<string, Map<string, string | null>>();
  const addProfile = (browser: string, directory: string | null | undefined, name: string | null | undefined): void => {
    if (!isBrowserId(browser) || SAFARIS.has(browser) || !directory) return;
    const known = profiles.get(browser) ?? new Map<string, string | null>();
    if (!known.get(directory)) known.set(directory, name?.trim() || null);
    profiles.set(browser, known);
  };
  for (const space of doc.spaces) addProfile(space.homeBrowser, space.profile, space.profileName);
  for (const rule of doc.rules) {
    if (rule.destinationKind !== 'profile' || typeof rule.destinationValue !== 'string') continue;
    const colon = rule.destinationValue.indexOf(':');
    if (colon > 0) addProfile(rule.destinationValue.slice(0, colon), rule.destinationValue.slice(colon + 1), null);
  }
  const browsers = [...new Set([...(connected.length > 0 ? connected : BROWSER_IDS), ...profiles.keys()])];
  const choices: ElsewhereChoice[] = [];
  for (const browser of browsers) {
    if (browser !== currentBrowser) choices.push({ browser, profile: null, profileName: null });
    for (const [directory, name] of [...(profiles.get(browser) ?? new Map<string, string | null>())].sort(([a], [b]) => a.localeCompare(b))) {
      choices.push({ browser, profile: directory, profileName: name });
    }
  }
  return choices;
}

/** How a choice reads in a menu, given a function that names a browser. */
export function choiceLabel(choice: ElsewhereChoice, browserName: (id: string) => string): string {
  const name = browserName(choice.browser);
  if (!choice.profile) return name;
  return `${name}, profile ${choice.profileName ?? choice.profile}`;
}
