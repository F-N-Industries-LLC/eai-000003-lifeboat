/**
 * Split View (E3): Lifeboat drives the browser's own Split View and never
 * draws one of its own (constitution 4). The browser pairs two tabs only when
 * they sit next to each other in the same window, with the same pinned state
 * and in the same tab group, so `splitTabs` first moves the chosen tab beside
 * the other one (E3 requirement 5).
 *
 * API facts, checked against Chrome 158 and the reference for chrome.tabs:
 * `tabs.createSplit([a, b])` resolves to the Split View's id, the pair is shown
 * in tab-strip order whatever order the ids are given in, `tabs.unsplit(id)`
 * separates them, each tab carries `splitViewId` (-1 for none), and a tab moved
 * with `tabs.move` inside its pair stays in the pair. There is no call that
 * swaps the sides, so swapping is that move.
 */
import { createItem, findItem, updateItem } from '../core/document';
import { LifeboatError } from '../core/errors';
import type { Item } from '../core/model';
import { normalizeUrl } from '../core/url';
import { capabilities } from '../platform/capabilities';
import { loadDocument, updateDocument, withLock } from '../storage/store';
import { getTab, NO_GROUP, splitIdOf, tabUrl, whenNotDragging } from './browser';
import type { ItemOpenContext } from './items';
import { LAYOUT_LOCK, openInSpace } from './layout';
import { activeSpaceOf, loadLive, updateLive, validSpaceId } from './state';

interface SplitApi {
  createSplit(tabIds: [number, number]): Promise<number>;
  unsplit(splitViewId: number): Promise<void>;
}

function splitApi(): SplitApi {
  if (!capabilities().splitView) throw new LifeboatError('unsupported', 'This browser has no Split View an extension can drive.');
  return chrome.tabs as unknown as SplitApi;
}

/** The two tabs of a Split View, left first. Empty when the tab is in none. */
export async function splitMembers(tabId: number): Promise<chrome.tabs.Tab[]> {
  const tab = await getTab(tabId);
  const splitId = tab ? splitIdOf(tab) : undefined;
  if (!tab || splitId === undefined) return [];
  const siblings = await chrome.tabs.query({ windowId: tab.windowId });
  return siblings.filter((other) => splitIdOf(other) === splitId).sort((a, b) => a.index - b.index);
}

async function unsplitIfSplit(tab: chrome.tabs.Tab): Promise<void> {
  const splitId = splitIdOf(tab);
  if (splitId !== undefined) await whenNotDragging(() => splitApi().unsplit(splitId));
}

/**
 * Makes `moving` a neighbour of `anchor` that the browser will accept as its
 * pair: same window, same pinned state, same group, next to it. `anchor` stays
 * where it is. Must be called with the layout lock held.
 */
async function bringTogether(anchor: chrome.tabs.Tab, moving: chrome.tabs.Tab): Promise<void> {
  const caps = capabilities();
  const anchorId = anchor.id as number;
  const movingId = moving.id as number;

  if (moving.windowId !== anchor.windowId) {
    if (!caps.tabsMove) throw new LifeboatError('unsupported', 'This browser cannot move a tab to another window.');
    await whenNotDragging(() => chrome.tabs.move(movingId, { windowId: anchor.windowId, index: -1 }));
  }
  if (moving.pinned !== anchor.pinned) await chrome.tabs.update(movingId, { pinned: anchor.pinned });

  if (caps.tabGroups) {
    const current = await getTab(movingId);
    const wanted = anchor.groupId ?? NO_GROUP;
    if (current && (current.groupId ?? NO_GROUP) !== wanted) {
      if (wanted === NO_GROUP) await whenNotDragging(() => chrome.tabs.ungroup(movingId));
      else await whenNotDragging(() => chrome.tabs.group({ tabIds: [movingId], groupId: wanted }));
    }
  }

  const [a, b] = await Promise.all([getTab(anchorId), getTab(movingId)]);
  if (!a || !b) throw new LifeboatError('noTab', 'That tab is no longer open.');
  if (Math.abs(a.index - b.index) !== 1) {
    if (!caps.tabsMove) throw new LifeboatError('unsupported', 'This browser cannot move tabs next to each other.');
    // Taking a tab out from the left of the anchor shifts the anchor one place left.
    const index = b.index < a.index ? a.index : a.index + 1;
    await whenNotDragging(() => chrome.tabs.move(movingId, { index }));
  }
}

