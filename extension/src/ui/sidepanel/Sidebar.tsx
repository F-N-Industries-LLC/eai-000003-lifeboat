/**
 * The sidebar's main view (F4): the favorites grid, then one tree holding the
 * Space's pinned items and folders, a divider with Clear, and the open tabs.
 *
 * Everything a pointer can do here a keyboard can do too (constitution 11):
 *   arrows, Home, End     move through the tree; Right and Left open and close folders
 *   Return or Space       open the item, or switch to the tab
 *   Alt+Up / Alt+Down     reorder; past the divider this pins or unpins
 *   Alt+Right / Alt+Left  file into the folder above / take out of the folder
 *   P, F                  pin or unpin; add to Favorites
 *   R or F2               rename
 *   Delete                close the tab, or remove the item
 *   M or the Menu key     every action for the row
 */
import { useCallback, useEffect, useMemo, useRef, useState } from 'preact/hooks';
import { request } from '../../bus/bus';
import { findItem } from '../../core/document';
import type { LiveTab } from '../../background/state';
import type { Id, Item } from '../../core/model';
import { ChevronIcon, CloseIcon, FolderIcon, FolderOpenIcon, MoreIcon, PlusIcon, ReturnIcon } from '../shared/icons';
import type { MenuItem, MenuState } from '../shared/menu';
import { Menu } from '../shared/menu';
import { SiteIcon } from '../shared/site-icon';
import type { DragSource, DropPosition, DropTarget, FavoriteCell, ItemRow, PanelAction, Row, TabRow } from './model';
import { dropAction, folderChoices, keyboardMove, neighbourKey, tabTitle } from './model';
import type { PanelContext } from './slots';
import { contributionsFor, menuContributions } from './slots';
import { useVirtual } from './virtual';

const DRAG_TYPE = 'application/x-lifeboat-drag';

interface Props {
  context: PanelContext;
  /** `newFolder` starts a folder in rename mode. */
  action?: string;
  onActionDone(): void;
  rowHeight: number;
}

interface DropMark {
  key: string;
  position: DropPosition;
}

