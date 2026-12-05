/**
 * Peek (E2). See ../peek.ts for why the preview is a popup window, and
 * ../../content/peek.ts for the script that catches the click in the page.
 *
 * What triggers a preview, most capable first:
 *   - Lifeboat's page script, on sites the user has allowed: a plain click in
 *     a favorite or pinned tab on a link to another site, and Shift+click on
 *     any link in any tab. The click is cancelled, so no tab is ever opened.
 *   - With no access to the site: a link in a favorite or pinned tab that
 *     opens a new tab (most links between sites do) has that tab turned into
 *     the preview the moment it appears.
 *   - "Open link in Peek" in the right-click menu of any link.
 */
import { emit, emitToTab, fromOwnPage } from '../../bus/bus';
import { LifeboatError } from '../../core/errors';
import { isModuleOn } from '../../core/model';
import { sameSite } from '../../core/peek-rules';
import { isWebAddress } from '../../core/url';
import { capabilities } from '../../platform/capabilities';
import { KEYS } from '../../storage/keys';
import { loadDocument, updateKey } from '../../storage/store';
import { getTab, tabUrl } from '../browser';
import type { FeatureModule } from '../feature';
import { guard, quietly } from '../guard';
import { grantedOrigins, injectIntoOpenTabs, syncPageScript } from '../page-scripts';
import type { PeekState, Viewport } from '../peek';
import { adoptAsPeek, closePeek, currentPeek, expandPeek, FOCUS_GRACE_MS, isPeekSource, openPeek, peekWindowGone } from '../peek';
import { splitTabs } from '../split';
import type { LiveState } from '../state';
import { isOwnWindow, loadLive } from '../state';

/** What the page script needs to know to decide about a click. */
export interface PeekPageContext {
  enabled: boolean;
  /** This tab is the one tab of a favorite or pinned item with Peek on. */
  pinned: boolean;
  /** This tab is the preview itself. */
  inPeek: boolean;
}

/** Where the click was, as the page saw it; the worker turns it into the page's place on the screen. */
export interface ClickPlace {
  screenX: number;
  screenY: number;
  clientX: number;
  clientY: number;
  innerWidth: number;
  innerHeight: number;
}

declare module '../../bus/protocol' {
  interface Requests {
    'peek.context': { req: Record<string, never>; res: PeekPageContext };
    'peek.open': { req: { url: string; originTabId?: number; place?: ClickPlace }; res: void };
    'peek.close': { req: Record<string, never>; res: void };
    'peek.expand': { req: Record<string, never>; res: void };
    'peek.split': { req: Record<string, never>; res: void };
    /** The pointer went down on Lifeboat's own Peek controls: do not treat the focus change as a click outside. */
    'peek.hold': { req: Record<string, never>; res: void };
    /** Access to sites changed: put the page script where it is now allowed. */
    'peek.sync': { req: Record<string, never>; res: void };
  }
}

declare module '../../bus/protocol' {
  interface Events {
    /** What the worker knows about a tab changed (it became a pinned item's tab, or the preview): its page script should ask again. */
    'peek.refresh': Record<string, never>;
  }
}

const SCRIPT_ID = 'lifeboat.peek';
const SCRIPT_FILE = 'content/peek.js';
const MENU_PEEK = 'lifeboat.peek.openLink';
const HOLD_MS = 4000;
/** How long after focus moves to another window the preview waits before closing, so a press on its own controls can be heard first. */
export const OUTSIDE_DELAY_MS = 300;

/** Registers the page script on every site Lifeboat has been given, or removes it while Peek is off. */
export async function syncPeekScript(inject = false): Promise<void> {
  const doc = await loadDocument();
  const on = isModuleOn(doc.settings, 'peek') && capabilities().windows;
  const script = { id: SCRIPT_ID, js: [SCRIPT_FILE], matches: on ? await grantedOrigins() : [], runAt: 'document_start' as const };
  await syncPageScript(script);
  if (inject && on) await injectIntoOpenTabs(script);
}

async function viewportOf(tabId: number | undefined, place: ClickPlace | undefined): Promise<Viewport | undefined> {
  if (!place || tabId === undefined) return undefined;
  // Page zoom scales what the page measures; the browser says by how much.
  const zoom = await chrome.tabs.getZoom(tabId).catch(() => 1);
  return {
    left: place.screenX - place.clientX * zoom,
    top: place.screenY - place.clientY * zoom,
    width: place.innerWidth * zoom,
    height: place.innerHeight * zoom,
  };
}

async function expand(): Promise<chrome.tabs.Tab | null> {
  return expandPeek();
}

