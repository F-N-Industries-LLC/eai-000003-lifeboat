/**
 * Pairing with the Lifeboat app (E6), the extension's side of
 * shared/schema/pairing-protocol.md, version 1.
 *
 * What is remembered lives in storage: whether the user turned pairing on and
 * where the handshake stands (`lifeboat.pairing`), and the token the app gave
 * (`lifeboat.device`). What lives in memory is only the connection itself:
 * the port to the native host, the slices of a chunked message that have
 * arrived so far, and the timer that gathers a burst of tab changes into one
 * snapshot. All of it belongs to the port and is gone with it; when the
 * worker starts again it reconnects and both sides send full state, which is
 * what makes every message safe to lose or repeat (constitution 9).
 *
 * The extension never depends on the app. If the host is missing, the app is
 * not running, the app is quit or the user declines, everything here goes
 * quiet and the sidebar works exactly as before with its own full copy.
 */
import { exportBackup } from '../core/backup';
import { isLifeboatError } from '../core/errors';
import type { MediaState } from '../core/media';
import { playersInOrder } from '../core/media';
import type { ArchiveEntry, BackupFile, LifeboatDocument } from '../core/model';
import { isModuleOn } from '../core/model';
import { adoptDocument, canonical, mergeFromApp } from '../core/pairing-merge';
import type { Envelope, PendingChunks } from '../core/pairing-protocol';
import { acceptChunk, envelope, fingerprint, NATIVE_HOST, PROTOCOL_VERSION, readEnvelope, refusal, splitMessage } from '../core/pairing-protocol';
import { siteOf } from '../core/url';
import { isRecord, toTime } from '../core/util';
import { browserId } from '../platform/browser-id';
import type { NativeTransport } from '../platform/capabilities';
import { capabilities, nativeTransport } from '../platform/capabilities';
import { KEYS } from '../storage/keys';
import { loadDevice, loadDocument, normalizeDocument, readKey, replaceDocument, updateDevice, updateKey, withLock } from '../storage/store';
import { loadPairingToken, savePairingToken } from '../storage/trusted-db';
import { archiveAndClose } from './archive';
import { isBoosted, loadBoostsDevice } from './boosts';
import { splitIdOf, tabUrl } from './browser';
import { quietly } from './guard';
import type { RoutedLink } from './routing-runner';
import { emptyMedia } from '../core/media';
import { loadLive, updateLive } from './state';
import { syncLive } from './tracker';

// ───────────────────────────── what is remembered ─────────────────────────────

export type PairingStatus =
  /** The user has not turned pairing on. */
  | 'off'
  | 'connecting'
  /** The host answered, the app is not running; the host keeps trying. */
  | 'waitingForApp'
  /** The app is asking its user whether to pair. */
  | 'awaitingConfirmation'
  | 'paired'
  /** The user said no in the app. Nothing is tried again until they ask from settings. */
  | 'declined'
  /** The browser found no native host: the Lifeboat app is not installed, or has not registered with this browser. */
  | 'hostMissing'
  /** The browser has not been allowed to talk to a native app. */
  | 'needsPermission'
  /** The app speaks a newer protocol than this extension. */
  | 'versionMismatch'
  /** Connected before, not now; a retry is scheduled. */
  | 'disconnected';

export interface PairingState {
  enabled: boolean;
  status: PairingStatus;
  appVersion: string | null;
  product: string | null;
  /** The browser's own words for the last failure, for the settings page. */
  lastError: string | null;
  lastConnectedAt: number | null;
  /** The first document from the app after pairing has been taken in. */
  adopted: boolean;
  /** A fingerprint of the document as both sides last agreed on it. */
  syncedHash: string | null;
  /** When this side last told the app what it has. */
  sentAt: number | null;
}

export const emptyPairing = (): PairingState => ({ enabled: false, status: 'off', appVersion: null, product: null, lastError: null, lastConnectedAt: null, adopted: false, syncedHash: null, sentAt: null });

export function loadPairing(): Promise<PairingState> {
  return readKey<PairingState>(KEYS.pairing, emptyPairing).then((state) => ({ ...emptyPairing(), ...state }));
}

