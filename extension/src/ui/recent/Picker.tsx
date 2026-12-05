/**
 * The recent-tab picker (build document X9.1): the list of recently used tabs
 * with one chosen. It is one of Lifeboat's own pages, so unlike the service
 * worker it can see keys: letting go of the shortcut's modifier switches to
 * the chosen tab, which is the one thing the browser's command system never
 * reports. Return and a click switch too; Escape goes back.
 *
 * The walk itself (which tabs, which is chosen) is in session storage and is
 * changed only by the service worker; this page draws it and asks.
 */
import { useEffect, useLayoutEffect, useMemo, useRef, useState } from 'preact/hooks';
import { request } from '../../bus/bus';
import type { RecentWalk } from '../../core/recent';
import { modifiersReleased, PICKER_IDLE_MS } from '../../core/recent';
import { isModuleOn, settingValue } from '../../core/model';
import { hostOf, isWebAddress } from '../../core/url';
import { KEYS } from '../../storage/keys';
import type { Stored } from '../shared/hooks';
import { applyTheme, useAccess, useStored } from '../shared/hooks';
import { SiteIcon, SiteIcons } from '../shared/site-icon';

export interface PickerProps {
  initial: Stored;
  walk: RecentWalk;
  surface: 'overlay' | 'window';
  /** The shortcut of the command as the browser writes it, or '' when it has none. */
  shortcut: string;
}

