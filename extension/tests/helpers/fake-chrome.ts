/**
 * A fake of the browser's extension API, faithful enough to run the service
 * worker's real code: tabs, windows, tab groups, storage, alarms, commands,
 * context menus, the side panel and permissions, with the events the real
 * browser fires. This is the "fake driver" of constitution 15.
 *
 * It also models the two things that matter most for crash safety: a failed
 * tab close, and a browser restart that gives every tab, group and window a
 * new id.
 */
import { buildManifest } from '../../src/manifest';

type Listener = (...args: never[]) => unknown;

class FakeEvent<F extends (...args: never[]) => unknown> {
  readonly listeners: F[] = [];
  addListener = (listener: F): void => {
    this.listeners.push(listener);
  };
  removeListener = (listener: F): void => {
    const at = this.listeners.indexOf(listener);
    if (at >= 0) this.listeners.splice(at, 1);
  };
  hasListener = (listener: F): boolean => this.listeners.includes(listener);
  fire(...args: Parameters<F>): unknown[] {
    return [...this.listeners].map((listener) => (listener as Listener)(...(args as never[])));
  }
}

class FakeStorageArea {
  data: Record<string, unknown> = {};
  constructor(
    private readonly name: string,
    private readonly changed: FakeEvent<(changes: Record<string, { oldValue?: unknown; newValue?: unknown }>, area: string) => void>,
  ) {}
  get = async (keys?: string | string[] | null): Promise<Record<string, unknown>> => {
    if (keys === undefined || keys === null) return structuredClone(this.data);
    const out: Record<string, unknown> = {};
    for (const key of Array.isArray(keys) ? keys : [keys]) if (key in this.data) out[key] = structuredClone(this.data[key]);
    return out;
  };
  set = async (items: Record<string, unknown>): Promise<void> => {
    const changes: Record<string, { oldValue?: unknown; newValue?: unknown }> = {};
    for (const [key, value] of Object.entries(items)) {
      const oldValue = this.data[key];
      const newValue = structuredClone(value);
      if (JSON.stringify(oldValue) === JSON.stringify(newValue)) continue;
      changes[key] = { oldValue, newValue };
      this.data[key] = newValue;
    }
    if (Object.keys(changes).length > 0) this.changed.fire(structuredClone(changes), this.name);
  };
  remove = async (keys: string | string[]): Promise<void> => {
    const changes: Record<string, { oldValue?: unknown }> = {};
    for (const key of Array.isArray(keys) ? keys : [keys]) {
      if (key in this.data) {
        changes[key] = { oldValue: this.data[key] };
        delete this.data[key];
      }
    }
    if (Object.keys(changes).length > 0) this.changed.fire(changes, this.name);
  };
  clear = async (): Promise<void> => {
    this.data = {};
  };
}

export interface FakeTab {
  id: number;
  windowId: number;
  index: number;
  url: string;
  pendingUrl?: string;
  title: string;
  active: boolean;
  pinned: boolean;
  highlighted: boolean;
  incognito: boolean;
  groupId: number;
  lastAccessed: number;
  openerTabId?: number;
  audible?: boolean;
  muted?: boolean;
  /** The Split View the tab is in; left out or -1 for none. */
  splitViewId?: number;
}

/** The test's end of a native messaging port: what the extension sent, and a way to answer. */
export interface FakeNativePort {
  host: string;
  sent: unknown[];
  open: boolean;
  /** The native host sends the extension a message. */
  deliver(message: unknown): void;
  /** The native host exits. */
  close(error?: string): void;
}

export interface FakeWindow {
  id: number;
  type: 'normal' | 'popup';
  focused: boolean;
  incognito: boolean;
  left: number;
  top: number;
  width: number;
  height: number;
  /** Tab ids in strip order. */
  tabIds: number[];
}

export interface FakeGroup {
  id: number;
  windowId: number;
  title: string;
  color: string;
  collapsed: boolean;
  shared: boolean;
}

export interface FakeOptions {
  target?: 'chrome' | 'safari';
  /** Remove APIs, to model a browser without them: 'tabGroups', 'sidePanel', 'tabs.move', 'storage.session'. */
  without?: string[];
  /** Add APIs the fake leaves out unless asked: 'splitView' (the browser's own Split View, Chrome 155 and later). */
  with?: string[];
  now?: () => number;
}

export class FakeBrowser {
  readonly tabs = new Map<number, FakeTab>();
  readonly windows = new Map<number, FakeWindow>();
  readonly groups = new Map<number, FakeGroup>();
  readonly alarms = new Map<string, { name: string; periodInMinutes?: number }>();
  readonly menus: { id: string; title: string; contexts: string[]; parentId?: string }[] = [];
  readonly granted = new Set<string>();
  readonly sidePanelOpened: number[] = [];
  readonly injected: { tabId: number; files?: string[]; func?: unknown }[] = [];
  readonly messages: unknown[] = [];
  /** Content scripts registered with the browser, by id. */
  readonly registered = new Map<string, Record<string, unknown>>();
  /** User scripts registered with the browser, by id. */
  readonly userScripts = new Map<string, Record<string, unknown>>();
  /** The browser's own "Allow User Scripts" switch for this extension. */
  userScriptsAllowed = false;
  /**
   * With the switch off, the namespace is there and reading works, but registering fails (Vivaldi
   * 8.3); Chrome hides the namespace instead.
   */
  userScriptsReadableWhenOff = false;
  /** Where a tab made without an index goes: the end of the window (Chrome), or right after the active tab (Vivaldi 8.3). */
  newTabsBesideActive = false;
  /** The browser opens a new tab where it likes, whatever `index` was asked for (Vivaldi 8.3, with `newTabsBesideActive`). */
  ignoresCreateIndex = false;
  /** `tabs.group` for one tab and no group answers with a new id and makes no group (Vivaldi 8.3, Opera 141). */
  noSingleTabGroups = false;
  /** `tabs.group` moves a tab already in that group to the group's end (Vivaldi 8.3); Chrome leaves it where it is. */
  regroupMovesToEnd = false;
  /** Tabs the browser has frozen in the background (Edge 158's sleeping tabs): a script or message sent there gets no answer. */
  readonly frozen = new Set<number>();
  /** What Lifeboat's content script in a tab answers to a message, by tab id. No entry: nothing is listening there. */
  readonly tabScripts = new Map<number, (message: unknown) => unknown>();
  /** Page zoom, by tab id. */
  readonly zoom = new Map<number, number>();
  /** Called when the extension connects to a native host. Null: no host is installed. */
  /** Every permission prompt the extension has caused, in order. */
  readonly permissionRequests: { permissions?: string[]; origins?: string[] }[] = [];
  /** When true, the user answers every permission prompt with no. */
  refusePermissions = false;
  nativeHost: ((port: FakeNativePort) => void) | null = null;
  readonly nativePorts: FakeNativePort[] = [];
  /** Safari: what the containing app answers to one native message. */
  nativeReply: ((message: unknown) => unknown) | null = null;
  readonly nativeMessages: unknown[] = [];
  /** Tab ids the browser will refuse to close. */
  /** The browser's own bookmarks and history, reachable only once the permission is granted, as in a real browser. */
  bookmarkNodes: { id: string; title: string; url?: string }[] = [];
  historyItems: { id: string; title?: string; url?: string; lastVisitTime?: number }[] = [];
  readonly failRemove = new Set<number>();
  /** When true, the browser refuses tab-group changes as if a tab were being dragged. */
  dragging = false;
  /** The size of the screen. When set, a window asked for mostly outside it is refused, as the browser refuses it. */
  screen: { width: number; height: number } | null = null;
  /** When set, script injection fails as it does on the browser's own pages. */
  refuseInjection = false;
  /** What an injected function returns. */
  injectionResult: unknown = true;
  panelBehavior: Record<string, unknown> = {};