export function updatePairing<T>(change: (state: PairingState) => T): Promise<T> {
  return updateKey<PairingState, T>(KEYS.pairing, emptyPairing, (state) => {
    Object.assign(state, { ...emptyPairing(), ...state });
    return change(state);
  });
}

export const PAIRING_ALARM = 'lifeboat.pairing';
/** The protocol's retry interval, which is also the shortest a browser alarm may repeat. */
export const RETRY_MINUTES = 0.5;
/** A burst of tab changes becomes one snapshot, sent this long after the first of them. */
export const SNAPSHOT_DELAY_MS = 50;

// ───────────────────────────── the connection (memory, by design) ─────────────────────────────

interface Link {
  transport: NativeTransport;
  port: chrome.runtime.Port | null;
  chunks: PendingChunks;
  snapshotTimer: ReturnType<typeof setTimeout> | null;
  /** The app has welcomed this browser as paired: state messages may flow. */
  live: boolean;
}

let link: Link | null = null;

export function isConnected(): boolean {
  return link !== null;
}

type RemoteRunner = (name: string, args: Record<string, unknown>) => Promise<unknown>;
// Set by the pairing feature module at start-up: how an app command is carried out. Wiring, not data.
let runRemote: RemoteRunner = () => Promise.reject(new Error('not wired'));

export function wireRemote(runner: RemoteRunner): void {
  runRemote = runner;
}

/** The id Safari hands to the containing app; Safari ignores it and always talks to the app the extension ships in. */
const SAFARI_APP_ID = 'app.lifeboat.Lifeboat';

function post(message: Envelope): void {
  const current = link;
  if (!current) return;
  for (const part of splitMessage(message)) {
    if (current.transport === 'port') {
      try {
        current.port?.postMessage(part);
      } catch {
        // The port closed under us; onDisconnect tidies up.
      }
    } else {
      void exchange(part);
    }
  }
}

/** Safari: one message to the app's handler, whose reply carries whatever the app had queued for us. */
async function exchange(message: unknown): Promise<void> {
  try {
    const reply = (await chrome.runtime.sendNativeMessage(SAFARI_APP_ID, message as object)) as unknown;
    const queued = isRecord(reply) && Array.isArray(reply.messages) ? reply.messages : [];
    for (const raw of queued) await receive(raw);
  } catch (error) {
    await dropped(error instanceof Error ? error.message : String(error));
  }
}

/** Safari: asks the app for what it has queued. Called about once a second while a Lifeboat page is open. */
export async function poll(): Promise<void> {
  if (!link || link.transport !== 'poll') return;
  await exchange({ type: 'poll' });
}

/**
 * The pairing token, from the store content scripts cannot reach
 * (src/storage/trusted-db.ts). A token an earlier version left in
 * storage.local is moved there first.
 */
export async function pairingToken(): Promise<string | null> {
  const device = await loadDevice();
  if ('pairingToken' in device) {
    const legacy = typeof device.pairingToken === 'string' && device.pairingToken ? device.pairingToken : null;
    if (legacy) await savePairingToken(legacy);
    await updateDevice((state) => {
      delete state.pairingToken;
    });
  }
  return loadPairingToken();
}

async function hello(): Promise<void> {
  const [token, caps] = [await pairingToken(), capabilities()];
  post(
    envelope('hello', {
      extensionVersion: chrome.runtime.getManifest().version,
      browser: browserId(),
      capabilities: { sidePanel: caps.sidePanel, tabGroups: caps.tabGroups, splitView: caps.splitView, userScripts: caps.userScripts, tabsMove: caps.tabsMove },
      token,
      // An extension is not told which profile it runs in.
      profileHint: null,
    }),
  );
}

async function setRetry(on: boolean): Promise<void> {
  if (!capabilities().alarms) return;
  if (on) {
    if (!(await chrome.alarms.get(PAIRING_ALARM))) await chrome.alarms.create(PAIRING_ALARM, { periodInMinutes: RETRY_MINUTES });
  } else {
    await chrome.alarms.clear(PAIRING_ALARM);
  }
}

