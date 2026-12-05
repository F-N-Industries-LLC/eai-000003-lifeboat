/**
 * The Space switcher at the foot of the sidebar, and the dialog that creates
 * and edits a Space (F3 requirement 1). Click or press Return to enter a
 * Space; Alt+Left and Alt+Right reorder, as dragging does.
 */
import { useRef, useState } from 'preact/hooks';
import { request } from '../../bus/bus';
import { ARCHIVE_PERIOD_LABELS } from '../../core/archive-policy';
import { SPACE_PALETTE } from '../../core/document';
import type { ArchivePeriod, Space } from '../../core/model';
import { ARCHIVE_PERIODS } from '../../core/model';
import { Dialog } from '../shared/dialog';
import { PlusIcon, SettingsIcon } from '../shared/icons';
import type { MenuState } from '../shared/menu';
import { Menu } from '../shared/menu';
import type { PanelContext } from './slots';

const PALETTE = [...SPACE_PALETTE, '#F97316', '#0EA5E9', '#84CC16', '#A16207'];
const ICONS = ['🏠', '💼', '📚', '🎨', '🧪', '✈️', '🎧', '🛒', '💬', '🌱', '🎮', '💡'];

/** What stands for a Space when it has no emoji: its initial on its colour. */
export function SpaceGlyph({ space }: { space: Pick<Space, 'name' | 'icon' | 'color'> }) {
  const emoji = space.icon && !space.icon.startsWith('symbol:') ? space.icon : null;
  return emoji ? (
    <span class="space-glyph emoji" aria-hidden="true">
      {emoji}
    </span>
  ) : (
    <span class="space-glyph dot" style={{ background: space.color }} aria-hidden="true">
      {([...space.name.trim()][0] ?? '•').toUpperCase()}
    </span>
  );
}

