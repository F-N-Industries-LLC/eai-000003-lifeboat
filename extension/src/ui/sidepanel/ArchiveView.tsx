/** The archive (F8 requirements 7 to 9): search, filter by Space, restore, delete, and clear with confirmation. */
import { useEffect, useMemo, useRef, useState } from 'preact/hooks';
import { request } from '../../bus/bus';
import type { ArchiveEntry } from '../../core/model';
import { settingValue } from '../../core/model';
import { hostOf } from '../../core/url';
import { parseTime } from '../../core/util';
import { allArchiveEntries, filterArchive } from '../../storage/archive-db';
import { KEYS } from '../../storage/keys';
import { Dialog } from '../shared/dialog';
import { plural, timeAgo } from '../shared/files';
import { GlobeIcon, ReturnIcon, SearchIcon, TrashIcon } from '../shared/icons';
import type { MenuState } from '../shared/menu';
import { Menu } from '../shared/menu';
import { elsewhereSubmenu, OPEN_ELSEWHERE_LABEL, useElsewhereOffered } from '../shared/open-elsewhere';
import { SiteIcon } from '../shared/site-icon';
import type { PanelContext } from './slots';
import { useVirtual } from './virtual';

const ROW = 46;
const REASONS: Record<string, string> = { auto: 'Archived automatically', manual: 'Closed', clear: 'Cleared', spaceDeleted: 'Its Space was deleted', miniWindow: 'Mini window' };

