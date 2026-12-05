/**
 * Pairing (E6): the module that turns the connection in ../pairing.ts on and
 * off, feeds it the browser's changes, and carries out the app's commands
 * that belong to no other feature (tabs, windows, Spaces).
 *
 * With pairing off, which is how it starts, nothing here does anything: the
 * listeners return at once and no native messaging permission is asked for.
 */
import { LifeboatError } from '../../core/errors';
import type { MediaState } from '../../core/media';
import { isModuleOn } from '../../core/model';
import { capabilities, nativeTransport } from '../../platform/capabilities';
import { onArchiveAdded } from '../../storage/archive-db';
import { KEYS } from '../../storage/keys';
import { loadDocument } from '../../storage/store';
import { archiveAndClose } from '../archive';
import { focusTab, getTab, getWindow } from '../browser';
import type { FeatureModule } from '../feature';
import { quietly } from '../guard';
import { openItem } from '../items';
import { activateSpace, moveTabToSpace, openInSpace } from '../layout';
import type { PairingState } from '../pairing';
import { connect, disconnect, greetAgain, isConnected, loadPairing, PAIRING_ALARM, poll, sendArchiveAdded, sendDocument, sendLinkRouted, sendMedia, setPairingEnabled, snapshotSoon, wireRemote } from '../pairing';
import { onLinkRouted } from '../routing-runner';
import { runRemoteCommand } from '../runtime';
import { activeSpaceOf, loadLive, validSpaceId } from '../state';

export interface PairingInfo extends PairingState {
  /** How this build reaches the app; null when this browser cannot pair. */
  transport: 'port' | 'poll' | null;
  connected: boolean;
}

declare module '../../bus/protocol' {
  interface Requests {
    'pairing.status': { req: Record<string, never>; res: PairingInfo };
    'pairing.setEnabled': { req: { on: boolean }; res: PairingInfo };
    /** Safari only: a Lifeboat page is open, so ask the app for what it has queued. */
    'pairing.poll': { req: Record<string, never>; res: void };
  }
}

async function info(): Promise<PairingInfo> {
  return { ...(await loadPairing()), transport: nativeTransport(), connected: isConnected() };
}

function int(value: unknown, name: string): number {
  if (typeof value !== 'number' || !Number.isInteger(value)) throw new LifeboatError('badArguments', `"${name}" must be a whole number.`);
  return value;
}

