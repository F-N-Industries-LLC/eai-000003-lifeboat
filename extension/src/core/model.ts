/**
 * The Lifeboat data model, exactly as fixed by shared/schema/backup.schema.json
 * (version 1). Every record type allows unknown properties, which are kept on
 * round trip: records are plain JSON objects and are never rebuilt field by
 * field.
 */

export const BACKUP_FORMAT = 'lifeboat-backup';
export const SCHEMA_VERSION = 1;

export type Id = string;
/** ISO 8601 UTC with a trailing Z. */
export type Time = string;

export type ArchivePeriod = '12h' | '24h' | '7d' | '30d' | 'never';
export const ARCHIVE_PERIODS: readonly ArchivePeriod[] = ['12h', '24h', '7d', '30d', 'never'];

export type ItemKind = 'favorite' | 'pin' | 'folder' | 'splitPair';
export type MatchType = 'contains' | 'startsWith' | 'hostIs' | 'hostEndsWith' | 'regex';
export const MATCH_TYPES: readonly MatchType[] = ['contains', 'startsWith', 'hostIs', 'hostEndsWith', 'regex'];
export type DestinationKind = 'space' | 'browser' | 'profile' | 'miniWindow';
export type FallbackKind = 'miniWindow' | 'activeSpace';
export type ArchiveReason = 'auto' | 'manual' | 'clear' | 'spaceDeleted' | 'miniWindow';

export interface Space {
  id: Id;
  name: string;
  color: string;
  icon?: string | null;
  homeBrowser: string;
  profile?: string | null;
  profileName?: string | null;
  archivePeriod: ArchivePeriod;
  order: number;
  updatedAt?: Time;
  [unknown: string]: unknown;
}

export interface Item {
  id: Id;
  spaceId?: Id | null;
  parentId?: Id | null;
  kind: ItemKind;
  title: string;
  customTitle?: string | null;
  url?: string | null;
  secondUrl?: string | null;
  secondTitle?: string | null;
  icon?: string | null;
  collapsed?: boolean;
  peekDisabled?: boolean;
  order: number;
  updatedAt?: Time;
  [unknown: string]: unknown;
}

export interface Rule {
  id: Id;
  matchType: MatchType;
  matchValue: string;
  sourceApp?: string | null;
  destinationKind: DestinationKind;
  destinationValue?: string | null;
  enabled: boolean;
  order: number;
  updatedAt?: Time;
  [unknown: string]: unknown;
}

export interface Boost {
  id: Id;
  site: string;
  enabled: boolean;
  tint?: string | null;
  colorScheme?: 'light' | 'dark' | null;
  font?: string | null;
  textSize?: number | null;
  hiddenElements?: string[];
  css?: string;
  javascript?: string;
  javascriptEnabled?: boolean;
  updatedAt?: Time;
  [unknown: string]: unknown;
}

export interface ArchiveEntry {
  id: Id;
  title: string;
  url: string;
  spaceId?: Id | null;
  spaceName?: string | null;
  browser?: string | null;
  closedAt: Time;
  reason: ArchiveReason;
  [unknown: string]: unknown;
}

export interface Tombstone {
  id: Id;
  deletedAt: Time;
  [unknown: string]: unknown;
}

export interface RoutingFallback {
  kind: FallbackKind;
  [unknown: string]: unknown;
}

/**
 * Feature ids. The first fourteen are the schema's `settings.modules` list. The
 * rest belong to the additions of build document section X; the schema lets
 * `modules` hold any id, a product keeps the ids it does not know, and a
 * missing id means on, as for every other.
 */
export type ModuleId =
  | 'spaces'
  | 'sidebar'
  | 'miniWindow'
  | 'routing'
  | 'commandBar'
  | 'quickKeys'
  | 'autoArchive'
  | 'arcImport'
  | 'backup'
  | 'peek'
  | 'splitView'
  | 'boosts'
  | 'media'
  | 'pairing'
  | 'recentTabs'
  | 'multiSelect'
  | 'otherImports'
  | 'openInBrowser'
  | 'guide'
  | 'diagnostics';

export const MODULE_IDS: readonly ModuleId[] = [
  'spaces',
  'sidebar',
  'miniWindow',
  'routing',
  'commandBar',
  'quickKeys',
  'autoArchive',
  'arcImport',
  'backup',
  'peek',
  'splitView',
  'boosts',
  'media',
  'pairing',
  'recentTabs',
  'multiSelect',
  'otherImports',
  'openInBrowser',
  'guide',
  'diagnostics',
];

