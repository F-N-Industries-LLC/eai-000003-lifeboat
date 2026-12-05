/**
 * The seam every feature plugs into (constitution 13: every feature is a
 * module that can be switched off and removed without breaking the others).
 *
 * A feature module is one object. The service worker (service-worker.ts)
 * walks the list in src/background/features/index.ts at start-up and wires
 * each part to the browser. To add a feature:
 *
 *   1. Write `src/background/features/<name>.ts` exporting a FeatureModule.
 *   2. Add it to the list in `src/background/features/index.ts`.
 *   3. Declare its messages in its own file by extending `Requests` and
 *      `Events` (see src/bus/protocol.ts), its commands in
 *      src/core/commands.ts, and any storage key in src/storage/keys.ts.
 *   4. For sidebar UI, register slots in src/ui/sidepanel/slots.ts.
 *
 * Rules a module must keep: no state in module-level variables; every
 * callback reads storage, acts and writes storage; every callback is safe to
 * run twice; and `register` only adds listeners, synchronously.
 */
import type { Handlers } from '../bus/bus';
import type { Id, LifeboatDocument, ModuleId } from '../core/model';
import type { Capabilities } from '../platform/capabilities';

export interface CommandContext {
  /** The tab the command is about: the one that was active when the key was pressed. */
  tab?: chrome.tabs.Tab;
  windowId?: number;
  /** For commands listed once per Space. */
  spaceId?: Id;
  /** For commands listed once per open tab: the tab that was chosen. */
  targetTabId?: number;
  /**
   * How the command was asked for: `key` when the browser reported its
   * shortcut being pressed, otherwise one of Lifeboat's own pages asked.
   */
  trigger?: 'key' | 'page';
}

/**
 * A command a paired Lifeboat app sends over the pairing link
 * (shared/schema/pairing-protocol.md, "Commands"). It returns the `data` of
 * the result, and refuses with a LifeboatError whose code is `unsupported`
 * when this browser cannot carry it out.
 */
export type RemoteHandler = (args: Record<string, unknown>) => unknown | Promise<unknown>;

export type CommandHandler = (context: CommandContext) => void | Promise<void>;

/** Where a right-click entry appears, by the name the browser uses for it. */
export type MenuContext = `${chrome.contextMenus.ContextType}`;

export interface ContextMenuEntry {
  id: string;
  title: string;
  contexts: [MenuContext, ...MenuContext[]];
  parentId?: string;
}

export interface FeatureModule {
  /** The id used in `settings.modules`; a module that is off gets no events. */
  id: ModuleId;
  /** Capabilities without which the module is hidden entirely (constitution 5). */
  requires?: (keyof Capabilities)[];
  /**
   * Adds the module's own browser listeners. Called synchronously at the top
   * level of the service worker on every start, so the listener exists before
   * the event that woke the worker is delivered. Wrap each listener in
   * `guard(id, fn)` so it is skipped while the module is switched off.
   */
  register?(): void;
  /** Answers to bus requests. Privileged: only the extension's own pages may send these (build document X9.9). */
  handlers?: Handlers;
  /**
   * The few requests the module's content scripts may send as well. Each must
   * be harmless in the hands of a hostile page: it acts only on the sender's
   * own tab or site, taken from `sender` and never from the payload. The full
   * list is pinned by tests/bus/privilege.test.ts.
   */
  contentHandlers?: Handlers;
  /** What each of the module's commands does, by command id. */
  commands?: Record<string, CommandHandler>;
  /** The pairing-protocol commands this module carries out, by protocol name. */
  remote?: Record<string, RemoteHandler>;
  /** Entries for the page's right-click menu, rebuilt whenever the document changes. */
  contextMenus?(doc: LifeboatDocument): ContextMenuEntry[];
  /** A click on one of the module's menu entries. */
  onContextMenu?(info: chrome.contextMenus.OnClickData, tab: chrome.tabs.Tab | undefined): void | Promise<void>;
  /** The extension was installed or updated, or the browser started. */
  onStart?(reason: 'install' | 'update' | 'startup'): void | Promise<void>;
  /** Once a minute. Keep it cheap and idempotent. */
  onTick?(now: number): void | Promise<void>;
  /**
   * The module was switched on or off in settings. Unlike every other hook,
   * this one is also called when the module has just been switched off, so it
   * can take away what it added to the browser (registered page scripts, an
   * open connection). It must leave the user's data alone.
   */
  onSwitch?(on: boolean, doc: LifeboatDocument): void | Promise<void>;
  /** The document changed, in any context. */
  onDocumentChanged?(doc: LifeboatDocument, previous: LifeboatDocument | null): void | Promise<void>;
}
