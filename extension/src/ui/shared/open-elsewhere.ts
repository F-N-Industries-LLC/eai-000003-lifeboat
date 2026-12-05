/**
 * The choices of "Open in another browser" (X3) as menu entries, shared by the
 * sidebar's row menus, the archive and the command bar. Each asks the worker,
 * which hands a `lifeboat://open` link to the paired app
 * (src/background/features/open-elsewhere.ts).
 */
import { useEffect, useState } from 'preact/hooks';
import { request } from '../../bus/bus';
import type { LifeboatDocument } from '../../core/model';
import { isModuleOn } from '../../core/model';
import { KEYS } from '../../storage/keys';
import { choiceLabel, elsewhereChoices } from '../../core/open-elsewhere';
import type { ElsewhereChoice } from '../../core/open-elsewhere';
import { isWebAddress } from '../../core/url';
import { browserId, browserName } from '../../platform/browser-id';
import type { MenuItem } from './menu';

export const OPEN_ELSEWHERE_LABEL = 'Open in another browser';

/** The browsers and profiles offered, labelled. Empty for an address the apps would refuse. */
export function elsewhereOptions(doc: LifeboatDocument, url: string | null | undefined): { choice: ElsewhereChoice; label: string }[] {
  if (!isWebAddress(url)) return [];
  // Only to leave out the browser this is: opening "in this browser" needs no app.
  return elsewhereChoices(doc, browserId()).map((choice) => ({ choice, label: choiceLabel(choice, browserName) }));
}

/** Asks the worker to open the address there. */
export function openElsewhere(url: string, choice: ElsewhereChoice, windowId: number | null): Promise<void> {
  return request('openElsewhere.open', { url, browser: choice.browser, profile: choice.profile, ...(windowId !== null ? { windowId } : {}) });
}

/** The submenu: one entry per browser and per profile. `run` wraps the work (errors shown by the caller). */
export function elsewhereSubmenu(doc: LifeboatDocument, url: string | null | undefined, windowId: number | null, run: (work: () => Promise<void>) => void | Promise<void>): MenuItem[] {
  return elsewhereOptions(doc, url).map(({ choice, label }) => ({ label, run: () => run(() => openElsewhere(url as string, choice, windowId)) }));
}

/** Whether "Open in another browser" is offered now: the feature is on and the Lifeboat app is connected. A hook. */
export function useElsewhereOffered(doc: LifeboatDocument): boolean {
  const [paired, setPaired] = useState(false);
  useEffect(() => {
    let alive = true;
    const read = (value: unknown): boolean => {
      const state = value as { enabled?: unknown; status?: unknown } | undefined;
      return state?.enabled === true && state.status === 'paired';
    };
    const listener = (changes: Record<string, chrome.storage.StorageChange>, area: string): void => {
      if (area === 'local' && KEYS.pairing in changes) setPaired(read(changes[KEYS.pairing]?.newValue));
    };
    chrome.storage.onChanged.addListener(listener);
    void chrome.storage.local.get(KEYS.pairing).then((stored) => {
      if (alive) setPaired(read(stored[KEYS.pairing]));
    });
    return () => {
      alive = false;
      chrome.storage.onChanged.removeListener(listener);
    };
  }, []);
  return paired && isModuleOn(doc.settings, 'openInBrowser');
}

/** The menu entry, with its submenu, or nothing when there is nothing to offer. */
export function elsewhereEntry(doc: LifeboatDocument, url: string | null | undefined, windowId: number | null, run: (work: () => Promise<void>) => void | Promise<void>): MenuItem[] {
  const submenu = elsewhereSubmenu(doc, url, windowId, run);
  return submenu.length > 0 ? [{ label: OPEN_ELSEWHERE_LABEL, submenu, run: () => undefined }] : [];
}
