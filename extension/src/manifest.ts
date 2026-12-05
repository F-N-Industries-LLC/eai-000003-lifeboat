/**
 * The extension manifest, built from code so that the commands come from the
 * registry and the two targets differ only where a browser forces it.
 *
 * Install-time permissions are fixed by the build document (section 8):
 * sidePanel, tabs, tabGroups, storage, unlimitedStorage, alarms, commands,
 * contextMenus. `commands` is a manifest key and not a permission in any
 * browser's permission list, so it appears as the `commands` key below and not
 * in `permissions`, where browsers would flag it as unknown. Everything else is optional
 * and asked for on first use (src/platform/permissions.ts).
 */
import { manifestCommands } from './core/commands';

export type Target = 'chrome' | 'safari';

/**
 * The oldest Chromium the core runs on: the side panel can be opened from a
 * shortcut (116) and tabs report when they were last used (121). Everything
 * newer (closing the side panel, Split View, user scripts) is feature-detected.
 */
export const MINIMUM_CHROME_VERSION = '121';
/** Safari 18.4 is the first that runs a Developer ID-signed web extension from outside the App Store. */
export const MINIMUM_SAFARI_VERSION = '18.4';

export const INSTALL_PERMISSIONS = ['sidePanel', 'tabs', 'tabGroups', 'storage', 'unlimitedStorage', 'alarms', 'contextMenus'] as const;
export const OPTIONAL_PERMISSIONS = ['activeTab', 'scripting', 'userScripts', 'nativeMessaging', 'downloads', 'favicon', 'clipboardWrite', 'bookmarks', 'history'] as const;

/** APIs Safari does not have (MDN browser-compat-data 8.1.12, read 2026-12-04). */
const SAFARI_MISSING_PERMISSIONS = new Set(['sidePanel', 'tabGroups', 'userScripts', 'downloads', 'favicon', 'bookmarks', 'history']);
/**
 * Safari has no prompt for native messaging: the extension talks only to the
 * app it ships inside, and Apple's documentation has `nativeMessaging` in
 * `permissions` ("Messaging between the app and JavaScript in a Safari web
 * extension", read 2026-12-04). Pairing is still off until the user turns it on.
 */
const SAFARI_INSTALL_ONLY = new Set(['nativeMessaging']);

export interface ManifestOptions {
  version: string;
  /** Base64 public key that fixes the unpacked extension's id. Left out of store packages. */
  key?: string;
  /**
   * For the end-to-end test build only (`node scripts/build.mjs chrome --e2e`):
   * every optional permission and all host access are granted at install,
   * because an automated run cannot answer the browser's permission prompt.
   * Never set for a build a person installs.
   */
  grantOptional?: boolean;
}

const CONTENT_SECURITY_POLICY =
  // No remote code, no network connections of our own (constitution 6), images
  // only from the extension itself (which includes the browser's favicon store).
  "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'";

export function buildManifest(target: Target, options: ManifestOptions): Record<string, unknown> {
  const icons = { 16: 'icons/icon-16.png', 32: 'icons/icon-32.png', 48: 'icons/icon-48.png', 128: 'icons/icon-128.png' };
  const safari = target === 'safari';

  const manifest: Record<string, unknown> = {
    manifest_version: 3,
    name: 'Lifeboat',
    short_name: 'Lifeboat',
    version: options.version,
    description: 'Spaces, a sidebar of pinned tabs and folders, a searchable tab archive and a command bar, on top of the browser you already use.',
    icons,
    // Private and Incognito windows are never listed and never stored.
    incognito: 'not_allowed',
    // One classic script: every supported browser can start it, with no module loading at start-up.
    background: { service_worker: 'service-worker.js' },
    permissions: safari ? [...INSTALL_PERMISSIONS.filter((p) => !SAFARI_MISSING_PERMISSIONS.has(p)), ...SAFARI_INSTALL_ONLY] : [...INSTALL_PERMISSIONS],
    optional_permissions: safari ? OPTIONAL_PERMISSIONS.filter((p) => !SAFARI_MISSING_PERMISSIONS.has(p) && !SAFARI_INSTALL_ONLY.has(p)) : [...OPTIONAL_PERMISSIONS],
    // Host access is never held up front: one site at a time, when a feature is first used there.
    optional_host_permissions: ['*://*/*'],
    // Safari has no Split View an extension can drive, so its build has no Split commands at all (E3 requirement 4).
    commands: manifestCommands(safari ? ['splitView'] : []),
    content_security_policy: { extension_pages: CONTENT_SECURITY_POLICY },
    // The command bar overlay and the recent-tab picker are these pages in a frame, so they have to be
    // loadable from a page. Each refuses to work in a frame without a fresh ticket from the service worker.
    web_accessible_resources: [{ resources: ['commandbar.html', 'recent.html'], matches: ['*://*/*'] }],
  };

  if (options.grantOptional) {
    manifest.permissions = [...(manifest.permissions as string[]), ...(manifest.optional_permissions as string[])];
    manifest.host_permissions = manifest.optional_host_permissions;
    delete manifest.optional_permissions;
    delete manifest.optional_host_permissions;
  }

  if (safari) {
    // No side panel in Safari: the sidebar opens from the toolbar button as a
    // popup, and "Open in a tab" inside it gives the full-height page.
    manifest.action = { default_title: 'Lifeboat', default_icon: icons, default_popup: 'sidepanel.html?surface=popup' };
    manifest.browser_specific_settings = { safari: { strict_min_version: MINIMUM_SAFARI_VERSION } };
  } else {
    manifest.minimum_chrome_version = MINIMUM_CHROME_VERSION;
    manifest.action = { default_title: 'Show or hide the Lifeboat sidebar', default_icon: icons };
    manifest.side_panel = { default_path: 'sidepanel.html' };
    if (options.key) manifest.key = options.key;
  }
  return manifest;
}
