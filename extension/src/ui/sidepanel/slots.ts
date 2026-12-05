/**
 * Where other features add to the sidebar without editing it (constitution
 * 13). A feature module's UI file calls `contribute` or `registerView` at
 * import time, and is imported once from src/ui/sidepanel/features.ts.
 *
 *   contribute({ id: 'media.controls', module: 'media', slot: 'sidebar.bottom', render: () => <Controls /> });
 *   registerView({ id: 'boosts', module: 'boosts', title: 'Boosts', render: (props) => <BoostsView {...props} /> });
 *
 * A contribution is shown only while its module is switched on and the
 * browser has the capabilities it names.
 */
import type { MenuItem } from '../shared/menu';
import type { ComponentChildren } from 'preact';
import type { PanelView, UndoInfo } from '../../bus/protocol';
import type { LifeboatDocument, ModuleId } from '../../core/model';
import { isModuleOn } from '../../core/model';
import type { LiveState } from '../../background/state';
import type { Capabilities } from '../../platform/capabilities';
import type { ItemRow, PanelModel, TabRow } from './model';

/** What every contribution and view receives. */
export interface PanelContext {
  doc: LifeboatDocument;
  live: LiveState;
  model: PanelModel;
  windowId: number | null;
  caps: Capabilities;
  /** Shows a short message at the bottom of the sidebar. */
  notify(text: string, tone?: 'info' | 'error'): void;
  /** Shows an Undo toast for a destructive action the worker just carried out. */
  offerUndo(undo: UndoInfo | null | undefined): void;
  /** Runs something that asks the worker, and shows its refusal, if any, in plain words. */
  run(work: () => Promise<unknown>): Promise<void>;
  go(view: PanelView, action?: string): void;
}

export interface SlotProps {
  /** Above the favorites grid. */
  'sidebar.top': { context: PanelContext };
  /** Between the tab list and the Space switcher. Media controls live here. */
  'sidebar.bottom': { context: PanelContext };
  /** Extra buttons on an open tab's row, shown on hover and focus. */
  'tabRow.actions': { context: PanelContext; row: TabRow };
  /** Extra buttons on a pinned item's row. */
  'itemRow.actions': { context: PanelContext; row: ItemRow };
  /** Extra sections at the end of the settings view. */
  'settings.sections': { context: PanelContext };
}

export type SlotName = keyof SlotProps;

export interface Contribution<S extends SlotName = SlotName> {
  /** Unique; registering the same id again replaces the earlier one. */
  id: string;
  module: ModuleId;
  requires?: (keyof Capabilities)[];
  slot: S;
  render(props: SlotProps[S]): ComponentChildren;
}

/** An entry in a row's menu (right-click, the "more" button, or the Menu key). */
export interface MenuContribution {
  id: string;
  module: ModuleId;
  requires?: (keyof Capabilities)[];
  /** Returns the entry for this row, or null to leave it out. */
  entry(row: TabRow | ItemRow, context: PanelContext): { label: string; run(): void | Promise<void>; disabled?: boolean; note?: string; submenu?: MenuItem[] } | null;
}

export interface ViewContribution {
  id: PanelView;
  module: ModuleId;
  requires?: (keyof Capabilities)[];
  title: string;
  /** Listed in the sidebar's "more" menu when set. */
  menuLabel?: string;
  render(props: { context: PanelContext; action?: string }): ComponentChildren;
}

const contributions = new Map<string, Contribution>();
const menuEntries = new Map<string, MenuContribution>();
const views = new Map<string, ViewContribution>();

export function contribute<S extends SlotName>(contribution: Contribution<S>): void {
  contributions.set(contribution.id, contribution as unknown as Contribution);
}

export function contributeMenu(entry: MenuContribution): void {
  menuEntries.set(entry.id, entry);
}

export function registerView(view: ViewContribution): void {
  views.set(view.id, view);
}

function usable(entry: { module: ModuleId; requires?: (keyof Capabilities)[] }, doc: LifeboatDocument, caps: Capabilities): boolean {
  return isModuleOn(doc.settings, entry.module) && (entry.requires ?? []).every((capability) => caps[capability]);
}

export function contributionsFor<S extends SlotName>(slot: S, doc: LifeboatDocument, caps: Capabilities): Contribution<S>[] {
  return [...contributions.values()].filter((c) => c.slot === slot && usable(c, doc, caps)) as unknown as Contribution<S>[];
}

export function menuContributions(doc: LifeboatDocument, caps: Capabilities): MenuContribution[] {
  return [...menuEntries.values()].filter((entry) => usable(entry, doc, caps));
}

export function viewFor(id: string, doc: LifeboatDocument, caps: Capabilities): ViewContribution | undefined {
  const view = views.get(id);
  return view && usable(view, doc, caps) ? view : undefined;
}

export function registeredViews(doc: LifeboatDocument, caps: Capabilities): ViewContribution[] {
  return [...views.values()].filter((view) => usable(view, doc, caps));
}

/** For tests. */
export function resetSlots(): void {
  contributions.clear();
  menuEntries.clear();
  views.clear();
}

// ───────────────────────────── the Features list in settings ─────────────────────────────

/** How a feature module appears in settings, where it is switched on and off. */
export interface ModuleInfo {
  id: ModuleId;
  title: string;
  /** One sentence saying what the feature does. */
  description: string;
  /** What this browser cannot do for the feature, stated beside it (constitution 5). Null when nothing. */
  limit?(caps: Capabilities): string | null;
  /** Hidden entirely when the browser lacks these. */
  requires?: (keyof Capabilities)[];
}

const moduleInfos = new Map<ModuleId, ModuleInfo>();

export function registerModuleInfo(info: ModuleInfo): void {
  moduleInfos.set(info.id, info);
}

export function moduleInfoList(caps: Capabilities): ModuleInfo[] {
  return [...moduleInfos.values()].filter((info) => (info.requires ?? []).every((capability) => caps[capability]));
}