export function SpaceSwitcher({ context, onEdit, onNew }: { context: PanelContext; onEdit(space: Space): void; onNew(): void }) {
  const { model, windowId, run } = context;
  const { spaces, space: active } = model;
  const ref = useRef<HTMLDivElement>(null);
  const [menu, setMenu] = useState<MenuState | null>(null);
  const [dragId, setDragId] = useState<string | null>(null);
  const [dropIndex, setDropIndex] = useState<number | null>(null);
  const enter = (space: Space): Promise<void> => run(() => request('space.activate', { id: space.id, ...(windowId !== null ? { windowId } : {}) }));
  const focusAt = (index: number): void => {
    requestAnimationFrame(() => ref.current?.querySelector<HTMLElement>(`[data-space-index="${index}"]`)?.focus());
  };
  const menuFor = (space: Space, x: number, y: number): void =>
    setMenu({
      x,
      y,
      label: `Actions for ${space.name}`,
      items: [
        { label: 'Edit Space…', run: () => onEdit(space) },
        { label: 'Move left', hint: 'Alt ←', disabled: spaces[0]?.id === space.id, run: () => run(() => request('space.reorder', { id: space.id, index: spaces.findIndex((s) => s.id === space.id) - 1 })) },
        { label: 'Move right', hint: 'Alt →', disabled: spaces[spaces.length - 1]?.id === space.id, run: () => run(() => request('space.reorder', { id: space.id, index: spaces.findIndex((s) => s.id === space.id) + 1 })) },
        { label: 'Delete Space', danger: true, separated: true, disabled: spaces.length <= 1, run: () => run(async () => context.offerUndo(await request('space.delete', { id: space.id }))) },
      ],
    });

  return (
    <nav class="spaces" aria-label="Spaces">
      <div ref={ref} class="space-list" role="tablist" aria-label="Spaces" aria-orientation="horizontal">
        {spaces.map((space, index) => {
          const selected = space.id === active?.id;
          return (
            <button
              key={space.id}
              type="button"
              role="tab"
              data-space-index={index}
              class={`space-tab${selected ? ' selected' : ''}${dropIndex === index ? ' drop' : ''}`}
              style={{ '--chip': space.color }}
              aria-selected={selected ? 'true' : 'false'}
              tabIndex={selected || (!active && index === 0) ? 0 : -1}
              title={`${space.name}${index < 9 ? ` · Space ${index + 1}` : ''}`}
              draggable
              onClick={() => void enter(space)}
              onDblClick={() => onEdit(space)}
              onContextMenu={(event) => {
                event.preventDefault();
                menuFor(space, event.clientX, event.clientY);
              }}
              onDragStart={(event) => {
                setDragId(space.id);
                if (event.dataTransfer) {
                  event.dataTransfer.effectAllowed = 'move';
                  event.dataTransfer.setData('text/plain', space.name);
                }
              }}
              onDragEnd={() => {
                setDragId(null);
                setDropIndex(null);
              }}
              onDragOver={(event) => {
                if (!dragId || dragId === space.id) return;
                event.preventDefault();
                setDropIndex(index);
              }}
              onDrop={(event) => {
                event.preventDefault();
                const id = dragId;
                setDragId(null);
                setDropIndex(null);
                if (id && id !== space.id) void run(() => request('space.reorder', { id, index }));
              }}
              onKeyDown={(event) => {
                const step = event.key === 'ArrowRight' ? 1 : event.key === 'ArrowLeft' ? -1 : 0;
                if (step !== 0) {
                  const next = index + step;
                  if (next < 0 || next >= spaces.length) return;
                  event.preventDefault();
                  if (event.altKey) void run(() => request('space.reorder', { id: space.id, index: next }));
                  focusAt(next);
                } else if (event.key === 'Home') {
                  event.preventDefault();
                  focusAt(0);
                } else if (event.key === 'End') {
                  event.preventDefault();
                  focusAt(spaces.length - 1);
                } else if (event.key === 'F2' || event.key.toLowerCase() === 'e') {
                  event.preventDefault();
                  onEdit(space);
                } else if (event.key === 'ContextMenu' || event.key.toLowerCase() === 'm' || (event.key === 'F10' && event.shiftKey)) {
                  event.preventDefault();
                  const rect = (event.currentTarget as HTMLElement).getBoundingClientRect();
                  menuFor(space, rect.left, rect.top - 130);
                }
              }}
            >
              <SpaceGlyph space={space} />
              {selected ? <span class="space-name">{space.name}</span> : <span class="sr-only">{space.name}</span>}
            </button>
          );
        })}
      </div>
      <button type="button" class="icon-btn" aria-label="New Space" title="New Space" onClick={onNew}>
        <PlusIcon />
      </button>
      {menu ? <Menu menu={menu} onClose={() => setMenu(null)} /> : null}
    </nav>
  );
}

/**
 * The Space drawer (build document X5.5): every Space by name, opened from
 * the Space mark at the top of the sidebar. Click or Return switches; drag,
 * or Alt+Up and Alt+Down, reorders; E edits; the last button adds one.
 */
