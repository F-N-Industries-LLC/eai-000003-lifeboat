/**
 * Peek (E2) and Split View (E3) in the sidebar: the bar that controls an open
 * preview, the per-item Peek switch, the Split entries of a row's menu, and
 * the settings where access for Peek's page script is given.
 */
import { request } from '../../../bus/bus';
import type { PeekState } from '../../../background/peek';
import { isModuleOn } from '../../../core/model';
import { hostOf, siteOf } from '../../../core/url';
import { ALL_SITES, requestAllSites, requestSites } from '../../../platform/permissions';
import { KEYS } from '../../../storage/keys';
import { CloseIcon } from '../../shared/icons';
import { Section, SettingRow, Switch } from '../SettingsView';
import type { PanelContext } from '../slots';
import { contribute, contributeMenu, registerModuleInfo } from '../slots';
import { ExpandIcon, hostAllowed, SplitIcon, useKey, useOrigins } from './shared';

const noPeek = (): PeekState => ({ open: null });

/** Shown while a preview is open: what it shows, and the three things that can be done with it. */
function PeekBar({ context }: { context: PanelContext }) {
  const peek = useKey<PeekState>(KEYS.peek, noPeek).open;
  if (!peek) return null;
  const canSplit = context.caps.splitView && isModuleOn(context.doc.settings, 'splitView') && peek.originTabId !== null;
  // A press here moves focus out of the preview's window; tell the worker first that this is not "a click outside".
  const hold = (): void => void request('peek.hold', {}).catch(() => undefined);
  return (
    <div class="peek-bar" role="group" aria-label="Peek preview" onPointerDown={hold}>
      <span class="peek-bar-text" title={peek.url}>
        Peek: {hostOf(peek.url) ?? peek.url}
      </span>
      <button type="button" class="icon-btn" aria-label="Open the preview as a tab" title="Open as a tab in this Space" onClick={() => void context.run(() => request('peek.expand', {}))}>
        <ExpandIcon />
      </button>
      {canSplit ? (
        <button type="button" class="icon-btn" aria-label="Open the preview beside this page" title="Open beside this page in Split View" onClick={() => void context.run(() => request('peek.split', {}))}>
          <SplitIcon />
        </button>
      ) : null}
      <button type="button" class="icon-btn" aria-label="Close the preview" title="Close the preview" onClick={() => void context.run(() => request('peek.close', {}))}>
        <CloseIcon />
      </button>
    </div>
  );
}

/** Where Peek's page script may run: the sites of pinned items one at a time, or every site. */
function PeekSettings({ context }: { context: PanelContext }) {
  const origins = useOrigins();
  const everywhere = origins.includes(ALL_SITES) || origins.includes('<all_urls>');
  const sites = [...new Set(context.doc.items.filter((item) => item.kind !== 'folder' && item.peekDisabled !== true).flatMap((item) => [siteOf(item.url), siteOf(item.secondUrl)]))].filter((site): site is string => Boolean(site)).sort();
  const missing = sites.filter((site) => !hostAllowed(origins, site));
  const sync = (): Promise<void> => context.run(() => request('peek.sync', {}));
  return (
    <Section id="peek" title="Peek">
      <p class="hint">
        A link in a favorite or pinned tab that leads to another site opens in a preview, and the pinned tab stays where it is. To catch the click before the browser acts on it, Lifeboat adds a small script to the page. It listens for clicks on links and
        for Escape, and reads nothing else.
      </p>
      {missing.length === 0 && sites.length > 0 ? <p class="hint">Peek is allowed on every site you have pinned.</p> : null}
      {everywhere
        ? null
        : missing.map((site) => (
            <SettingRow
              key={site}
              title={site}
              note="Allow Peek to catch link clicks in this pinned site."
              control={
                <button
                  type="button"
                  class="btn"
                  aria-label={`Allow Peek on ${site}`}
                  onClick={() => {
                    // Asked for this one site, at the moment it is needed (constitution 7).
                    void requestSites([site]).then((granted) => (granted ? sync() : undefined));
                  }}
                >
                  Allow
                </button>
              }
            />
          ))}
      <SettingRow
        title="Peek on every site"
        note="Lets Shift+click open a preview from any link in any tab, and lets Escape close a preview of any site."
        limit="Without this, a plain click opens a preview only on the pinned sites allowed above; links that open a new tab from a pinned tab still become a preview, and “Open link in Peek” in the right-click menu works everywhere. A preview of a site Lifeboat has no access to closes with a click outside it, or its own close button, but not with Escape."
        control={
          <Switch
            checked={everywhere}
            label="Peek on every site"
            onChange={(on) => {
              if (on) void requestAllSites().then((granted) => (granted ? sync() : undefined));
              else void chrome.permissions.remove({ origins: [ALL_SITES] }).then(sync);
            }}
          />
        }
      />
    </Section>
  );
}

