/**
 * The core feature modules as settings shows them, each with the limits this
 * browser puts on it (E1 requirement 8). Later features add their own entry
 * with `registerModuleInfo` from their own UI file.
 */
import { registerModuleInfo } from './slots';

export function registerCoreModules(): void {
  registerModuleInfo({
    id: 'spaces',
    title: 'Spaces',
    description: 'Named groups of tabs, so you only see the tabs for what you are doing now.',
    limit: (caps) =>
      caps.tabGroups
        ? 'A Space is a set of tab groups in this window: entering a Space collapses the groups of the others. A browser profile cannot be chosen for a Space from inside the browser; the Lifeboat app can do that.'
        : 'This browser has no tab groups, so each Space is its own window.',
  });
  registerModuleInfo({
    id: 'sidebar',
    title: 'Favorites, pinned tabs and folders',
    description: 'One vertical list of the things you use every day, always in the same place.',
    limit: (caps) =>
      caps.sidePanel
        ? 'The list lives in the browser’s side panel. The browser decides which edge the panel sits on and how wide it is, and it cannot float as its own window.'
        : 'This browser has no side panel, so the list opens from the toolbar button or in a tab.',
  });
  registerModuleInfo({
    id: 'autoArchive',
    title: 'Auto-archive',
    description: 'Tabs you have stopped looking at close themselves and stay findable in the archive.',
    limit: () => 'The check runs about once a minute while the browser is open. Time spent with the browser closed still counts, so an overdue tab is archived at the first check after the browser starts.',
  });
  registerModuleInfo({
    id: 'commandBar',
    title: 'Command bar',
    description: 'One shortcut to find any tab, pinned item or archived page, and to run any action.',
    limit: () =>
      'It opens over the page once you allow that below, and in a small window otherwise and on the browser’s own pages. An extension cannot take over the New Tab shortcut or open over other apps; the Lifeboat app can.',
  });
  registerModuleInfo({
    id: 'quickKeys',
    title: 'Quick keys',
    description: 'Copy the address, copy it as a Markdown link, and jump back to the previous tab.',
    limit: () => 'A browser only lets a page write to the clipboard after a key press in that page, so copying asks for one press of Return unless you allow copying below.',
  });
  registerModuleInfo({
    id: 'miniWindow',
    title: 'Mini window',
    description: 'A small temporary window for a link you only want to glance at.',
    requires: ['windows'],
    limit: () => 'It opens from its shortcut or from “Open link in mini window” in the right-click menu. Links clicked in other apps cannot be caught by an extension; the Lifeboat app does that.',
  });
  registerModuleInfo({
    id: 'routing',
    title: 'Link routing',
    description: 'Rules that send new tabs from certain sites to the right Space.',
    limit: () => 'Rules apply by address to every newly opened tab. There are no links from other apps inside a browser, so nothing here uses the fallback: a tab no rule matches stays in the Space it opened in. An extension cannot see which app a link came from, and cannot open a tab in another browser or profile, so rules that need those are kept but only the Lifeboat app applies them.',
  });
  registerModuleInfo({
    id: 'arcImport',
    title: 'Arc import',
    description: 'Bring your Spaces, pinned tabs, folders and favorites over from Arc.',
    limit: () => 'An extension cannot read Arc’s files by itself, so you pick the file.',
  });
  registerModuleInfo({
    id: 'backup',
    title: 'Backup and transfer',
    description: 'All your Lifeboat data in one file that also opens in the Lifeboat app.',
    limit: () => 'The automatic daily backups are kept inside the browser profile, beside the data. Export a file now and then to be safe if the profile is lost.',
  });
}
