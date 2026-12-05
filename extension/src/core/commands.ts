/**
 * The command registry. Every action in the extension is declared here once,
 * and three places read it (F7 requirement 5, constitution 10):
 *   - src/manifest.ts turns it into the manifest's `commands`, which is what
 *     makes each one a shortcut the user can rebind in the browser;
 *   - the command bar lists it under "Actions";
 *   - the settings view shows it with its current shortcut.
 *
 * The ids are the canonical ones of shared/schema/commands.json, which every
 * Lifeboat product uses, because they are the keys of `settings.shortcuts` in
 * the shared backup file. Two entries exist only as command-bar rows listed
 * once per Space (`space.switch`, beside the canonical `space.switch1` to
 * `space.switch9`) and never as a shortcut.
 *
 * To add a command: add an entry to COMMANDS, then give it a handler in a
 * feature module's `commands` map (src/background/feature.ts).
 */
import type { Capabilities } from '../platform/capabilities';
import type { ModuleId, Settings } from './model';
import { isModuleOn } from './model';

export interface CommandDef {
  /** Stable id, also the key under `settings.shortcuts`. */
  id: string;
  /** What the command bar and settings show. */
  title: string;
  /** The feature module it belongs to; switching the module off hides it. */
  module: ModuleId;
  /** Extra words the command bar matches on. */
  keywords?: string;
  /** Suggested shortcut. The browser accepts at most four across the extension. */
  suggestedKey?: { default: string; mac?: string };
  /** The browser's built-in command this one rides on, instead of a name of its own. */
  manifestName?: '_execute_action';
  /** Capabilities the browser must have; otherwise the command is hidden (constitution 5). */
  requires?: (keyof Capabilities)[];
  /** Left out of the command bar, for commands that only make sense as a key press. */
  hiddenInCommandBar?: boolean;
  /** The command acts on one Space; the command bar lists it once per Space. */
  perSpace?: boolean;
  /** The command needs a second tab; the command bar lists it once per other open tab of the window. */
  perTab?: boolean;
}

const SPACE_NUMBERS = [1, 2, 3, 4, 5, 6, 7, 8, 9] as const;

