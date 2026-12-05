/**
 * Wires the feature modules to the browser: bus handlers, commands, the
 * right-click menu, the minute tick and document-change notices. Everything
 * here is derived from the list of modules; nothing is remembered between
 * events.
 */
import { handle, handleFromContent, onRefused } from '../bus/bus';
import { record } from './diagnostics';
import { availableCommands, commandByManifestName, findCommand } from '../core/commands';
import { LifeboatError } from '../core/errors';
import type { LifeboatDocument } from '../core/model';
import { isModuleOn } from '../core/model';
import { capabilities } from '../platform/capabilities';
import { loadDocument, normalizeDocument, prepareDocument } from '../storage/store';
import { KEYS } from '../storage/keys';
import { flushOrphans, pruneArchiveIfDue } from './archive';
import { currentNormalWindow, getTab } from './browser';
import type { CommandContext, FeatureModule } from './feature';
import { quietly } from './guard';
import { applyLayout } from './layout';
import { openSidePanelNow, PANEL_COMMANDS } from './panel';
import { ensureSynced, markNewSession, syncLive } from './tracker';
import { pruneUndo } from './undo';

export const TICK_ALARM = 'lifeboat.tick';
const TICK_MINUTES = 1;

function usable(feature: FeatureModule, doc: LifeboatDocument): boolean {
  if (!isModuleOn(doc.settings, feature.id)) return false;
  const caps = capabilities();
  return (feature.requires ?? []).every((capability) => caps[capability]);
}

// ───────────────────────────── commands ─────────────────────────────

/**
 * Carries out a command by id. This is the one path every trigger takes: a
 * keyboard shortcut, the command bar, and the sidebar.
 */
export async function runCommand(features: readonly FeatureModule[], id: string, context: CommandContext = {}): Promise<void> {
  const command = findCommand(id);
  if (!command) throw new LifeboatError('unknownCommand', 'That command does not exist.');
  const doc = await loadDocument();
  if (!availableCommands(doc.settings, capabilities()).some((c) => c.id === id)) {
    throw new LifeboatError('commandOff', 'That command is switched off, or this browser cannot do it.');
  }
  await ensureSynced();
  const full: CommandContext = { ...context };
  if (!full.tab) {
    const win = await currentNormalWindow(full.windowId);
    full.tab = win?.tabs?.find((tab) => tab.active);
    if (full.windowId === undefined && win?.id !== undefined) full.windowId = win.id;
  }
  if (full.windowId === undefined && full.tab) full.windowId = full.tab.windowId;
  for (const feature of features) {
    const handler = feature.commands?.[id];
    if (handler && usable(feature, doc)) {
      await handler(full);
      return;
    }
  }
  throw new LifeboatError('commandOff', 'That command is switched off.');
}

// ───────────────────────────── commands from a paired app ─────────────────────────────

// The modules this worker was started with. Wiring, not data: it is set once,
// synchronously, every time the worker starts.
let installed: readonly FeatureModule[] = [];

/**
 * Carries out a pairing-protocol command by name, whichever module owns it. A
 * command nobody can carry out here (its module is off, the browser lacks the
 * capability, or the name is unknown) is refused as `unsupported`, which is
 * what the app is told (constitution 5).
 */
export async function runRemoteCommand(name: string, args: Record<string, unknown>): Promise<unknown> {
  const doc = await loadDocument();
  for (const feature of installed) {
    const handler = feature.remote?.[name];
    if (!handler) continue;
    if (!usable(feature, doc)) break;
    await ensureSynced();
    return handler(args);
  }
  throw new LifeboatError('unsupported', 'This browser cannot do that.');
}

// ───────────────────────────── right-click menu ─────────────────────────────

/** Rebuilds the right-click menu from scratch. Safe to call at any time. */
export async function rebuildContextMenus(features: readonly FeatureModule[]): Promise<void> {
  if (!capabilities().contextMenus) return;
  const doc = await loadDocument();
  await chrome.contextMenus.removeAll();
  for (const feature of features) {
    if (!feature.contextMenus || !usable(feature, doc)) continue;
    for (const entry of feature.contextMenus(doc)) {
      chrome.contextMenus.create({ id: entry.id, title: entry.title, contexts: entry.contexts, ...(entry.parentId ? { parentId: entry.parentId } : {}) }, () => {
        void chrome.runtime.lastError; // An entry that already exists is fine.
      });
    }
  }
}

function menuSignature(doc: LifeboatDocument): string {
  return JSON.stringify([doc.spaces.map((s) => [s.id, s.name, s.order]), doc.settings.modules ?? {}, doc.settings.miniWindowEnabled ?? true, doc.boosts.map((b) => b.site)]);
}

// ───────────────────────────── start-up ─────────────────────────────

/**
 * Asks the browser to keep storage.local away from content scripts, where it
 * offers that (X9.9). Chromium has long accepted this only for
 * storage.session and Safari may not have it at all, so nothing depends on it:
 * no content script reads storage, and the pairing token and the approval of
 * Boost JavaScript live in src/storage/trusted-db.ts, which a content script
 * cannot reach either way. Returns whether the browser agreed.
 */