export function Sidebar({ context, action, onActionDone, rowHeight }: Props) {
  const { doc, model, windowId, caps, run } = context;
  const space = model.space;
  const rows = model.rows;
  const treeRef = useRef<HTMLDivElement>(null);
  const virtual = useVirtual(treeRef, rows.length, rowHeight);

  const [focusedKey, setFocusedKey] = useState<string>('h:pinned');
  const [renaming, setRenaming] = useState<string | null>(null);
  const [menu, setMenu] = useState<MenuState | null>(null);
  const [dropMark, setDropMark] = useState<DropMark | null>(null);
  const [favoriteDrop, setFavoriteDrop] = useState<number | null>(null);
  const dragSource = useRef<DragSource | null>(null);
  const wantsFocus = useRef(false);

  const indexOfKey = useMemo(() => new Map(rows.map((row, index) => [row.key, index])), [rows]);

  // The focused row went away (closed, unpinned, another Space): focus its neighbour.
  const lastRows = useRef(rows);
  useEffect(() => {
    if (!indexOfKey.has(focusedKey)) {
      const next = neighbourKey(lastRows.current, focusedKey);
      setFocusedKey(next !== null && indexOfKey.has(next) ? next : 'h:pinned');
    }
    lastRows.current = rows;
  }, [rows, focusedKey, indexOfKey]);

  // Keyboard focus follows `focusedKey`, even to a row that was scrolled out of the page.
  useEffect(() => {
    // Never while a name is being typed or a menu is open: taking focus back would end either.
    if (!wantsFocus.current || renaming !== null || menu !== null) return;
    const index = indexOfKey.get(focusedKey);
    if (index === undefined) return;
    virtual.reveal(index);
    const frame = requestAnimationFrame(() => {
      const row = treeRef.current?.querySelector<HTMLElement>(`[data-key="${CSS.escape(focusedKey)}"]`);
      if (row && document.activeElement !== row && !(document.activeElement instanceof HTMLInputElement)) row.focus({ preventScroll: true });
    });
    return () => cancelAnimationFrame(frame);
  }, [focusedKey, indexOfKey, virtual, renaming, menu]);

  const focusRow = useCallback((key: string) => {
    wantsFocus.current = true;
    setFocusedKey(key);
  }, []);

  // ───────────────────────────── actions ─────────────────────────────

  const perform = useCallback(
    (panelAction: PanelAction | null, from?: Row) =>
      run(async () => {
        if (!panelAction) return;
        switch (panelAction.type) {
          case 'item.move': {
            const moved = await request('item.move', { id: panelAction.id, target: panelAction.target });
            if (moved.kind !== 'favorite') focusRow(`i:${moved.id}`);
            break;
          }
          case 'item.unpin': {
            const tabId = from?.type === 'item' ? from.tab?.id : undefined;
            context.offerUndo(await request('item.unpin', { id: panelAction.id }));
            if (tabId !== undefined) focusRow(`t:${tabId}`);
            break;
          }
          case 'tab.pin': {
            const { type: _type, ...payload } = panelAction;
            const item = await request('tab.pin', payload);
            if (item.kind === 'pin') focusRow(`i:${item.id}`);
            break;
          }
          case 'tab.reorder':
            await request('tab.reorder', { tabId: panelAction.tabId, beforeTabId: panelAction.beforeTabId });
            break;
        }
      }),
    [run, context, focusRow],
  );

  const activate = useCallback(
    (row: Row) =>
      run(async () => {
        if (row.type === 'tab') await request('tab.focus', { tabId: row.tab.id });
        else if (row.type === 'item') await request('item.open', { id: row.item.id, ...(windowId !== null ? { windowId } : {}) });
      }),
    [run, windowId],
  );

  const remove = useCallback(
    (row: Row) =>
      run(async () => {
        if (row.type === 'tab') await request('tab.close', { tabId: row.tab.id });
        else if (row.type === 'item') context.offerUndo(await request('item.delete', { id: row.item.id }));
      }),
    [run, context],
  );

  const newFolder = useCallback(
    (parentId: Id | null) =>
      run(async () => {
        if (!space) return;
        const folder = await request('item.create', { kind: 'folder', spaceId: space.id, parentId, title: 'New folder' });
        focusRow(`i:${folder.id}`);
        setRenaming(`i:${folder.id}`);
      }),
    [run, space, focusRow],
  );

  useEffect(() => {
    if (action === 'newFolder') {
      void newFolder(null);
      onActionDone();
    }
  }, [action, newFolder, onActionDone]);

  const clear = useCallback(
    () =>
      run(async () => {
        if (space) context.offerUndo(await request('sidebar.clear', { spaceId: space.id, ...(windowId !== null ? { windowId } : {}) }));
      }),
    [run, space, context, windowId],
  );

  const newTab = useCallback(() => run(() => request('tab.new', { ...(space ? { spaceId: space.id } : {}), ...(windowId !== null ? { windowId } : {}) })), [run, space, windowId]);

  // ───────────────────────────── menus ─────────────────────────────

  const menuFor = useCallback(
    (row: Row): MenuItem[] => {
      if (!space) return [];
      const others = model.spaces.filter((s) => s.id !== space.id);
      if (row.type === 'section') {
        return row.zone === 'pinned'
          ? [{ label: 'New folder', run: () => newFolder(null) }]
          : [
              { label: 'New tab', run: newTab },
              { label: 'Clear open tabs', run: clear, disabled: model.openCount === 0 },
            ];
      }
      if (row.type === 'tab') {
        const tabId = row.tab.id;
        return [
          { label: 'Pin', hint: 'P', run: () => perform({ type: 'tab.pin', tabId, kind: 'pin', spaceId: space.id, parentId: null }) },
          { label: 'Add to Favorites', hint: 'F', run: () => perform({ type: 'tab.pin', tabId, kind: 'favorite' }), disabled: model.favorites.length >= 12 },
          ...folderChoices(doc, space, null).map((folder, index) => ({
            label: `Pin into ${folder.label}`,
            separated: index === 0,
            run: () => perform({ type: 'tab.pin', tabId, kind: 'pin', spaceId: space.id, parentId: folder.id }),
          })),
          ...others.map((other, index) => ({ label: `Move to ${other.name}`, separated: index === 0, run: () => run(() => request('tab.moveToSpace', { tabId, spaceId: other.id })) })),
          ...(caps.windows && row.tab.url ? [{ label: 'Open in a mini window', separated: true, run: () => run(() => request('miniWindow.open', { url: row.tab.url })) }] : []),
          ...extraMenu(row),
          { label: 'Close', hint: 'Del', separated: true, run: () => remove(row) },
        ];
      }
      if (row.type !== 'item') return [];
      const item = row.item;
      const isFolder = item.kind === 'folder';
      return [
        ...(isFolder ? [] : [{ label: row.tab ? 'Go to tab' : 'Open', run: () => activate(row) }]),
        ...(row.away ? [{ label: 'Back to the pinned address', run: () => run(() => request('item.returnToPinned', { id: item.id })) }] : []),
        { label: 'Rename', hint: 'R', run: () => setRenaming(row.key) },
        ...(isFolder ? [{ label: 'New folder inside', run: () => newFolder(item.id), disabled: row.level >= 4 }] : []),
        ...(isFolder ? [] : [{ label: 'Add to Favorites', hint: 'F', run: () => perform({ type: 'item.move', id: item.id, target: { kind: 'favorite', spaceId: null, parentId: null } }), disabled: model.favorites.length >= 12 }]),
        ...(item.parentId ? [{ label: 'Move out of this folder', hint: 'Alt ←', separated: true, run: () => perform(keyboardMove(doc, model, row, 'out'), row) }] : []),
        ...folderChoices(doc, space, item).map((folder, index) => ({
          label: `Move into ${folder.label}`,
          separated: index === 0 && !item.parentId,
          run: () => perform({ type: 'item.move', id: item.id, target: { parentId: folder.id } }),
        })),
        ...others.map((other, index) => ({
          label: `Move to ${other.name}`,
          separated: index === 0,
          run: () => run(() => request('item.move', { id: item.id, target: { spaceId: other.id, parentId: null } })),
        })),
        ...extraMenu(row),
        { label: isFolder ? 'Delete folder' : 'Unpin', hint: 'Del', danger: isFolder, separated: true, run: () => (isFolder ? remove(row) : perform({ type: 'item.unpin', id: item.id }, row)) },
      ];

      function extraMenu(target: TabRow | ItemRow): MenuItem[] {
        return menuContributions(doc, caps).flatMap((entry, index) => {
          const made = entry.entry(target, context);
          return made ? [{ ...made, separated: index === 0 }] : [];
        });
      }
    },
    [space, model, doc, caps, context, run, perform, remove, activate, newFolder, newTab, clear],
  );

  const openMenu = useCallback(
    (row: Row, x: number, y: number) => {
      const items = menuFor(row);
      if (items.length > 0) setMenu({ x, y, items, label: `Actions for ${row.type === 'section' ? row.label : row.type === 'empty' ? '' : row.title}` });
    },
    [menuFor],
  );

  const menuAtRow = useCallback(
    (row: Row) => {
      const el = treeRef.current?.querySelector<HTMLElement>(`[data-key="${CSS.escape(row.key)}"]`);
      const rect = el?.getBoundingClientRect();
      openMenu(row, rect ? rect.left + 32 : 40, rect ? rect.bottom - 4 : 80);
    },
    [openMenu],
  );

  // ───────────────────────────── keyboard ─────────────────────────────

  const onTreeKeyDown = (event: KeyboardEvent): void => {
    if (renaming || menu) return;
    if ((event.target as HTMLElement).closest('input, textarea')) return;
    // The row the key was pressed on; the remembered one when focus sits on the tree itself.
    const pressedKey = (event.target as HTMLElement).closest<HTMLElement>('[data-key]')?.dataset.key;
    const index = indexOfKey.get(pressedKey !== undefined && indexOfKey.has(pressedKey) ? pressedKey : focusedKey);
    const row = index === undefined ? undefined : rows[index];
    if (!row || index === undefined) return;
    const focusable = (candidate: Row | undefined): candidate is Row => candidate !== undefined && candidate.type !== 'empty';
    const seek = (from: number, by: number): void => {
      for (let i = from + by; i >= 0 && i < rows.length; i += by) {
        if (focusable(rows[i])) {
          focusRow((rows[i] as Row).key);
          return;
        }
      }
    };
    const key = event.key;
    const plain = !event.altKey && !event.ctrlKey && !event.metaKey;
    let handled = true;

    if (event.altKey && !event.ctrlKey && !event.metaKey && ['ArrowUp', 'ArrowDown', 'ArrowLeft', 'ArrowRight'].includes(key)) {
      const direction = key === 'ArrowUp' ? 'up' : key === 'ArrowDown' ? 'down' : key === 'ArrowRight' ? 'in' : 'out';
      void perform(keyboardMove(doc, model, row, direction), row);
    } else if (!plain) {
      handled = false;
    } else if (key === 'ArrowDown') seek(index, 1);
    else if (key === 'ArrowUp') seek(index, -1);
    else if (key === 'Home') seek(-1, 1);
    else if (key === 'End') seek(rows.length, -1);
    else if (key === 'ArrowRight') {
      if (row.type === 'item' && row.item.kind === 'folder' && !row.expanded) void run(() => request('item.update', { id: row.item.id, patch: { collapsed: false } }));
      else if ((row.type === 'item' && row.expanded) || row.type === 'section') seek(index, 1);
    } else if (key === 'ArrowLeft') {
      if (row.type === 'item' && row.item.kind === 'folder' && row.expanded) void run(() => request('item.update', { id: row.item.id, patch: { collapsed: true } }));
      else {
        for (let i = index - 1; i >= 0; i--) {
          if ((rows[i] as Row).level < row.level && focusable(rows[i])) {
            focusRow((rows[i] as Row).key);
            break;
          }
        }
      }
    } else if (key === 'Enter' || key === ' ') {
      if (row.type === 'tab' || row.type === 'item') void activate(row);
      else handled = false;
    } else if (key === 'Delete' || key === 'Backspace') {
      if (row.type === 'tab') void remove(row);
      else if (row.type === 'item') void (row.item.kind === 'folder' ? remove(row) : perform({ type: 'item.unpin', id: row.item.id }, row));
      else handled = false;
    } else if (key === 'F2' || key.toLowerCase() === 'r') {
      if (row.type === 'item') setRenaming(row.key);
      else handled = false;
    } else if (key.toLowerCase() === 'p') {
      if (row.type === 'tab' && space) void perform({ type: 'tab.pin', tabId: row.tab.id, kind: 'pin', spaceId: space.id, parentId: null });
      else if (row.type === 'item' && row.item.kind !== 'folder') void perform({ type: 'item.unpin', id: row.item.id }, row);
      else handled = false;
    } else if (key.toLowerCase() === 'f') {
      if (row.type === 'tab') void perform({ type: 'tab.pin', tabId: row.tab.id, kind: 'favorite' });
      else if (row.type === 'item' && row.item.kind !== 'folder') void perform({ type: 'item.move', id: row.item.id, target: { kind: 'favorite', spaceId: null, parentId: null } });
      else handled = false;
    } else if (key.toLowerCase() === 'm' || key === 'ContextMenu' || (key === 'F10' && event.shiftKey)) menuAtRow(row);
    else handled = false;

    if (handled) {
      event.preventDefault();
      event.stopPropagation();
    }
  };

  // ───────────────────────────── drag and drop ─────────────────────────────

  const sourceOf = (row: Row): DragSource | null => (row.type === 'tab' ? { kind: 'tab', tabId: row.tab.id } : row.type === 'item' ? { kind: 'item', id: row.item.id } : null);

  const positionIn = (event: DragEvent, row: Row): DropPosition => {
    const rect = (event.currentTarget as HTMLElement).getBoundingClientRect();
    const ratio = rect.height > 0 ? (event.clientY - rect.top) / rect.height : 0.5;
    if (row.type === 'item' && row.item.kind === 'folder') return ratio < 0.28 ? 'before' : ratio > 0.72 ? 'after' : 'inside';
    if (row.type === 'section' || row.type === 'empty') return row.zone === 'open' && row.type === 'section' && ratio < 0.5 ? 'before' : 'inside';
    return ratio < 0.5 ? 'before' : 'after';
  };

  const rowDragOver = (event: DragEvent, row: Row): void => {
    const source = dragSource.current;
    if (!source) return;
    const position = positionIn(event, row);
    const target: DropTarget = { zone: 'row', row, position };
    if (!dropAction(doc, model, source, target)) {
      if (dropMark?.key === row.key) setDropMark(null);
      return;
    }
    event.preventDefault();
    if (event.dataTransfer) event.dataTransfer.dropEffect = 'move';
    if (dropMark?.key !== row.key || dropMark.position !== position) setDropMark({ key: row.key, position });
  };

  const rowDrop = (event: DragEvent, row: Row): void => {
    const source = dragSource.current;
    setDropMark(null);
    if (!source) return;
    const panelAction = dropAction(doc, model, source, { zone: 'row', row, position: positionIn(event, row) });
    if (!panelAction) return;
    event.preventDefault();
    const from = source.kind === 'item' ? rows.find((r) => r.key === `i:${source.id}`) : undefined;
    void perform(panelAction, from);
  };

  const endDrag = (): void => {
    dragSource.current = null;
    setDropMark(null);
    setFavoriteDrop(null);
  };

  const startDrag = (event: DragEvent, source: DragSource, title: string): void => {
    dragSource.current = source;
    if (event.dataTransfer) {
      event.dataTransfer.effectAllowed = 'move';
      event.dataTransfer.setData(DRAG_TYPE, JSON.stringify(source));
      event.dataTransfer.setData('text/plain', title);
    }
  };

  const favoriteDragOver = (event: DragEvent, index: number): void => {
    const source = dragSource.current;
    if (!source || !dropAction(doc, model, source, { zone: 'favorites', index })) return;
    event.preventDefault();
    event.stopPropagation();
    if (favoriteDrop !== index) setFavoriteDrop(index);
  };

  const favoriteDrop_ = (event: DragEvent, index: number): void => {
    const source = dragSource.current;
    setFavoriteDrop(null);
    if (!source) return;
    const panelAction = dropAction(doc, model, source, { zone: 'favorites', index });
    if (!panelAction) return;
    event.preventDefault();
    event.stopPropagation();
    void perform(panelAction);
  };

  // ───────────────────────────── rendering ─────────────────────────────

  const commitRename = (row: ItemRow | FavoriteCell, value: string): void => {
    setRenaming(null);
    const item = row.item;
    const name = value.trim();
    if (item.kind === 'folder') {
      if (name && name !== item.title) void run(() => request('item.update', { id: item.id, patch: { title: name } }));
    } else if (name !== (item.customTitle ?? item.title)) {
      void run(() => request('item.rename', { id: item.id, name }));
    }
    if ('key' in row) focusRow(row.key);
  };

  const visible = rows.slice(virtual.start, virtual.end);
  const tabActions = contributionsFor('tabRow.actions', doc, caps);
  const itemActions = contributionsFor('itemRow.actions', doc, caps);

  return (
    <div class="sidebar">
      {contributionsFor('sidebar.top', doc, caps).map((c) => (
        <div key={c.id}>{c.render({ context })}</div>
      ))}
      <Favorites
        cells={model.favorites}
        dropIndex={favoriteDrop}
        renaming={renaming}
        onRename={setRenaming}
        onCommitRename={commitRename}
        onOpen={(cell) => run(() => request('item.open', { id: cell.item.id, ...(windowId !== null ? { windowId } : {}) }))}
        onRemove={(cell) => run(async () => context.offerUndo(await request('item.delete', { id: cell.item.id })))}
        onMove={(cell, index) => run(() => request('item.move', { id: cell.item.id, target: { kind: 'favorite', spaceId: null, parentId: null, index } }))}
        onMenu={(cell, x, y) =>
          setMenu({
            x,
            y,
            label: `Actions for ${cell.title}`,
            items: [
              { label: cell.tab ? 'Go to tab' : 'Open', run: () => run(() => request('item.open', { id: cell.item.id, ...(windowId !== null ? { windowId } : {}) })) },
              ...(cell.away ? [{ label: 'Back to the saved address', run: () => run(() => request('item.returnToPinned', { id: cell.item.id })) }] : []),
              { label: 'Rename', hint: 'R', run: () => setRenaming(`f:${cell.item.id}`) },
              ...(space ? [{ label: `Move to Pinned in ${space.name}`, run: () => run(() => request('item.move', { id: cell.item.id, target: { kind: 'pin', spaceId: space.id, parentId: null } })) }] : []),
              { label: 'Remove from Favorites', hint: 'Del', separated: true, run: () => run(async () => context.offerUndo(await request('item.delete', { id: cell.item.id }))) },
            ],
          })
        }
        onDragStart={(event, cell) => startDrag(event, { kind: 'item', id: cell.item.id }, cell.title)}
        onDragEnd={endDrag}
        onDragOver={favoriteDragOver}
        onDrop={favoriteDrop_}
        onDragLeave={() => setFavoriteDrop(null)}
      />

      <div
        ref={treeRef}
        class="tree"
        role="tree"
        aria-label={space ? `Pinned and open tabs in ${space.name}` : 'Tabs'}
        onKeyDown={onTreeKeyDown}
        onFocusCapture={(event) => {
          wantsFocus.current = true;
          // Focus can arrive on any row (assistive technology moves it directly): remember where it is.
          const key = (event.target as HTMLElement).dataset?.key;
          if (key !== undefined && key !== focusedKey && indexOfKey.has(key)) setFocusedKey(key);
        }}
        onBlurCapture={(event) => {
          if (!treeRef.current?.contains(event.relatedTarget as Node | null)) wantsFocus.current = false;
        }}
        onDragLeave={(event) => {
          if (!treeRef.current?.contains(event.relatedTarget as Node | null)) setDropMark(null);
        }}
      >
        <div class="tree-sizer" role="presentation" style={{ height: `${virtual.totalHeight}px` }}>
          {visible.map((row, offset) => {
            const index = virtual.start + offset;
            const focused = row.key === focusedKey;
            const mark = dropMark?.key === row.key ? ` drop-${dropMark.position}` : '';
            const common = {
              key: row.key,
              'data-key': row.key,
              style: { transform: `translateY(${index * rowHeight}px)`, height: `${rowHeight}px`, '--level': String(Math.max(0, row.level - 2)) },
              onDragOver: (event: DragEvent) => rowDragOver(event, row),
              onDrop: (event: DragEvent) => rowDrop(event, row),
            };
            if (row.type === 'empty') {
              return (
                <div {...common} class={`row empty${mark}`} role="none">
                  <span class="empty-text">{row.text}</span>
                </div>
              );
            }
            const treeItem = {
              role: 'treeitem' as const,
              'aria-level': row.level,
              'aria-posinset': row.posInSet,
              'aria-setsize': row.setSize,
              tabIndex: focused ? 0 : -1,
              onFocus: () => setFocusedKey(row.key),
              onContextMenu: (event: MouseEvent) => {
                event.preventDefault();
                setFocusedKey(row.key);
                openMenu(row, event.clientX, event.clientY);
              },
            };
            if (row.type === 'section') {
              return (
                <div {...common} {...treeItem} class={`row section ${row.zone}${mark}`} aria-expanded="true" aria-label={`${row.label}, ${row.count} ${row.count === 1 ? 'tab' : 'tabs'}`}>
                  <span class="section-label">{row.label}</span>
                  {row.zone === 'open' ? (
                    <>
                      <span class="section-count" aria-hidden="true">
                        {row.count || ''}
                      </span>
                      <span class="section-line" aria-hidden="true" />
                      <button type="button" class="link-btn" tabIndex={-1} disabled={model.openCount === 0} onClick={() => void clear()} title="Archive every open tab in this Space except the one you are on">
                        Clear
                      </button>
                      <button type="button" class="icon-btn" tabIndex={-1} aria-label="New tab" title="New tab" onClick={() => void newTab()}>
                        <PlusIcon />
                      </button>
                    </>
                  ) : (
                    <>
                      <span class="section-line" aria-hidden="true" />
                      <button type="button" class="icon-btn" tabIndex={-1} aria-label="New folder" title="New folder" onClick={() => void newFolder(null)}>
                        <FolderIcon />
                      </button>
                    </>
                  )}
                </div>
              );
            }
            const isFolder = row.type === 'item' && row.item.kind === 'folder';
            const closed = row.type === 'item' && !isFolder && !row.tab;
            const url = row.type === 'tab' ? row.tab.url : row.item.url;
            return (
              <div
                {...common}
                {...treeItem}
                class={`row ${row.type}${row.active ? ' active' : ''}${closed ? ' closed' : ''}${isFolder ? ' folder' : ''}${mark}`}
                aria-expanded={isFolder ? (row.type === 'item' && row.expanded ? 'true' : 'false') : undefined}
                aria-current={row.active ? 'page' : undefined}
                aria-label={`${row.title}${row.partner ? `, split with ${tabTitle(row.partner)}` : ''}${row.active ? ', current tab' : ''}${closed ? ', closed' : ''}${row.type === 'item' && row.away ? ', away from its pinned address' : ''}`}
                title={row.partner ? `${row.title}\n${tabTitle(row.partner)}` : url ? `${row.title}\n${url}` : row.title}
                draggable={renaming !== row.key}
                onDragStart={(event) => {
                  const source = sourceOf(row);
                  if (source) startDrag(event, source, row.title);
                }}
                onDragEnd={endDrag}
                onClick={(event) => {
                  if ((event.target as HTMLElement).closest('button, input')) return;
                  setFocusedKey(row.key);
                  void activate(row);
                }}
                onAuxClick={(event) => {
                  // Middle click closes, as it does in the browser's own tab strip.
                  if (event.button === 1 && row.type === 'tab') void remove(row);
                }}
                onDblClick={() => row.type === 'item' && setRenaming(row.key)}
              >
                {isFolder ? (
                  <>
                    <span class={`twisty${row.type === 'item' && row.expanded ? ' open' : ''}`} aria-hidden="true">
                      <ChevronIcon />
                    </span>
                    <span class="folder-icon" aria-hidden="true">
                      {row.type === 'item' && row.expanded ? <FolderOpenIcon /> : <FolderIcon />}
                    </span>
                  </>
                ) : (
                  <SiteIcon url={url} title={row.title} />
                )}
                {renaming === row.key && row.type === 'item' ? (
                  <RenameField initial={row.item.kind === 'folder' ? row.item.title : (row.item.customTitle ?? row.item.title)} label={`Rename ${row.title}`} onCommit={(value) => commitRename(row, value)} onCancel={() => { setRenaming(null); focusRow(row.key); }} />
                ) : row.partner && row.tab ? (
                  <SplitHalves left={row.tab} right={row.partner} activeTabId={model.activeTabId} leftTitle={row.type === 'item' ? row.title : tabTitle(row.tab)} onFocus={(tabId) => void run(() => request('tab.focus', { tabId }))} />
                ) : (
                  <span class="title">{row.title}</span>
                )}
                {isFolder && row.type === 'item' && !row.expanded && row.childCount ? <span class="count" aria-hidden="true">{row.childCount}</span> : null}
                <span class="row-actions">
                  {row.type === 'item' && row.away ? (
                    <button type="button" class="icon-btn always" tabIndex={-1} aria-label="Back to the pinned address" title="Back to the pinned address" onClick={() => void run(() => request('item.returnToPinned', { id: row.item.id }))}>
                      <ReturnIcon />
                    </button>
                  ) : null}
                  {row.type === 'tab' ? tabActions.map((c) => <span key={c.id}>{c.render({ context, row })}</span>) : null}
                  {row.type === 'item' ? itemActions.map((c) => <span key={c.id}>{c.render({ context, row })}</span>) : null}
                  <button
                    type="button"
                    class="icon-btn"
                    tabIndex={-1}
                    aria-label={`More actions for ${row.title}`}
                    title="More"
                    onClick={(event) => {
                      const rect = (event.currentTarget as HTMLElement).getBoundingClientRect();
                      setFocusedKey(row.key);
                      openMenu(row, rect.left - 160, rect.bottom + 2);
                    }}
                  >
                    <MoreIcon />
                  </button>
                  {row.type === 'tab' || (row.type === 'item' && row.tab) ? (
                    <button
                      type="button"
                      class="icon-btn"
                      tabIndex={-1}
                      aria-label={`Close ${row.title}`}
                      title={row.type === 'tab' ? 'Close and archive' : 'Close the tab; the pin stays'}
                      onClick={() => void run(() => request('tab.close', { tabId: (row.type === 'tab' ? row.tab : (row.tab as NonNullable<ItemRow['tab']>)).id }))}
                    >
                      <CloseIcon />
                    </button>
                  ) : null}
                </span>
              </div>
            );
          })}
        </div>
      </div>

      {contributionsFor('sidebar.bottom', doc, caps).map((c) => (
        <div key={c.id}>{c.render({ context })}</div>
      ))}
      {menu ? <Menu menu={menu} onClose={() => setMenu(null)} /> : null}
    </div>
  );
}

