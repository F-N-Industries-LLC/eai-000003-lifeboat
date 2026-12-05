/**
 * Acting on several open tabs at once (build document X9.3): close, pin, move
 * to a Space, and reorder, each in the order given and each undone as a whole
 * by one Undo.
 */
import type { UndoInfo } from '../bus/protocol';
import { LifeboatError } from '../core/errors';
import type { Id } from '../core/model';
import { capabilities } from '../platform/capabilities';
import { loadDocument } from '../storage/store';
import { archiveAndClose } from './archive';
import { getTab } from './browser';
import type { PinOptions } from './items';
import { pinTab, reorderTab } from './items';
import { moveTabToSpace } from './layout';
import { loadLive, validSpaceId } from './state';
import { pushUndo } from './undo';

const count = (n: number): string => `${n} ${n === 1 ? 'tab' : 'tabs'}`;

function unique(tabIds: readonly number[]): number[] {
  return [...new Set(tabIds.filter((id) => Number.isInteger(id)))];
}

/** Archives and closes the tabs. One Undo reopens every one of them where it stood. */
export async function closeMany(tabIds: readonly number[]): Promise<UndoInfo | null> {
  const closedTabs = await archiveAndClose(unique(tabIds), 'manual');
  if (closedTabs.length === 0) return null;
  return pushUndo({ label: `Closed ${count(closedTabs.length)}`, closedTabs });
}

/** Pins the tabs, or adds them to Favorites, in the order given. One Undo takes back exactly the items this made. */
export async function pinMany(tabIds: readonly number[], options: PinOptions = {}): Promise<UndoInfo | null> {
  const before = new Set((await loadDocument()).items.map((item) => item.id));
  const live = await loadLive();
  const made: Id[] = [];
  let index = options.index;
  let problem: unknown = null;
  for (const tabId of unique(tabIds)) {
    // A tab that already is an item's tab is left as it is.
    if (live.tabs[tabId]?.itemId) continue;
    try {
      const item = await pinTab(tabId, { ...options, ...(index !== undefined ? { index } : {}) });
      if (!before.has(item.id) && !made.includes(item.id)) {
        made.push(item.id);
        if (index !== undefined) index += 1;
      }
    } catch (error) {
      // Favorites being full, or a tab with no address yet, stops that tab only.
      problem ??= error;
    }
  }
  if (made.length === 0) {
    if (problem) throw problem;
    return null;
  }
  const verb = options.kind === 'favorite' ? 'Added' : 'Pinned';
  return pushUndo({ label: options.kind === 'favorite' ? `${verb} ${count(made.length)} to Favorites` : `${verb} ${count(made.length)}`, unpin: made });
}

/** Moves the tabs to a Space, in the order given. One Undo sends each back to the Space it came from. */
export async function moveManyToSpace(tabIds: readonly number[], spaceId: Id): Promise<UndoInfo | null> {
  const doc = await loadDocument();
  const space = doc.spaces.find((entry) => entry.id === spaceId);
  if (!space || !validSpaceId(doc, spaceId)) throw new LifeboatError('noSpace', 'That Space no longer exists.');
  const live = await loadLive();
  const moveBack: { tabId: number; spaceId: Id }[] = [];
  for (const tabId of unique(tabIds)) {
    const from = live.tabs[tabId]?.spaceId;
    if (!from || from === spaceId) continue;
    await moveTabToSpace(tabId, spaceId);
    // Where tabs cannot be moved the tab is reopened under a new id, and there is nothing to send back.
    if (await getTab(tabId)) moveBack.push({ tabId, spaceId: from });
  }
  if (moveBack.length === 0) return null;
  return pushUndo({ label: `Moved ${count(moveBack.length)} to “${space.name}”`, moveBack: moveBack.reverse() });
}

/**
 * Moves the tabs, keeping the order given, to just before `beforeTabId` in the
 * browser's tab strip (null: the end of their Space). One Undo puts each back.
 */
export async function reorderMany(tabIds: readonly number[], beforeTabId: number | null): Promise<UndoInfo | null> {
  if (!capabilities().tabsMove) throw new LifeboatError('unsupported', 'This browser cannot reorder tabs from an extension.');
  const ids = unique(tabIds).filter((id) => id !== beforeTabId);
  if (ids.length === 0) return null;
  const moving = new Set(ids);
  // What each tab stood before, read from the strip itself, so Undo can put it back.
  const reorderBack: { tabId: number; beforeTabId: number | null }[] = [];
  const strip = (await chrome.tabs.query({})).sort((a, b) => a.windowId - b.windowId || a.index - b.index);
  for (let i = strip.length - 1; i >= 0; i--) {
    const tab = strip[i] as chrome.tabs.Tab;
    if (tab.id === undefined || !moving.has(tab.id)) continue;
    const next = strip[i + 1];
    const sameGroup = next !== undefined && next.windowId === tab.windowId && (next.groupId ?? -1) === (tab.groupId ?? -1) && next.pinned === tab.pinned;
    reorderBack.push({ tabId: tab.id, beforeTabId: sameGroup && next.id !== undefined ? next.id : null });
  }
  const orderBefore = strip.map((tab) => tab.id).join(',');
  for (const tabId of ids) await reorderTab(tabId, beforeTabId);
  const orderAfter = (await chrome.tabs.query({})).sort((a, b) => a.windowId - b.windowId || a.index - b.index).map((tab) => tab.id).join(',');
  if (orderAfter === orderBefore) return null;
  return pushUndo({ label: `Moved ${count(reorderBack.length)}`, reorderBack });
}
