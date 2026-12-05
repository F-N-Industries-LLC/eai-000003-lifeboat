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
 *   lifeboat.boost:<site>  one site's Boost, compiled, for the page to read before it paints
 *   lifeboat.media   the tabs that are playing (E5)
 *   lifeboat.pairing the state of the link with the Lifeboat app (E6)
 * storage.session (cleared when the browser restarts):
 *   lifeboat.session   a stamp that tells a service-worker restart from a browser restart
 *   lifeboat.handoff   short-lived values passed between the worker and a page it opens
 * IndexedDB "lifeboat-archive": the archive (src/storage/archive-db.ts).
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
} as const;

/** The key a page reads at document start to learn its site's Boost. */
export const BOOST_KEY_PREFIX = 'lifeboat.boost:';
export function boostKey(site: string): string {
  return `${BOOST_KEY_PREFIX}${site}`;
}

export const ARCHIVE_DB_NAME = 'lifeboat-archive';
