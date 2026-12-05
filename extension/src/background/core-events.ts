/**
 * The browser events Lifeboat always listens to, whatever modules are on:
 * they keep the live state true. After the state is updated, the Spaces,
 * routing and archive behaviour that depends on the event runs, each only
 * while its module is on.
 */
import type { LifeboatDocument } from '../core/model';
import { isModuleOn } from '../core/model';
import { capabilities } from '../platform/capabilities';
import { loadDocument } from '../storage/store';
import { archiveClosedByHand } from './archive';
import { quietly } from './guard';
import { adoptTab, followActiveTab } from './layout';
import { routeNewTab } from './routing-runner';
import { ensureSynced, groupCreated, groupRemoved, refreshWindowTabs, tabActivated, tabCreated, tabRemoved, tabReplaced, tabUpdated, windowCreated, windowFocused, windowRemoved } from './tracker';

// Browser events are handled one at a time, in the order they arrived: a tab's
// "title changed" must be recorded before its "closed". This is a queue of
// work in flight, not data; when the worker stops there is nothing in it.
let queue: Promise<void> = Promise.resolve();

function on(label: string, work: (doc: LifeboatDocument) => Promise<void>): void {
  const run = (): Promise<void> =>
    quietly(label, async () => {
      await ensureSynced();
      await work(await loadDocument());
    });
  queue = queue.then(run, run);
}

export function installCoreEvents(): void {
  chrome.tabs.onCreated.addListener((tab) => {
    on('tab created', async (doc) => {
      const created = await tabCreated(tab);
      if (!created || tab.id === undefined) return;
      // Routing first: if a rule sends the tab elsewhere, there is no point grouping it here.
      if (!created.expected) await routeNewTab(tab.id);
      if (isModuleOn(doc.settings, 'spaces')) await adoptTab(tab.id);
    });
  });

  chrome.tabs.onUpdated.addListener((tabId, change, tab) => {
    // Loading progress, icons and sound are of no interest; leave before touching storage.
    if (change.url === undefined && change.title === undefined && change.groupId === undefined && change.pinned === undefined && (change as { splitViewId?: number }).splitViewId === undefined) return;
    on('tab updated', async (doc) => {
      const result = await tabUpdated(tabId, change, tab);
      if (!result) return;
      if (change.url !== undefined && !result.record.routed) await routeNewTab(tabId);
      if (isModuleOn(doc.settings, 'spaces')) {
        if (result.spaceChanged && tab.active) await followActiveTab(tab.windowId, tabId);
        if (change.pinned === false) await adoptTab(tabId);
      }
    });
  });

  chrome.tabs.onActivated.addListener(({ tabId, windowId }) => {
    on('tab activated', async (doc) => {
      await tabActivated(tabId, windowId);
      if (isModuleOn(doc.settings, 'spaces')) await followActiveTab(windowId, tabId);
    });
  });

  chrome.tabs.onRemoved.addListener((tabId, info) => {
    on('tab removed', async () => {
      const removed = await tabRemoved(tabId, info);
      // Tabs the user closes by hand enter the archive too (F8 requirement 5).
      if (removed?.byHand) await archiveClosedByHand(removed.record);
    });
  });

  chrome.tabs.onMoved.addListener((_tabId, info) => on('tab moved', () => refreshWindowTabs(info.windowId)));
  chrome.tabs.onAttached.addListener((_tabId, info) => on('tab attached', () => refreshWindowTabs(info.newWindowId)));
  chrome.tabs.onReplaced.addListener((added, removed) => on('tab replaced', () => tabReplaced(added, removed)));

  chrome.windows.onCreated.addListener((window) => on('window created', () => windowCreated(window)));
  chrome.windows.onRemoved.addListener((windowId) => on('window removed', () => windowRemoved(windowId)));
  chrome.windows.onFocusChanged.addListener((windowId) => on('window focused', () => windowFocused(windowId)));

  if (capabilities().tabGroups) {
    chrome.tabGroups.onCreated.addListener((group) => on('group created', () => groupCreated(group)));
    chrome.tabGroups.onRemoved.addListener((group) => on('group removed', () => groupRemoved(group)));
  }
}
