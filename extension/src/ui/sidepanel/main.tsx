/**
 * The sidebar page. In a browser with a side panel this is the panel; where
 * there is none it is the toolbar popup (`?surface=popup`) or a tab
 * (`?surface=tab`). One read of storage, one render.
 */
import { render } from 'preact';
import { readStored } from '../shared/hooks';
import '../shared/theme.css';
import { App } from './App';
import type { AppProps } from './App';
import { registerFeatures } from './features';
import './sidepanel.css';

async function currentWindowId(): Promise<number | null> {
  try {
    const win = await chrome.windows.getCurrent();
    return win.id ?? null;
  } catch {
    return null;
  }
}

async function start(): Promise<void> {
  performance.mark('lifeboat:start');
  registerFeatures();
  const requested = new URLSearchParams(location.search).get('surface');
  const surface: AppProps['surface'] = requested === 'popup' || requested === 'tab' ? requested : 'panel';
  const [initial, windowId] = await Promise.all([readStored(), currentWindowId()]);
  performance.mark('lifeboat:data');
  const root = document.getElementById('app');
  if (!root) return;
  render(<App initial={initial} windowId={windowId} surface={surface} />, root);
  // How long drawing took, for anyone measuring (and for the tests): `render` is the drawing
  // alone, `open` counts from this script starting, `painted` runs to the first frame on screen.
  performance.mark('lifeboat:rendered');
  performance.measure('lifeboat:render', {
    start: 'lifeboat:data',
    end: 'lifeboat:rendered',
    detail: { tabs: Object.keys(initial.live.tabs).length, rows: root.querySelectorAll('.row').length },
  });
  performance.measure('lifeboat:open', 'lifeboat:start', 'lifeboat:rendered');
  requestAnimationFrame(() => {
    setTimeout(() => performance.measure('lifeboat:painted', 'lifeboat:start'), 0);
  });
}

void start();
