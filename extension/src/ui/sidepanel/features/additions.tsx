/**
 * The sidebar's share of the section X additions that are features of their
 * own, each switched off like any other (constitution 13):
 *
 *   guide          the getting-started checklist above the favorites (X9.7)
 *   diagnostics    the log, shown and cleared in settings (X9.8)
 *   recentTabs     what the recent-tab picker can and cannot do here (X9.1)
 *   multiSelect    selecting several tabs (X9.3); its UI is in Sidebar.tsx
 *   otherImports   bookmarks files and search-spaces exports (X2)
 *   openInBrowser  "Open in another browser", offered only while paired (X3)
 */
import { useEffect, useState } from 'preact/hooks';
import { request } from '../../../bus/bus';
import type { PairingState } from '../../../background/pairing';
import { describeLogEntry, logAsText } from '../../../core/diagnostics';
import type { LogEntry } from '../../../core/diagnostics';
import { emptyGuide, guideProgress, guideShown, guideSteps, normalizeGuide } from '../../../core/guide';
import type { GuideState, GuideStep } from '../../../core/guide';
import { browserId, browserName } from '../../../platform/browser-id';
import { KEYS } from '../../../storage/keys';
import { CloseIcon } from '../../shared/icons';
import { elsewhereSubmenu, OPEN_ELSEWHERE_LABEL } from '../../shared/open-elsewhere';
import { Section } from '../SettingsView';
import type { PanelContext } from '../slots';
import { OtherImportsView } from '../OtherImportsView';
import { contribute, contributeMenu, registerModuleInfo, registerView } from '../slots';
import { useKey } from './shared';

// ───────────────────────────── the getting-started guide ─────────────────────────────

function GuideCard({ context }: { context: PanelContext }) {
  const { doc, windowId, model, run } = context;
  const state = normalizeGuide(useKey<GuideState>(KEYS.guide, emptyGuide));
  if (!guideShown(state, doc.settings)) return null;
  const steps = guideSteps(doc.settings);
  const progress = guideProgress(state, doc.settings);
  const act = (step: GuideStep): void => {
    if (step.id === 'space') context.go('sidebar', 'newSpace');
    else if (step.id === 'arcImport') context.go('arcImport');
    else void run(() => request('command.run', { id: step.action.command, ...(windowId !== null ? { windowId } : {}), ...(model.activeTabId !== null ? { tabId: model.activeTabId } : {}) }));
  };
  return (
    <section class="guide" aria-label="Getting started">
      <header class="guide-top">
        <strong>{progress.finished ? 'You are all set' : 'Getting started'}</strong>
        <span class="guide-progress" aria-label={`${progress.done} of ${progress.total} done`}>
          {progress.done}/{progress.total}
        </span>
        <span class="spacer" />
        <button type="button" class="icon-btn" aria-label="Close the guide" title="Close the guide. It comes back from settings." onClick={() => void run(() => request('guide.dismiss', {}))}>
          <CloseIcon />
        </button>
      </header>
      <ul class="guide-steps">
        {steps.map((step) => {
          const done = state.done[step.id] === true;
          return (
            <li key={step.id} class={`guide-step${done ? ' done' : ''}`} data-step={step.id}>
              <span class="guide-mark" role="img" aria-label={done ? 'Done' : 'Not done yet'}>
                {done ? '✓' : ''}
              </span>
              <span class="guide-text">
                <span class="guide-title">{step.title}</span>
                {done ? null : <span class="hint">{step.hint}</span>}
              </span>
              {done ? null : (
                <button type="button" class="btn small" onClick={() => act(step)}>
                  {step.action.label}
                </button>
              )}
            </li>
          );
        })}
      </ul>
      {progress.finished ? (
        <button type="button" class="btn small quiet guide-done" onClick={() => void run(() => request('guide.dismiss', {}))}>
          Close the guide
        </button>
      ) : null}
    </section>
  );
}

function GuideSettings({ context }: { context: PanelContext }) {
  const state = normalizeGuide(useKey<GuideState>(KEYS.guide, emptyGuide));
  const progress = guideProgress(state, context.doc.settings);
  return (
    <Section id="guide" title="Getting-started guide">
      <p class="hint">
        A short checklist at the top of the sidebar: {progress.done} of {progress.total} done. {state.dismissed ? 'You closed it.' : 'It is showing now.'}
      </p>
      <div class="setting-links">
        {state.dismissed ? (
          <button
            type="button"
            class="btn"
            onClick={() =>
              void context.run(async () => {
                await request('guide.show', {});
                context.go('sidebar', 'guide');
              })
            }
          >
            Show the guide again
          </button>
        ) : (
          <button type="button" class="btn" onClick={() => void context.run(() => request('guide.dismiss', {}))}>
            Close the guide
          </button>
        )}
      </div>
    </Section>
  );
}