export async function restrictStorageAccess(): Promise<boolean> {
  const area = chrome.storage?.local as (chrome.storage.StorageArea & { setAccessLevel?: (options: { accessLevel: string }) => Promise<void> }) | undefined;
  if (typeof area?.setAccessLevel !== 'function') return false;
  try {
    await area.setAccessLevel({ accessLevel: 'TRUSTED_CONTEXTS' });
    return true;
  } catch {
    return false;
  }
}

async function start(features: readonly FeatureModule[], reason: 'install' | 'update' | 'startup'): Promise<void> {
  await record((await restrictStorageAccess()) ? 'storage.restricted' : 'storage.unrestricted');
  const doc = await prepareDocument();
  if (reason === 'startup') await markNewSession();
  await syncLive();
  if (capabilities().alarms) await chrome.alarms.create(TICK_ALARM, { periodInMinutes: TICK_MINUTES });
  if (capabilities().sidePanel) await chrome.sidePanel.setPanelBehavior({ openPanelOnActionClick: true }).catch(() => undefined);
  await rebuildContextMenus(features);
  if (isModuleOn(doc.settings, 'spaces')) await quietly('layout', applyLayout);
  for (const feature of features) {
    if (feature.onStart && usable(feature, doc)) await quietly(`${feature.id} start`, async () => feature.onStart?.(reason));
  }
}

/** The minute tick: reconcile, archive what vanished, then let each module do its periodic work. */
export async function tick(features: readonly FeatureModule[], now = Date.now()): Promise<void> {
  const doc = await prepareDocument();
  await syncLive();
  await flushOrphans(now);
  await pruneUndo(now);
  await pruneArchiveIfDue(now);
  for (const feature of features) {
    if (feature.onTick && usable(feature, doc)) await quietly(`${feature.id} tick`, async () => feature.onTick?.(now));
  }
}

/**
 * Installs every listener. Called once, synchronously, at the top level of the
 * service worker, so each listener exists before the event that woke the
 * worker is delivered.
 */
export function installRuntime(features: readonly FeatureModule[]): void {
  installed = features;
  // Every time the worker wakes, in case the browser does not keep the setting across restarts.
  void restrictStorageAccess();
  // A refused request is noted by its type only, written as one word (settings.set → settingsSet).
  onRefused((type) => void record('message.refused', { code: type.replace(/[^A-Za-z0-9]+([A-Za-z0-9])/g, (_, next: string) => next.toUpperCase()) }, 'error'));
  for (const feature of features) {
    if (feature.handlers) handle(feature.handlers);
    if (feature.contentHandlers) handleFromContent(feature.contentHandlers);
  }
  handle({
    'command.run': async ({ id, spaceId, tabId, windowId, targetTabId }) => {
      // Asked for from a page of ours in answer to a key press or click: the panel may still be opened now.
      if (PANEL_COMMANDS[id]) openSidePanelNow(windowId);
      const tab = tabId !== undefined ? ((await getTab(tabId)) ?? undefined) : undefined;
      await runCommand(features, id, { ...(tab ? { tab } : {}), ...(windowId !== undefined ? { windowId } : {}), ...(spaceId ? { spaceId } : {}), ...(targetTabId !== undefined ? { targetTabId } : {}) });
    },
  });

  chrome.runtime.onInstalled.addListener((details) => {
    void quietly('install', () => start(features, details.reason === 'install' ? 'install' : 'update'));
  });
  chrome.runtime.onStartup.addListener(() => {
    void quietly('startup', () => start(features, 'startup'));
  });

  if (capabilities().alarms) {
    chrome.alarms.onAlarm.addListener((alarm) => {
      if (alarm.name === TICK_ALARM) void quietly('tick', () => tick(features));
    });
  }

  if (capabilities().commands) {
    chrome.commands.onCommand.addListener((name, tab) => {
      const command = commandByManifestName(name);
      if (!command) return;
      // Opening the side panel is only allowed in direct response to the key
      // press, so it happens before anything asynchronous.
      if (PANEL_COMMANDS[command.id]) openSidePanelNow(tab?.windowId);
      void quietly(`command ${command.id}`, () => runCommand(features, command.id, tab ? { tab, windowId: tab.windowId, trigger: 'key' } : { trigger: 'key' }));
    });
  }

  if (capabilities().contextMenus) {
    chrome.contextMenus.onClicked.addListener((info, tab) => {
      void quietly('context menu', async () => {
        const doc = await loadDocument();
        await ensureSynced();
        for (const feature of features) {
          if (feature.onContextMenu && usable(feature, doc)) await feature.onContextMenu(info, tab);
        }
      });
    });
  }

  chrome.storage.onChanged.addListener((changes, area) => {
    const change = area === 'local' ? changes[KEYS.doc] : undefined;
    if (!change) return;
    void quietly('document changed', async () => {
      const doc = normalizeDocument(change.newValue);
      const previous = change.oldValue === undefined ? null : normalizeDocument(change.oldValue);
      if (!previous || menuSignature(previous) !== menuSignature(doc)) await rebuildContextMenus(features);
      for (const feature of features) {
        if (feature.onSwitch && previous && isModuleOn(previous.settings, feature.id) !== isModuleOn(doc.settings, feature.id)) {
          await quietly(`${feature.id} switch`, async () => feature.onSwitch?.(isModuleOn(doc.settings, feature.id), doc));
        }
        if (feature.onDocumentChanged && usable(feature, doc)) await feature.onDocumentChanged(doc, previous);
      }
    });
  });

  for (const feature of features) feature.register?.();
}
