/** What the command bar lists, and in what order (F7). */
import { describe, expect, it } from 'vitest';
import { COMMANDS } from '../../src/core/commands';
import type { Result, ResultSources } from '../../src/ui/commandbar/results';
import { buildResults, GROUP_ORDER, groupResults } from '../../src/ui/commandbar/results';
import { addTab, ALL_CAPS, archiveEntry, NOW, scene, WINDOW } from './fixtures';

function sources(overrides: Partial<ResultSources> = {}): ResultSources & ReturnType<typeof scene> {
  const made = scene();
  return {
    ...made,
    archive: [archiveEntry(1, { title: 'Boat hire prices', url: 'https://boats.example.net/hire' }), archiveEntry(2, { title: 'News digest', spaceName: 'Work' })],
    caps: ALL_CAPS,
    origin: { tabId: made.tab('https://news.example.com/today').id, windowId: WINDOW },
    shortcuts: { 'quickKeys.copyUrl': '⌥⇧C', 'miniWindow.open': 'Alt+Shift+N' },
    ...overrides,
  };
}

const groupsOf = (results: Result[]): string[] => [...new Set(results.map((result) => result.group))];
const titles = (results: Result[], group: string): string[] => results.filter((result) => result.group === group).map((result) => result.title);

describe('command bar results', () => {
  it('come in the documented order: open tabs, favorites and pinned, archive, actions, then the web', () => {
    const results = buildResults('e', sources());
    expect(groupsOf(results)).toEqual(['tabs', 'items', 'archive', 'actions', 'web']);
    expect(groupsOf(results)).toEqual([...GROUP_ORDER]);
    expect(groupResults(results).map((section) => section.title)).toEqual(['Open tabs', 'Favorites and pinned', 'Archive', 'Actions', 'Web']);
    // Never interleaved.
    const order = results.map((result) => GROUP_ORDER.indexOf(result.group));
    expect(order).toEqual([...order].sort((a, b) => a - b));
  });

  it('with nothing typed lists other open tabs most recently used first, then closed items and actions; no archive, no web', () => {
    const results = buildResults('', sources());
    expect(groupsOf(results)).toEqual(['tabs', 'items', 'actions']);
    // The tab the bar was opened from is not offered as a place to go.
    expect(titles(results, 'tabs')).toEqual(['Inbox (3)', 'boats - Search', 'Weather', 'Chat']);
    expect(titles(results, 'items')).toEqual(['Calendar', 'Roadmap', 'Goals', 'Tracker', 'Recipes']);
  });

  it('finds an open tab by title or address, and jumps to it rather than opening another', () => {
    const made = sources();
    const [first] = buildResults('boats', made);
    expect(first).toMatchObject({ group: 'tabs', title: 'boats - Search', action: { do: 'focusTab', tabId: made.tab('https://search.example.com/?q=boats').id } });
    const byAddress = buildResults('weather.example', made);
    expect(byAddress[0]).toMatchObject({ group: 'tabs', title: 'Weather', detail: 'weather.example.org · Home' });
  });

  it('says where a result lives in words a person can use', () => {
    const made = sources();
    addTab(made.live, { url: 'chrome://settings/', title: 'Settings', spaceId: made.work.id });
    addTab(made.live, { url: 'chrome-extension://abcdefghijklmnop/options.html', title: 'Some options', spaceId: made.work.id });
    addTab(made.live, { url: '', title: 'New tab', spaceId: null });
    const details = Object.fromEntries(buildResults('', made, { tabs: 50, items: 0, archive: 0, actions: 0 }).map((result) => [result.title, result.detail]));
    expect(details).toMatchObject({ Settings: 'chrome://settings · Work', 'Some options': 'Extension page · Work', 'New tab': '', Weather: 'weather.example.org · Home' });
  });

  it('lists a favorite or pinned item under its item only while it has no open tab', () => {
    const made = sources();
    const results = buildResults('mail', made);
    // Mail is open: it is found once, as the open tab.
    expect(titles(results, 'tabs')).toEqual(['Inbox (3)']);
    expect(titles(results, 'items')).toEqual([]);
    const closed = buildResults('tracker', made);
    expect(closed.find((result) => result.group === 'items')).toMatchObject({ title: 'Tracker', detail: 'tracker.example.com · Work', action: { do: 'openItem', itemId: made.items.Tracker?.id } });
    expect(buildResults('calendar', made).find((result) => result.group === 'items')).toMatchObject({ detail: 'calendar.example.com · Favorite' });
  });

  it('searches the archive once something is typed, and restores from it', () => {
    const results = buildResults('boat hire', sources());
    expect(results.find((result) => result.group === 'archive')).toMatchObject({ title: 'Boat hire prices', icon: 'archive', action: { do: 'restore' } });
  });

  it('ends with Open the address when the text reads as one, then Search the web', () => {
    const made = sources();
    made.doc.settings.searchEngine = 'https://search.example.com/find?q=%s';
    const address = buildResults('docs.example.org/guide', made).filter((result) => result.group === 'web');
    expect(address.map((result) => result.action)).toEqual([
      { do: 'openAddress', url: 'https://docs.example.org/guide' },
      { do: 'openAddress', url: 'https://search.example.com/find?q=docs.example.org%2Fguide' },
    ]);
    const words = buildResults('how to tie a bowline', made);
    expect(words[words.length - 1]).toMatchObject({ key: 'web-search', title: 'Search the web for “how to tie a bowline”', detail: 'search.example.com' });
    expect(words.filter((result) => result.key === 'web-address')).toEqual([]);
  });

  it('lists every command from the one registry, with the shortcut the browser reports', () => {
    const made = sources();
    const actions = buildResults('', made, { tabs: 0, items: 0, archive: 0, actions: 200 }).filter((result) => result.group === 'actions');
    const ids = new Set(actions.map((result) => (result.action.do === 'command' ? result.action.commandId : '')));
    for (const command of COMMANDS) {
      if (command.hiddenInCommandBar) expect(ids.has(command.id), command.id).toBe(false);
    }
    // Every other command is there, except those that do not apply to this tab.
    const missing = COMMANDS.filter((command) => !command.hiddenInCommandBar && !ids.has(command.id)).map((command) => command.id);
    // No mini window and no Peek preview are open, the tab is not pinned, and this browser has neither Split View nor native messaging.
    expect(missing.sort()).toEqual([
      'miniWindow.openInSpace',
      'pairing.open',
      'peek.close',
      'peek.expand',
      'peek.split',
      'split.openLink',
      'split.pin',
      'split.swap',
      'split.unsplit',
      'split.with',
      'split.withPrevious',
      'tab.returnToPinned',
      'tab.unpin',
    ]);
    expect(actions.find((result) => result.title === 'Copy the address of this tab')?.shortcut).toEqual(['⌥', '⇧', 'C']);
    expect(actions.find((result) => result.title === 'Open a mini window')?.shortcut).toEqual(['Alt', 'Shift', 'N']);
  });

  it('offers per-Space commands once for each other Space', () => {
    const made = sources();
    const results = buildResults('space home', made);
    const actions = titles(results, 'actions');
    expect(actions).toContain('Switch to Space: Home');
    expect(actions).toContain('Move this tab to Space: Home');
    expect(actions).not.toContain('Switch to Space: Work');
    expect(results.find((result) => result.title === 'Switch to Space: Home')?.action).toEqual({ do: 'command', commandId: 'space.switch', spaceId: made.home.id });
  });

  it('offers what fits the tab: unpin and return for a pinned tab, pin for a loose one', () => {
    const made = sources();
    const loose = titles(buildResults('pin', made), 'actions');
    expect(loose).toContain('Pin this tab');
    expect(loose).not.toContain('Unpin this tab');
    const pinned = titles(buildResults('pin', { ...made, origin: { tabId: made.tab('https://mail.example.com/inbox').id, windowId: WINDOW } }), 'actions');
    expect(pinned).toContain('Unpin this tab');
    expect(pinned).toContain('Return this tab to its pinned address');
    expect(pinned).not.toContain('Pin this tab');
  });

  it('hides the commands of a module that is switched off, and of a capability the browser lacks', () => {
    const made = sources();
    made.doc.settings.modules = { miniWindow: false, arcImport: false };
    const off = titles(buildResults('', made, { tabs: 0, items: 0, archive: 0, actions: 200 }), 'actions');
    expect(off).not.toContain('Open a mini window');
    expect(off).not.toContain('Import from Arc');
    const noWindows = titles(buildResults('mini', sources({ caps: { ...ALL_CAPS, windows: false } })), 'actions');
    expect(noWindows).not.toContain('Open a mini window');
  });

  it('matches a command by its extra words', () => {
    expect(titles(buildResults('preferences', sources()), 'actions')).toContain('Open Lifeboat settings');
  });

  it('keeps each group short once something is typed', () => {
    const made = sources();
    for (let i = 0; i < 40; i++) addTab(made.live, { url: `https://docs.example.com/page-${i}`, title: `Docs page ${i}`, spaceId: made.work.id, lastViewed: NOW - i });
    const results = buildResults('docs', { ...made, archive: Array.from({ length: 50 }, (_, i) => archiveEntry(i, { title: `Docs archived ${i}` })) });
    expect(titles(results, 'tabs')).toHaveLength(8);
    expect(titles(results, 'archive')).toHaveLength(5);
    expect(new Set(results.map((result) => result.key)).size).toBe(results.length);
  });

  it('answers within 50 ms with 500 open tabs and 10,000 archived pages', () => {
    const made = sources();
    for (let i = 0; i < 500; i++) addTab(made.live, { url: `https://site-${i % 40}.example.com/page/${i}`, title: `Page ${i} of a long working day`, spaceId: i % 2 ? made.work.id : made.home.id, lastViewed: NOW - i * 1000 });
    const archive = Array.from({ length: 10_000 }, (_, i) => archiveEntry(i));
    const all = { ...made, archive };
    // Warm up once, as the first keystroke would.
    buildResults('p', all);
    const times: number[] = [];
    for (const query of ['pa', 'page 4', 'long day', 'archive 99', 'site-7.example', 'zzzz', '']) {
      const started = performance.now();
      const results = buildResults(query, all);
      times.push(performance.now() - started);
      expect(results.length).toBeGreaterThan(0);
    }
    const worst = Math.max(...times);
    expect(worst, `slowest query took ${worst.toFixed(1)} ms`).toBeLessThan(50);
  });
});
