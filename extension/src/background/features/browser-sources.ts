/**
 * Bookmarks and history for a paired app (build document X9.2, pairing
 * protocol "Commands"): `bookmarks.search` and `history.search` answer with
 * what the browser finds while the user has that source turned on here, and
 * `unsupported` otherwise. Nothing is stored.
 */
import { LifeboatError } from '../../core/errors';
import type { BrowserSource } from '../../platform/browser-sources';
import { searchBookmarks, searchHistory, sourceOn } from '../../platform/browser-sources';
import { loadDocument } from '../../storage/store';
import type { FeatureModule } from '../feature';

async function requireSource(source: BrowserSource): Promise<void> {
  if (!(await sourceOn((await loadDocument()).settings, source))) {
    throw new LifeboatError('unsupported', source === 'bookmarks' ? 'Bookmarks are not turned on as a source in this browser.' : 'History is not turned on as a source in this browser.');
  }
}

function queryOf(args: Record<string, unknown>): { query: string; limit: number | undefined } {
  if (typeof args.query !== 'string') throw new LifeboatError('badArguments', 'A search needs a query.');
  return { query: args.query, limit: typeof args.limit === 'number' ? args.limit : undefined };
}

export const browserSourcesFeature: FeatureModule = {
  id: 'commandBar',
  remote: {
    'bookmarks.search': async (args) => {
      await requireSource('bookmarks');
      const { query, limit } = queryOf(args);
      return { items: await searchBookmarks(query, limit) };
    },
    'history.search': async (args) => {
      await requireSource('history');
      const { query, limit } = queryOf(args);
      return { items: await searchHistory(query, limit) };
    },
  },
};