async function expandBeside(): Promise<void> {
  const record = await currentPeek();
  if (!record) throw new LifeboatError('noPeek', 'There is no Peek preview open.');
  const doc = await loadDocument();
  const tab = await expandPeek();
  if (tab?.id === undefined || record.originTabId === null) return;
  if (!capabilities().splitView || !isModuleOn(doc.settings, 'splitView')) return;
  await splitTabs(record.originTabId, tab.id);
  await chrome.tabs.update(tab.id, { active: true }).catch(() => undefined);
}

async function hold(): Promise<void> {
  await updateKey<PeekState, void>(KEYS.peek, () => ({ open: null }), (state) => {
    state.holdUntil = Date.now() + HOLD_MS;
  });
}

/** Focus moved to another browser window: that is a click outside the preview (E2 requirement 4). */
async function focusMoved(windowId: number): Promise<void> {
  if (windowId === chrome.windows.WINDOW_ID_NONE) return; // Another app came forward; the preview waits.
  const record = await currentPeek();
  if (!record || windowId === record.windowId) return;
  if (Date.now() - record.openedAt < FOCUS_GRACE_MS) return;
  const live = await loadLive();
  // The command bar and Lifeboat's other small windows are not "outside": commands for the preview are run from them.
  if (isOwnWindow(live.windows[windowId]?.kind)) return;
  // Where the page behind is dimmed, a click on it is heard there, with the buttons drawn on it.
  if (record.backdrop && windowId === record.originWindowId) return;
  await new Promise((resolve) => setTimeout(resolve, OUTSIDE_DELAY_MS));
  const held = await updateKey<PeekState, boolean>(KEYS.peek, () => ({ open: null }), (state) => (state.holdUntil ?? 0) > Date.now());
  if (held) return;
  await closePeek((open) => open.windowId === record.windowId);
}

/** The tabs whose link to a favorite or pinned item is not what it was. */
export function relinkedTabs(before: Pick<LiveState, 'tabs'> | undefined, after: Pick<LiveState, 'tabs'> | undefined): number[] {
  const out: number[] = [];
  for (const tab of Object.values(after?.tabs ?? {})) {
    if ((before?.tabs?.[tab.id]?.itemId ?? null) !== (tab.itemId ?? null)) out.push(tab.id);
  }
  return out;
}

/**
 * The page script decides about a click at the moment of the click, from
 * what it last heard, because a click cannot wait for an answer. So whenever
 * the answer changes for a tab, that tab's script is told to ask again.
 */
function watchContext(changes: Record<string, chrome.storage.StorageChange>, area: string): void {
  if (area !== 'local') return;
  const nudge = (tabId: number | null | undefined): void => {
    if (typeof tabId === 'number') emitToTab(tabId, 'peek.refresh', {});
  };
  const live = changes[KEYS.live];
  if (live) for (const tabId of relinkedTabs(live.oldValue as LiveState | undefined, live.newValue as LiveState | undefined)) nudge(tabId);
  const peek = changes[KEYS.peek];
  if (peek) {
    const [before, after] = [(peek.oldValue as PeekState | undefined)?.open, (peek.newValue as PeekState | undefined)?.open];
    if (before?.tabId !== after?.tabId) {
      nudge(before?.tabId);
      nudge(after?.tabId);
    }
  }
  const doc = changes[KEYS.doc];
  if (doc) {
    type Loose = { items?: { id: string; peekDisabled?: boolean }[]; settings?: { modules?: Record<string, boolean> } } | undefined;
    const sign = (value: Loose): string => JSON.stringify([value?.settings?.modules?.peek !== false, (value?.items ?? []).filter((item) => item.peekDisabled === true).map((item) => item.id).sort()]);
    if (sign(doc.oldValue as Loose) !== sign(doc.newValue as Loose)) {
      void quietly('peek context', async () => {
        const state = await loadLive();
        for (const tab of Object.values(state.tabs)) if (tab.itemId) nudge(tab.id);
      });
    }
  }
}

/** A tab opened from a favorite or pinned tab, to another site, with no page script to have caught the click. */
async function maybeAdopt(tab: chrome.tabs.Tab): Promise<void> {
  if (tab.id === undefined || tab.openerTabId === undefined || !capabilities().windows) return;
  const url = tabUrl(tab);
  if (!isWebAddress(url)) return;
  const opener = await getTab(tab.openerTabId);
  if (!opener || opener.windowId !== tab.windowId) return;
  const openerUrl = tabUrl(opener);
  if (!isWebAddress(openerUrl) || sameSite(url, openerUrl)) return;
  if (!(await isPeekSource(tab.openerTabId))) return;
  const live = await loadLive();
  if (live.windows[tab.windowId]?.kind !== 'normal') return;
  await adoptAsPeek(tab, opener);
}

