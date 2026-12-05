/**
 * Leftover hand-off tabs (build document X9.5). A tab that only exists to
 * launch another app (a Zoom join link, or a pattern the user added) is
 * archived and closed a minute after it opens. Off until the user turns it on
 * (`closeHandoffTabs`), and part of the auto-archive feature, so switching
 * that off switches this off too.
 *
 * The tab is left alone when it is a pinned item's tab, when it has moved on
 * to another address, and when it is the only tab in its window (closing it
 * would close the window).
 */
import { HANDOFF_CLOSE_MS, isModuleOn, settingValue } from '../../core/model';
import type { LifeboatDocument } from '../../core/model';
import { cleanHandoffPatterns, isHandoffUrl } from '../../core/handoff';
import { capabilities } from '../../platform/capabilities';
import { KEYS } from '../../storage/keys';
import { loadDocument, readKey, updateKey, writeKey } from '../../storage/store';
import { archiveAndClose } from '../archive';
import { getTab, tabUrl } from '../browser';
import { record } from '../diagnostics';
import type { FeatureModule } from '../feature';
import { guard, quietly } from '../guard';
import { loadLive } from '../state';

export const HANDOFF_ALARM = 'lifeboat.handoff';

/** Tab id to the moment the tab first showed a hand-off address. */
type Waiting = Record<string, number>;

function isOn(doc: LifeboatDocument): boolean {
  return isModuleOn(doc.settings, 'autoArchive') && settingValue(doc.settings, 'closeHandoffTabs') === true;
}

function patternsOf(doc: LifeboatDocument): string[] {
  return cleanHandoffPatterns(Array.isArray(doc.settings.handoffPatterns) ? doc.settings.handoffPatterns : []);
}

async function scheduleNext(waiting: Waiting): Promise<void> {
  if (!capabilities().alarms) return;
  const times = Object.values(waiting);
  if (times.length === 0) {
    await chrome.alarms.clear(HANDOFF_ALARM).catch(() => undefined);
    return;
  }
  await chrome.alarms.create(HANDOFF_ALARM, { when: Math.min(...times) + HANDOFF_CLOSE_MS });
}

/** A tab opened or went somewhere: starts its minute if it now shows a hand-off address, and forgets it if it no longer does. */
export async function noticeTab(tabId: number, url: string | undefined, now = Date.now()): Promise<void> {
  const doc = await loadDocument();
  if (!isOn(doc)) return;
  const matches = isHandoffUrl(url, patternsOf(doc));
  const waiting = await updateKey<Waiting, Waiting | null>(KEYS.handoffTabs, () => ({}), (state) => {
    const known = state[tabId] !== undefined;
    if (matches === known) return null;
    if (matches) state[tabId] = now;
    else delete state[tabId];
    return { ...state };
  });
  if (waiting) await scheduleNext(waiting);
}

/** Archives and closes the hand-off tabs whose minute has passed. Returns how many. */
export async function closeDueHandoffTabs(now = Date.now()): Promise<number> {
  const doc = await loadDocument();
  const waiting = await readKey<Waiting>(KEYS.handoffTabs, () => ({}));
  if (Object.keys(waiting).length === 0) return 0;
  if (!isOn(doc)) {
    await writeKey<Waiting>(KEYS.handoffTabs, {});
    return 0;
  }
  const patterns = patternsOf(doc);
  const live = await loadLive();
  const close: number[] = [];
  const forget: number[] = [];
  for (const [key, since] of Object.entries(waiting)) {
    const tabId = Number(key);
    if (now - since < HANDOFF_CLOSE_MS) continue;
    forget.push(tabId);
    const tab = await getTab(tabId);
    if (!tab || !isHandoffUrl(tabUrl(tab), patterns)) continue;
    const known = live.tabs[tabId];
    if (!known || known.itemId !== null || live.windows[known.windowId]?.kind !== 'normal') continue;
    const siblings = await chrome.tabs.query({ windowId: tab.windowId });
    if (siblings.filter((other) => !close.includes(other.id ?? -1)).length <= 1) continue;
    close.push(tabId);
  }
  const closed = await archiveAndClose(close, 'auto');
  const left = await updateKey<Waiting, Waiting>(KEYS.handoffTabs, () => ({}), (state) => {
    for (const tabId of forget) delete state[tabId];
    return { ...state };
  });
  await scheduleNext(left);
  if (closed.length > 0) await record('handoff.closed', { count: closed.length, module: 'autoArchive' });
  return closed.length;
}

export const handoffFeature: FeatureModule = {
  id: 'autoArchive',
  register() {
    chrome.tabs.onCreated.addListener(
      guard('autoArchive', async (tab) => {
        if (tab.id !== undefined) await noticeTab(tab.id, tabUrl(tab));
      }),
    );
    chrome.tabs.onUpdated.addListener((tabId, change, tab) => {
      // Only a change of address matters; leave before touching storage for anything else.
      if (change.url === undefined) return;
      guard('autoArchive', () => noticeTab(tabId, tabUrl(tab)))();
    });
    chrome.tabs.onRemoved.addListener((tabId) => {
      void quietly('handoff tab closed', async () => {
        const waiting = await readKey<Waiting>(KEYS.handoffTabs, () => ({}));
        if (waiting[tabId] === undefined) return;
        await updateKey<Waiting, void>(KEYS.handoffTabs, () => ({}), (state) => {
          delete state[tabId];
        });
      });
    });
    if (capabilities().alarms) {
      chrome.alarms.onAlarm.addListener((alarm) => {
        if (alarm.name === HANDOFF_ALARM) guard('autoArchive', async () => void (await closeDueHandoffTabs()))();
      });
    }
  },
  async onStart(reason) {
    // Tab ids do not survive a browser restart, and a minute has long passed.
    if (reason === 'startup') await writeKey<Waiting>(KEYS.handoffTabs, {});
  },
  // The alarm is the clock; the minute tick catches a tab whose alarm the browser dropped.
  async onTick(now) {
    await closeDueHandoffTabs(now);
  },
  async onDocumentChanged(doc, previous) {
    // Switched off: nothing is left waiting to be closed.
    if (previous && isOn(previous) && !isOn(doc)) {
      await writeKey<Waiting>(KEYS.handoffTabs, {});
      await scheduleNext({});
    }
  },
};