/** The connection ended, or never started. The extension carries on alone; the alarm tries again. */
async function dropped(reason: string | null): Promise<void> {
  const current = link;
  link = null;
  if (current?.snapshotTimer) clearTimeout(current.snapshotTimer);
  try {
    current?.port?.disconnect();
  } catch {
    // Already closed.
  }
  await updatePairing((state) => {
    if (!state.enabled || state.status === 'declined' || state.status === 'off') return;
    state.lastError = reason;
    if (reason && /host not found|not found/i.test(reason)) state.status = 'hostMissing';
    else if (reason && /forbidden|not allowed|permission/i.test(reason)) state.status = 'needsPermission';
    else if (state.status !== 'versionMismatch') state.status = 'disconnected';
  });
}

/** Connects if the user has pairing on and no connection exists. Safe to call at any time, any number of times. */
export async function connect(): Promise<void> {
  if (link) return;
  const [doc, state] = await Promise.all([loadDocument(), loadPairing()]);
  if (!state.enabled || state.status === 'declined' || !isModuleOn(doc.settings, 'pairing')) return;
  const transport = nativeTransport();
  if (!transport) return;
  if (link) return; // Another event got here first while storage was being read.
  await setRetry(true);

  if (transport === 'poll') {
    if (typeof chrome.runtime.sendNativeMessage !== 'function') return;
    link = { transport, port: null, chunks: new Map(), snapshotTimer: null, live: false };
    await updatePairing((s) => {
      if (s.status !== 'paired') s.status = 'connecting';
    });
    await hello();
    return;
  }

  if (typeof chrome.runtime.connectNative !== 'function') {
    await updatePairing((s) => {
      s.status = 'needsPermission';
    });
    return;
  }
  let port: chrome.runtime.Port;
  try {
    port = chrome.runtime.connectNative(NATIVE_HOST);
  } catch (error) {
    await updatePairing((s) => {
      s.status = 'needsPermission';
      s.lastError = error instanceof Error ? error.message : String(error);
    });
    return;
  }
  const mine: Link = { transport, port, chunks: new Map(), snapshotTimer: null, live: false };
  link = mine;
  port.onMessage.addListener((message: unknown) => {
    void quietly('pairing message', () => receive(message));
  });
  port.onDisconnect.addListener(() => {
    const reason = chrome.runtime.lastError?.message ?? null;
    if (link === mine) void quietly('pairing disconnected', () => dropped(reason));
  });
  await updatePairing((s) => {
    s.status = 'connecting';
    s.lastError = null;
  });
  await hello();
}

/** Ends the connection on purpose. */
export async function disconnect(): Promise<void> {
  const current = link;
  link = null;
  if (current?.snapshotTimer) clearTimeout(current.snapshotTimer);
  try {
    current?.port?.disconnect();
  } catch {
    // Already closed.
  }
}

/** The user turned pairing on or off in settings. */
export async function setPairingEnabled(on: boolean): Promise<void> {
  if (on) {
    await updatePairing((state) => {
      state.enabled = true;
      state.status = 'connecting';
      state.lastError = null;
    });
    await disconnect();
    await connect();
    return;
  }
  await disconnect();
  await setRetry(false);
  await updatePairing((state) => {
    Object.assign(state, emptyPairing());
  });
  // Unpairing forgets the token: pairing again asks the app's user again.
  await savePairingToken(null);
  await updateDevice((device) => {
    delete device.pairingToken;
  });
}

// ───────────────────────────── what the extension sends ─────────────────────────────

