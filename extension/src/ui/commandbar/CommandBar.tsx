/**
 * The command bar (F7): one field over a list of results. Up and Down choose,
 * Return goes, Alt+Return opens the result's page in a mini window, Escape
 * clears the field and then closes the bar. While paired with the Lifeboat
 * app, Alt+Return shows Open With instead (X3): the mini window, each other
 * browser and each known profile; Escape goes back to the results.
 */
import { useEffect, useMemo, useRef, useState } from 'preact/hooks';
import { request } from '../../bus/bus';
import { userMessage } from '../../core/errors';
import type { ArchiveEntry } from '../../core/model';
import { isModuleOn, settingValue } from '../../core/model';
import { capabilities } from '../../platform/capabilities';
import { allArchiveEntries } from '../../storage/archive-db';
import type { Stored } from '../shared/hooks';
import { applyTheme, useAccess, useStored } from '../shared/hooks';
import { ArchiveIcon, BoltIcon, GlobeIcon, SearchIcon } from '../shared/icons';
import { SiteIcon, SiteIcons } from '../shared/site-icon';
import type { Result } from './results';
import { searchBookmarks, searchHistory, sourceOn } from '../../platform/browser-sources';
import type { BrowserHit } from './results';
import { buildResults, defaultSelection, groupResults, TYPED_LIMITS } from './results';
import type { ElsewhereChoice } from '../../core/open-elsewhere';
import { elsewhereOptions, openElsewhere, useElsewhereOffered } from '../shared/open-elsewhere';

/** One line of Open With: the mini window, or a browser (and profile) through the app. */
interface WithChoice {
  key: string;
  label: string;
  choice: ElsewhereChoice | null;
}

export interface Origin {
  tabId: number | null;
  windowId: number | null;
}

export interface BarProps {
  initial: Stored;
  origin: Origin;
  surface: 'overlay' | 'window';
}

function ResultIcon({ result }: { result: Result }) {
  if (result.icon === 'site' && result.url) return <SiteIcon url={result.url} title={result.title} />;
  return (
    <span class="result-icon" aria-hidden="true">
      {result.icon === 'archive' ? <ArchiveIcon /> : result.icon === 'action' ? <BoltIcon /> : result.icon === 'search' ? <SearchIcon /> : <GlobeIcon />}
    </span>
  );
}