export interface Settings {
  appearance?: 'system' | 'light' | 'dark';
  sidebarMode?: 'floating' | 'dockedLeft' | 'dockedRight';
  compactSidebar?: boolean;
  connectedBrowsers?: string[];
  miniWindowEnabled?: boolean;
  miniWindowBrowser?: string | null;
  miniWindowIdleHours?: number;
  archiveRetentionDays?: number | null;
  commandBarReplacesNewTab?: boolean;
  spacePerWindow?: boolean;
  checkForUpdates?: boolean;
  searchEngine?: string;
  shortcuts?: Record<string, string>;
  modules?: Record<string, boolean>;
  /** Text size of the sidebar (build document X5.2). Default medium. */
  sidebarTextSize?: SidebarTextSize;
  /** Resting the pointer on a collapsed folder lists what is inside (X5.3). Default true. */
  folderHoverPreview?: boolean;
  /** Going past the last Space comes round to the first, and the other way (X5.6). Default true. */
  spaceWrapAround?: boolean;
  /** The command bar forgives one typing mistake in a word (X6). Default true. */
  commandBarTypos?: boolean;
  /** The browser's bookmarks are a source of the command bar (X9.2). Default false; needs the browser's permission. */
  bookmarksInCommandBar?: boolean;
  /** The browser's history is a source of the command bar (X9.2). Default false; needs the browser's permission. */
  historyInCommandBar?: boolean;
  /** Tabs that only launch another app are archived and closed a minute after they open (X9.5). Default false. */
  closeHandoffTabs?: boolean;
  /** The user's own hand-off patterns, beside the built-in ones: `host/path` with `*` for anything. */
  handoffPatterns?: string[];
  /**
   * When each setting last changed, for merging with the paired app key by key (pairing protocol,
   * "Loose ends, decided"). Keys are setting names; an entry of `shortcuts` or `modules` is
   * `shortcuts.<id>` or `modules.<id>`. A key missing here counts as oldest.
   */
  settingsUpdatedAt?: Record<string, string>;
  [unknown: string]: unknown;
}

export type SidebarTextSize = 'small' | 'medium' | 'large' | 'larger';
export const SIDEBAR_TEXT_SIZES: readonly SidebarTextSize[] = ['small', 'medium', 'large', 'larger'];

/** The defaults named in the schema's descriptions, and those of the section X settings. A missing key means these. */
export const SETTINGS_DEFAULTS = {
  appearance: 'system',
  sidebarMode: 'floating',
  compactSidebar: false,
  miniWindowEnabled: true,
  miniWindowBrowser: null,
  miniWindowIdleHours: 6,
  archiveRetentionDays: 30,
  commandBarReplacesNewTab: false,
  spacePerWindow: false,
  checkForUpdates: true,
  searchEngine: 'https://www.google.com/search?q=%s',
  sidebarTextSize: 'medium',
  folderHoverPreview: true,
  spaceWrapAround: true,
  commandBarTypos: true,
  bookmarksInCommandBar: false,
  historyInCommandBar: false,
  closeHandoffTabs: false,
} as const satisfies Settings;

/**
 * Everything Lifeboat stores about the user's sidebar: the backup file without
 * `exportedAt`, `app` and `archive`. This is the one object kept in
 * storage.local, and the object sent to a paired app as `data.changed`.
 */
export interface LifeboatDocument {
  format: typeof BACKUP_FORMAT;
  version: number;
  spaces: Space[];
  items: Item[];
  rules: Rule[];
  routingFallback: RoutingFallback;
  boosts: Boost[];
  settings: Settings;
  tombstones: Tombstone[];
  [unknown: string]: unknown;
}

/** A backup file as written to disk. */
export interface BackupFile {
  format: typeof BACKUP_FORMAT;
  version: number;
  exportedAt: Time;
  app?: { product?: 'mac' | 'extension' | 'windows'; version?: string; [unknown: string]: unknown };
  spaces: Space[];
  items: Item[];
  rules: Rule[];
  routingFallback: RoutingFallback;
  boosts?: Boost[];
  settings: Settings;
  archive?: ArchiveEntry[];
  tombstones?: Tombstone[];
  [unknown: string]: unknown;
}

export function emptyDocument(): LifeboatDocument {
  return {
    format: BACKUP_FORMAT,
    version: SCHEMA_VERSION,
    spaces: [],
    items: [],
    rules: [],
    routingFallback: { kind: 'miniWindow' },
    boosts: [],
    settings: {},
    tombstones: [],
  };
}

export function isModuleOn(settings: Settings, id: ModuleId): boolean {
  return settings.modules?.[id] !== false;
}

export function settingValue<K extends keyof typeof SETTINGS_DEFAULTS>(
  settings: Settings,
  key: K,
): NonNullable<Settings[K]> | (typeof SETTINGS_DEFAULTS)[K] {
  const value = settings[key];
  return (value === undefined ? SETTINGS_DEFAULTS[key] : value) as NonNullable<Settings[K]> | (typeof SETTINGS_DEFAULTS)[K];
}

/** The name shown for an item: the user's own name wins over the page title. */
export function displayTitle(item: Pick<Item, 'title' | 'customTitle' | 'url'>): string {
  const custom = item.customTitle?.trim();
  if (custom) return custom;
  return item.title || item.url || '';
}

/** Folders nest at most 3 levels deep. */
export const MAX_FOLDER_DEPTH = 3;
/** The favorites grid holds up to 12. */
export const MAX_FAVORITES = 12;
/** Clear asks first when it would archive more than this many tabs (build document X9.4). */
export const CLEAR_CONFIRM_ABOVE = 5;
/** A hand-off tab is archived and closed this long after it opens (X9.5). */
export const HANDOFF_CLOSE_MS = 60_000;
/** Destructive actions can be undone for 10 seconds. */
export const UNDO_WINDOW_MS = 10_000;
/** Tombstones older than 90 days may be dropped. */
export const TOMBSTONE_MAX_AGE_MS = 90 * 24 * 60 * 60 * 1000;