  private nextId = 100;
  private readonly without: Set<string>;
  private readonly extras: Set<string>;
  private readonly clock: () => number;
  readonly chrome: typeof chrome;

  readonly events = {
    storageChanged: new FakeEvent<(changes: Record<string, { oldValue?: unknown; newValue?: unknown }>, area: string) => void>(),
    tabCreated: new FakeEvent<(tab: chrome.tabs.Tab) => void>(),
    tabUpdated: new FakeEvent<(tabId: number, change: chrome.tabs.OnUpdatedInfo, tab: chrome.tabs.Tab) => void>(),
    tabActivated: new FakeEvent<(info: { tabId: number; windowId: number }) => void>(),
    tabRemoved: new FakeEvent<(tabId: number, info: { windowId: number; isWindowClosing: boolean }) => void>(),
    tabMoved: new FakeEvent<(tabId: number, info: { windowId: number; fromIndex: number; toIndex: number }) => void>(),
    tabAttached: new FakeEvent<(tabId: number, info: { newWindowId: number; newPosition: number }) => void>(),
    tabDetached: new FakeEvent<(tabId: number, info: { oldWindowId: number; oldPosition: number }) => void>(),
    tabReplaced: new FakeEvent<(added: number, removed: number) => void>(),
    windowCreated: new FakeEvent<(window: chrome.windows.Window) => void>(),
    windowRemoved: new FakeEvent<(windowId: number) => void>(),
    windowFocused: new FakeEvent<(windowId: number) => void>(),
    groupCreated: new FakeEvent<(group: chrome.tabGroups.TabGroup) => void>(),
    groupUpdated: new FakeEvent<(group: chrome.tabGroups.TabGroup) => void>(),
    groupRemoved: new FakeEvent<(group: chrome.tabGroups.TabGroup) => void>(),
    groupMoved: new FakeEvent<(group: chrome.tabGroups.TabGroup) => void>(),
    message: new FakeEvent<(message: unknown, sender: chrome.runtime.MessageSender, sendResponse: (response?: unknown) => void) => unknown>(),
    installed: new FakeEvent<(details: { reason: string }) => void>(),
    startup: new FakeEvent<() => void>(),
    alarm: new FakeEvent<(alarm: { name: string }) => void>(),
    command: new FakeEvent<(command: string, tab?: chrome.tabs.Tab) => void>(),
    menuClicked: new FakeEvent<(info: chrome.contextMenus.OnClickData, tab?: chrome.tabs.Tab) => void>(),
    permissionsAdded: new FakeEvent<(permissions: unknown) => void>(),
    permissionsRemoved: new FakeEvent<(permissions: unknown) => void>(),
  };

  readonly local = new FakeStorageArea('local', this.events.storageChanged);
  readonly session = new FakeStorageArea('session', this.events.storageChanged);

  constructor(options: FakeOptions = {}) {
    this.without = new Set(options.without ?? []);
    this.extras = new Set(options.with ?? []);
    this.clock = options.now ?? (() => Date.now());
    this.chrome = this.build(options.target ?? 'chrome');
  }

  // ───────────────────────────── set-up helpers for tests ─────────────────────────────

  /** The service worker stopped: every listener it added is gone. Storage and tabs are untouched. */
  dropListeners(): void {
    for (const event of Object.values(this.events)) event.listeners.length = 0;
  }

  /** Adds a window with tabs, quietly: as if it had been there before the extension started. */
  seedWindow(urls: string[], options: { type?: 'normal' | 'popup'; focused?: boolean; incognito?: boolean } = {}): FakeWindow {
    const id = this.nextId++;
    const win: FakeWindow = { id, type: options.type ?? 'normal', focused: options.focused ?? this.windows.size === 0, incognito: options.incognito ?? false, left: 0, top: 0, width: 1280, height: 800, tabIds: [] };
    this.windows.set(id, win);
    if (win.focused) for (const other of this.windows.values()) if (other.id !== id) other.focused = false;
    urls.forEach((url, index) => {
      const tab = this.makeTab(win, url);
      tab.active = index === 0;
    });
    this.reindex(win);
    return win;
  }

  tabsIn(windowId: number): FakeTab[] {
    return (this.windows.get(windowId)?.tabIds ?? []).map((id) => this.tabs.get(id) as FakeTab);
  }

  activeTab(windowId: number): FakeTab | undefined {
    return this.tabsIn(windowId).find((tab) => tab.active);
  }

  /**
   * The browser gives a group a new id and drops its name, and says nothing (Vivaldi 8.3 does this
   * when it rearranges its tab stacks). Returns the new id.
   */
  rekeyGroupSilently(groupId: number): number {
    const group = this.groups.get(groupId);
    if (!group) throw new Error(`No group with id: ${groupId}.`);
    const id = this.nextId++;
    this.groups.delete(groupId);
    this.groups.set(id, { ...group, id, title: '' });
    for (const tab of this.tabs.values()) if (tab.groupId === groupId) tab.groupId = id;
    return id;
  }

