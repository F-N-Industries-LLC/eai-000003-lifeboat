/**
 * Optional permissions, asked for at the moment of need with one sentence
 * saying why (constitution 7). Nothing here is granted at install: the
 * install-time list is fixed by src/manifest.ts.
 */
import { hostOf } from '../core/url';

export interface OptionalAccess {
  permissions: string[];
  /** The one sentence shown before the browser's own prompt. */
  reason: string;
}

export const OPTIONAL_ACCESS = {
  /** Draws the command bar on top of the current page instead of in a small window. */
  overlay: {
    permissions: ['activeTab', 'scripting'],
    reason: 'Lets Lifeboat draw the command bar on top of the page you are on, only when you press its shortcut.',
  },
  /** Shows each site's own icon, read from the browser's local icon cache. */
  siteIcons: {
    permissions: ['favicon'],
    reason: 'Lets Lifeboat show each site’s icon from the browser’s own icon store. Nothing is fetched from the network.',
  },
  /** Copies an address without an extra key press (quick keys). */
  clipboard: {
    permissions: ['clipboardWrite'],
    reason: 'Lets Lifeboat put an address on the clipboard the moment you press the copy key.',
  },
  /** Saves backups through the browser's download manager. */
  downloads: {
    permissions: ['downloads'],
    reason: 'Lets Lifeboat save backup files straight to your Downloads folder.',
  },
  /** Talks to the Lifeboat desktop app (pairing, E6). */
  nativeMessaging: {
    permissions: ['nativeMessaging'],
    reason: 'Lets Lifeboat talk to the Lifeboat app on this computer so the two act as one.',
  },
  /** Runs custom JavaScript for a Boost (E4). */
  userScripts: {
    permissions: ['userScripts'],
    reason: 'Lets Lifeboat run the JavaScript you write for a Boost, on that Boost’s site only.',
  },
  /** Injects page features such as Peek and Boosts (E2, E4). */
  scripting: {
    permissions: ['scripting'],
    reason: 'Lets Lifeboat add its page features to the sites you choose.',
  },
  /** The browser's bookmarks as a source of the command bar (X9.2). */
  bookmarks: {
    permissions: ['bookmarks'],
    reason: 'Lets Lifeboat search your browser’s bookmarks from the command bar. Nothing is copied, kept or sent anywhere.',
  },
  /** The browser's history as a source of the command bar (X9.2). */
  history: {
    permissions: ['history'],
    reason: 'Lets Lifeboat search the pages you have visited from the command bar. Nothing is copied, kept or sent anywhere.',
  },
} as const satisfies Record<string, OptionalAccess>;

export type OptionalAccessId = keyof typeof OPTIONAL_ACCESS;

function available(permissions: readonly string[]): boolean {
  const optional = (chrome.runtime.getManifest().optional_permissions ?? []) as string[];
  return permissions.every((permission) => optional.includes(permission));
}

/**
 * Whether this build already holds the access from the moment it is installed,
 * so there is nothing to ask and nothing to give back. The Safari build holds
 * native messaging this way (Safari only ever lets the extension talk to the
 * app it ships in), and the automated-test build holds everything.
 */
export function heldFromInstall(id: OptionalAccessId): boolean {
  const installed = (chrome.runtime.getManifest().permissions ?? []) as string[];
  return OPTIONAL_ACCESS[id].permissions.every((permission) => installed.includes(permission));
}

/** Whether this browser's build can ask for the access at all. */
export function canRequest(id: OptionalAccessId): boolean {
  return typeof chrome.permissions?.request === 'function' && available(OPTIONAL_ACCESS[id].permissions);
}

export async function hasAccess(id: OptionalAccessId): Promise<boolean> {
  try {
    if (heldFromInstall(id)) return true;
    if (!available(OPTIONAL_ACCESS[id].permissions)) return false;
    return await chrome.permissions.contains({ permissions: [...OPTIONAL_ACCESS[id].permissions] as chrome.runtime.ManifestPermission[] });
  } catch {
    return false;
  }
}

/** Asks the browser for the access. Must be called from a click or key press. */
export async function requestAccess(id: OptionalAccessId): Promise<boolean> {
  if (heldFromInstall(id)) return true;
  if (!canRequest(id)) return false;
  try {
    return await chrome.permissions.request({ permissions: [...OPTIONAL_ACCESS[id].permissions] as chrome.runtime.ManifestPermission[] });
  } catch {
    return false;
  }
}

export async function removeAccess(id: OptionalAccessId): Promise<boolean> {
  try {
    return await chrome.permissions.remove({ permissions: [...OPTIONAL_ACCESS[id].permissions] as chrome.runtime.ManifestPermission[] });
  } catch {
    return false;
  }
}

/** The match patterns that cover a site: the host itself and its `www.` twin. Ports are not part of a pattern. */
export function siteOrigins(site: string): string[] {
  const host = site.replace(/^www\./, '');
  // An address made of numbers, or a bare name such as localhost, has no `www.` twin.
  if (/^\[|^\d+(\.\d+){3}$/.test(host) || !host.includes('.')) return [`*://${host}/*`];
  return [`*://${host}/*`, `*://www.${host}/*`];
}

export const ALL_SITES = '*://*/*';

/**
 * Asks for access to the sites named, and for the scripting permission that
 * lets Lifeboat add its page features there, in one browser prompt. Must be
 * called from a click or key press in one of the extension's own pages.
 */
export async function requestSites(sites: readonly string[]): Promise<boolean> {
  const origins = [...new Set(sites.flatMap(siteOrigins))];
  if (origins.length === 0) return false;
  try {
    const optional = (chrome.runtime.getManifest().optional_permissions ?? []) as string[];
    const permissions = optional.includes('scripting') ? (['scripting'] as chrome.runtime.ManifestPermission[]) : [];
    return await chrome.permissions.request({ origins, permissions });
  } catch {
    return false;
  }
}

/** Access to every site, for the features the user asks to work everywhere. */
export async function requestAllSites(): Promise<boolean> {
  try {
    const optional = (chrome.runtime.getManifest().optional_permissions ?? []) as string[];
    const permissions = optional.includes('scripting') ? (['scripting'] as chrome.runtime.ManifestPermission[]) : [];
    return await chrome.permissions.request({ origins: [ALL_SITES], permissions });
  } catch {
    return false;
  }
}

export async function hasAllSites(): Promise<boolean> {
  try {
    return await chrome.permissions.contains({ origins: [ALL_SITES] });
  } catch {
    return false;
  }
}

/** Whether Lifeboat may add its page features to this address right now. */
export async function canScript(url: string | null | undefined): Promise<boolean> {
  if (!url || !/^https?:\/\//i.test(url)) return false;
  try {
    if (typeof chrome.scripting?.executeScript !== 'function') return false;
    const host = hostOf(url);
    return host !== null && (await chrome.permissions.contains({ origins: [`*://${host}/*`] }));
  } catch {
    return false;
  }
}

/** Host access for one site, asked for when a feature is first used on it. */
export async function requestSite(site: string): Promise<boolean> {
  try {
    return await chrome.permissions.request({ origins: [`*://${site}/*`, `*://www.${site}/*`] });
  } catch {
    return false;
  }
}

export async function hasSite(site: string): Promise<boolean> {
  try {
    return await chrome.permissions.contains({ origins: [`*://${site}/*`] });
  } catch {
    return false;
  }
}