/** A split pair's row: its two pages as two halves, each of which brings its own page forward (E3 requirement 2). */
function SplitHalves({ left, right, leftTitle, activeTabId, onFocus }: { left: LiveTab; right: LiveTab; leftTitle: string; activeTabId: number | null; onFocus(tabId: number): void }) {
  const half = (tab: LiveTab, title: string, side: string) => (
    <button type="button" class={`half${tab.id === activeTabId ? ' current' : ''}`} tabIndex={-1} data-half={side} aria-label={`${title}, ${side} half`} title={`${title}\n${tab.url}`} onClick={() => onFocus(tab.id)}>
      {title}
    </button>
  );
  return (
    <span class="title halves" data-split="true">
      {half(left, leftTitle, 'left')}
      <span class="half-divider" aria-hidden="true" />
      {half(right, tabTitle(right), 'right')}
    </span>
  );
}

function RenameField({ initial, label, onCommit, onCancel }: { initial: string; label: string; onCommit(value: string): void; onCancel(): void }) {
  const ref = useRef<HTMLInputElement>(null);
  const done = useRef(false);
  useEffect(() => {
    ref.current?.focus();
    ref.current?.select();
  }, []);
  return (
    <input
      ref={ref}
      class="rename"
      type="text"
      aria-label={label}
      defaultValue={initial}
      maxLength={200}
      onKeyDown={(event) => {
        event.stopPropagation();
        if (event.key === 'Enter') {
          done.current = true;
          onCommit((event.currentTarget as HTMLInputElement).value);
        } else if (event.key === 'Escape') {
          done.current = true;
          onCancel();
        }
      }}
      onBlur={(event) => {
        if (!done.current) onCommit((event.currentTarget as HTMLInputElement).value);
      }}
      onClick={(event) => event.stopPropagation()}
    />
  );
}