export function CommandBar({ initial, origin, surface }: BarProps) {
  const { doc, live } = useStored(initial);
  const caps = useMemo(() => capabilities(), []);
  const siteIcons = useAccess('siteIcons');
  const [query, setQuery] = useState('');
  const [archive, setArchive] = useState<ArchiveEntry[]>([]);
  const [shortcuts, setShortcuts] = useState<Record<string, string>>({});
  // Where the user has moved to; null until they move, and again after each keystroke.
  const [chosen, setSelected] = useState<number | null>(null);
  const [error, setError] = useState<string | null>(null);
  const inputRef = useRef<HTMLInputElement>(null);
  const listRef = useRef<HTMLDivElement>(null);

  // What the browser's own bookmarks and history searches said for a query (X9.2). Asked afresh each time; nothing is kept.
  const [found, setFound] = useState<{ query: string; bookmarks?: BrowserHit[]; history?: BrowserHit[] }>({ query: '' });
  useEffect(() => {
    const text = query.trim();
    let alive = true;
    if (!text) {
      setFound({ query: '' });
      return;
    }
    void (async () => {
      const [bookmarksOn, historyOn] = await Promise.all([sourceOn(doc.settings, 'bookmarks'), sourceOn(doc.settings, 'history')]);
      if (!bookmarksOn && !historyOn) return;
      // More than will be shown, because pages already listed as tabs or pinned items are left out.
      const [bookmarks, history] = await Promise.all([bookmarksOn ? searchBookmarks(text, (TYPED_LIMITS.bookmarks ?? 5) * 4) : undefined, historyOn ? searchHistory(text, (TYPED_LIMITS.history ?? 5) * 4) : undefined]);
      if (alive) setFound({ query: text, ...(bookmarks ? { bookmarks } : {}), ...(history ? { history } : {}) });
    })();
    return () => {
      alive = false;
    };
  }, [query, doc.settings]);
  const sources = found.query === query.trim() ? found : { query: '' };

  const results = useMemo(
    () => buildResults(query, { doc, live, archive, caps, origin, shortcuts, ...(sources.bookmarks ? { bookmarks: sources.bookmarks } : {}), ...(sources.history ? { history: sources.history } : {}) }),
    [query, doc, live, archive, caps, origin, shortcuts, sources.bookmarks, sources.history],
  );
  const sections = useMemo(() => groupResults(results), [results]);
  // Until the user moves, Return acts on a command only when the whole query names it (X6).
  const selected = chosen ?? defaultSelection(results, query);
  const current = results[Math.min(selected, results.length - 1)];
  const canMini = caps.windows && isModuleOn(doc.settings, 'miniWindow') && settingValue(doc.settings, 'miniWindowEnabled');
  // Open With (X3): shown in place of the results after Alt+Return while the Lifeboat app is connected.
  const elsewhere = useElsewhereOffered(doc);
  const [openWith, setOpenWith] = useState<{ result: Result; url: string; choices: WithChoice[] } | null>(null);
  const [withIndex, setWithIndex] = useState(0);
  const withCurrent = openWith?.choices[Math.min(withIndex, openWith.choices.length - 1)];

  useEffect(() => applyTheme(settingValue(doc.settings, 'appearance')), [doc.settings]);
  useEffect(() => {
    const spaceId = (origin.windowId !== null ? live.windows[origin.windowId]?.activeSpaceId : null) ?? live.activeSpaceId;
    const color = doc.spaces.find((space) => space.id === spaceId)?.color;
    if (color) document.documentElement.style.setProperty('--space', color);
  }, [doc.spaces, live.windows, live.activeSpaceId, origin.windowId]);

  useEffect(() => {
    if (isModuleOn(doc.settings, 'autoArchive')) void allArchiveEntries().then(setArchive, () => undefined);
    if (caps.commands) void chrome.commands.getAll().then((all) => setShortcuts(Object.fromEntries(all.map((command) => [command.name ?? '', command.shortcut ?? '']))));
    const focus = (): void => inputRef.current?.focus();
    focus();
    window.addEventListener('focus', focus);
    return () => window.removeEventListener('focus', focus);
    // Read once when the bar opens.
  }, []);

  // A bar in its own window goes away when you click elsewhere, as an overlay does.
  useEffect(() => {
    if (surface !== 'window') return;
    const onBlur = (): void => {
      setTimeout(() => {
        if (!document.hasFocus()) void close();
      }, 200);
    };
    window.addEventListener('blur', onBlur);
    return () => window.removeEventListener('blur', onBlur);
  }, [surface]);

  useEffect(() => {
    setSelected(null);
    setOpenWith(null);
  }, [query]);
  useEffect(() => {
    if (current) listRef.current?.querySelector(`#${CSS.escape(current.key)}`)?.scrollIntoView?.({ block: 'nearest' });
  }, [current?.key]);

  const close = async (): Promise<void> => {
    await request('commandBar.close', origin.tabId !== null && surface === 'overlay' ? { tabId: origin.tabId } : {}).catch(() => undefined);
    if (surface === 'window') window.close();
  };

  const withChoices = (url: string): WithChoice[] => [
    ...(canMini ? [{ key: 'with-mini', label: 'Mini window', choice: null }] : []),
    ...elsewhereOptions(doc, url).map(({ choice, label }) => ({ key: `with-${choice.browser}-${choice.profile ?? ''}`.replace(/[^A-Za-z0-9_-]/g, '_'), label, choice })),
  ];

  const openWithChoice = async (url: string, choice: WithChoice): Promise<void> => {
    try {
      if (choice.choice) await openElsewhere(url, choice.choice, origin.windowId);
      else await request('tab.new', { url, miniWindow: true, ...(origin.windowId !== null ? { windowId: origin.windowId } : {}) });
      await close();
    } catch (problem) {
      setError(userMessage(problem));
    }
  };

  const run = async (result: Result, alternate: boolean): Promise<void> => {
    const windowId = origin.windowId !== null ? { windowId: origin.windowId } : {};
    try {
      const action = result.action;
      if (alternate && elsewhere && result.url) {
        const choices = withChoices(result.url);
        if (choices.some((choice) => choice.choice !== null)) {
          setOpenWith({ result, url: result.url, choices });
          setWithIndex(0);
          return;
        }
      }
      if (alternate && canMini && result.url) {
        // Alt+Return: a glance at the page in a mini window, leaving your tabs as they are.
        await request('tab.new', { url: result.url, miniWindow: true, ...windowId });
      } else if (action.do === 'focusTab') {
        await request('tab.focus', { tabId: action.tabId });
      } else if (action.do === 'openItem') {
        await request('item.open', { id: action.itemId, ...windowId });
      } else if (action.do === 'restore') {
        await request('archive.restore', { id: action.entryId, ...windowId });
      } else if (action.do === 'openAddress') {
        await request('tab.new', { url: action.url, ...windowId });
      } else {
        // The bar goes first: a command may open a window of its own, or need the page back.
        const closing = request('commandBar.close', origin.tabId !== null && surface === 'overlay' ? { tabId: origin.tabId } : {}).catch(() => undefined);
        const running = request('command.run', { id: action.commandId, ...(action.spaceId ? { spaceId: action.spaceId } : {}), ...(action.targetTabId !== undefined ? { targetTabId: action.targetTabId } : {}), ...(origin.tabId !== null ? { tabId: origin.tabId } : {}), ...windowId });
        await Promise.all([closing, running]);
        if (surface === 'window') window.close();
        return;
      }
      await close();
    } catch (problem) {
      setError(userMessage(problem));
    }
  };

  const move = (to: number): void => {
    if (results.length === 0) return;
    setSelected(((to % results.length) + results.length) % results.length);
  };

  const onKeyDown = (event: KeyboardEvent): void => {
    if (openWith) {
      const count = openWith.choices.length;
      if (event.key === 'ArrowDown' || (event.key === 'n' && event.ctrlKey)) setWithIndex((index) => (index + 1) % count);
      else if (event.key === 'ArrowUp' || (event.key === 'p' && event.ctrlKey)) setWithIndex((index) => (index - 1 + count) % count);
      else if (event.key === 'Enter') {
        if (withCurrent) void openWithChoice(openWith.url, withCurrent);
      } else if (event.key === 'Escape' || event.key === 'ArrowLeft') setOpenWith(null);
      else return;
      event.preventDefault();
      return;
    }
    const at = Math.min(selected, results.length - 1);
    if (event.key === 'ArrowDown' || (event.key === 'n' && event.ctrlKey)) move(at + 1);
    else if (event.key === 'ArrowUp' || (event.key === 'p' && event.ctrlKey)) move(at - 1);
    else if (event.key === 'PageDown') move(Math.min(results.length - 1, at + 6));
    else if (event.key === 'PageUp') move(Math.max(0, at - 6));
    else if (event.key === 'Home' && event.ctrlKey) move(0);
    else if (event.key === 'End' && event.ctrlKey) move(results.length - 1);
    else if (event.key === 'Enter') {
      if (current) void run(current, event.altKey);
    } else if (event.key === 'Escape') {
      if (query) {
        setQuery('');
        inputRef.current?.focus();
      } else void close();
    } else return;
    event.preventDefault();
  };
  // Vivaldi 8.3 takes the focus out of the field when Escape is pressed in it, so the next key
  // lands on the page's body, outside the bar: it is handled the same way.
  const keyHandler = useRef(onKeyDown);
  keyHandler.current = onKeyDown;
  const barRef = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const outside = (event: KeyboardEvent): void => {
      if (event.defaultPrevented || barRef.current?.contains(event.target as Node | null)) return;
      keyHandler.current(event);
      if (event.defaultPrevented) inputRef.current?.focus();
    };
    document.addEventListener('keydown', outside);
    return () => document.removeEventListener('keydown', outside);
  }, []);

  return (
    <SiteIcons.Provider value={siteIcons.granted}>
      <div ref={barRef} class={`bar surface-${surface}`} onKeyDown={onKeyDown}>
        <div class="bar-field">
          <SearchIcon />
          <input
            ref={inputRef}
            type="text"
            role="combobox"
            aria-label="Search tabs, pinned items, the archive and commands"
            aria-expanded="true"
            aria-controls="results"
            aria-autocomplete="list"
            aria-activedescendant={openWith ? withCurrent?.key : current?.key}
            placeholder="Search tabs, or type a command or an address"
            autocomplete="off"
            spellcheck={false}
            value={query}
            onInput={(event) => {
              setError(null);
              setQuery((event.currentTarget as HTMLInputElement).value);
            }}
          />
          <kbd>esc</kbd>
        </div>

        <div ref={listRef} id="results" class="results" role="listbox" aria-label={openWith ? 'Open with' : 'Results'}>
          {openWith ? (
            <div role="group" aria-labelledby="group-openWith" class="result-group">
              <div id="group-openWith" class="group-title" role="presentation">
                Open “{openWith.result.title}” with
              </div>
              {openWith.choices.map((choice, index) => {
                const isCurrent = choice.key === withCurrent?.key;
                return (
                  <div
                    key={choice.key}
                    id={choice.key}
                    role="option"
                    aria-selected={isCurrent ? 'true' : 'false'}
                    class={`result${isCurrent ? ' current' : ''}`}
                    onMouseMove={() => index !== withIndex && setWithIndex(index)}
                    onMouseDown={(event) => event.preventDefault()}
                    onClick={() => void openWithChoice(openWith.url, choice)}
                  >
                    <span class="result-icon" aria-hidden="true">
                      <GlobeIcon />
                    </span>
                    <span class="result-title">{choice.label}</span>
                  </div>
                );
              })}
            </div>
          ) : null}
          {(openWith ? [] : sections).map((section) => (
            <div key={section.group} role="group" aria-labelledby={`group-${section.group}`} class="result-group">
              <div id={`group-${section.group}`} class="group-title" role="presentation">
                {section.title}
              </div>
              {section.results.map((result) => {
                const isCurrent = result.key === current?.key;
                return (
                  <div
                    key={result.key}
                    id={result.key}
                    role="option"
                    aria-selected={isCurrent ? 'true' : 'false'}
                    class={`result${isCurrent ? ' current' : ''}`}
                    onMouseMove={() => {
                      const index = results.indexOf(result);
                      if (index !== selected) setSelected(index);
                    }}
                    onMouseDown={(event) => event.preventDefault()}
                    onClick={(event) => void run(result, event.altKey)}
                  >
                    <ResultIcon result={result} />
                    <span class="result-title">{result.title}</span>
                    {result.detail ? <span class="result-detail">{result.detail}</span> : null}
                    {result.shortcut.length > 0 ? (
                      <span class="keys">
                        {result.shortcut.map((key, index) => (
                          <kbd key={`${key}${index}`}>{key}</kbd>
                        ))}
                      </span>
                    ) : null}
                  </div>
                );
              })}
            </div>
          ))}
          {!openWith && results.length === 0 ? <p class="no-results">Nothing here yet. Type to search your tabs, or an address to open it.</p> : null}
        </div>

        <div class="bar-foot">
          {error ? (
            <span class="bar-error" role="alert">
              {error}
            </span>
          ) : (
            <>
              <span>
                <kbd>↑</kbd>
                <kbd>↓</kbd> to choose
              </span>
              <span>
                <kbd>↵</kbd> to go
              </span>
              {openWith ? (
                <span>
                  <kbd>esc</kbd> back
                </span>
              ) : elsewhere && current?.url ? (
                <span>
                  <kbd>alt</kbd>
                  <kbd>↵</kbd> open with…
                </span>
              ) : canMini && current?.url ? (
                <span>
                  <kbd>alt</kbd>
                  <kbd>↵</kbd> in a mini window
                </span>
              ) : null}
            </>
          )}
          <span class="spacer" />
          <span class="bar-brand">Lifeboat</span>
        </div>
      </div>
    </SiteIcons.Provider>
  );
}