export function SpaceDrawer({ context, onClose, onEdit, onNew }: { context: PanelContext; onClose(): void; onEdit(space: Space): void; onNew(): void }) {
  const { model, live, windowId, run } = context;
  const { spaces, space: active } = model;
  const ref = useRef<HTMLDivElement>(null);
  const [dragId, setDragId] = useState<string | null>(null);
  const [dropIndex, setDropIndex] = useState<number | null>(null);
  const openIn = (space: Space): number => Object.values(live.tabs).filter((tab) => tab.spaceId === space.id && !tab.closing).length;
  /** Moves focus at once; after a reorder, once the list is drawn in its new order. */
  const focusAt = (index: number, afterReorder = false): void => {
    const go = (): void => ref.current?.querySelector<HTMLElement>(`[data-drawer-index="${index}"]`)?.focus();
    if (afterReorder) requestAnimationFrame(go);
    else go();
  };
  const enter = (space: Space): void => {
    onClose();
    void run(() => request('space.activate', { id: space.id, ...(windowId !== null ? { windowId } : {}) }));
  };
  const reorder = (id: string, index: number): Promise<void> => run(() => request('space.reorder', { id, index }));
  return (
    <Dialog title="Spaces" onClose={onClose} variant="drawer" describedBy="drawer-keys">
      <div ref={ref} class="drawer-list" role="listbox" aria-label="Spaces" aria-orientation="vertical">
        {spaces.map((space, index) => {
          const selected = space.id === active?.id;
          const count = openIn(space);
          return (
            <div
              key={space.id}
              role="option"
              tabIndex={0}
              data-drawer-index={index}
              {...(selected ? { 'data-autofocus': true } : {})}
              class={`drawer-space${selected ? ' selected' : ''}${dropIndex === index ? ' drop' : ''}`}
              style={{ '--chip': space.color }}
              aria-selected={selected ? 'true' : 'false'}
              aria-label={`${space.name}, ${count} open ${count === 1 ? 'tab' : 'tabs'}${selected ? ', current Space' : ''}`}
              draggable
              onClick={(event) => {
                if (!(event.target as HTMLElement).closest('button')) enter(space);
              }}
              onDragStart={(event) => {
                setDragId(space.id);
                if (event.dataTransfer) {
                  event.dataTransfer.effectAllowed = 'move';
                  event.dataTransfer.setData('text/plain', space.name);
                }
              }}
              onDragEnd={() => {
                setDragId(null);
                setDropIndex(null);
              }}
              onDragOver={(event) => {
                if (!dragId || dragId === space.id) return;
                event.preventDefault();
                setDropIndex(index);
              }}
              onDrop={(event) => {
                event.preventDefault();
                const id = dragId;
                setDragId(null);
                setDropIndex(null);
                if (id && id !== space.id) void reorder(id, index);
              }}
              onKeyDown={(event) => {
                if ((event.target as HTMLElement).closest('button')) return;
                const step = event.key === 'ArrowDown' ? 1 : event.key === 'ArrowUp' ? -1 : 0;
                if (step !== 0) {
                  const next = index + step;
                  if (next < 0 || next >= spaces.length) return;
                  event.preventDefault();
                  if (event.altKey) void reorder(space.id, next).then(() => focusAt(next, true));
                  else focusAt(next);
                } else if (event.key === 'Home' || event.key === 'End') {
                  event.preventDefault();
                  focusAt(event.key === 'Home' ? 0 : spaces.length - 1);
                } else if (event.key === 'Enter' || event.key === ' ') {
                  event.preventDefault();
                  enter(space);
                } else if (event.key === 'F2' || event.key.toLowerCase() === 'e') {
                  event.preventDefault();
                  onClose();
                  onEdit(space);
                }
              }}
            >
              <SpaceGlyph space={space} />
              <span class="drawer-name">{space.name}</span>
              <span class="drawer-count" aria-hidden="true">
                {count || ''}
              </span>
              <button
                type="button"
                class="icon-btn"
                tabIndex={-1}
                aria-label={`Edit ${space.name}`}
                title="Edit this Space (E)"
                onClick={() => {
                  onClose();
                  onEdit(space);
                }}
              >
                <SettingsIcon />
              </button>
            </div>
          );
        })}
      </div>
      <button
        type="button"
        class="drawer-add"
        onClick={() => {
          onClose();
          onNew();
        }}
      >
        <PlusIcon />
        <span>New Space…</span>
      </button>
      <p id="drawer-keys" class="hint drawer-keys">
        Return switches. Drag, or Alt with the up and down arrows, changes the order. E edits.
      </p>
    </Dialog>
  );
}