interface FavoritesProps {
  cells: FavoriteCell[];
  dropIndex: number | null;
  renaming: string | null;
  onRename(key: string | null): void;
  onCommitRename(cell: FavoriteCell, value: string): void;
  onOpen(cell: FavoriteCell): void;
  onRemove(cell: FavoriteCell): void;
  onMove(cell: FavoriteCell, index: number): void;
  onMenu(cell: FavoriteCell, x: number, y: number): void;
  onDragStart(event: DragEvent, cell: FavoriteCell): void;
  onDragEnd(): void;
  onDragOver(event: DragEvent, index: number): void;
  onDrop(event: DragEvent, index: number): void;
  onDragLeave(): void;
}

/** The favorites grid: up to 12 icons shared by every Space. Arrow keys move through it; Alt+arrows reorder. */
function Favorites(props: FavoritesProps) {
  const { cells } = props;
  const [current, setCurrent] = useState(0);
  const ref = useRef<HTMLDivElement>(null);
  const at = Math.min(current, Math.max(0, cells.length - 1));
  const focusCell = (index: number): void => {
    const next = Math.max(0, Math.min(cells.length - 1, index));
    setCurrent(next);
    requestAnimationFrame(() => ref.current?.querySelector<HTMLElement>(`[data-cell="${next}"]`)?.focus());
  };

  if (cells.length === 0) {
    return (
      <div class={`favorites empty${props.dropIndex !== null ? ' drop' : ''}`} role="group" aria-label="Favorites" onDragOver={(event) => props.onDragOver(event, 0)} onDrop={(event) => props.onDrop(event, 0)} onDragLeave={props.onDragLeave}>
        <span class="favorites-hint">Favorites stay here in every Space. Drag a tab in, or press F on it.</span>
      </div>
    );
  }
  const renamingCell = cells.find((cell) => props.renaming === `f:${cell.item.id}`);
  return (
    <div
      ref={ref}
      class="favorites"
      role="group"
      aria-label="Favorites"
      onDragOver={(event) => props.onDragOver(event, cells.length)}
      onDrop={(event) => props.onDrop(event, cells.length)}
      onDragLeave={props.onDragLeave}
    >
      <div class="favorites-grid">
        {cells.map((cell, index) => (
          <button
            key={cell.item.id}
            type="button"
            data-cell={index}
            class={`favorite${cell.active ? ' active' : ''}${cell.tab ? '' : ' closed'}${props.dropIndex === index ? ' drop' : ''}`}
            tabIndex={index === at ? 0 : -1}
            aria-label={`${cell.title}${cell.active ? ', current tab' : ''}${cell.tab ? '' : ', closed'}`}
            aria-current={cell.active ? 'page' : undefined}
            title={`${cell.title}\n${cell.item.url ?? ''}`}
            draggable
            onClick={() => props.onOpen(cell)}
            onFocus={() => setCurrent(index)}
            onContextMenu={(event) => {
              event.preventDefault();
              props.onMenu(cell, event.clientX, event.clientY);
            }}
            onDragStart={(event) => props.onDragStart(event, cell)}
            onDragEnd={props.onDragEnd}
            onDragOver={(event) => props.onDragOver(event, index)}
            onDrop={(event) => props.onDrop(event, index)}
            onKeyDown={(event) => {
              const key = event.key;
              const move = event.altKey;
              if (key === 'ArrowRight' || key === 'ArrowLeft') {
                const next = index + (key === 'ArrowRight' ? 1 : -1);
                if (next < 0 || next >= cells.length) return;
                if (move) props.onMove(cell, next);
                focusCell(next);
              } else if (key === 'Home') focusCell(0);
              else if (key === 'End') focusCell(cells.length - 1);
              else if (key === 'Delete' || key === 'Backspace') props.onRemove(cell);
              else if (key === 'F2' || key.toLowerCase() === 'r') props.onRename(`f:${cell.item.id}`);
              else if (key.toLowerCase() === 'm' || key === 'ContextMenu' || (key === 'F10' && event.shiftKey)) {
                const rect = (event.currentTarget as HTMLElement).getBoundingClientRect();
                props.onMenu(cell, rect.left, rect.bottom + 2);
              } else return;
              event.preventDefault();
            }}
          >
            <SiteIcon url={cell.item.url} title={cell.title} large />
            {cell.away ? <span class="away-dot" aria-hidden="true" /> : null}
          </button>
        ))}
      </div>
      {renamingCell ? (
        <div class="favorite-rename">
          <RenameField initial={renamingCell.item.customTitle ?? renamingCell.item.title} label={`Rename ${renamingCell.title}`} onCommit={(value) => props.onCommitRename(renamingCell, value)} onCancel={() => props.onRename(null)} />
        </div>
      ) : null}
    </div>
  );
}

/** Used by tests and by features that need the item behind a row key. */
export function itemOfKey(doc: Parameters<typeof findItem>[0], key: string): Item | undefined {
  return key.startsWith('i:') || key.startsWith('f:') ? findItem(doc, key.slice(2)) : undefined;
}