async function splitLocked(anchorId: number, otherId: number): Promise<number> {
  const api = splitApi();
  if (anchorId === otherId) throw new LifeboatError('sameTab', 'Pick a different tab to split with.');
  let [anchor, other] = await Promise.all([getTab(anchorId), getTab(otherId)]);
  if (!anchor || !other) throw new LifeboatError('noTab', 'That tab is no longer open.');
  const live = await loadLive();
  if (live.windows[anchor.windowId]?.kind !== 'normal') throw new LifeboatError('unsupported', 'Split View works in an ordinary browser window.');

  // Already a pair: nothing to do. Otherwise each leaves the pair it is in.
  const existing = splitIdOf(anchor);
  if (existing !== undefined && existing === splitIdOf(other)) return existing;
  await unsplitIfSplit(anchor);
  await unsplitIfSplit(other);

  await bringTogether(anchor, other);
  [anchor, other] = await Promise.all([getTab(anchorId), getTab(otherId)]);
  if (!anchor || !other) throw new LifeboatError('noTab', 'That tab is no longer open.');
  const pair = (anchor.index < other.index ? [anchorId, otherId] : [otherId, anchorId]) as [number, number];
  const splitId = await whenNotDragging(() => api.createSplit(pair));
  if (splitId === null) throw new LifeboatError('busy', 'The browser is busy with a tab being dragged. Try again.');

  const windowId = anchor.windowId;
  await updateLive((state) => {
    const first = state.tabs[anchorId];
    const second = state.tabs[otherId];
    if (first) first.splitId = splitId;
    if (second) {
      second.splitId = splitId;
      second.windowId = windowId;
      // The two now share a group, so they share a Space.
      if (first && !second.itemId) second.spaceId = first.spaceId;
    }
  });
  return splitId;
}

/** Shows two open tabs side by side, moving the second next to the first if it has to. */
export function splitTabs(anchorId: number, otherId: number): Promise<number> {
  return withLock(LAYOUT_LOCK, () => splitLocked(anchorId, otherId));
}

/** Separates the Split View a tab is in. Returns false when it was in none. */
export async function unsplitTab(tabId: number): Promise<boolean> {
  const api = splitApi();
  const tab = await getTab(tabId);
  const splitId = tab ? splitIdOf(tab) : undefined;
  if (splitId === undefined) return false;
  const members = await splitMembers(tabId);
  await whenNotDragging(() => api.unsplit(splitId));
  await updateLive((state) => {
    for (const member of members) if (member.id !== undefined) delete state.tabs[member.id]?.splitId;
  });
  return true;
}

/** Swaps the left and right page of the Split View a tab is in. */
export async function swapSplit(tabId: number): Promise<void> {
  const api = splitApi();
  if (!capabilities().tabsMove) throw new LifeboatError('unsupported', 'This browser cannot swap the sides of a split.');
  const [left, right] = await splitMembers(tabId);
  if (!left || !right || left.id === undefined || right.id === undefined) throw new LifeboatError('noSplit', 'This tab is not in a Split View.');
  const leftId = left.id;
  const rightId = right.id;
  await whenNotDragging(() => chrome.tabs.move(leftId, { index: right.index }));
  // Should a browser dissolve the pair when one half moves, pair them again in the new order.
  const after = await getTab(leftId);
  if (after && splitIdOf(after) === undefined) await whenNotDragging(() => api.createSplit([rightId, leftId]));

  // A pinned pair remembers its sides: they swap with the tabs.
  const live = await loadLive();
  const itemId = live.tabs[leftId]?.itemId;
  if (itemId && live.tabs[rightId]?.itemId === itemId) {
    await updateDocument((doc, now) => {
      const item = findItem(doc, itemId);
      if (item?.kind !== 'splitPair') return;
      updateItem(doc, itemId, { url: item.secondUrl ?? item.url, secondUrl: item.url, title: item.secondTitle ?? item.title, secondTitle: item.title }, now);
    });
    await updateLive((state) => {
      const first = state.tabs[leftId];
      const second = state.tabs[rightId];
      if (first?.itemId === itemId && second?.itemId === itemId) {
        const half = first.half ?? 1;
        first.half = second.half ?? 2;
        second.half = half;
      }
    });
  }
}

