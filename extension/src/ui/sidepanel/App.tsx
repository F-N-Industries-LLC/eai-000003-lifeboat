/** The sidebar's shell: header, the current view, the Space switcher and the toasts. */
import { useCallback, useEffect, useMemo, useRef, useState } from 'preact/hooks';
import { on, request } from '../../bus/bus';
import type { PanelView } from '../../bus/protocol';
import { userMessage } from '../../core/errors';
import type { Space } from '../../core/model';
import { isModuleOn, settingValue } from '../../core/model';
import type { Handoff } from '../../background/panel';
import { capabilities, spaceLayout } from '../../platform/capabilities';
import { hasAccess } from '../../platform/permissions';
import { KEYS } from '../../storage/keys';
import type { Stored } from '../shared/hooks';
import { applyTheme, prefersReducedMotion, useAccess, useStored } from '../shared/hooks';
import { ArchiveIcon, BackIcon, MoreIcon, SearchIcon, SettingsIcon } from '../shared/icons';
import type { MenuState } from '../shared/menu';
import { Menu } from '../shared/menu';
import { SiteIcons } from '../shared/site-icon';
import { ArchiveView } from './ArchiveView';
import { ArcImportView, BackupView } from './ImportViews';
import { buildPanel, ROW_HEIGHTS, textSizeOf, TILE_SIZES } from './model';
import { SettingsView } from './SettingsView';
import { Sidebar } from './Sidebar';
import type { PanelContext } from './slots';
import { registeredViews, viewFor } from './slots';
import { SpaceDrawer, SpaceEditor, SpaceGlyph, SpaceSwitcher } from './Spaces';
import type { Notice } from './Toasts';
import { Toasts } from './Toasts';

const TITLES: Record<string, string> = { archive: 'Archive', settings: 'Settings', arcImport: 'Import from Arc', backup: 'Backup and transfer' };
const SWIPE_DISTANCE = 140;
const SWIPE_PAUSE_MS = 700;

export interface AppProps {
  initial: Stored;
  windowId: number | null;
  surface: 'panel' | 'popup' | 'tab';
}