/** Creates a Space (no `space`) or edits one. */
export function SpaceEditor({ context, space, onClose }: { context: PanelContext; space: Space | null; onClose(): void }) {
  const { model, windowId, run } = context;
  const [name, setName] = useState(space?.name ?? '');
  const [color, setColor] = useState(space?.color ?? (PALETTE[model.spaces.length % PALETTE.length] as string));
  const [icon, setIcon] = useState(space?.icon && !space.icon.startsWith('symbol:') ? space.icon : '');
  const [period, setPeriod] = useState<ArchivePeriod>(space?.archivePeriod ?? '12h');
  const canSave = name.trim().length > 0;

  const save = (): void => {
    if (!canSave) return;
    const patch = { name: name.trim(), color: color.toUpperCase(), icon: icon.trim() || null, archivePeriod: period };
    void run(async () => {
      if (space) await request('space.update', { id: space.id, patch });
      else await request('space.create', { ...patch, activate: true, ...(windowId !== null ? { windowId } : {}) });
      onClose();
    });
  };

  return (
    <Dialog title={space ? 'Edit Space' : 'New Space'} onClose={onClose}>
      <form
        class="form"
        onSubmit={(event) => {
          event.preventDefault();
          save();
        }}
      >
        <label class="form-row">
          <span class="form-label">Name</span>
          <input class="field" type="text" data-autofocus value={name} maxLength={60} placeholder="Work, Home, Reading…" onInput={(event) => setName((event.currentTarget as HTMLInputElement).value)} />
        </label>

        <div class="form-row" role="radiogroup" aria-label="Colour">
          <span class="form-label">Colour</span>
          <div class="swatches">
            {PALETTE.map((value) => (
              <button
                key={value}
                type="button"
                role="radio"
                class="swatch"
                style={{ background: value }}
                aria-checked={value.toUpperCase() === color.toUpperCase() ? 'true' : 'false'}
                aria-label={`Colour ${value}`}
                onClick={() => setColor(value)}
              />
            ))}
            <label class="swatch custom" title="Another colour">
              <span class="sr-only">Another colour</span>
              <input type="color" value={color} onInput={(event) => setColor((event.currentTarget as HTMLInputElement).value)} />
            </label>
          </div>
        </div>

        <div class="form-row">
          <label class="form-label" for="space-icon">
            Icon
          </label>
          <div class="icon-row">
            <input id="space-icon" class="field icon-field" type="text" value={icon} maxLength={8} aria-label="Icon: any emoji" aria-describedby="space-icon-hint" onInput={(event) => setIcon((event.currentTarget as HTMLInputElement).value)} />
            <div class="icon-picks" role="group" aria-label="Suggested icons">
              {ICONS.map((value) => (
                <button key={value} type="button" class={`icon-pick${icon === value ? ' on' : ''}`} aria-label={`Use ${value}`} aria-pressed={icon === value ? 'true' : 'false'} onClick={() => setIcon(icon === value ? '' : value)}>
                  {value}
                </button>
              ))}
            </div>
          </div>
          <span id="space-icon-hint" class="hint">
            Any emoji. Leave it empty to show the Space’s initial on its colour.
          </span>
        </div>

        <label class="form-row">
          <span class="form-label">Archive tabs not looked at for</span>
          <select class="field" value={period} onChange={(event) => setPeriod((event.currentTarget as HTMLSelectElement).value as ArchivePeriod)}>
            {ARCHIVE_PERIODS.map((value) => (
              <option key={value} value={value}>
                {ARCHIVE_PERIOD_LABELS[value]}
              </option>
            ))}
          </select>
          <span class="hint">Archived tabs are closed and kept in the archive. Pinned tabs, favorites and the tab you are on are never archived.</span>
        </label>

        <div class="dialog-actions">
          {space ? (
            <button
              type="button"
              class="btn quiet danger"
              disabled={model.spaces.length <= 1}
              title={model.spaces.length <= 1 ? 'This is your only Space' : 'Its open tabs go to the archive. You can undo for 10 seconds.'}
              onClick={() =>
                void run(async () => {
                  context.offerUndo(await request('space.delete', { id: space.id }));
                  onClose();
                })
              }
            >
              Delete Space
            </button>
          ) : null}
          <span class="spacer" />
          <button type="button" class="btn" onClick={onClose}>
            Cancel
          </button>
          <button type="submit" class="btn primary" disabled={!canSave}>
            {space ? 'Save' : 'Create Space'}
          </button>
        </div>
      </form>
    </Dialog>
  );
}