/** A page of ours may act on any preview; a page's script only on the preview of its own tab. */
async function ownsPeek(sender: chrome.runtime.MessageSender): Promise<boolean> {
  if (fromOwnPage(sender)) return true;
  const tabId = sender.tab?.id;
  if (tabId === undefined) return false;
  const record = await currentPeek();
  return record !== null && (record.tabId === tabId || record.originTabId === tabId);
}

export const peekFeature: FeatureModule = {
  id: 'peek',
  requires: ['windows'],

  register() {
    chrome.windows.onRemoved.addListener((windowId) => {
      void quietly('peek window closed', () => peekWindowGone(windowId));
    });
    chrome.windows.onFocusChanged.addListener(guard('peek', (windowId) => focusMoved(windowId)));
    chrome.tabs.onCreated.addListener(guard('peek', (tab) => maybeAdopt(tab)));
    // Some browsers only know a new tab's address a moment after it is created.
    chrome.tabs.onUpdated.addListener(
      guard('peek', async (_tabId, change, tab) => {
        if (change.url === undefined || tab.openerTabId === undefined) return;
        const live = await loadLive();
        const record = tab.id !== undefined ? live.tabs[tab.id] : undefined;
        // Only while the tab is brand new: it has not been looked at since it was created with no address.
        if (record && record.url === '' && Date.now() - record.lastViewed < 5000) await maybeAdopt(tab);
      }),
    );
    chrome.storage.onChanged.addListener(watchContext);
    if (chrome.permissions?.onAdded) {
      chrome.permissions.onAdded.addListener(() => void quietly('peek access', () => syncPeekScript(true)));
      chrome.permissions.onRemoved.addListener(() => void quietly('peek access', () => syncPeekScript()));
    }
  },

  // What the page's own script may ask (build document X9.9): about its own tab, and about the
  // preview that belongs to its own tab. A page's script can never name another tab.
  contentHandlers: {
    'peek.context': async (_payload, sender) => {
      const doc = await loadDocument();
      const tabId = sender.tab?.id;
      const enabled = isModuleOn(doc.settings, 'peek') && capabilities().windows;
      if (!enabled || tabId === undefined) return { enabled: false, pinned: false, inPeek: false };
      const record = await currentPeek();
      return { enabled, pinned: await isPeekSource(tabId), inPeek: record?.tabId === tabId };
    },
    'peek.open': async ({ url, originTabId, place }, sender) => {
      const doc = await loadDocument();
      if (!isModuleOn(doc.settings, 'peek')) throw new LifeboatError('moduleOff', 'Peek is switched off.');
      // `openPeek` refuses anything but a web address, whoever asks.
      const tabId = fromOwnPage(sender) ? (sender.tab?.id ?? originTabId) : sender.tab?.id;
      await openPeek({ url, originTabId: tabId ?? null, viewport: await viewportOf(tabId, place) });
    },
    'peek.close': async (_payload, sender) => {
      if (await ownsPeek(sender)) await closePeek();
    },
    'peek.expand': async (_payload, sender) => {
      if (await ownsPeek(sender)) await expand();
    },
    'peek.split': async (_payload, sender) => {
      if (await ownsPeek(sender)) await expandBeside();
    },
    'peek.hold': async (_payload, sender) => {
      if (await ownsPeek(sender)) await hold();
    },
  },

  handlers: {
    'peek.sync': () => syncPeekScript(true),
  },

  commands: {
    'peek.expand': async () => {
      await expand();
    },
    'peek.split': () => expandBeside(),
    'peek.close': async () => {
      if (!(await closePeek())) emit('panel.notice', { text: 'There is no Peek preview open.', tone: 'info' });
    },
  },

  remote: {
    'peek.open': async (args) => {
      if (typeof args.url !== 'string' || !isWebAddress(args.url)) throw new LifeboatError('badArguments', '"url" must be a web address.');
      await openPeek({ url: args.url, originTabId: typeof args.tabId === 'number' ? args.tabId : null });
      return {};
    },
  },

  contextMenus() {
    return [{ id: MENU_PEEK, title: 'Open link in Peek', contexts: ['link'] }];
  },

  async onContextMenu(info, tab) {
    if (info.menuItemId !== MENU_PEEK || !info.linkUrl) return;
    await openPeek({ url: info.linkUrl, originTabId: tab?.id ?? null });
  },

  onStart: () => syncPeekScript(),
  onSwitch: async (on) => {
    await syncPeekScript(on);
    if (!on) await closePeek();
  },
};