export function registerPeekAndSplit(): void {
  registerModuleInfo({
    id: 'peek',
    title: 'Peek',
    description: 'A link to another site, clicked in a favorite or pinned tab, opens in a preview over the page.',
    requires: ['windows'],
    limit: () =>
      'The preview is a small window of this browser placed over the page. Showing another site inside the page itself would mean removing that site’s security headers, which Lifeboat never does, and the page would not be signed in. Which clicks are caught depends on the access given under “Peek” below.',
  });
  registerModuleInfo({
    id: 'splitView',
    title: 'Split View',
    description: 'Two tabs side by side, as one row in the sidebar, which can be pinned as one item.',
    requires: ['splitView'],
    limit: () =>
      'Lifeboat drives the browser’s own Split View. The browser only pairs tabs that sit next to each other in the same window and tab group, so the second tab is moved beside the first. The browser has no command to swap the sides, so Lifeboat swaps them by moving one tab past the other.',
  });

  contribute({ id: 'peek.bar', module: 'peek', requires: ['windows'], slot: 'sidebar.top', render: ({ context }) => <PeekBar context={context} /> });
  contribute({ id: 'peek.settings', module: 'peek', requires: ['windows'], slot: 'settings.sections', render: ({ context }) => <PeekSettings context={context} /> });

  // Peek can be turned off for one favorite or pinned item (E2 requirement 7).
  contributeMenu({
    id: 'peek.item',
    module: 'peek',
    requires: ['windows'],
    entry: (row, context) => {
      if (row.type !== 'item' || row.item.kind === 'folder') return null;
      const off = row.item.peekDisabled === true;
      return { label: off ? 'Turn Peek on for this item' : 'Turn Peek off for this item', run: () => context.run(() => request('item.update', { id: row.item.id, patch: { peekDisabled: !off } })) };
    },
  });

  // Split View (E3 requirement 1). All of it needs the browser's own Split View, and is absent without it.
  contributeMenu({
    id: 'split.with',
    module: 'splitView',
    requires: ['splitView'],
    entry: (row, context) => {
      const current = context.model.activeTabId;
      if (!row.tab || row.partner || row.tab.splitId !== undefined || current === null || row.tab.id === current) return null;
      if (row.type === 'item' && row.item.kind === 'splitPair') return null;
      const tabId = row.tab.id;
      return { label: 'Split with the current tab', run: () => context.run(() => request('split.create', { tabId: current, withTabId: tabId })) };
    },
  });
  contributeMenu({
    id: 'split.swap',
    module: 'splitView',
    requires: ['splitView'],
    entry: (row, context) => {
      const tab = row.tab;
      return tab && row.partner ? { label: 'Swap sides', run: () => context.run(() => request('split.swap', { tabId: tab.id })) } : null;
    },
  });
  contributeMenu({
    id: 'split.unsplit',
    module: 'splitView',
    requires: ['splitView'],
    entry: (row, context) => {
      const tab = row.tab;
      return tab && row.partner ? { label: 'Unsplit', run: () => context.run(() => request('split.remove', { tabId: tab.id })) } : null;
    },
  });
  contributeMenu({
    id: 'split.pin',
    module: 'splitView',
    requires: ['splitView'],
    entry: (row, context) => {
      if (row.type !== 'tab' || !row.partner) return null;
      return { label: 'Pin this split pair', run: () => context.run(() => request('split.pin', { tabId: row.tab.id })) };
    },
  });
}