function webAddress(value: unknown): string {
  if (typeof value !== 'string' || !/^https?:\/\//i.test(value)) throw new LifeboatError('badArguments', '"url" must be a web address.');
  return value;
}

/** Every browser event that changes what a snapshot would say. */
function watchTabs(): void {
  const changed = (): void => snapshotSoon();
  chrome.tabs.onCreated.addListener(changed);
  chrome.tabs.onRemoved.addListener(changed);
  chrome.tabs.onUpdated.addListener(changed);
  chrome.tabs.onMoved.addListener(changed);
  chrome.tabs.onActivated.addListener(changed);
  chrome.tabs.onAttached.addListener(changed);
  chrome.tabs.onDetached.addListener(changed);
  chrome.tabs.onReplaced?.addListener(changed);
  chrome.windows.onCreated.addListener(changed);
  chrome.windows.onRemoved.addListener(changed);
  chrome.windows.onFocusChanged.addListener(changed);
  chrome.windows.onBoundsChanged?.addListener(changed);
  if (capabilities().tabGroups) {
    chrome.tabGroups.onCreated.addListener(changed);
    chrome.tabGroups.onUpdated.addListener(changed);
    chrome.tabGroups.onRemoved.addListener(changed);
    chrome.tabGroups.onMoved?.addListener(changed);
  }
}

export const pairingFeature: FeatureModule = {
  id: 'pairing',
  requires: ['nativeMessaging'],

  register() {
    wireRemote(runRemoteCommand);
    watchTabs();
    chrome.storage.onChanged.addListener((changes, area) => {
      if (area !== 'local' || !isConnected()) return;
      // Which Space or pinned item a tab belongs to, and which tabs are boosted, are part of the snapshot.
      if (changes[KEYS.live] || changes[KEYS.boosts]) snapshotSoon();
      const media = changes[KEYS.media];
      if (media) void quietly('pairing media', () => sendMedia(media.newValue as MediaState | undefined));
    });
    onArchiveAdded((entries) => sendArchiveAdded(entries));
    onLinkRouted((routed) => sendLinkRouted(routed));
    if (capabilities().alarms) {
      chrome.alarms.onAlarm.addListener((alarm) => {
        if (alarm.name !== PAIRING_ALARM) return;
        void quietly('pairing retry', async () => {
          await connect();
          await greetAgain();
          await poll();
        });
      });
    }
    // The worker has just started, for whatever reason: if the user has pairing on, be connected.
    void quietly('pairing connect', connect);
  },

  handlers: {
    'pairing.status': () => info(),
    'pairing.setEnabled': async ({ on }) => {
      const doc = await loadDocument();
      if (on && !isModuleOn(doc.settings, 'pairing')) throw new LifeboatError('moduleOff', 'Pairing is switched off in Features.');
      if (on && !nativeTransport()) throw new LifeboatError('unsupported', 'This browser cannot talk to the Lifeboat app.');
      await setPairingEnabled(on);
      return info();
    },
    'pairing.poll': async () => {
      await connect();
      await poll();
    },
  },

  commands: {
    // The panel is opened by the runtime (PANEL_COMMANDS); nothing more to do here.
    'pairing.open': () => undefined,
  },

  remote: {
    'tabs.open': async (args) => {
      const url = webAddress(args.url);
      const active = args.active !== false;
      const [doc, live] = await Promise.all([loadDocument(), loadLive()]);
      if (args.newWindow === true) {
        if (!capabilities().windows) throw new LifeboatError('unsupported', 'This browser cannot open a window from an extension.');
        const created = await chrome.windows.create({ url, focused: active });
        const tab = created?.tabs?.[0];
        if (created?.id === undefined || tab?.id === undefined) throw new LifeboatError('failed', 'The window could not be opened.');
        return { tabId: tab.id, windowId: created.id };
      }
      const windowId = typeof args.windowId === 'number' ? args.windowId : undefined;
      if (typeof args.itemId === 'string' && doc.items.some((item) => item.id === args.itemId)) {
        // The item's one tab: opened if it is closed, focused if it is open.
        await openItem(args.itemId, windowId);
        const linked = Object.values((await loadLive()).tabs).find((tab) => tab.itemId === args.itemId);
        if (!linked) throw new LifeboatError('failed', 'The item could not be opened.');
        return { tabId: linked.id, windowId: linked.windowId };
      }
      const spaceId = validSpaceId(doc, typeof args.spaceId === 'string' ? args.spaceId : null) ?? activeSpaceOf(live, doc, windowId ?? live.lastFocusedWindowId);
      if (!spaceId) throw new LifeboatError('failed', 'There is no Space to open the tab in.');
      const tab = await openInSpace({ url, spaceId, windowId: windowId ?? null, active });
      if (tab?.id === undefined) throw new LifeboatError('failed', 'The tab could not be opened.');
      return { tabId: tab.id, windowId: tab.windowId };
    },
    'tabs.focus': async (args) => {
      if (!(await focusTab(int(args.tabId, 'tabId')))) throw new LifeboatError('noTab', 'That tab is no longer open.');
      return {};
    },
    'tabs.close': async (args) => {
      const ids = Array.isArray(args.tabIds) ? args.tabIds.filter((id): id is number => Number.isInteger(id)) : [];
      // Closed on the user's say-so in the app: archived like any tab closed by hand, so it can be found again.
      await archiveAndClose(ids, 'manual');
      return {};
    },
    'tabs.navigate': async (args) => {
      await chrome.tabs.update(int(args.tabId, 'tabId'), { url: webAddress(args.url) });
      return {};
    },
    'tabs.move': async (args) => {
      const tabId = int(args.tabId, 'tabId');
      const tab = await getTab(tabId);
      if (!tab) throw new LifeboatError('noTab', 'That tab is no longer open.');
      const windowId = typeof args.windowId === 'number' ? args.windowId : tab.windowId;
      const index = typeof args.index === 'number' ? args.index : undefined;
      if (windowId !== tab.windowId || index !== undefined) {
        if (!capabilities().tabsMove) throw new LifeboatError('unsupported', 'This browser cannot move tabs from an extension.');
        await chrome.tabs.move(tabId, { windowId, index: index ?? -1 });
      }
      if (typeof args.spaceId === 'string') {
        const doc = await loadDocument();
        const spaceId = validSpaceId(doc, args.spaceId);
        if (!spaceId) throw new LifeboatError('badArguments', 'That Space does not exist.');
        await moveTabToSpace(tabId, spaceId);
      }
      return {};
    },
    'windows.focus': async (args) => {
      await chrome.windows.update(int(args.windowId, 'windowId'), { focused: true });
      return {};
    },
    'windows.setFrame': async (args) => {
      const windowId = int(args.windowId, 'windowId');
      const frame = (typeof args.frame === 'object' && args.frame !== null ? args.frame : {}) as Record<string, unknown>;
      const win = await getWindow(windowId);
      if (!win) throw new LifeboatError('noWindow', 'That window is no longer open.');
      const number = (value: unknown): number | undefined => (typeof value === 'number' && Number.isFinite(value) ? Math.round(value) : undefined);
      // A minimized, maximized or full-screen window has no frame to set until it is made normal.
      if (win.state !== 'normal') await chrome.windows.update(windowId, { state: 'normal' });
      await chrome.windows.update(windowId, { left: number(frame.x), top: number(frame.y), width: number(frame.width), height: number(frame.height) });
      return {};
    },
    'spaces.activate': async (args) => {
      const doc = await loadDocument();
      const spaceId = validSpaceId(doc, typeof args.spaceId === 'string' ? args.spaceId : null);
      if (!spaceId) throw new LifeboatError('badArguments', 'That Space does not exist.');
      await activateSpace(spaceId);
      return {};
    },
  },

  onStart: () => connect(),
  onSwitch: async (on) => {
    if (on) await connect();
    else await disconnect();
  },
  onDocumentChanged: (doc) => sendDocument(doc),
};