export const COMMANDS: readonly CommandDef[] = [
  {
    id: 'sidebar.toggle',
    title: 'Show or hide the sidebar',
    module: 'sidebar',
    keywords: 'side panel',
    suggestedKey: { default: 'Alt+S' },
    manifestName: '_execute_action',
  },
  {
    id: 'commandBar.open',
    title: 'Open the command bar',
    module: 'commandBar',
    keywords: 'search find',
    suggestedKey: { default: 'Ctrl+Shift+K', mac: 'Command+Shift+K' },
    hiddenInCommandBar: true,
  },
  {
    id: 'tab.copyUrl',
    title: 'Copy the address of this tab',
    module: 'quickKeys',
    keywords: 'copy url link',
    suggestedKey: { default: 'Alt+Shift+C' },
  },
  {
    id: 'miniWindow.new',
    title: 'Open a mini window',
    module: 'miniWindow',
    keywords: 'little small popup new',
    suggestedKey: { default: 'Alt+Shift+N' },
    requires: ['windows'],
  },
  { id: 'tab.copyMarkdownLink', title: 'Copy this tab as a Markdown link', module: 'quickKeys', keywords: 'copy url md' },
  { id: 'tab.switchToPrevious', title: 'Switch to the previously used tab', module: 'quickKeys', keywords: 'recent last back' },
  { id: 'miniWindow.openInSpace', title: 'Open this mini window’s page in the current Space', module: 'miniWindow', keywords: 'keep move', requires: ['windows'] },
  { id: 'space.next', title: 'Go to the next Space', module: 'spaces', keywords: 'switch' },
  { id: 'space.previous', title: 'Go to the previous Space', module: 'spaces', keywords: 'switch' },
  ...SPACE_NUMBERS.map(
    (n): CommandDef => ({ id: `space.switch${n}`, title: `Go to Space ${n}`, module: 'spaces', hiddenInCommandBar: true }),
  ),
  { id: 'space.switch', title: 'Switch to Space', module: 'spaces', perSpace: true },
  { id: 'space.new', title: 'New Space', module: 'spaces', keywords: 'create add' },
  { id: 'space.edit', title: 'Edit the current Space', module: 'spaces', keywords: 'rename colour color icon' },
  { id: 'space.delete', title: 'Delete the current Space', module: 'spaces', keywords: 'remove' },
  { id: 'tab.moveToSpace', title: 'Move this tab to Space', module: 'spaces', perSpace: true },
  { id: 'tab.pin', title: 'Pin this tab', module: 'sidebar', keywords: 'keep save' },
  { id: 'tab.unpin', title: 'Unpin this tab', module: 'sidebar', keywords: 'remove' },
  { id: 'tab.addToFavorites', title: 'Add this tab to Favorites', module: 'sidebar', keywords: 'star favourite' },
  { id: 'tab.close', title: 'Close this tab', module: 'sidebar', keywords: 'archive' },
  { id: 'tab.returnToPinnedAddress', title: 'Return this tab to its pinned address', module: 'sidebar', keywords: 'reset back home' },
  { id: 'sidebar.clear', title: 'Clear open tabs in this Space', module: 'sidebar', keywords: 'archive close tidy' },
  { id: 'sidebar.newFolder', title: 'New folder', module: 'sidebar', keywords: 'create add' },
  { id: 'edit.undo', title: 'Undo', module: 'sidebar', keywords: 'restore bring back' },
  { id: 'archive.open', title: 'Open the archive', module: 'autoArchive', keywords: 'closed tabs history restore' },
  { id: 'archive.runCheck', title: 'Archive idle tabs now', module: 'autoArchive', keywords: 'auto tidy close' },
  { id: 'archive.clear', title: 'Clear the archive', module: 'autoArchive', keywords: 'delete empty' },
  { id: 'routing.open', title: 'Open link routing', module: 'routing', keywords: 'rules air traffic control' },
  { id: 'settings.open', title: 'Open Lifeboat settings', module: 'sidebar', keywords: 'preferences options' },
  { id: 'shortcuts.open', title: 'Open shortcut settings', module: 'sidebar', keywords: 'keyboard keys rebind', requires: ['commands'] },
  { id: 'arcImport.start', title: 'Import from Arc', module: 'arcImport', keywords: 'storablesidebar migrate' },
  { id: 'backup.export', title: 'Export a backup', module: 'backup', keywords: 'save file transfer' },
  { id: 'backup.import', title: 'Import a backup', module: 'backup', keywords: 'restore file transfer merge replace' },

  // Peek (E2)
  { id: 'peek.expand', title: 'Open the Peek preview as a tab', module: 'peek', keywords: 'expand keep full', requires: ['windows'] },
  { id: 'peek.split', title: 'Open the Peek preview beside this page', module: 'peek', keywords: 'split side', requires: ['windows', 'splitView'] },
  { id: 'peek.close', title: 'Close the Peek preview', module: 'peek', keywords: 'dismiss', requires: ['windows'] },

  // Split View (E3). Hidden entirely where the browser has no Split View an extension can drive.
  { id: 'split.with', title: 'Split with', module: 'splitView', keywords: 'side by side pair', requires: ['splitView'], perTab: true },
  { id: 'split.withPrevious', title: 'Split with the previously used tab', module: 'splitView', keywords: 'side by side pair recent', requires: ['splitView'] },
  { id: 'split.openLink', title: 'Open the focused link in Split View', module: 'splitView', keywords: 'side by side', requires: ['splitView'] },
  { id: 'split.remove', title: 'Unsplit', module: 'splitView', keywords: 'separate split view', requires: ['splitView'] },
  { id: 'split.swap', title: 'Swap the sides of this split', module: 'splitView', keywords: 'switch left right', requires: ['splitView'] },
  { id: 'split.pin', title: 'Pin this split pair', module: 'splitView', keywords: 'keep save', requires: ['splitView'] },

  // Boosts (E4)
  { id: 'boosts.open', title: 'Boost this site', module: 'boosts', keywords: 'style css restyle theme font' },
  { id: 'boosts.zap', title: 'Zap an element on this page', module: 'boosts', keywords: 'hide remove banner declutter' },
  { id: 'boosts.restore', title: 'Restore zapped elements on this site', module: 'boosts', keywords: 'show unhide undo zap' },
  { id: 'boosts.disableAll', title: 'Switch all Boosts off', module: 'boosts', keywords: 'disable pause' },
  { id: 'boosts.enableAll', title: 'Switch all Boosts on', module: 'boosts', keywords: 'enable resume back' },

  // Media controls (E5)
  { id: 'media.playPause', title: 'Play or pause what is playing', module: 'media', keywords: 'music video sound toggle' },
  { id: 'media.mute', title: 'Mute or unmute what is playing', module: 'media', keywords: 'silence sound' },
  { id: 'media.next', title: 'Next track', module: 'media', keywords: 'skip forward' },
  { id: 'media.previous', title: 'Previous track', module: 'media', keywords: 'skip back' },
  { id: 'media.jump', title: 'Go to the tab that is playing', module: 'media', keywords: 'music video sound find' },
  { id: 'media.pictureInPicture', title: 'Picture in picture for the playing video', module: 'media', keywords: 'pip float' },

  // Pairing (E6)
  { id: 'pairing.open', title: 'Pair with the Lifeboat app', module: 'pairing', keywords: 'connect mac windows desktop', requires: ['nativeMessaging'] },
];