  groupsIn(windowId: number): FakeGroup[] {
    return [...this.groups.values()].filter((group) => group.windowId === windowId);
  }

  tabsInGroup(groupId: number): FakeTab[] {
    return [...this.tabs.values()].filter((tab) => tab.groupId === groupId).sort((a, b) => a.index - b.index);
  }

  /** The user opens a tab themselves (a link, Cmd+T). Fires the events the browser would. */
  userOpensTab(windowId: number, url: string, options: { active?: boolean; groupId?: number; openerTabId?: number } = {}): FakeTab {
    const win = this.windows.get(windowId) as FakeWindow;
    const tab = this.makeTab(win, url);
    if (options.groupId !== undefined) tab.groupId = options.groupId;
    // A link that opens a new tab: the browser says which tab it came from, and the new tab joins that tab's group.
    if (options.openerTabId !== undefined) {
      tab.openerTabId = options.openerTabId;
      tab.pendingUrl = url;
    }
    this.reindex(win);
    this.events.tabCreated.fire(this.toTab(tab));
    if (options.active ?? true) this.activate(tab);
    return tab;
  }

  /** The page finishes loading and reports its title. */
  userNavigates(tabId: number, url: string, title?: string): void {
    const tab = this.tabs.get(tabId) as FakeTab;
    tab.url = url;
    delete tab.pendingUrl;
    this.events.tabUpdated.fire(tabId, { url }, this.toTab(tab));
    if (title !== undefined) {
      tab.title = title;
      this.events.tabUpdated.fire(tabId, { title }, this.toTab(tab));
    }
  }

  userActivates(tabId: number): void {
    this.activate(this.tabs.get(tabId) as FakeTab);
  }

  userClosesTab(tabId: number): void {
    this.closeTab(tabId, false);
  }

  userClosesWindow(windowId: number): void {
    this.closeWindow(windowId);
  }

  userFocusesWindow(windowId: number): void {
    this.focusWindow(windowId);
  }

  /** The user presses a shortcut. `tab` defaults to the active tab of the focused window. */
  pressCommand(name: string): void {
    const focused = [...this.windows.values()].find((win) => win.focused);
    const tab = focused ? this.activeTab(focused.id) : undefined;
    this.events.command.fire(name, tab ? this.toTab(tab) : undefined);
  }

  clickMenu(menuItemId: string, info: Partial<chrome.contextMenus.OnClickData>, tabId?: number): void {
    const tab = tabId !== undefined ? this.tabs.get(tabId) : undefined;
    this.events.menuClicked.fire({ menuItemId, editable: false, pageUrl: tab?.url ?? '', ...info } as chrome.contextMenus.OnClickData, tab ? this.toTab(tab) : undefined);
  }

  fireAlarm(name: string): void {
    this.events.alarm.fire({ name });
  }

  /**
   * The browser quits and starts again with its session restored: the same
   * windows, tabs and groups come back, every one with a new id, and session
   * storage is empty. The extension's own storage is untouched.
   */
  restart(options: { restore?: boolean } = {}): void {
    const restore = options.restore ?? true;
    const windows = [...this.windows.values()];
    const tabs = new Map(this.tabs);
    const groups = new Map(this.groups);
    this.windows.clear();
    this.tabs.clear();
    this.groups.clear();
    this.session.data = {};
    this.nextId += 1000;
    if (!restore) {
      this.seedWindow(['chrome://newtab/']);
      return;
    }
    const groupIds = new Map<number, number>();
    for (const group of groups.values()) {
      const id = this.nextId++;
      groupIds.set(group.id, id);
    }
    for (const old of windows) {
      if (old.incognito) continue;
      const id = this.nextId++;
      const win: FakeWindow = { ...old, id, tabIds: [] };
      this.windows.set(id, win);
      for (const oldTabId of old.tabIds) {
        const oldTab = tabs.get(oldTabId) as FakeTab;
        const tab: FakeTab = { ...oldTab, id: this.nextId++, windowId: id, groupId: groupIds.get(oldTab.groupId) ?? -1 };
        this.tabs.set(tab.id, tab);
        win.tabIds.push(tab.id);
      }
      this.reindex(win);
    }
    for (const group of groups.values()) {
      const windowId = [...this.windows.values()].find((win) => this.tabsIn(win.id).some((tab) => tab.groupId === groupIds.get(group.id)))?.id;
      if (windowId === undefined) continue;
      this.groups.set(groupIds.get(group.id) as number, { ...group, id: groupIds.get(group.id) as number, windowId });
    }
  }

  // ───────────────────────────── internals ─────────────────────────────

  /** A message from Lifeboat's content script in a tab, as the browser delivers it to the worker. */
  async sendFromTab(tabId: number, message: unknown): Promise<unknown> {
    const tab = this.tabs.get(tabId);
    if (!tab) throw new Error(`No tab with id: ${tabId}.`);
    return new Promise((resolve) => {
      let answered = false;
      const respond = (response?: unknown): void => {
        if (!answered) {
          answered = true;
          resolve(structuredClone(response));
        }
      };
      const sender = { id: 'lifeboat-test-extension-id', tab: this.toTab(tab), url: tab.url, origin: /^https?:/.test(tab.url) ? new URL(tab.url).origin : 'null', frameId: 0 } as chrome.runtime.MessageSender;
      const results = this.events.message.fire(structuredClone(message) as never, sender, respond);
      if (!results.some((r) => r === true)) respond(undefined);
    });
  }

  /** A tab starts or stops making sound. */
  setAudible(tabId: number, audible: boolean): void {
    const tab = this.tabs.get(tabId);
    if (!tab || tab.audible === audible) return;
    tab.audible = audible;
    this.events.tabUpdated.fire(tabId, { audible }, this.toTab(tab));
  }

  /** The user grants or takes away access in the browser's own settings. */
  userGrants(...permissions: string[]): void {
    for (const p of permissions) this.granted.add(p);
    this.events.permissionsAdded.fire({});
  }

