/** The manifest: exact permissions (build document section 8), commands from the registry, and the two targets. */
import { describe, expect, it } from 'vitest';
import { COMMANDS, commandByManifestName, manifestCommands, manifestName, shortcutParts } from '../../src/core/commands';
import { buildManifest, INSTALL_PERMISSIONS, OPTIONAL_PERMISSIONS } from '../../src/manifest';
import { FEATURES } from '../../src/background/features';
import { PANEL_COMMANDS } from '../../src/background/panel';
import { installFakeBrowser } from '../helpers/fake-chrome';

// A manifest is read loosely here: the tests look at whatever keys a browser would.
// eslint-disable-next-line @typescript-eslint/no-explicit-any
type Manifest = Record<string, any>;
const chromeManifest = buildManifest('chrome', { version: '1.2.3', key: 'KEY' }) as Manifest;
const safariManifest = buildManifest('safari', { version: '1.2.3', key: 'KEY' }) as Manifest;

describe('permissions', () => {
  it('asks at install for exactly the permissions the build document names', () => {
    // "commands" in the document's list is the manifest key of that name; it is not a permission string.
    expect([...chromeManifest.permissions].sort()).toEqual(['alarms', 'contextMenus', 'sidePanel', 'storage', 'tabGroups', 'tabs', 'unlimitedStorage']);
    expect(chromeManifest.commands).toBeDefined();
    expect(INSTALL_PERMISSIONS).toHaveLength(7);
  });

  it('holds no host access and no content scripts at install: the core never sees page content', () => {
    expect(chromeManifest.host_permissions).toBeUndefined();
    expect(chromeManifest.content_scripts).toBeUndefined();
    expect(chromeManifest.optional_host_permissions).toEqual(['*://*/*']);
    for (const manifest of [chromeManifest, safariManifest]) {
      expect(JSON.stringify(manifest.permissions)).not.toMatch(/<all_urls>|\*:\/\//);
    }
  });

  it('keeps everything else optional, to be asked on first use', () => {
    expect([...chromeManifest.optional_permissions].sort()).toEqual([...OPTIONAL_PERMISSIONS].sort());
    for (const needed of ['scripting', 'userScripts', 'nativeMessaging', 'downloads']) expect(chromeManifest.optional_permissions).toContain(needed);
    expect(chromeManifest.permissions.filter((p: string) => chromeManifest.optional_permissions.includes(p))).toEqual([]);
  });

  it('never runs in private windows and allows no network connection or remote code', () => {
    expect(chromeManifest.incognito).toBe('not_allowed');
    const csp: string = chromeManifest.content_security_policy.extension_pages;
    expect(csp).toContain("connect-src 'none'");
    expect(csp).toContain("script-src 'self'");
    expect(csp).not.toMatch(/https?:/);
    expect(csp).not.toContain('unsafe-eval');
  });
});

describe('the two targets', () => {
  it('Chrome: side panel, a fixed key, a classic service worker', () => {
    expect(chromeManifest.manifest_version).toBe(3);
    expect(chromeManifest.side_panel).toEqual({ default_path: 'sidepanel.html' });
    expect(chromeManifest.action.default_popup).toBeUndefined();
    expect(chromeManifest.key).toBe('KEY');
    expect(chromeManifest.background).toEqual({ service_worker: 'service-worker.js' });
    expect(chromeManifest.version).toBe('1.2.3');
  });

  it('Safari: the same code with no side panel, tab groups, user scripts, downloads or favicon store', () => {
    expect(safariManifest.side_panel).toBeUndefined();
    expect(safariManifest.key).toBeUndefined();
    expect(safariManifest.action.default_popup).toBe('sidepanel.html?surface=popup');
    for (const missing of ['sidePanel', 'tabGroups', 'userScripts', 'downloads', 'favicon']) {
      expect(safariManifest.permissions).not.toContain(missing);
      expect(safariManifest.optional_permissions).not.toContain(missing);
    }
    expect(safariManifest.permissions).toEqual(expect.arrayContaining(['tabs', 'storage', 'unlimitedStorage', 'alarms', 'contextMenus']));
    // The same commands, less the ones for Split View, which Safari does not have.
    const withoutSplit = Object.fromEntries(Object.entries(chromeManifest.commands as Record<string, unknown>).filter(([name]) => !name.startsWith('split.') && name !== 'peek.split'));
    expect(safariManifest.commands).toEqual(withoutSplit);
    expect(safariManifest.browser_specific_settings.safari.strict_min_version).toBeDefined();
  });

  it('a store package has no key', () => {
    expect(buildManifest('chrome', { version: '1.0.0' })).not.toHaveProperty('key');
  });
});

describe('the command registry', () => {
  it('every command is registered once, and the manifest is generated from it', () => {
    const ids = COMMANDS.map((c) => c.id);
    expect(new Set(ids).size).toBe(ids.length);
    const inManifest = Object.keys(manifestCommands());
    expect(inManifest.sort()).toEqual(COMMANDS.filter((c) => !c.perSpace && !c.perTab).map(manifestName).sort());
    expect(chromeManifest.commands).toEqual(manifestCommands());
    for (const name of inManifest) expect(commandByManifestName(name)).toBeDefined();
  });

  it('suggests at most four shortcuts, each with Ctrl, Alt or Command, as the browser requires', () => {
    const suggested = Object.values(manifestCommands()).filter((c) => c.suggested_key);
    expect(suggested.length).toBeLessThanOrEqual(4);
    for (const command of suggested) expect(command.suggested_key!.default).toMatch(/^(Ctrl|Alt|Command|MacCtrl)\+/);
    const keys = suggested.map((c) => c.suggested_key!.default);
    expect(new Set(keys).size).toBe(keys.length);
  });

  it('the Safari build has no Split View command to bind a key to, and keeps every other command (E3 requirement 4)', () => {
    const safari = Object.keys(buildManifest('safari', { version: '1.0.0' }).commands as Record<string, unknown>);
    const chrome = Object.keys(buildManifest('chrome', { version: '1.0.0' }).commands as Record<string, unknown>);
    expect(safari.filter((name) => name.startsWith('split.') || name === 'peek.split')).toEqual([]);
    expect(chrome.filter((name) => name.startsWith('split.') || name === 'peek.split').sort()).toEqual(['peek.split', 'split.openLink', 'split.pin', 'split.remove', 'split.swap', 'split.withPrevious']);
    expect(chrome.filter((name) => !safari.includes(name)).every((name) => name.startsWith('split.') || name === 'peek.split')).toBe(true);
    expect(safari).toEqual(expect.arrayContaining(['peek.expand', 'peek.close', 'boosts.open', 'boosts.zap', 'media.playPause', 'pairing.open']));
  });

  it('includes every command the build document lists, and the three quick keys', () => {
    const ids = new Set(COMMANDS.map((c) => c.id));
    for (const id of ['space.switch', 'space.new', 'tab.pin', 'tab.unpin', 'sidebar.clear', 'sidebar.toggle', 'archive.open', 'settings.open', 'tab.copyUrl', 'tab.copyMarkdownLink', 'tab.switchToPrevious', 'commandBar.open', 'miniWindow.new']) {
      expect(ids.has(id), id).toBe(true);
    }
  });

  it('every command has exactly one handler in a feature module of the same module id', () => {
    installFakeBrowser();
    for (const command of COMMANDS) {
      const owners = FEATURES.filter((feature) => feature.commands?.[command.id]);
      expect(owners.map((f) => f.id), command.id).toEqual([command.module]);
    }
    const known = new Set(COMMANDS.map((c) => c.id));
    for (const feature of FEATURES) for (const id of Object.keys(feature.commands ?? {})) expect(known.has(id), id).toBe(true);
    for (const id of Object.keys(PANEL_COMMANDS)) expect(known.has(id), id).toBe(true);
  });

  it('shows shortcuts key by key, in both ways browsers write them', () => {
    expect(shortcutParts('Ctrl+Shift+K')).toEqual(['Ctrl', 'Shift', 'K']);
    expect(shortcutParts('⇧⌘K')).toEqual(['⇧', '⌘', 'K']);
    expect(shortcutParts('')).toEqual([]);
  });
});
