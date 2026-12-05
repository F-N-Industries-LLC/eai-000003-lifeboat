/**
 * Every key Lifeboat stores, in one place.
 *
 * storage.local (survives everything; the only source of truth, constitution 9):
 *   lifeboat.doc    the document: Spaces, items, rules, Boosts, settings, tombstones
 *   lifeboat.live   what is known about open tabs, groups and windows
 *   lifeboat.undo   destructive actions that can still be undone
 *   lifeboat.device things that belong to this device only and never travel in a backup
 *   lifeboat.backups the automatic daily backups, newest last, at most 7
 *   lifeboat.peek    the Peek preview that is open, if any (E2)
 *   lifeboat.boosts  what the Boosts module worked out on this device (E4)
 *   lifeboat.media   the tabs that are playing (E5)
 *   lifeboat.pairing the state of the link with the Lifeboat app (E6)
 *   lifeboat.log     the diagnostics log: no address and no title in it (X9.8)
 *   lifeboat.guide   the getting-started guide's ticks (X9.7)
 *   lifeboat.handoffTabs  hand-off tabs waiting out their minute (X9.5)
 * storage.session (cleared when the browser restarts):
 *   lifeboat.recent    the recent-tab picker's walk in progress (X9.1)
 *   lifeboat.session   a stamp that tells a service-worker restart from a browser restart
 *   lifeboat.handoff   short-lived values passed between the worker and a page it opens
 * IndexedDB "lifeboat-archive": the archive (src/storage/archive-db.ts).
 * IndexedDB "lifeboat-trusted": the pairing token and the Boost JavaScript the
 *   user approved on this device (src/storage/trusted-db.ts). A content script
 *   sees the page's IndexedDB, never this one; storage.local is open to content
 *   scripts unless the browser agrees to restrict it, so nothing secret and
 *   nothing that gates running code is kept there (X9.9).
 *
 * No content script reads storage: the Boost page script asks the worker for
 * its site's compiled Boost over the message bus.
 *
 * A feature module that needs storage of its own adds a key here, named
 * `lifeboat.<module>`, and uses readKey/updateKey from src/storage/store.ts.
 */
export const KEYS = {
  doc: 'lifeboat.doc',
  live: 'lifeboat.live',
  undo: 'lifeboat.undo',
  device: 'lifeboat.device',
  session: 'lifeboat.session',
  handoff: 'lifeboat.handoff',
  backups: 'lifeboat.backups',
  peek: 'lifeboat.peek',
  boosts: 'lifeboat.boosts',
  media: 'lifeboat.media',
  pairing: 'lifeboat.pairing',
  /** The diagnostics log (X9.8): no address and no title, see src/core/diagnostics.ts. */
  log: 'lifeboat.log',
  /** The getting-started guide: what is ticked, and whether it was dismissed (X9.7). */
  guide: 'lifeboat.guide',
  /** Hand-off tabs waiting out their minute, by tab id (X9.5). Emptied when the browser starts. */
  handoffTabs: 'lifeboat.handoffTabs',
  /** storage.session: the recent-tab picker's walk in progress (X9.1). */
  recent: 'lifeboat.recent',
} as const;

/**
 * Where earlier versions kept each site's compiled Boost for the page to read.
 * No longer written; the worker removes what is left of it.
 */
export const BOOST_KEY_PREFIX = 'lifeboat.boost:';
export function boostKey(site: string): string {
  return `${BOOST_KEY_PREFIX}${site}`;
}

export const ARCHIVE_DB_NAME = 'lifeboat-archive';
export const TRUSTED_DB_NAME = 'lifeboat-trusted';

/** The Web Lock every read-modify-write of the handoff record takes, in the worker and in pages alike. */
export const HANDOFF_LOCK = 'handoff';