// ───────────────────────────── the diagnostics log ─────────────────────────────

function when(at: string): string {
  const date = new Date(at);
  return Number.isNaN(date.getTime()) ? at : date.toLocaleString(undefined, { month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit', second: '2-digit' });
}

function DiagnosticsSettings({ context }: { context: PanelContext }) {
  const stored = useKey<LogEntry[]>(KEYS.log, () => []);
  const [open, setOpen] = useState(false);
  const [entries, setEntries] = useState<LogEntry[]>([]);
  // The worker reads the log clean; storage only says that it changed.
  useEffect(() => {
    if (!open) return;
    let alive = true;
    void request('log.read', {})
      .then((log) => {
        if (alive) setEntries(log);
      })
      .catch(() => undefined);
    return () => {
      alive = false;
    };
  }, [open, stored]);
  const count = Array.isArray(stored) ? stored.length : 0;
  return (
    <Section id="diagnostics" title="Diagnostics log">
      <p class="hint">
        A short record of what Lifeboat did on this device, to help find a fault: when it started, which feature failed and how, how many tabs were archived. It never holds an address, a title or anything you typed, it keeps the last 200 lines, and it is never sent anywhere.
      </p>
      <div class="setting-links">
        <button type="button" class="btn" aria-expanded={open ? 'true' : 'false'} onClick={() => setOpen(!open)}>
          {open ? 'Hide the log' : `Show the log (${count} ${count === 1 ? 'line' : 'lines'})`}
        </button>
        <button
          type="button"
          class="btn quiet"
          disabled={count === 0}
          onClick={() =>
            void context.run(async () => {
              await navigator.clipboard.writeText(logAsText(await request('log.read', {})));
              context.notify('The log is on the clipboard.');
            })
          }
        >
          Copy
        </button>
        <button type="button" class="btn quiet" disabled={count === 0} onClick={() => void context.run(() => request('log.clear', {}))}>
          Clear
        </button>
      </div>
      {open ? (
        entries.length === 0 ? (
          <p class="hint">The log is empty.</p>
        ) : (
          <ol class="log" aria-label="Diagnostics log, newest first">
            {[...entries].reverse().map((entry, index) => (
              <li key={`${entry.at}:${index}`} class={`log-line${entry.kind === 'error' ? ' error' : ''}`}>
                <time dateTime={entry.at}>{when(entry.at)}</time>
                <span>{describeLogEntry(entry)}</span>
              </li>
            ))}
          </ol>
        )
      ) : null}
    </Section>
  );
}

// ───────────────────────────── the recent-tab picker ─────────────────────────────

function RecentSettings({ context }: { context: PanelContext }) {
  const [shortcut, setShortcut] = useState<string | null>(null);
  useEffect(() => {
    void chrome.commands
      ?.getAll?.()
      .then((all) => setShortcut(all.find((command) => command.name === 'tab.showRecent')?.shortcut || ''))
      .catch(() => setShortcut(''));
  }, []);
  const overlay = context.caps.scripting;
  return (
    <Section id="recent" title="Recent-tab picker">
      <p class="hint">
        Press the shortcut once to go back to the tab you used before. Keep its modifier key held and press again to open the picker one tab further back; each more press walks on, and letting go of the modifier switches. Return or a click also switches, and Escape goes back to where you started.
      </p>
      <p class="hint">
        {shortcut === null ? '' : shortcut ? `Its shortcut is ${shortcut}. ` : 'It has no shortcut yet. '}
        {browserName(browserId())} lets an extension suggest only four shortcuts and Lifeboat uses them for the sidebar, the command bar, copying the address and the mini window, so you choose this one yourself on the browser’s shortcuts page. The browser keeps Ctrl+Tab for itself: it cannot be given to an extension.
      </p>
      <p class="limit">
        The browser tells an extension when a shortcut is pressed but never when its keys are let go. The picker therefore watches for the release itself once it is open
        {overlay ? ': drawn over the page where you have allowed that below under “Open the command bar over the page”, and in a small window of its own otherwise and on the browser’s own pages' : ', in a small window of its own'}. If you let go before the picker has appeared, it stays open until you press Return, click a tab or press Escape. Tabs of other browsers are in the list only in the Lifeboat app.
      </p>
      <div class="setting-links">
        <button type="button" class="btn" onClick={() => void context.run(() => chrome.tabs.create({ url: 'chrome://extensions/shortcuts' }))}>
          Open the browser’s shortcuts page
        </button>
      </div>
    </Section>
  );
}

// ───────────────────────────── registration ─────────────────────────────

const unpaired = (): Partial<PairingState> => ({ enabled: false, status: 'off' });

/** Whether the Lifeboat app is connected right now. A hook: call it from a component. */
export function usePaired(): boolean {
  const state = useKey<Partial<PairingState>>(KEYS.pairing, unpaired);
  return state.enabled === true && state.status === 'paired';
}

/** The pairing state as last read, for menu entries, which are built outside a component. */
let pairedNow = false;
function PairingWatch() {
  pairedNow = usePaired();
  return null;
}


export function registerAdditions(): void {
  registerModuleInfo({
    id: 'recentTabs',
    title: 'Recent-tab picker',
    description: 'One shortcut goes back to the previous tab; repeat it with the modifier held to choose from the tabs you used lately.',
    requires: ['windows'],
    limit: () => 'The browser reports a shortcut being pressed but never released, and gives no extension a default key for this. How it works here is spelled out under “Recent-tab picker” below.',
  });
  registerModuleInfo({
    id: 'multiSelect',
    title: 'Selecting several tabs',
    description: 'Ctrl-click or Shift-click open tabs (Command on a Mac), then pin, move, close or drag them together. One Undo reverses the lot.',
    limit: () => 'Open tabs can be selected together. Pinned items and folders are moved one at a time.',
  });
  registerModuleInfo({
    id: 'otherImports',
    title: 'Bookmarks and other imports',
    description: 'Import a bookmarks file exported by any browser into a Space, or a Spaces file exported by the Search browser.',
    limit: () => 'You pick the file. Nothing is read from another browser directly.',
  });
  registerModuleInfo({
    id: 'openInBrowser',
    title: 'Open in another browser',
    description: 'While paired with the Lifeboat app, the menu of a tab, a pinned tab, a favorite or an archived page, and Alt+Return in the command bar, offer to open it in another browser or profile.',
    limit: () => 'An extension cannot start another browser, so the Lifeboat app does it: the browser asks once before handing the page to the app, and you can let it always allow that. Offered only while the app is connected.',
  });
  registerModuleInfo({
    id: 'guide',
    title: 'Getting-started guide',
    description: 'A four-step checklist at the top of the sidebar that ticks itself off as you go.',
    limit: () => 'Closing it hides it for good. It comes back from settings or from the “Show the getting-started guide” command.',
  });
  registerModuleInfo({
    id: 'diagnostics',
    title: 'Diagnostics log',
    description: 'A short local record of what Lifeboat did, with no address and no title in it, to help find a fault.',
    limit: () => 'Kept in this browser profile only. It is never sent anywhere.',
  });

  registerView({ id: 'otherImports', module: 'otherImports', title: 'Import bookmarks', menuLabel: 'Import bookmarks…', render: ({ context }) => <OtherImportsView context={context} /> });
  contribute({ id: 'guide.card', module: 'guide', slot: 'sidebar.top', render: ({ context }) => <GuideCard context={context} /> });
  contribute({ id: 'guide.settings', module: 'guide', slot: 'settings.sections', render: ({ context }) => <GuideSettings context={context} /> });
  contribute({ id: 'recent.settings', module: 'recentTabs', requires: ['windows'], slot: 'settings.sections', render: ({ context }) => <RecentSettings context={context} /> });
  contribute({ id: 'diagnostics.settings', module: 'diagnostics', slot: 'settings.sections', render: ({ context }) => <DiagnosticsSettings context={context} /> });

  // "Open in another browser" (X3): only while the app is connected; the app opens it there.
  contribute({ id: 'openInBrowser.watch', module: 'openInBrowser', slot: 'sidebar.top', render: () => <PairingWatch /> });
  contributeMenu({
    id: 'openInBrowser.menu',
    module: 'openInBrowser',
    entry: (row, context) => {
      if (!pairedNow) return null;
      if (row.type === 'item' && row.item.kind === 'folder') return null;
      // An open tab where it is now; a closed favorite or pin at its saved address.
      const url = row.type === 'tab' ? row.tab.url : (row.tab?.url ?? row.item.url);
      const submenu = elsewhereSubmenu(context.doc, url, context.windowId, (work) => context.run(work));
      if (submenu.length === 0) return null;
      return { label: OPEN_ELSEWHERE_LABEL, submenu, run: () => undefined };
    },
  });
}