  private makeTab(win: FakeWindow, url: string): FakeTab {
    const id = this.nextId++;
    const tab: FakeTab = { id, windowId: win.id, index: win.tabIds.length, url, title: url, active: false, pinned: false, highlighted: false, incognito: win.incognito, groupId: -1, lastAccessed: this.clock() };
    this.tabs.set(id, tab);
    win.tabIds.push(id);
    return tab;
  }

  private reindex(win: FakeWindow): void {
    win.tabIds.forEach((id, index) => {
      const tab = this.tabs.get(id);
      if (tab) tab.index = index;
    });
  }

  toTab(tab: FakeTab): chrome.tabs.Tab {
    return { ...tab, discarded: false, autoDiscardable: true, frozen: false, selected: tab.active, audible: tab.audible === true, mutedInfo: { muted: tab.muted === true }, splitViewId: tab.splitViewId ?? -1 } as unknown as chrome.tabs.Tab;
  }

  private toWindow(win: FakeWindow, populate: boolean): chrome.windows.Window {
    return {
      id: win.id,
      type: win.type,
      focused: win.focused,
      incognito: win.incognito,
      left: win.left,
      top: win.top,
      width: win.width,
      height: win.height,
      state: 'normal',
      alwaysOnTop: false,
      ...(populate ? { tabs: this.tabsIn(win.id).map((tab) => this.toTab(tab)) } : {}),
    } as chrome.windows.Window;
  }

  private toGroup(group: FakeGroup): chrome.tabGroups.TabGroup {
    return { ...group } as unknown as chrome.tabGroups.TabGroup;
  }

  private activate(tab: FakeTab): void {
    if (tab.active) return;
    for (const other of this.tabsIn(tab.windowId)) other.active = false;
    tab.active = true;
    tab.lastAccessed = this.clock();
    // The browser expands a collapsed group when one of its tabs becomes active.
    const group = this.groups.get(tab.groupId);
    if (group?.collapsed) {
      group.collapsed = false;
      this.events.groupUpdated.fire(this.toGroup(group));
    }
    this.events.tabActivated.fire({ tabId: tab.id, windowId: tab.windowId });
  }

  private focusWindow(windowId: number): void {
    for (const win of this.windows.values()) win.focused = win.id === windowId;
    this.events.windowFocused.fire(windowId);
  }

  private dropEmptyGroups(): void {
    for (const group of [...this.groups.values()]) {
      if (![...this.tabs.values()].some((tab) => tab.groupId === group.id)) {
        this.groups.delete(group.id);
        this.events.groupRemoved.fire(this.toGroup(group));
      }
    }
  }

  private closeTab(tabId: number, windowClosing: boolean): void {
    const tab = this.tabs.get(tabId);
    if (!tab) throw new Error(`No tab with id: ${tabId}.`);
    const win = this.windows.get(tab.windowId) as FakeWindow;
    this.tabs.delete(tabId);
    win.tabIds = win.tabIds.filter((id) => id !== tabId);
    this.reindex(win);
    this.events.tabRemoved.fire(tabId, { windowId: win.id, isWindowClosing: windowClosing });
    this.dropEmptyGroups();
    if (windowClosing) return;
    if (win.tabIds.length === 0) {
      this.windows.delete(win.id);
      this.events.windowRemoved.fire(win.id);
      return;
    }
    if (tab.active) {
      // The browser prefers a neighbour that is not hidden in a collapsed group.
      const rest = this.tabsIn(win.id);
      const visible = rest.filter((other) => !this.groups.get(other.groupId)?.collapsed);
      const next = visible[Math.min(tab.index, visible.length - 1)] ?? rest[Math.min(tab.index, rest.length - 1)];
      if (next) this.activate(next);
    }
  }

  private closeWindow(windowId: number): void {
    const win = this.windows.get(windowId);
    if (!win) throw new Error(`No window with id: ${windowId}.`);
    for (const id of [...win.tabIds]) this.closeTab(id, true);
    this.windows.delete(windowId);
    this.events.windowRemoved.fire(windowId);
    const next = [...this.windows.values()][0];
    if (win.focused && next) this.focusWindow(next.id);
  }

  private assertNotDragging(): void {
    if (this.dragging) throw new Error('Tabs cannot be edited right now (user may be dragging a tab).');
  }