/** `tabs.snapshot`: every window, tab and group, in the protocol's shapes. */
export async function buildSnapshot(): Promise<{ windows: unknown[]; groups: unknown[] }> {
  const [windows, live, doc, boosts] = await Promise.all([chrome.windows.getAll({ populate: true }), loadLive(), loadDocument(), loadBoostsDevice()]);
  const groups = capabilities().tabGroups ? await chrome.tabGroups.query({}).catch(() => []) : [];
  const out: unknown[] = [];
  for (const win of windows) {
    // Private windows are never sent; nor are Lifeboat's own small windows, which are not the user's.
    // A Peek preview is one of those until it is expanded: it is no tab of the user's, here or in the app.
    if (win.id === undefined || win.incognito) continue;
    const kind = live.windows[win.id]?.kind;
    if (kind === 'commandBar' || kind === 'tool' || kind === 'peek') continue;
    const tabs = win.tabs ?? [];
    out.push({
      id: win.id,
      focused: win.focused === true,
      type: win.type === 'normal' ? 'normal' : win.type === 'app' ? 'app' : 'popup',
      state: win.state === 'minimized' || win.state === 'maximized' || win.state === 'fullscreen' ? win.state : 'normal',
      frame: { x: win.left ?? 0, y: win.top ?? 0, width: win.width ?? 0, height: win.height ?? 0 },
      tabs: tabs
        .filter((tab) => tab.id !== undefined)
        .map((tab) => {
          const record = live.tabs[tab.id as number];
          const splitId = splitIdOf(tab);
          const partner = splitId !== undefined ? tabs.find((other) => other.id !== tab.id && splitIdOf(other) === splitId) : undefined;
          const url = tabUrl(tab);
          return {
            id: tab.id,
            index: tab.index,
            title: tab.title ?? '',
            url,
            active: tab.active === true,
            loading: tab.status === 'loading',
            pinned: tab.pinned === true,
            audible: tab.audible === true,
            muted: tab.mutedInfo?.muted === true,
            groupId: tab.groupId ?? -1,
            splitWith: partner?.id ?? null,
            spaceId: record?.spaceId ?? null,
            itemId: record?.itemId ?? null,
            boosted: isBoosted(doc, boosts, siteOf(url)),
            lastViewed: toTime(record?.lastViewed ?? tab.lastAccessed ?? Date.now()),
          };
        }),
    });
  }
  return {
    windows: out,
    groups: groups.map((group) => ({ id: group.id, windowId: group.windowId, title: group.title ?? '', color: group.color, collapsed: group.collapsed === true, spaceId: live.groups[group.id] ?? null })),
  };
}

export async function sendSnapshot(): Promise<void> {
  if (!link?.live) return;
  const snapshot = await buildSnapshot();
  post(envelope('tabs.snapshot', snapshot));
}

/**
 * Something about the tabs changed: a snapshot goes out 50 ms after the first
 * change of a burst. Does nothing, and costs nothing, while not paired.
 */
export function snapshotSoon(): void {
  const current = link;
  if (!current?.live || current.snapshotTimer) return;
  current.snapshotTimer = setTimeout(() => {
    current.snapshotTimer = null;
    if (link === current) void quietly('pairing snapshot', sendSnapshot);
  }, SNAPSHOT_DELAY_MS);
}

export async function sendMedia(state?: MediaState): Promise<void> {
  if (!link?.live) return;
  const media = state ?? (await readKey<MediaState>(KEYS.media, emptyMedia));
  post(
    envelope('media.state', {
      players: playersInOrder({ ...emptyMedia(), ...media }).map((player) => ({
        tabId: player.tabId,
        title: player.mediaTitle ?? player.title,
        artist: player.artist,
        playing: player.playing,
        muted: player.muted,
        hasNext: player.hasNext,
        hasPrevious: player.hasPrevious,
        canPictureInPicture: player.canPictureInPicture,
        inPictureInPicture: player.inPictureInPicture,
      })),
    }),
  );
}

function documentFile(doc: LifeboatDocument, now: number): BackupFile {
  return exportBackup(doc, { now, appVersion: chrome.runtime.getManifest().version });
}

/** `data.changed`: this side's whole document, sent after pairing and after every local edit the app has not seen. */
export async function sendDocument(doc?: LifeboatDocument, force = false): Promise<void> {
  if (!link?.live) return;
  const current = doc ?? (await loadDocument());
  const hash = fingerprint(canonical(current));
  const state = await loadPairing();
  if (!force && state.syncedHash === hash) return; // The app already has exactly this.
  const now = Date.now();
  post(envelope('data.changed', { document: documentFile(current, now) }));
  await updatePairing((s) => {
    s.syncedHash = hash;
    s.sentAt = now;
  });
}

