/**
 * The one place that answers "can this browser do X?" (build document section
 * 8, "Capability checks"). Every answer comes from looking for the API itself,
 * never from the browser's name, so a browser that gains a feature gets it
 * without a code change and one that lacks it has the feature hidden or
 * labelled (constitution 5).
 *
 * Feature modules import `capabilities()` and nothing else. The ESLint rule
 * `no-restricted-syntax` in eslint.config.js forbids reading the user agent
 * anywhere outside src/platform/browser-id.ts.
 */

export interface Capabilities {
  /** The browser has a side panel an extension can live in (chrome.sidePanel). */
  sidePanel: boolean;
  /** The side panel can be closed from code (Chrome 141 and later). */
  sidePanelClose: boolean;
  /** Tab groups can be read and changed (chrome.tabGroups and tabs.group). */
  tabGroups: boolean;
  /** The browser's own Split View can be driven (tabs.createSplit, Chrome 155 and later). */
  splitView: boolean;
  /**
   * The user-scripts API exists in this browser. Whether it may be used right
   * now also depends on a permission and on the user's own "Allow User
   * Scripts" switch: ask `userScriptsAvailable()` for that.
   */
  userScripts: boolean;
  /** Tabs can be moved within and between windows (tabs.move). */
  tabsMove: boolean;
  /** Windows can be created from code, which the mini window and per-window Spaces need. */
  windows: boolean;
  /** Storage that lasts for the browser session only (storage.session). */
  sessionStorage: boolean;
  /** Entries can be added to the page's right-click menu. */
  contextMenus: boolean;
  /** Keyboard shortcuts can be registered with the browser. */
  commands: boolean;
  /** The browser offers its own favicon cache to extensions (the `favicon` permission). */
  favicons: boolean;
  /** Scripts can be injected on demand, once the user allows it (optional `scripting`). */
  scripting: boolean;
  /** A native app can be talked to (optional `nativeMessaging`), for pairing. */
  nativeMessaging: boolean;
  /** Files can be saved through the downloads API (optional `downloads`). */
  downloads: boolean;
  /** Alarms can wake the service worker. */
  alarms: boolean;
  /** The browser's bookmarks can be searched, once the user allows it (optional `bookmarks`). */
  bookmarks: boolean;
  /** The browser's history can be searched, once the user allows it (optional `history`). */
  history: boolean;
}

type Loose = Record<string, unknown> | undefined;

function api(): Record<string, Loose> {
  return (globalThis as unknown as { chrome?: Record<string, Loose> }).chrome ?? {};
}

function has(namespace: string, member: string): boolean {
  return typeof api()[namespace]?.[member] === 'function';
}

/** A permission the manifest lists as optional, or already holds. */
function declared(permission: string): boolean {
  try {
    const manifest = (api().runtime?.getManifest as (() => chrome.runtime.Manifest) | undefined)?.();
    if (!manifest) return false;
    const lists = [manifest.permissions, manifest.optional_permissions] as (string[] | undefined)[];
    return lists.some((list) => list?.includes(permission));
  } catch {
    return false;
  }
}

/** Looks at the browser as it is right now. Cheap; call it wherever a decision is made. */
export function capabilities(): Capabilities {
  return {
    sidePanel: has('sidePanel', 'open') && has('sidePanel', 'setPanelBehavior'),
    sidePanelClose: has('sidePanel', 'close'),
    tabGroups: has('tabGroups', 'query') && has('tabGroups', 'update') && has('tabs', 'group'),
    splitView: has('tabs', 'createSplit') && has('tabs', 'unsplit'),
    userScripts: declared('userScripts'),
    tabsMove: has('tabs', 'move'),
    windows: has('windows', 'create') && has('windows', 'update'),
    sessionStorage: typeof (api().storage?.session as Loose)?.get === 'function',
    contextMenus: has('contextMenus', 'create'),
    commands: has('commands', 'getAll'),
    favicons: declared('favicon'),
    scripting: declared('scripting'),
    nativeMessaging: declared('nativeMessaging'),
    downloads: declared('downloads'),
    alarms: has('alarms', 'create'),
    bookmarks: declared('bookmarks'),
    history: declared('history'),
  };
}

/**
 * Whether user scripts can run right now: the permission is granted and the
 * user has turned on the browser's own switch. This is the check Chrome
 * documents: the call throws when either is missing.
 */
export async function userScriptsAvailable(): Promise<boolean> {
  try {
    const userScripts = api().userScripts as { getScripts?: () => Promise<unknown> } | undefined;
    if (typeof userScripts?.getScripts !== 'function') return false;
    await userScripts.getScripts();
    return true;
  } catch {
    return false;
  }
}

/**
 * How this build reaches the Lifeboat app (shared/schema/pairing-protocol.md):
 * through a long-lived port to a native messaging host, or, in the build that
 * ships inside the app for Safari, by single messages to the app's own handler
 * with a poll for what the app has queued. The answer comes from the
 * extension's own manifest, which is what differs between the two builds;
 * null means this build cannot pair at all.
 */
export type NativeTransport = 'port' | 'poll';

export function nativeTransport(): NativeTransport | null {
  if (!declared('nativeMessaging')) return null;
  try {
    const manifest = (api().runtime?.getManifest as (() => Record<string, unknown>) | undefined)?.();
    const specific = manifest?.browser_specific_settings as { safari?: unknown } | undefined;
    return specific?.safari ? 'poll' : 'port';
  } catch {
    return null;
  }
}

/** How Spaces are laid out in this browser with these settings. */
export type SpaceLayout = 'groups' | 'windows';

/**
 * A Space is a set of tab groups in one window, unless the user asked for a
 * window per Space or the browser has no tab groups (E1 requirement 3).
 */
export function spaceLayout(spacePerWindow: boolean | undefined, caps: Capabilities = capabilities()): SpaceLayout {
  return caps.tabGroups && !spacePerWindow ? 'groups' : 'windows';
}

/** One sentence for settings, beside each feature, wherever this browser falls short. */
export function capabilityNotes(caps: Capabilities = capabilities()): Partial<Record<keyof Capabilities, string>> {
  const notes: Partial<Record<keyof Capabilities, string>> = {};
  if (!caps.sidePanel) notes.sidePanel = 'This browser has no side panel, so the sidebar opens from the toolbar button or in a tab.';
  if (!caps.tabGroups) notes.tabGroups = 'This browser has no tab groups, so each Space is its own window.';
  if (!caps.tabsMove) notes.tabsMove = 'This browser cannot move tabs, so a tab sent to another Space is reopened there.';
  if (!caps.splitView) notes.splitView = 'This browser has no Split View an extension can drive.';
  if (!caps.userScripts) notes.userScripts = 'This browser does not run user-written scripts from extensions.';
  if (!caps.favicons) notes.favicons = 'This browser does not share site icons with extensions, so a letter is shown.';
  if (!caps.commands) notes.commands = 'This browser does not let extensions register keyboard shortcuts.';
  if (!caps.contextMenus) notes.contextMenus = 'This browser does not let extensions add to the right-click menu.';
  if (!caps.downloads) notes.downloads = 'This browser has no downloads API; files are saved with a normal download link.';
  return notes;
}