export function App({ initial, windowId, surface }: AppProps) {
  const stored = useStored(initial);
  const { doc, live } = stored;
  const caps = useMemo(() => capabilities(), []);
  const siteIcons = useAccess('siteIcons');
  const [view, setView] = useState<PanelView>('sidebar');
  const [action, setAction] = useState<string | undefined>(undefined);
  const [notices, setNotices] = useState<Notice[]>([]);
  const [editing, setEditing] = useState<Space | 'new' | null>(null);
  const [drawer, setDrawer] = useState(false);
  const [menu, setMenu] = useState<MenuState | null>(null);
  const [iconHint, setIconHint] = useState(false);
  const noticeId = useRef(0);

  const layout = spaceLayout(settingValue(doc.settings, 'spacePerWindow'), caps);
  const splitRows = caps.splitView && isModuleOn(doc.settings, 'splitView');
  const model = useMemo(() => buildPanel(doc, live, windowId, layout, { splitRows }), [doc, live, windowId, layout, splitRows]);
  const space = model.space;
  const compact = settingValue(doc.settings, 'compactSidebar');
  const textSize = textSizeOf(doc.settings);

  const notify = useCallback((text: string, tone: 'info' | 'error' = 'info') => {
    setNotices((list) => [...list.slice(-2), { id: ++noticeId.current, text, tone }]);
  }, []);
  const dismissNotice = useCallback((id: number) => setNotices((list) => list.filter((notice) => notice.id !== id)), []);
  const run = useCallback(
    async (work: () => Promise<unknown>) => {
      try {
        await work();
      } catch (error) {
        notify(userMessage(error), 'error');
      }
    },
    [notify],
  );
  // The Space on show, for commands that arrive from outside this page ("Edit the current Space").
  const currentSpace = useRef<Space | null>(null);
  currentSpace.current = space ?? null;
  const go = useCallback((next: PanelView, nextAction?: string) => {
    if (next === 'sidebar' && nextAction === 'newSpace') {
      setView('sidebar');
      setEditing('new');
      return;
    }
    if (next === 'sidebar' && nextAction === 'editSpace') {
      setView('sidebar');
      if (currentSpace.current) setEditing(currentSpace.current);
      return;
    }
    setView(next);
    setAction(nextAction);
  }, []);
  // Undo toasts are driven by storage, so there is nothing to do here but keep the seam.
  const offerUndo = useCallback(() => undefined, []);

  const context: PanelContext = useMemo(() => ({ doc, live, model, windowId, caps, notify, offerUndo, run, go }), [doc, live, model, windowId, caps, notify, offerUndo, run, go]);

  // The look follows the settings and the Space.
  useEffect(() => applyTheme(settingValue(doc.settings, 'appearance')), [doc.settings]);
  useEffect(() => {
    document.documentElement.style.setProperty('--space', space?.color ?? '#3B82F6');
    document.title = space ? `Lifeboat · ${space.name}` : 'Lifeboat';
  }, [space?.color, space?.name]);

  // On opening: bring the live state up to date, and go where a shortcut asked us to.
  useEffect(() => {
    void request('state.sync', {}).catch(() => undefined);
    void chrome.storage.session
      ?.get(KEYS.handoff)
      .then((found) => {
        const intent = (found[KEYS.handoff] as Handoff | undefined)?.panel;
        if (intent && Date.now() - intent.at < 10_000) go(intent.view, intent.action);
      })
      .catch(() => undefined);
    const stop = on('panel.navigate', (event) => {
      if (event.windowId !== undefined && windowId !== null && event.windowId !== windowId) return;
      go(event.view, event.action);
    });
    const stopNotice = on('panel.notice', (event) => notify(event.text, event.tone));
    return () => {
      stop();
      stopNotice();
    };
  }, [go, notify, windowId]);

  // Site icons are asked for once, the first time there is something to show them on.
  useEffect(() => {
    if (!caps.favicons || siteIcons.granted) return;
    void Promise.all([hasAccess('siteIcons'), chrome.storage.local.get(KEYS.device)]).then(([granted, found]) => {
      const dismissed = ((found[KEYS.device] as { dismissed?: string[] } | undefined)?.dismissed ?? []).includes('siteIcons');
      setIconHint(!granted && !dismissed);
    });
  }, [caps.favicons, siteIcons.granted]);

  const dismissIconHint = (): void => {
    setIconHint(false);
    void chrome.storage.local.get(KEYS.device).then((found) => {
      const device = (found[KEYS.device] as { dismissed?: string[] } | undefined) ?? {};
      return chrome.storage.local.set({ [KEYS.device]: { ...device, dismissed: [...new Set([...(device.dismissed ?? []), 'siteIcons'])] } });
    });
  };

  // Two-finger swipe left or right switches Space (F3 requirement 5).
  const swipe = useRef({ distance: 0, last: 0, pausedUntil: 0 });
  const onWheel = (event: WheelEvent): void => {
    if (view !== 'sidebar' || !isModuleOn(doc.settings, 'spaces') || model.spaces.length < 2) return;
    if (Math.abs(event.deltaX) <= Math.abs(event.deltaY) * 1.5) return;
    const now = Date.now();
    const state = swipe.current;
    if (now < state.pausedUntil) return;
    if (now - state.last > 250) state.distance = 0;
    state.last = now;
    state.distance += event.deltaX;
    if (Math.abs(state.distance) >= SWIPE_DISTANCE) {
      const direction = state.distance > 0 ? 1 : -1;
      state.distance = 0;
      state.pausedUntil = now + SWIPE_PAUSE_MS;
      void run(() => request('space.step', { direction, ...(windowId !== null ? { windowId } : {}) }));
    }
  };

  const undoLatest = useCallback(() => {
    const latest = [...stored.undo].reverse().find((entry) => entry.expiresAt > Date.now());
    if (latest) void run(() => request('undo.run', { id: latest.id }));
  }, [stored.undo, run]);

  const onKeyDown = (event: KeyboardEvent): void => {
    if (event.defaultPrevented) return;
    const inField = (event.target as HTMLElement).closest('input, textarea, select');
    if ((event.metaKey || event.ctrlKey) && !event.shiftKey && event.key.toLowerCase() === 'z' && !inField) {
      event.preventDefault();
      undoLatest();
    } else if (event.key === 'Escape' && view !== 'sidebar' && !editing && !menu && !drawer && !document.querySelector('[role="dialog"], [role="menu"]')) {
      event.preventDefault();
      go('sidebar');
    }
  };

  // On the document, not the app's element: after the focused row closes, focus is on the page body and
  // Undo must still answer its key.
  const keyHandler = useRef(onKeyDown);
  keyHandler.current = onKeyDown;
  useEffect(() => {
    const listener = (event: KeyboardEvent): void => keyHandler.current(event);
    document.addEventListener('keydown', listener);
    return () => document.removeEventListener('keydown', listener);
  }, []);

  const onActionDone = useCallback(() => setAction(undefined), []);
  const openCommandBar = (): Promise<void> => run(() => request('command.run', { id: 'commandBar.open', ...(windowId !== null ? { windowId } : {}) }));
  const moreMenu = (event: MouseEvent): void => {
    const rect = (event.currentTarget as HTMLElement).getBoundingClientRect();
    setMenu({
      x: rect.right - 220,
      y: rect.bottom + 4,
      label: 'More',
      items: [
        ...(isModuleOn(doc.settings, 'spaces') ? [{ label: 'New Space…', run: () => setEditing('new') }] : []),
        ...(isModuleOn(doc.settings, 'sidebar') ? [{ label: 'New folder', run: () => go('sidebar', 'newFolder') }] : []),
        ...(isModuleOn(doc.settings, 'autoArchive') ? [{ label: 'Archive', separated: true, run: () => go('archive') }] : []),
        ...registeredViews(doc, caps)
          .filter((entry) => entry.menuLabel)
          .map((entry) => ({ label: entry.menuLabel as string, run: () => go(entry.id) })),
        ...(isModuleOn(doc.settings, 'arcImport') ? [{ label: 'Import from Arc…', separated: true, run: () => go('arcImport') }] : []),
        ...(isModuleOn(doc.settings, 'backup') ? [{ label: 'Backup and transfer…', run: () => go('backup') }] : []),
        { label: 'Settings', separated: true, run: () => go('settings') },
        ...(surface === 'popup' ? [{ label: 'Open in a tab', run: () => run(() => chrome.tabs.create({ url: chrome.runtime.getURL('sidepanel.html?surface=tab') })) }] : []),
      ],
    });
  };

  const custom = view === 'sidebar' ? undefined : viewFor(view, doc, caps);
  const title = custom?.title ?? TITLES[view] ?? '';
  const sidebarOn = isModuleOn(doc.settings, 'sidebar');

  return (
    <SiteIcons.Provider value={siteIcons.granted}>
      <div class={`app surface-${surface} text-${textSize}${compact ? ' compact' : ''}${prefersReducedMotion() ? ' calm' : ''}`} onWheel={onWheel}>
        <header class="top">
          {view === 'sidebar' ? (
            <>
              {isModuleOn(doc.settings, 'spaces') ? (
                <button type="button" class="space-button" aria-haspopup="dialog" aria-expanded={drawer ? 'true' : 'false'} onClick={() => setDrawer(true)} title="Spaces: switch, reorder, add" aria-label={space ? `${space.name}. Show all Spaces` : 'Show all Spaces'}>
                  {space ? <SpaceGlyph space={space} /> : null}
                  <span class="space-title">{space?.name ?? 'Lifeboat'}</span>
                  <span class="space-caret" aria-hidden="true">
                    ▾
                  </span>
                </button>
              ) : (
                <span class="space-button plain">
                  {space ? <SpaceGlyph space={space} /> : null}
                  <span class="space-title">{space?.name ?? 'Lifeboat'}</span>
                </span>
              )}
              <span class="spacer" />
              {isModuleOn(doc.settings, 'commandBar') ? (
                <button type="button" class="icon-btn" aria-label="Search tabs and run commands" title="Command bar" onClick={() => void openCommandBar()}>
                  <SearchIcon />
                </button>
              ) : null}
              {isModuleOn(doc.settings, 'autoArchive') ? (
                <button type="button" class="icon-btn" aria-label="Archive" title="Archive" onClick={() => go('archive')}>
                  <ArchiveIcon />
                </button>
              ) : null}
              <button type="button" class="icon-btn" aria-label="Settings" title="Settings" onClick={() => go('settings')}>
                <SettingsIcon />
              </button>
              <button type="button" class="icon-btn" aria-label="More" title="More" aria-haspopup="menu" onClick={moreMenu}>
                <MoreIcon />
              </button>
            </>
          ) : (
            <>
              <button type="button" class="icon-btn" aria-label="Back to the sidebar" title="Back" onClick={() => go('sidebar')}>
                <BackIcon />
              </button>
              <h1 class="view-title">{title}</h1>
            </>
          )}
        </header>

        <main class="main">
          {view === 'sidebar' ? (
            sidebarOn && space ? (
              <>
                {iconHint && model.rows.some((row) => row.type === 'tab' || (row.type === 'item' && row.item.kind !== 'folder')) ? (
                  <div class="hint-card" role="region" aria-label="Site icons">
                    <p>
                      <strong>Show each site’s icon?</strong> Lifeboat reads them from the browser’s own icon store. Nothing is fetched from the network.
                    </p>
                    <div class="hint-actions">
                      <button type="button" class="btn primary" onClick={() => void siteIcons.ask().then(() => setIconHint(false))}>
                        Show icons
                      </button>
                      <button type="button" class="btn quiet" onClick={dismissIconHint}>
                        Not now
                      </button>
                    </div>
                  </div>
                ) : null}
                <Sidebar context={context} action={action} onActionDone={onActionDone} rowHeight={compact ? TILE_SIZES[textSize] : ROW_HEIGHTS[textSize]} compact={compact} />
              </>
            ) : (
              <div class="empty-state">
                <span class="empty-art" aria-hidden="true">
                  🛟
                </span>
                <strong>The tab list is switched off</strong>
                <p>Favorites, pinned tabs and folders are turned off in settings. Spaces and the other features still work.</p>
                <button type="button" class="btn primary" onClick={() => go('settings')}>
                  Open settings
                </button>
              </div>
            )
          ) : view === 'archive' ? (
            <ArchiveView context={context} action={action} onActionDone={() => setAction(undefined)} />
          ) : view === 'settings' ? (
            <SettingsView context={context} action={action} />
          ) : view === 'arcImport' ? (
            <ArcImportView context={context} />
          ) : view === 'backup' ? (
            <BackupView context={context} action={action} />
          ) : custom ? (
            custom.render({ context, ...(action ? { action } : {}) })
          ) : null}
        </main>

        {isModuleOn(doc.settings, 'spaces') ? <SpaceSwitcher context={context} onEdit={setEditing} onNew={() => setEditing('new')} /> : null}
        <Toasts undo={stored.undo} notices={notices} onUndo={(id) => void run(() => request('undo.run', { id }))} onDismissNotice={dismissNotice} />
        {drawer ? <SpaceDrawer context={context} onClose={() => setDrawer(false)} onEdit={setEditing} onNew={() => setEditing('new')} /> : null}
        {editing ? <SpaceEditor context={context} space={editing === 'new' ? null : editing} onClose={() => setEditing(null)} /> : null}
        {menu ? <Menu menu={menu} onClose={() => setMenu(null)} /> : null}
      </div>
    </SiteIcons.Provider>
  );
}