export function sendArchiveAdded(entries: readonly ArchiveEntry[]): void {
  if (!link?.live || entries.length === 0) return;
  post(envelope('archive.added', { entries }));
}

export function sendLinkRouted(routed: RoutedLink): void {
  if (!link?.live || routed.result.ruleId === null) return;
  post(envelope('link.routed', { url: routed.url, tabId: routed.tabId, destination: { kind: routed.result.kind, value: routed.result.value } }));
}

async function sendEverything(): Promise<void> {
  if (link) link.live = true;
  await sendSnapshot();
  await sendMedia();
  await sendDocument(undefined, true);
}

// ───────────────────────────── what the app sends ─────────────────────────────

/** Takes in the app's document (`data.replace`). */
export function applyRemoteDocument(raw: unknown): Promise<void> {
  return withLock('pairing.data', async () => {
    if (!isRecord(raw) || !Array.isArray(raw.spaces) || !Array.isArray(raw.items)) return; // Not a document: ignore it whole.
    const incoming = normalizeDocument(raw);
    const [local, state] = await Promise.all([loadDocument(), loadPairing()]);
    const now = Date.now();
    const first = !state.adopted;
    const outcome = first ? adoptDocument(local, incoming, now, state.sentAt) : { ...mergeFromApp(local, incoming, now), idMap: {} as Record<string, string> };
    if (outcome.doc.spaces.length === 0) return; // A document with no Space cannot be shown; keep ours.

    const changed = canonical(outcome.doc) !== canonical(local);
    const agreed = canonical(outcome.doc) === canonical(incoming);
    // Both sides will hold the same thing: remembered before the document is written, so the change notice
    // that write causes is not sent back to the app as if it were an edit made here.
    if (agreed) {
      await updatePairing((s) => {
        s.syncedHash = fingerprint(canonical(outcome.doc));
      });
    }
    if (changed) {
      // A Space that is going has its open tabs archived first: nothing is deleted without an archive entry.
      if (outcome.deletedSpaceIds.length > 0) {
        const gone = new Set(outcome.deletedSpaceIds);
        const live = await loadLive();
        const tabIds = Object.values(live.tabs)
          .filter((tab) => tab.spaceId && gone.has(tab.spaceId))
          .map((tab) => tab.id);
        await archiveAndClose(tabIds, 'spaceDeleted', { includeLinked: true });
      }
      await replaceDocument(outcome.doc);
      const map = outcome.idMap;
      const spaces = new Set(outcome.doc.spaces.map((space) => space.id));
      const items = new Set(outcome.doc.items.map((item) => item.id));
      const heir = outcome.doc.spaces[0]?.id ?? null;
      const space = (id: string | null): string | null => (id === null ? null : spaces.has(map[id] ?? id) ? (map[id] ?? id) : heir);
      await updateLive((live) => {
        for (const tab of Object.values(live.tabs)) {
          if (tab.spaceId !== null) tab.spaceId = space(tab.spaceId);
          if (tab.itemId !== null) {
            const next = map[tab.itemId] ?? tab.itemId;
            tab.itemId = items.has(next) ? next : null;
            if (tab.itemId === null) delete tab.half;
          }
        }
        for (const [groupId, owner] of Object.entries(live.groups)) {
          const next = space(owner);
          if (next) live.groups[groupId] = next;
          else delete live.groups[groupId];
        }
        for (const win of Object.values(live.windows)) if (win.activeSpaceId !== null) win.activeSpaceId = space(win.activeSpaceId);
        if (live.activeSpaceId !== null) live.activeSpaceId = space(live.activeSpaceId);
      });
      await syncLive();
    }

    await updatePairing((s) => {
      s.adopted = true;
    });
    // This side knows something the app's copy does not (an edit made meanwhile, or JavaScript kept off): say so.
    // Not forced: a document already sent exactly like this is not sent again, so two sides that keep
    // disagreeing about something settle after one round and cannot send to each other for ever.
    if (!agreed) await sendDocument(outcome.doc);
  });
}