export function findCommand(id: string): CommandDef | undefined {
  return COMMANDS.find((command) => command.id === id);
}

/** The name a command has in the manifest and in chrome.commands. */
export function manifestName(command: CommandDef): string {
  return command.manifestName ?? command.id;
}

export function commandByManifestName(name: string): CommandDef | undefined {
  return COMMANDS.find((command) => manifestName(command) === name);
}

/** Commands this browser can carry out, with the user's modules applied. */
export function availableCommands(settings: Settings, caps: Capabilities): CommandDef[] {
  return COMMANDS.filter(
    (command) =>
      isModuleOn(settings, command.module) &&
      (command.module !== 'miniWindow' || settings.miniWindowEnabled !== false) &&
      (command.requires ?? []).every((capability) => caps[capability]),
  );
}

/**
 * The `commands` object of the manifest, generated from the registry. `lacking`
 * names what the target browser is known not to have at all (the Safari build
 * has no Split View): commands that need it are left out of that build, so
 * they are not offered a shortcut there either.
 */
export function manifestCommands(lacking: readonly (keyof Capabilities)[] = []): Record<string, { description: string; suggested_key?: { default: string; mac?: string } }> {
  const out: Record<string, { description: string; suggested_key?: { default: string; mac?: string } }> = {};
  for (const command of COMMANDS) {
    if (command.perSpace || command.perTab) continue; // Listed once per Space or per tab in the command bar; not a single key.
    if ((command.requires ?? []).some((capability) => lacking.includes(capability))) continue;
    out[manifestName(command)] = {
      description: command.title,
      ...(command.suggestedKey ? { suggested_key: command.suggestedKey } : {}),
    };
  }
  return out;
}

/**
 * Turns the browser's way of writing a shortcut ("⌘⇧K", "Ctrl+Shift+K") into
 * the keys shown in settings and the command bar.
 */
export function shortcutParts(shortcut: string | undefined | null): string[] {
  if (!shortcut) return [];
  if (shortcut.includes('+')) return shortcut.split('+').map((part) => part.trim()).filter(Boolean);
  // macOS reports symbols run together, for example "⇧⌘K".
  return [...shortcut];
}