/** "Open link in split": the link opens beside the tab it was in. */
export async function openLinkInSplit(tabId: number, url: string): Promise<void> {
  splitApi();
  if (!/^https?:\/\//i.test(url)) throw new LifeboatError('noAddress', 'Only web addresses can be opened in Split View.');
  const tab = await getTab(tabId);
  if (!tab) throw new LifeboatError('noTab', 'That tab is no longer open.');
  const members = await splitMembers(tabId);
  const partner = members.find((member) => member.id !== tabId);
  if (partner?.id !== undefined) {
    // Already split: the link replaces the other side.
    await chrome.tabs.update(partner.id, { url });
    return;
  }
  const [doc, live] = await Promise.all([loadDocument(), loadLive()]);
  const spaceId = validSpaceId(doc, live.tabs[tabId]?.spaceId) ?? activeSpaceOf(live, doc, tab.windowId);
  if (!spaceId) throw new LifeboatError('noSpace', 'Create a Space first.');
  const opened = await openInSpace({ url, spaceId, windowId: tab.windowId, active: false });
  if (opened?.id === undefined) throw new LifeboatError('noTab', 'The link could not be opened.');
  await splitTabs(tabId, opened.id);
}

/** Pins the Split View a tab is in as one item that remembers both pages (E3 requirement 3). */
export async function pinSplit(tabId: number): Promise<Item> {
  const [left, right] = await splitMembers(tabId);
  if (!left || !right || left.id === undefined || right.id === undefined) throw new LifeboatError('noSplit', 'This tab is not in a Split View.');
  const [leftUrl, rightUrl] = [tabUrl(left), tabUrl(right)];
  if (!leftUrl || !rightUrl) throw new LifeboatError('noAddress', 'These tabs have no address to pin yet.');
  const live = await loadLive();
  const item = await updateDocument((doc, now) => {
    const spaceId = validSpaceId(doc, live.tabs[left.id as number]?.spaceId) ?? activeSpaceOf(live, doc, left.windowId);
    if (!spaceId) throw new LifeboatError('noSpace', 'Create a Space first.');
    const same = doc.items.find((i) => i.kind === 'splitPair' && i.spaceId === spaceId && normalizeUrl(i.url) === normalizeUrl(leftUrl) && normalizeUrl(i.secondUrl) === normalizeUrl(rightUrl));
    if (same) return same;
    return createItem(doc, { kind: 'splitPair', spaceId, title: left.title || leftUrl, url: leftUrl, secondUrl: rightUrl, secondTitle: right.title || rightUrl }, now);
  });
  await updateLive((state) => {
    const taken = Object.values(state.tabs).some((other) => other.itemId === item.id && other.id !== left.id && other.id !== right.id);
    if (taken) return;
    const first = state.tabs[left.id as number];
    const second = state.tabs[right.id as number];
    if (first) Object.assign(first, { itemId: item.id, half: 1 });
    if (second) Object.assign(second, { itemId: item.id, half: 2 });
  });
  return item;
}

/** Opens a pinned split pair: both pages, side by side (E3 requirement 3). */
export async function openSplitPair({ item, spaceId, windowId }: ItemOpenContext): Promise<void> {
  if (!item.url) return;
  const first = await openInSpace({ url: item.url, spaceId, itemId: item.id, half: 1, windowId, active: true });
  if (!item.secondUrl) return;
  const second = await openInSpace({ url: item.secondUrl, spaceId, itemId: item.id, half: 2, windowId: first?.windowId ?? windowId, active: false });
  if (first?.id === undefined || second?.id === undefined) return;
  await splitTabs(first.id, second.id);
  await chrome.tabs.update(first.id, { active: true }).catch(() => undefined);
}