async function command(message: Envelope): Promise<void> {
  const payload = isRecord(message.payload) ? message.payload : {};
  const name = typeof payload.name === 'string' ? payload.name : '';
  const args = isRecord(payload.args) ? payload.args : {};
  const reply = message.id ? { replyTo: message.id } : {};
  try {
    const data = await runRemote(name, args);
    post(envelope('result', { ok: true, data: isRecord(data) ? data : {} }, reply));
  } catch (error) {
    // One of the protocol's own words: unsupported, notFound, denied, or failed with the reason beside it.
    const answer = refusal(error);
    if (answer.error === 'failed' && !isLifeboatError(error)) console.error('[lifeboat] pairing command', name, error);
    post(envelope('result', answer, reply));
  }
}

/** Handles one message from the app or the host. An unknown type is answered `unknown` when it carries an id, and ignored otherwise. */
export async function receive(raw: unknown): Promise<void> {
  const message = readEnvelope(raw);
  if (!message || !link) return;

  if (message.v > PROTOCOL_VERSION) {
    // A newer protocol: say so, and each side works alone.
    post(envelope('result', { ok: false, error: 'version' }, message.id ? { replyTo: message.id } : {}));
    link.live = false;
    await updatePairing((state) => {
      state.status = 'versionMismatch';
    });
    return;
  }

  const payload = isRecord(message.payload) ? message.payload : {};
  switch (message.type) {
    case 'host.appNotRunning':
      link.live = false;
      await updatePairing((state) => {
        if (state.enabled) state.status = 'waitingForApp';
      });
      return;
    case 'welcome': {
      const paired = payload.paired === true;
      await updatePairing((state) => {
        state.appVersion = typeof payload.appVersion === 'string' ? payload.appVersion : null;
        state.product = typeof payload.product === 'string' ? payload.product : null;
        state.status = paired ? 'paired' : 'awaitingConfirmation';
        state.lastError = null;
        if (paired) state.lastConnectedAt = Date.now();
      });
      if (paired) await sendEverything();
      return;
    }
    case 'pair.confirmed': {
      if (typeof payload.token !== 'string' || !payload.token) return;
      const token = payload.token;
      await savePairingToken(token);
      await updatePairing((state) => {
        state.status = 'paired';
        state.lastConnectedAt = Date.now();
        // A new pairing: the app's next document is the merged one, to be taken whole.
        state.adopted = false;
        state.syncedHash = null;
      });
      await sendEverything();
      return;
    }
    case 'pair.declined':
      await updatePairing((state) => {
        state.status = 'declined';
      });
      await setRetry(false);
      await disconnect();
      return;
    case 'data.chunk': {
      const whole = acceptChunk(link.chunks, message.payload);
      if (whole) await receive(whole);
      return;
    }
    case 'data.replace':
      if (link.live) await applyRemoteDocument(payload.document);
      return;
    case 'command':
      if (link.live) await command(message);
      // Not paired (yet): the user has not agreed to this app acting here.
      else post(envelope('result', { ok: false, error: 'denied' }, message.id ? { replyTo: message.id } : {}));
      return;
    case 'snapshot.request':
      await sendSnapshot();
      return;
    case 'ping':
      post(envelope('pong', {}, message.id ? { replyTo: message.id } : {}));
      return;
    case 'result':
    case 'pong':
      // Answers to something this side sent. Nothing waits for them, and an answer is never answered.
      return;
    default:
      // An unknown type that carries an id is told so; without an id it is ignored.
      if (message.id) post(envelope('result', { ok: false, error: 'unknown' }, { replyTo: message.id }));
      return;
  }
}

/** While the host waits for the app to start, the greeting is repeated, in case the host could not hold on to it. */
export async function greetAgain(): Promise<void> {
  if (!link || link.live) return;
  const state = await loadPairing();
  if (state.status === 'waitingForApp' || state.status === 'connecting') await hello();
}