  private build(target: 'chrome' | 'safari'): typeof chrome {
    const manifest = buildManifest(target, { version: '1.0.0' });
    const ev = this.events;
    const has = (name: string): boolean => !this.without.has(name);
    const granted = this.granted;
    const bookmarksApi = {
      search: async (query: string) => {
        const words = query.toLowerCase().split(/\s+/).filter(Boolean);
        return this.bookmarkNodes.filter((node) => words.every((word) => `${node.title} ${node.url ?? ''}`.toLowerCase().includes(word))).map((node) => structuredClone(node));
      },
    };
    const historyApi = {
      search: async (query: { text: string; startTime?: number; maxResults?: number }) => {
        const words = query.text.toLowerCase().split(/\s+/).filter(Boolean);
        return this.historyItems
          .filter((item) => (item.lastVisitTime ?? 0) >= (query.startTime ?? this.clock() - 86_400_000))
          .filter((item) => words.every((word) => `${item.title ?? ''} ${item.url ?? ''}`.toLowerCase().includes(word)))
          .slice(0, query.maxResults ?? 100)
          .map((item) => structuredClone(item));
      },
    };

    const tabsApi = {
      TAB_ID_NONE: -1,
      onCreated: ev.tabCreated,
      onUpdated: ev.tabUpdated,
      onActivated: ev.tabActivated,
      onRemoved: ev.tabRemoved,
      onMoved: ev.tabMoved,
      onAttached: ev.tabAttached,
      onDetached: ev.tabDetached,
      onReplaced: ev.tabReplaced,
      get: async (id: number) => {
        const tab = this.tabs.get(id);
        if (!tab) throw new Error(`No tab with id: ${id}.`);
        return this.toTab(tab);
      },
      query: async (query: { windowId?: number; active?: boolean; url?: string; currentWindow?: boolean } = {}) => {
        let list = [...this.tabs.values()].filter((tab) => !tab.incognito);
        if (query.windowId !== undefined) list = list.filter((tab) => tab.windowId === query.windowId);
        if (query.active !== undefined) list = list.filter((tab) => tab.active === query.active);
        if (query.url !== undefined) {
          const prefix = query.url.replace(/\*$/, '');
          list = list.filter((tab) => tab.url.startsWith(prefix));
        }
        return list.sort((a, b) => a.windowId - b.windowId || a.index - b.index).map((tab) => this.toTab(tab));
      },
      create: async (props: { windowId?: number; url?: string; active?: boolean; index?: number } = {}) => {
        const win = this.windows.get(props.windowId ?? [...this.windows.values()].find((w) => w.focused && w.type === 'normal')?.id ?? -1) ?? [...this.windows.values()].find((w) => w.type === 'normal');
        if (!win) throw new Error('No current window');
        const url = props.url ?? 'chrome://newtab/';
        const tab = this.makeTab(win, url);
        tab.pendingUrl = url;
        const index = this.ignoresCreateIndex ? undefined : props.index;
        const beside = index === undefined && this.newTabsBesideActive ? win.tabIds.findIndex((id) => id !== tab.id && this.tabs.get(id)?.active) : -1;
        const at = index ?? (beside >= 0 ? beside + 1 : undefined);
        // As in Chromium, a tab opened right after a grouped tab joins that group.
        const neighbour = beside >= 0 ? this.tabs.get(win.tabIds[beside] as number) : undefined;
        if (index === undefined && neighbour && neighbour.groupId !== undefined && neighbour.groupId !== -1) tab.groupId = neighbour.groupId;
        if (at !== undefined) {
          win.tabIds = win.tabIds.filter((id) => id !== tab.id);
          win.tabIds.splice(at, 0, tab.id);
        }
        this.reindex(win);
        this.events.tabCreated.fire(this.toTab(tab));
        if (props.active ?? true) this.activate(tab);
        return this.toTab(tab);
      },
      update: async (id: number, props: { active?: boolean; url?: string; pinned?: boolean; muted?: boolean }) => {
        const tab = this.tabs.get(id);
        if (!tab) throw new Error(`No tab with id: ${id}.`);
        if (props.muted !== undefined && props.muted !== (tab.muted === true)) {
          tab.muted = props.muted;
          this.events.tabUpdated.fire(id, { mutedInfo: { muted: props.muted } } as chrome.tabs.OnUpdatedInfo, this.toTab(tab));
        }
        if (props.url !== undefined) {
          tab.url = props.url;
          this.events.tabUpdated.fire(id, { url: props.url }, this.toTab(tab));
        }
        if (props.pinned !== undefined && props.pinned !== tab.pinned) {
          tab.pinned = props.pinned;
          if (props.pinned) tab.groupId = -1;
          this.events.tabUpdated.fire(id, { pinned: props.pinned }, this.toTab(tab));
          this.dropEmptyGroups();
        }
        if (props.active) this.activate(tab);
        return this.toTab(tab);
      },
      remove: async (ids: number | number[]) => {
        for (const id of Array.isArray(ids) ? ids : [ids]) {
          if (this.failRemove.has(id)) throw new Error('Tabs cannot be edited right now (user may be dragging a tab).');
          this.closeTab(id, false);
        }
      },
      sendMessage: async (tabId: number, message: unknown) => {
        this.messages.push({ tabId, message });
        if (this.frozen.has(tabId)) return new Promise<never>(() => undefined);
        const script = this.tabScripts.get(tabId);
        if (!script) throw new Error('Could not establish connection. Receiving end does not exist.');
        return structuredClone(script(structuredClone(message)));
      },
      getZoom: async (tabId: number) => this.zoom.get(tabId) ?? 1,
      ...(this.extras.has('splitView')
        ? {
            // As in Chrome 158: the two tabs must be neighbours in one window, with the same pinned state and group.
            createSplit: async (ids: [number, number]) => {
              this.assertNotDragging();
              const [a, b] = ids.map((id) => this.tabs.get(id));
              if (!a || !b) throw new Error('No tab with that id.');
              for (const tab of [a, b]) if ((tab.splitViewId ?? -1) !== -1) throw new Error(`Tab ID ${tab.id} is already in a split view.`);
              if (a.windowId !== b.windowId || Math.abs(a.index - b.index) !== 1) throw new Error('Cannot create split view with non-adjacent tabs.');
              if (a.pinned !== b.pinned || a.groupId !== b.groupId) throw new Error('Tabs must have the same pinned state and group to be split.');
              const splitId = this.nextId++;
              for (const tab of [a, b]) {
                tab.splitViewId = splitId;
                this.events.tabUpdated.fire(tab.id, { splitViewId: splitId } as chrome.tabs.OnUpdatedInfo, this.toTab(tab));
              }
              return splitId;
            },
            unsplit: async (splitId: number) => {
              this.assertNotDragging();
              const members = [...this.tabs.values()].filter((tab) => tab.splitViewId === splitId);
              if (members.length === 0) throw new Error(`No split view with id: ${splitId}.`);
              for (const tab of members) {
                tab.splitViewId = -1;
                this.events.tabUpdated.fire(tab.id, { splitViewId: -1 } as chrome.tabs.OnUpdatedInfo, this.toTab(tab));
              }
            },
          }
        : {}),
      ...(has('tabs.move')
        ? {
            move: async (id: number, props: { windowId?: number; index: number }) => {
              const tab = this.tabs.get(id);
              if (!tab) throw new Error(`No tab with id: ${id}.`);
              const from = this.windows.get(tab.windowId) as FakeWindow;
              const to = this.windows.get(props.windowId ?? tab.windowId);
              if (!to) throw new Error(`No window with id: ${props.windowId}.`);
              const fromIndex = tab.index;
              from.tabIds = from.tabIds.filter((other) => other !== id);
              const index = props.index < 0 ? to.tabIds.length : Math.min(props.index, to.tabIds.length);
              to.tabIds.splice(index, 0, id);
              const crossed = from.id !== to.id;
              const wasActive = tab.active;
              tab.windowId = to.id;
              if (crossed) {
                tab.groupId = -1;
                tab.active = false;
              }
              this.reindex(from);
              this.reindex(to);
              if (crossed) {
                this.events.tabDetached.fire(id, { oldWindowId: from.id, oldPosition: fromIndex });
                this.events.tabAttached.fire(id, { newWindowId: to.id, newPosition: tab.index });
                this.dropEmptyGroups();
                if (from.tabIds.length === 0) {
                  this.windows.delete(from.id);
                  this.events.windowRemoved.fire(from.id);
                } else if (wasActive) {
                  const next = this.tabsIn(from.id)[0];
                  if (next) this.activate(next);
                }
              } else {
                this.events.tabMoved.fire(id, { windowId: to.id, fromIndex, toIndex: tab.index });
              }
              return this.toTab(tab);
            },
          }
        : {}),
      ...(has('tabGroups')
        ? {
            group: async (options: { tabIds: number | number[]; groupId?: number; createProperties?: { windowId?: number } }) => {
              this.assertNotDragging();
              const ids = Array.isArray(options.tabIds) ? options.tabIds : [options.tabIds];
              if (ids.length === 0) throw new Error('Error in invocation of tabs.group: tabIds must not be empty.');
              const first = this.tabs.get(ids[0] as number);
              if (!first) throw new Error(`No tab with id: ${ids[0]}.`);
              let group = options.groupId !== undefined ? this.groups.get(options.groupId) : undefined;
              if (options.groupId !== undefined && !group) throw new Error(`No group with id: ${options.groupId}.`);
              if (!group && ids.length === 1 && this.noSingleTabGroups) return this.nextId++;
              let created = false;
              if (!group) {
                group = { id: this.nextId++, windowId: options.createProperties?.windowId ?? first.windowId, title: '', color: 'grey', collapsed: false, shared: false };
                this.groups.set(group.id, group);
                created = true;
              }
              const win = this.windows.get(group.windowId) as FakeWindow;
              if (win.type !== 'normal') throw new Error('Tabs can only be moved to and from normal windows.');
              for (const id of ids) {
                const tab = this.tabs.get(id);
                if (!tab) throw new Error(`No tab with id: ${id}.`);
                if (tab.pinned) throw new Error('Pinned tabs cannot be grouped.');
                if (tab.groupId === group.id && !this.regroupMovesToEnd) continue;
                tab.groupId = group.id;
                // Grouped tabs sit together: after the group's last tab, or where the tab was.
                const members = win.tabIds.filter((other) => other !== id && this.tabs.get(other)?.groupId === group?.id);
                if (members.length > 0) {
                  win.tabIds = win.tabIds.filter((other) => other !== id);
                  const after = win.tabIds.indexOf(members[members.length - 1] as number);
                  win.tabIds.splice(after + 1, 0, id);
                  this.reindex(win);
                }
              }
              if (created) this.events.groupCreated.fire(this.toGroup(group));
              for (const id of ids) this.events.tabUpdated.fire(id, { groupId: group.id }, this.toTab(this.tabs.get(id) as FakeTab));
              this.dropEmptyGroups();
              return group.id;
            },
            ungroup: async (tabIds: number | number[]) => {
              this.assertNotDragging();
              for (const id of Array.isArray(tabIds) ? tabIds : [tabIds]) {
                const tab = this.tabs.get(id);
                if (!tab || tab.groupId === -1) continue;
                tab.groupId = -1;
                this.events.tabUpdated.fire(id, { groupId: -1 }, this.toTab(tab));
              }
              this.dropEmptyGroups();
            },
          }
        : {}),
    };

    const windowsApi = {
      WINDOW_ID_NONE: -1,
      WINDOW_ID_CURRENT: -2,
      onCreated: ev.windowCreated,
      onRemoved: ev.windowRemoved,
      onFocusChanged: ev.windowFocused,
      get: async (id: number, options: { populate?: boolean } = {}) => {
        const win = this.windows.get(id);
        if (!win) throw new Error(`No window with id: ${id}.`);
        return this.toWindow(win, Boolean(options.populate));
      },
      getAll: async (options: { populate?: boolean; windowTypes?: string[] } = {}) =>
        [...this.windows.values()].filter((win) => !options.windowTypes || options.windowTypes.includes(win.type)).map((win) => this.toWindow(win, Boolean(options.populate))),
      getLastFocused: async (options: { populate?: boolean; windowTypes?: string[] } = {}) => {
        const list = [...this.windows.values()].filter((win) => !options.windowTypes || options.windowTypes.includes(win.type));
        const win = list.find((w) => w.focused) ?? list[0];
        if (!win) throw new Error('No last-focused window');
        return this.toWindow(win, Boolean(options.populate));
      },
      getCurrent: async (options: { populate?: boolean } = {}) => {
        const win = [...this.windows.values()].find((w) => w.focused) ?? [...this.windows.values()][0];
        if (!win) throw new Error('No current window');
        return this.toWindow(win, Boolean(options.populate));
      },
      create: async (props: { type?: 'normal' | 'popup'; url?: string; tabId?: number; focused?: boolean; left?: number; top?: number; width?: number; height?: number } = {}) => {
        if (this.screen && props.left !== undefined && props.top !== undefined) {
          const [width, height] = [props.width ?? 1280, props.height ?? 800];
          const seen = Math.max(0, Math.min(this.screen.width, props.left + width) - Math.max(0, props.left)) * Math.max(0, Math.min(this.screen.height, props.top + height) - Math.max(0, props.top));
          if (seen < (width * height) / 2) throw new Error('Invalid value for bounds. Bounds must be at least 50% within visible screen space.');
        }
        const id = this.nextId++;
        const win: FakeWindow = { id, type: props.type ?? 'normal', focused: false, incognito: false, left: props.left ?? 0, top: props.top ?? 0, width: props.width ?? 1280, height: props.height ?? 800, tabIds: [] };
        this.windows.set(id, win);
        this.events.windowCreated.fire(this.toWindow(win, false));
        if (props.tabId !== undefined) {
          const tab = this.tabs.get(props.tabId);
          if (!tab) throw new Error(`No tab with id: ${props.tabId}.`);
          const from = this.windows.get(tab.windowId) as FakeWindow;
          const wasActive = tab.active;
          from.tabIds = from.tabIds.filter((other) => other !== tab.id);
          this.reindex(from);
          const oldPosition = tab.index;
          tab.windowId = id;
          tab.groupId = -1;
          tab.active = true;
          win.tabIds.push(tab.id);
          this.reindex(win);
          this.events.tabDetached.fire(tab.id, { oldWindowId: from.id, oldPosition });
          this.events.tabAttached.fire(tab.id, { newWindowId: id, newPosition: 0 });
          this.dropEmptyGroups();
          if (from.tabIds.length === 0) {
            this.windows.delete(from.id);
            this.events.windowRemoved.fire(from.id);
          } else if (wasActive) {
            const next = this.tabsIn(from.id)[0];
            if (next) {
              next.active = false;
              this.activate(next);
            }
          }
        } else {
          const url = props.url ?? 'chrome://newtab/';
          const tab = this.makeTab(win, url);
          tab.pendingUrl = url;
          tab.active = true;
          this.events.tabCreated.fire(this.toTab(tab));
          this.events.tabActivated.fire({ tabId: tab.id, windowId: id });
        }
        if (props.focused ?? true) this.focusWindow(id);
        return this.toWindow(win, true);
      },
      update: async (id: number, props: { focused?: boolean; left?: number; top?: number; width?: number; height?: number }) => {
        const win = this.windows.get(id);
        if (!win) throw new Error(`No window with id: ${id}.`);
        for (const edge of ['left', 'top', 'width', 'height'] as const) {
          const value = props[edge];
          if (value !== undefined) win[edge] = value;
        }
        if (props.focused && !win.focused) this.focusWindow(id);
        return this.toWindow(win, false);
      },
      remove: async (id: number) => {
        this.closeWindow(id);
      },
    };

    const tabGroupsApi = {
      TAB_GROUP_ID_NONE: -1,
      onCreated: ev.groupCreated,
      onUpdated: ev.groupUpdated,
      onRemoved: ev.groupRemoved,
      onMoved: ev.groupMoved,
      get: async (id: number) => {
        const group = this.groups.get(id);
        if (!group) throw new Error(`No group with id: ${id}.`);
        return this.toGroup(group);
      },
      query: async (query: { windowId?: number; collapsed?: boolean } = {}) =>
        [...this.groups.values()]
          .filter((group) => (query.windowId === undefined || group.windowId === query.windowId) && (query.collapsed === undefined || group.collapsed === query.collapsed))
          .map((group) => this.toGroup(group)),
      update: async (id: number, props: { collapsed?: boolean; title?: string; color?: string }) => {
        this.assertNotDragging();
        const group = this.groups.get(id);
        if (!group) throw new Error(`No group with id: ${id}.`);
        if (props.title !== undefined) group.title = props.title;
        if (props.color !== undefined) group.color = props.color;
        if (props.collapsed !== undefined && props.collapsed !== group.collapsed) {
          group.collapsed = props.collapsed;
          if (props.collapsed) {
            // Collapsing the group that holds the active tab moves the browser to a visible tab.
            const active = this.activeTab(group.windowId);
            if (active?.groupId === id) {
              const visible = this.tabsIn(group.windowId).find((tab) => tab.groupId !== id && !this.groups.get(tab.groupId)?.collapsed);
              if (visible) {
                for (const other of this.tabsIn(group.windowId)) other.active = false;
                visible.active = true;
                this.events.tabActivated.fire({ tabId: visible.id, windowId: group.windowId });
              } else {
                group.collapsed = false; // Nothing else to show: the browser keeps it open.
              }
            }
          }
        }
        this.events.groupUpdated.fire(this.toGroup(group));
        return this.toGroup(group);
      },
    };

    const api: Record<string, unknown> = {
      runtime: {
        id: 'lifeboat-test-extension-id',
        lastError: undefined,
        getManifest: () => manifest,
        getURL: (path: string) => `chrome-extension://lifeboat-test-extension-id/${path.replace(/^\//, '')}`,
        onMessage: ev.message,
        onInstalled: ev.installed,
        onStartup: ev.startup,
        sendMessage: async (message: unknown) => {
          this.messages.push(message);
          return new Promise((resolve) => {
            let answered = false;
            const respond = (response?: unknown): void => {
              if (!answered) {
                answered = true;
                resolve(structuredClone(response));
              }
            };
            // As the browser reports one of the extension's own pages: its address is inside the extension.
            const sender = { id: 'lifeboat-test-extension-id', url: 'chrome-extension://lifeboat-test-extension-id/sidepanel.html', origin: 'chrome-extension://lifeboat-test-extension-id' } as chrome.runtime.MessageSender;
            const results = ev.message.fire(structuredClone(message), sender, respond);
            // A listener that returns true answers later; otherwise nobody did.
            if (!results.some((r) => r === true)) respond(undefined);
          });
        },
      },
      storage: { local: this.local, onChanged: ev.storageChanged, ...(has('storage.session') ? { session: this.session } : {}) },
      tabs: tabsApi,
      windows: windowsApi,
      alarms: {
        onAlarm: ev.alarm,
        create: async (name: string, info: { periodInMinutes?: number }) => {
          this.alarms.set(name, { name, ...info });
        },
        get: async (name: string) => this.alarms.get(name),
        clear: async (name: string) => this.alarms.delete(name),
      },
      commands: {
        onCommand: ev.command,
        getAll: async () =>
          Object.entries(manifest.commands as Record<string, { description: string; suggested_key?: { default: string } }>).map(([name, def]) => ({
            name,
            description: def.description,
            shortcut: def.suggested_key?.default ?? '',
          })),
      },
      contextMenus: {
        onClicked: ev.menuClicked,
        create: (props: { id: string; title: string; contexts: string[]; parentId?: string }, callback?: () => void) => {
          this.menus.push({ ...props });
          callback?.();
          return props.id;
        },
        removeAll: async () => {
          this.menus.length = 0;
        },
      },
      permissions: {
        onAdded: ev.permissionsAdded,
        onRemoved: ev.permissionsRemoved,
        getAll: async () => ({ permissions: [...this.granted].filter((p) => !p.includes('://')), origins: [...this.granted].filter((p) => p.includes('://')) }),
        contains: async (query: { permissions?: string[]; origins?: string[] }) => [...(query.permissions ?? []), ...(query.origins ?? [])].every((p) => this.granted.has(p)),
        request: async (query: { permissions?: string[]; origins?: string[] }) => {
          this.permissionRequests.push(structuredClone(query));
          if (this.refusePermissions) return false;
          for (const p of [...(query.permissions ?? []), ...(query.origins ?? [])]) this.granted.add(p);
          this.events.permissionsAdded.fire(query);
          return true;
        },
        remove: async (query: { permissions?: string[]; origins?: string[] }) => {
          for (const p of [...(query.permissions ?? []), ...(query.origins ?? [])]) this.granted.delete(p);
          this.events.permissionsRemoved.fire(query);
          return true;
        },
      },
      // Like the real thing, these namespaces do not exist until the permission is held.
      get bookmarks() {
        return granted.has('bookmarks') ? bookmarksApi : undefined;
      },
      get history() {
        return granted.has('history') ? historyApi : undefined;
      },
      scripting: {
        registerContentScripts: async (scripts: { id: string }[]) => {
          for (const script of scripts) {
            if (this.registered.has(script.id)) throw new Error(`Duplicate script ID '${script.id}'`);
            this.registered.set(script.id, structuredClone(script));
          }
        },
        updateContentScripts: async (scripts: { id: string }[]) => {
          for (const script of scripts) {
            if (!this.registered.has(script.id)) throw new Error(`Script with ID '${script.id}' does not exist`);
            this.registered.set(script.id, { ...this.registered.get(script.id), ...structuredClone(script) });
          }
        },
        unregisterContentScripts: async (filter?: { ids?: string[] }) => {
          for (const id of filter?.ids ?? [...this.registered.keys()]) this.registered.delete(id);
        },
        getRegisteredContentScripts: async (filter?: { ids?: string[] }) => [...this.registered.values()].filter((script) => !filter?.ids || filter.ids.includes(script.id as string)).map((script) => structuredClone(script)),
        executeScript: async (injection: { target: { tabId: number }; files?: string[]; func?: unknown; world?: string }) => {
          if (this.frozen.has(injection.target.tabId)) return new Promise<never>(() => undefined);
          const tab = this.tabs.get(injection.target.tabId);
          if (!tab) throw new Error(`No tab with id: ${injection.target.tabId}.`);
          if (this.refuseInjection || !/^https?:/i.test(tab.url)) throw new Error('Cannot access a chrome:// URL');
          this.injected.push({ tabId: tab.id, ...(injection.files ? { files: injection.files } : {}), ...(injection.func ? { func: injection.func } : {}) });
          return [{ frameId: 0, result: this.injectionResult }];
        },
      },
    };
    // The user-scripts namespace only exists once the permission is held and the user's own switch is on.
    const userScriptsApi = {
      getScripts: async (filter?: { ids?: string[] }) => [...this.userScripts.values()].filter((script) => !filter?.ids || filter.ids.includes(script.id as string)).map((script) => structuredClone(script)),
      register: async (scripts: { id: string }[]) => {
        if (!this.userScriptsAllowed) throw new Error('No changes to loaded scripts would result from this operation.');
        for (const script of scripts) {
          if (this.userScripts.has(script.id)) throw new Error(`Duplicate script ID '${script.id}'`);
          this.userScripts.set(script.id, structuredClone(script));
        }
      },
      update: async (scripts: { id: string }[]) => {
        for (const script of scripts) this.userScripts.set(script.id, { ...this.userScripts.get(script.id), ...structuredClone(script) });
      },
      unregister: async (filter?: { ids?: string[] }) => {
        for (const id of filter?.ids ?? [...this.userScripts.keys()]) this.userScripts.delete(id);
      },
    };
    if (target === 'chrome' && has('userScripts')) {
      let replaced: unknown;
      Object.defineProperty(api, 'userScripts', {
        enumerable: true,
        get: () => replaced ?? (this.granted.has('userScripts') && (this.userScriptsAllowed || this.userScriptsReadableWhenOff) ? userScriptsApi : undefined),
        set: (value: unknown) => {
          replaced = value;
        },
      });
    }

    // Native messaging: the functions exist only while the permission is held.
    const runtime = api.runtime as Record<string, unknown>;
    const mayTalk = (): boolean => this.granted.has('nativeMessaging') || ((manifest.permissions as string[]) ?? []).includes('nativeMessaging');
    const connectNative = (host: string): chrome.runtime.Port => {
      const onMessage = new FakeEvent<(message: unknown) => void>();
      const onDisconnect = new FakeEvent<() => void>();
      const end: FakeNativePort = {
        host,
        sent: [],
        open: true,
        deliver: (message) => {
          if (end.open) onMessage.fire(structuredClone(message));
        },
        close: (error) => {
          if (!end.open) return;
          end.open = false;
          runtime.lastError = error ? { message: error } : undefined;
          onDisconnect.fire();
          runtime.lastError = undefined;
        },
      };
      this.nativePorts.push(end);
      const start = this.nativeHost;
      queueMicrotask(() => {
        if (start) start(end);
        else end.close('Specified native messaging host not found.');
      });
      return {
        name: host,
        onMessage,
        onDisconnect,
        postMessage: (message: unknown) => {
          if (!end.open) throw new Error('Attempting to use a disconnected port object');
          end.sent.push(structuredClone(message));
        },
        disconnect: () => {
          end.open = false;
        },
      } as unknown as chrome.runtime.Port;
    };
    const sendNativeMessage = async (_application: string, message: unknown): Promise<unknown> => {
      this.nativeMessages.push(structuredClone(message));
      if (!this.nativeReply) throw new Error('The containing app did not answer.');
      return structuredClone(this.nativeReply(structuredClone(message)));
    };
    Object.defineProperty(runtime, 'connectNative', { enumerable: true, get: () => (target === 'chrome' && mayTalk() ? connectNative : undefined) });
    Object.defineProperty(runtime, 'sendNativeMessage', { enumerable: true, get: () => (mayTalk() ? sendNativeMessage : undefined) });

    if (has('tabGroups')) api.tabGroups = tabGroupsApi;
    if (has('sidePanel') && target === 'chrome') {
      api.sidePanel = {
        open: async (options: { windowId: number }) => {
          this.sidePanelOpened.push(options.windowId);
        },
        close: async () => undefined,
        setPanelBehavior: async (behavior: Record<string, unknown>) => {
          this.panelBehavior = behavior;
        },
        setOptions: async () => undefined,
      };
    }
    return api as unknown as typeof chrome;
  }
}

/** Installs a fake browser as the global `chrome` for the current test. */
export function installFakeBrowser(options: FakeOptions = {}): FakeBrowser {
  const fake = new FakeBrowser(options);
  (globalThis as { chrome?: unknown }).chrome = fake.chrome;
  return fake;
}
