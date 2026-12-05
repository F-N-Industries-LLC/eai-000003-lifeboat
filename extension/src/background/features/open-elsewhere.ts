/**
 * "Open in another browser" (build document X3), offered only while paired
 * with the Lifeboat app. The extension builds the `lifeboat://open` link the
 * apps register (X4; see src/core/open-elsewhere.ts) and hands it to the
 * operating system through the browser, which passes it to the app after
 * asking the user once. Opening destroys nothing, which is why the apps accept
 * such a link from anywhere.
 */
import { LifeboatError } from '../../core/errors';
import { isBrowserId, openElsewhereLink } from '../../core/open-elsewhere';
import { createTabAt, currentNormalWindow } from '../browser';
import type { FeatureModule } from '../feature';
import { loadPairing } from '../pairing';

declare module '../../bus/protocol' {
  interface Requests {
    /** Opens an address in another browser (and profile) through the paired Lifeboat app. */
    'openElsewhere.open': { req: { url: string; browser: string; profile?: string | null; windowId?: number }; res: void };
  }
}

/** The link goes to the operating system from a tab of the user's window; the browser hands it to the app and the tab stays where it was. */
async function handToTheApp(link: string, windowId?: number): Promise<void> {
  const win = await currentNormalWindow(windowId);
  const tab = win?.tabs?.find((candidate) => candidate.active);
  if (tab?.id !== undefined) {
    await chrome.tabs.update(tab.id, { url: link });
    return;
  }
  if (win?.id !== undefined) await createTabAt({ url: link, active: false, windowId: win.id });
  else await chrome.tabs.create({ url: link, active: false });
}

export const openElsewhereFeature: FeatureModule = {
  id: 'openInBrowser',

  handlers: {
    'openElsewhere.open': async ({ url, browser, profile, windowId }) => {
      const pairing = await loadPairing();
      if (!pairing.enabled || pairing.status !== 'paired') throw new LifeboatError('notPaired', 'Opening in another browser needs the Lifeboat app, and it is not connected.');
      if (!isBrowserId(browser)) throw new LifeboatError('unknownBrowser', 'Lifeboat does not know that browser.');
      const link = openElsewhereLink(url, { browser, profile: profile ?? null });
      if (!link) throw new LifeboatError('badAddress', 'Only web pages (http and https) can be opened in another browser.');
      await handToTheApp(link, windowId);
    },
  },
};
