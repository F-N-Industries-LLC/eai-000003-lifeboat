/**
 * The message bus's vocabulary: every request a page or content script can
 * make of the service worker, and every event that is broadcast.
 *
 * A feature module adds its own messages by declaration merging, from its own
 * file, without editing this one:
 *
 *   declare module '../bus/protocol' {
 *     interface Requests { 'peek.open': { req: { tabId: number; url: string }; res: void } }
 *     interface Events { 'peek.closed': { tabId: number } }
 *   }
 */
import type { ArcImportResult } from '../core/arc-import';
import type { ImportPreview } from '../core/backup';
import type { ItemPatch, MoveTarget, NewRule, RulePatch, SpacePatch } from '../core/document';
import type { ArchivePeriod, Id, Item, ModuleId, Rule, Settings, Space } from '../core/model';
import type { RouteResult } from '../core/routing';

/**
 * The views of the sidebar. A feature adds a view of its own by declaration
 * merging (`interface PanelViews { boosts: true }`) and registers what it
 * shows with `registerView` in src/ui/sidepanel/slots.ts.
 */
export interface PanelViews {
  sidebar: true;
  archive: true;
  settings: true;
  arcImport: true;
  backup: true;
}
export type PanelView = keyof PanelViews;

export interface UndoInfo {
  id: string;
  label: string;
  expiresAt: number;
}

export interface Requests {
  // Spaces (F3)
  'space.create': { req: { name: string; color?: string; icon?: string | null; archivePeriod?: ArchivePeriod; activate?: boolean; windowId?: number }; res: Space };
  'space.update': { req: { id: Id; patch: SpacePatch }; res: Space };
  'space.reorder': { req: { id: Id; index: number }; res: void };
  'space.delete': { req: { id: Id }; res: UndoInfo };
  'space.activate': { req: { id: Id; windowId?: number }; res: void };
  'space.step': { req: { direction: 1 | -1; windowId?: number }; res: void };

  // Sidebar items and tabs (F4)
  'item.open': { req: { id: Id; windowId?: number }; res: void };
  'item.create': { req: { kind: 'pin' | 'favorite' | 'folder'; spaceId: Id | null; parentId?: Id | null; title: string; url?: string | null; index?: number }; res: Item };
  'item.update': { req: { id: Id; patch: ItemPatch }; res: Item };
  'item.rename': { req: { id: Id; name: string }; res: Item };
  'item.move': { req: { id: Id; target: MoveTarget }; res: Item };
  /** For a folder, `contents: 'keep'` deletes the folder alone and moves its items up into its place (X5.5). */
  'item.delete': { req: { id: Id; contents?: 'keep' | 'delete' }; res: UndoInfo };
  'item.unpin': { req: { id: Id }; res: UndoInfo | null };
  'item.returnToPinned': { req: { id: Id }; res: void };
  'tab.focus': { req: { tabId: number }; res: void };
  'tab.close': { req: { tabId: number }; res: void };
  'tab.pin': { req: { tabId: number; kind?: 'pin' | 'favorite'; spaceId?: Id; parentId?: Id | null; index?: number }; res: Item };
  'tab.moveToSpace': { req: { tabId: number; spaceId: Id }; res: void };
  'tab.reorder': { req: { tabId: number; beforeTabId: number | null }; res: void };
  'tab.new': { req: { url?: string; spaceId?: Id; windowId?: number; miniWindow?: boolean }; res: void };
  'sidebar.clear': { req: { spaceId: Id; windowId?: number }; res: UndoInfo | null };

  // Undo (constitution 8)
  'undo.run': { req: { id: string }; res: boolean };

  // Archive (F8)
  'archive.restore': { req: { id: Id; windowId?: number }; res: void };
  'archive.delete': { req: { id: Id }; res: UndoInfo | null };
  'archive.clear': { req: Record<string, never>; res: UndoInfo | null };
  'archive.runNow': { req: Record<string, never>; res: { archived: number } };

  // Routing (F6)
  'rule.create': { req: NewRule; res: Rule };
  'rule.update': { req: { id: Id; patch: RulePatch }; res: Rule };
  'rule.reorder': { req: { id: Id; index: number }; res: void };
  'rule.delete': { req: { id: Id }; res: UndoInfo };
  'routing.test': { req: { url: string }; res: RouteResult };
  'routing.setFallback': { req: { kind: 'miniWindow' | 'activeSpace' }; res: void };

  // Settings
  'settings.set': { req: { patch: Partial<Settings> }; res: void };
  'settings.setModule': { req: { id: ModuleId; on: boolean }; res: void };

  // Import and export (F2, F9)
  'arc.apply': { req: { result: ArcImportResult }; res: { added: ArcImportResult['counts'] } };
  'backup.preview': { req: { text: string; mode: 'merge' | 'replace' }; res: ImportPreview };
  'backup.apply': { req: { text: string; mode: 'merge' | 'replace' }; res: ImportPreview & { undo: UndoInfo } };
  'backup.export': { req: { includeArchive: boolean }; res: { fileName: string; text: string } };
  /** The text of one automatic daily backup, by its date (YYYY-MM-DD). */
  'backup.automatic': { req: { date: string }; res: { fileName: string; text: string } };

  // Commands (F7) and windows the worker opens
  'command.run': { req: { id: string; spaceId?: Id; tabId?: number; windowId?: number; targetTabId?: number }; res: void };
  'commandBar.close': { req: { tabId?: number }; res: void };
  'miniWindow.open': { req: { url?: string }; res: void };
  'miniWindow.openInSpace': { req: { windowId?: number; tabId?: number; spaceId?: Id }; res: void };
  'panel.show': { req: { view: PanelView; action?: string; windowId?: number }; res: void };

  // Housekeeping
  'state.sync': { req: Record<string, never>; res: void };
}

export interface Events {
  /** The sidebar should show this view. */
  'panel.navigate': { view: PanelView; action?: string; windowId?: number };
  /** A short message for the sidebar to show. */
  'panel.notice': { text: string; tone?: 'info' | 'error' };
  /** The command bar overlay in this tab should go away. */
  'commandBar.dismiss': { tabId?: number };
}

export type RequestType = keyof Requests;
export type RequestPayload<K extends RequestType> = Requests[K]['req'];
export type RequestResult<K extends RequestType> = Requests[K]['res'];
export type EventType = keyof Events;

export interface RequestEnvelope {
  lifeboat: 1;
  kind: 'request';
  type: string;
  payload: unknown;
}

export interface EventEnvelope {
  lifeboat: 1;
  kind: 'event';
  type: string;
  payload: unknown;
}

export type ResponseEnvelope = { ok: true; data: unknown } | { ok: false; error: { code: string; message: string } };