export function ArchiveView({ context, action, onActionDone }: { context: PanelContext; action?: string | undefined; onActionDone?: () => void }) {
  const { doc, live, windowId, run } = context;
  const [entries, setEntries] = useState<ArchiveEntry[] | null>(null);
  const [query, setQuery] = useState('');
  const [spaceFilter, setSpaceFilter] = useState('all');
  const [confirming, setConfirming] = useState(false);
  const listRef = useRef<HTMLDivElement>(null);
  const [focused, setFocused] = useState(0);
  // "Open in another browser" (X3), while the Lifeboat app is connected.
  const elsewhere = useElsewhereOffered(doc);
  const [menu, setMenu] = useState<MenuState | null>(null);
  const openElsewhereMenu = (entry: ArchiveEntry, x: number, y: number): void => {
    const items = elsewhereSubmenu(doc, entry.url, windowId, (work) => run(work));
    if (items.length > 0) setMenu({ x, y, items, label: `${OPEN_ELSEWHERE_LABEL}: ${entry.title || entry.url}` });
  };

  // "Clear the archive" as a command lands here, on the same confirmation the button opens.
  useEffect(() => {
    if (action !== 'clear') return;
    setConfirming(true);
    onActionDone?.();
  }, [action, onActionDone]);

  const reload = (): void => {
    void allArchiveEntries().then(setEntries, () => setEntries([]));
  };
  // The archive changes when tabs close, and tabs closing changes the live state.
  const openTabs = Object.keys(live.tabs).length;
  useEffect(() => {
    const timer = setTimeout(reload, entries === null ? 0 : 250);
    return () => clearTimeout(timer);
    // `entries` is deliberately left out: this reloads on tab changes, not on its own result.
  }, [openTabs]);
  // Undo of a delete or a clear puts entries back: reload when such an offer leaves the undo list.
  useEffect(() => {
    const stashes = (value: unknown): Set<string> =>
      new Set((Array.isArray(value) ? value : []).flatMap((entry: { archiveStash?: unknown }) => (typeof entry?.archiveStash === 'string' ? [entry.archiveStash] : [])));
    const listener = (changes: Record<string, chrome.storage.StorageChange>, area: string): void => {
      const change = area === 'local' ? changes[KEYS.undo] : undefined;
      if (!change) return;
      const after = stashes(change.newValue);
      if ([...stashes(change.oldValue)].some((id) => !after.has(id))) reload();
    };
    chrome.storage.onChanged.addListener(listener);
    return () => chrome.storage.onChanged.removeListener(listener);
  }, []);

  const shown = useMemo(
    () => filterArchive(entries ?? [], { query, ...(spaceFilter === 'all' ? {} : { spaceId: spaceFilter === 'none' ? null : spaceFilter }) }),
    [entries, query, spaceFilter],
  );
  const virtual = useVirtual(listRef, shown.length, ROW);
  const retention = settingValue(doc.settings, 'archiveRetentionDays');
  const now = Date.now();

  const restore = (entry: ArchiveEntry): Promise<void> =>
    run(async () => {
      await request('archive.restore', { id: entry.id, ...(windowId !== null ? { windowId } : {}) });
      setEntries((list) => (list ?? []).filter((e) => e.id !== entry.id));
    });
  const remove = (entry: ArchiveEntry): Promise<void> =>
    run(async () => {
      context.offerUndo(await request('archive.delete', { id: entry.id }));
      setEntries((list) => (list ?? []).filter((e) => e.id !== entry.id));
    });
  const focusRow = (index: number): void => {
    const next = Math.max(0, Math.min(shown.length - 1, index));
    setFocused(next);
    virtual.reveal(next);
    requestAnimationFrame(() => listRef.current?.querySelector<HTMLElement>(`[data-entry="${next}"]`)?.focus({ preventScroll: true }));
  };

  return (
    <div class="view archive-view">
      <div class="view-tools">
        <label class="search">
          <SearchIcon />
          <span class="sr-only">Search the archive</span>
          <input class="field" type="search" placeholder="Search title or address" value={query} onInput={(event) => setQuery((event.currentTarget as HTMLInputElement).value)} />
        </label>
        <label>
          <span class="sr-only">Show pages from</span>
          <select class="field" value={spaceFilter} onChange={(event) => setSpaceFilter((event.currentTarget as HTMLSelectElement).value)}>
            <option value="all">All Spaces</option>
            {context.model.spaces.map((space) => (
              <option key={space.id} value={space.id}>
                {space.name}
              </option>
            ))}
            <option value="none">No Space</option>
          </select>
        </label>
      </div>

      {entries !== null && shown.length === 0 ? (
        <div class="empty-state">
          <span class="empty-art" aria-hidden="true">
            🗂️
          </span>
          {entries.length === 0 ? (
            <>
              <strong>Nothing archived yet</strong>
              <p>Tabs you close, and tabs Lifeboat closes for you, are kept here{retention === null ? '' : ` for ${plural(retention, 'day')}`} so you can always find them again.</p>
            </>
          ) : (
            <>
              <strong>No archived page matches</strong>
              <p>Try fewer letters, or another Space.</p>
            </>
          )}
        </div>
      ) : (
        <div
          ref={listRef}
          class="archive-list"
          role="list"
          aria-label={`Archived pages, ${shown.length}`}
          onKeyDown={(event) => {
            if (event.key === 'ArrowDown') focusRow(focused + 1);
            else if (event.key === 'ArrowUp') focusRow(focused - 1);
            else if (event.key === 'Home') focusRow(0);
            else if (event.key === 'End') focusRow(shown.length - 1);
            else if ((event.key === 'Delete' || event.key === 'Backspace') && shown[focused]) void remove(shown[focused] as ArchiveEntry);
            else if (elsewhere && (event.key === 'ContextMenu' || (event.key === 'F10' && event.shiftKey)) && shown[focused]) {
              const rect = (event.target as HTMLElement).getBoundingClientRect?.();
              openElsewhereMenu(shown[focused] as ArchiveEntry, rect ? rect.left + 32 : 40, rect ? rect.bottom - 4 : 80);
            } else return;
            event.preventDefault();
          }}
        >
          <div class="tree-sizer" role="presentation" style={{ height: `${virtual.totalHeight}px` }}>
            {shown.slice(virtual.start, virtual.end).map((entry, offset) => {
              const index = virtual.start + offset;
              const closed = parseTime(entry.closedAt);
              return (
                <div key={entry.id} class="archive-row" role="listitem" style={{ transform: `translateY(${index * ROW}px)`, height: `${ROW}px` }}>
                  <button type="button" class="archive-main" data-entry={index} tabIndex={index === Math.min(focused, shown.length - 1) ? 0 : -1} onFocus={() => setFocused(index)} onClick={() => void restore(entry)} title={`Restore\n${entry.url}`}>
                    <SiteIcon url={entry.url} title={entry.title} />
                    <span class="archive-text">
                      <span class="title">{entry.title || entry.url}</span>
                      <span class="meta">
                        {hostOf(entry.url) ?? entry.url}
                        {entry.spaceName ? ` · ${entry.spaceName}` : ''}
                        {Number.isNaN(closed) ? '' : ` · ${timeAgo(closed, now)}`}
                        <span class="sr-only">. {REASONS[entry.reason ?? ''] ?? ''}. Press Return to restore.</span>
                      </span>
                    </span>
                    <span class="restore-hint" aria-hidden="true">
                      <ReturnIcon />
                    </span>
                  </button>
                  {elsewhere ? (
                    <button
                      type="button"
                      class="icon-btn"
                      tabIndex={-1}
                      aria-haspopup="menu"
                      aria-label={`${OPEN_ELSEWHERE_LABEL}: ${entry.title}`}
                      title={OPEN_ELSEWHERE_LABEL}
                      onClick={(event) => {
                        const rect = (event.currentTarget as HTMLElement).getBoundingClientRect();
                        openElsewhereMenu(entry, rect.left - 160, rect.bottom + 2);
                      }}
                    >
                      <GlobeIcon />
                    </button>
                  ) : null}
                  <button type="button" class="icon-btn" tabIndex={-1} aria-label={`Delete ${entry.title} from the archive`} title="Delete from the archive" onClick={() => void remove(entry)}>
                    <TrashIcon />
                  </button>
                </div>
              );
            })}
          </div>
        </div>
      )}

      <div class="view-foot">
        <span class="hint">
          {entries === null ? 'Loading…' : `${plural(entries.length, 'page')} · ${retention === null ? 'kept forever' : `kept for ${plural(retention, 'day')}`}`}
        </span>
        <button type="button" class="btn quiet danger" disabled={!entries || entries.length === 0} onClick={() => setConfirming(true)}>
          Clear archive…
        </button>
      </div>

      {menu ? <Menu menu={menu} onClose={() => setMenu(null)} /> : null}

      {confirming ? (
        <Dialog title="Clear the archive?" onClose={() => setConfirming(false)} describedBy="clear-archive-text">
          <p id="clear-archive-text">This deletes all {plural(entries?.length ?? 0, 'archived page')}. You can undo it for a few seconds afterwards.</p>
          <div class="dialog-actions">
            <span class="spacer" />
            <button type="button" class="btn" data-autofocus onClick={() => setConfirming(false)}>
              Cancel
            </button>
            <button
              type="button"
              class="btn danger"
              onClick={() =>
                void run(async () => {
                  context.offerUndo(await request('archive.clear', {}));
                  setEntries([]);
                  setConfirming(false);
                })
              }
            >
              Clear archive
            </button>
          </div>
        </Dialog>
      ) : null}
    </div>
  );
}