function placeOf(url: string): string {
  if (!url) return '';
  if (isWebAddress(url)) return hostOf(url) ?? url;
  if (/^[a-z-]+-extension:\/\//i.test(url)) return 'Extension page';
  return url.replace(/\/$/, '');
}

export function Picker({ initial, walk: firstWalk, surface, shortcut }: PickerProps) {
  const { doc, live } = useStored(initial);
  const siteIcons = useAccess('siteIcons');
  const [walk, setWalk] = useState<RecentWalk | null>(firstWalk);
  const root = useRef<HTMLDivElement>(null);
  const list = useRef<HTMLUListElement>(null);

  // The service worker moves the choice when the shortcut is pressed again; follow it.
  useEffect(() => {
    const listener = (changes: Record<string, chrome.storage.StorageChange>, area: string): void => {
      if (area === 'session' && KEYS.recent in changes) setWalk((changes[KEYS.recent]?.newValue as RecentWalk | undefined) ?? null);
    };
    chrome.storage.onChanged.addListener(listener);
    void chrome.storage.session.get(KEYS.recent).then((found) => setWalk((found[KEYS.recent] as RecentWalk | undefined) ?? null));
    return () => chrome.storage.onChanged.removeListener(listener);
  }, []);

  useEffect(() => applyTheme(settingValue(doc.settings, 'appearance')), [doc.settings]);
  useEffect(() => {
    const spaceId = (walk?.originWindowId != null ? live.windows[walk.originWindowId]?.activeSpaceId : null) ?? live.activeSpaceId;
    const color = doc.spaces.find((space) => space.id === spaceId)?.color;
    if (color) document.documentElement.style.setProperty('--space', color);
  }, [doc.spaces, live.windows, live.activeSpaceId, walk?.originWindowId]);

  const rows = useMemo(() => {
    const names = new Map(doc.spaces.map((space) => [space.id, space.name]));
    return (walk?.tabIds ?? []).flatMap((id) => {
      const tab = live.tabs[id];
      if (!tab || tab.closing !== undefined) return [];
      const place = placeOf(tab.url);
      const space = tab.spaceId ? names.get(tab.spaceId) : live.windows[tab.windowId]?.kind === 'mini' ? 'Mini window' : undefined;
      return [{ id, title: tab.title || tab.url || 'New tab', url: tab.url, detail: space ? (place ? `${place} · ${space}` : space) : place }];
    });
  }, [walk?.tabIds, live.tabs, live.windows, doc.spaces]);
  const chosenId = walk ? walk.tabIds[walk.index] : undefined;

  // The keyboard has to be here for the release of the modifier to be seen.
  useEffect(() => {
    const focus = (): void => {
      window.focus();
      root.current?.focus({ preventScroll: true });
    };
    focus();
    window.addEventListener('focus', focus);
    return () => window.removeEventListener('focus', focus);
  }, []);

  useEffect(() => {
    if (chosenId !== undefined) list.current?.querySelector(`[data-tab="${chosenId}"]`)?.scrollIntoView?.({ block: 'nearest' });
  }, [chosenId]);

  const finish = (): void => {
    if (surface === 'window') window.close();
  };
  const commit = (tabId?: number): void => {
    void request('recent.commit', tabId !== undefined ? { tabId } : {})
      .catch(() => undefined)
      .then(finish);
  };
  const cancel = (restore: boolean): void => {
    void request('recent.cancel', { restore })
      .catch(() => undefined)
      .then(finish);
  };

  // Keys, wherever in the page the keyboard is: listening from the first frame, so a key pressed at once is not lost.
  useLayoutEffect(() => {
    const byKey = walk?.byKey === true;
    const onKeyUp = (event: KeyboardEvent): void => {
      // Letting go of the modifier is the switch. This is the release the browser never tells the worker about.
      if (byKey && modifiersReleased(shortcut, event)) commit();
    };
    const onKeyDown = (event: KeyboardEvent): void => {
      if (event.key === 'Enter') commit();
      else if (event.key === 'Escape') cancel(true);
      else if (event.key === 'ArrowDown' || (event.key === 'Tab' && !event.shiftKey)) void request('recent.step', { direction: 1 }).catch(() => undefined);
      else if (event.key === 'ArrowUp' || (event.key === 'Tab' && event.shiftKey)) void request('recent.step', { direction: -1 }).catch(() => undefined);
      else return;
      event.preventDefault();
    };
    window.addEventListener('keyup', onKeyUp, true);
    window.addEventListener('keydown', onKeyDown, true);
    return () => {
      window.removeEventListener('keyup', onKeyUp, true);
      window.removeEventListener('keydown', onKeyDown, true);
    };
  }, [walk?.byKey, shortcut, surface]);

  // A picker in its own window goes away when the user clicks elsewhere; one left alone closes itself.
  useEffect(() => {
    const idle = setTimeout(() => cancel(false), PICKER_IDLE_MS);
    if (surface !== 'window') return () => clearTimeout(idle);
    const onBlur = (): void => {
      setTimeout(() => {
        if (!document.hasFocus()) cancel(false);
      }, 200);
    };
    window.addEventListener('blur', onBlur);
    return () => {
      clearTimeout(idle);
      window.removeEventListener('blur', onBlur);
    };
  }, [surface, walk?.pressedAt]);

  // The walk ended elsewhere (the worker switched, or the feature was switched off).
  useEffect(() => {
    if (!walk || !isModuleOn(doc.settings, 'recentTabs')) finish();
  }, [walk, doc.settings]);

  if (!walk) return null;
  return (
    <SiteIcons.Provider value={siteIcons.granted}>
      <div ref={root} class={`picker surface-${surface}`} tabIndex={-1}>
        <div id="picker-title" class="picker-title">
          Recent tabs
        </div>
        {rows.length === 0 ? (
          <p class="picker-empty">No other tab is open.</p>
        ) : (
          <ul ref={list} class="picker-list" role="listbox" aria-labelledby="picker-title" aria-activedescendant={chosenId !== undefined ? `recent-${chosenId}` : undefined}>
            {rows.map((row) => (
              <li
                key={row.id}
                id={`recent-${row.id}`}
                data-tab={row.id}
                role="option"
                aria-selected={row.id === chosenId ? 'true' : 'false'}
                class={`picker-row${row.id === chosenId ? ' current' : ''}`}
                onMouseDown={(event) => event.preventDefault()}
                onClick={() => commit(row.id)}
              >
                <SiteIcon url={row.url} title={row.title} />
                <span class="picker-name">{row.title}</span>
                {row.id === walk.originTabId ? <span class="picker-here">Started here</span> : null}
                <span class="picker-place">{row.detail}</span>
              </li>
            ))}
          </ul>
        )}
        <div class="picker-foot">
          {walk.byKey ? <span>Let go to switch</span> : null}
          <span>
            <kbd>↵</kbd>Switch
          </span>
          <span>
            <kbd>↑</kbd>
            <kbd>↓</kbd>Move
          </span>
          <span>
            <kbd>esc</kbd>
            {walk.byKey ? 'Go back' : 'Close'}
          </span>
        </div>
      </div>
    </SiteIcons.Provider>
  );
}
