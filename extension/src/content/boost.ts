/**
 * Applies a site's Boost to the page (E4). Registered by the service worker
 * to run at document start on the sites that have an active Boost, so the
 * styles are in place before the page first paints: the page is kept from
 * painting for the few milliseconds it takes to read the compiled Boost from
 * storage, and never longer than the safety limit below.
 *
 * It keeps listening to storage, so an edit in the sidebar, a Zap, or "switch
 * all Boosts off" shows at once without a reload.
 */
import { request } from '../bus/bus';
import type { CompiledBoost } from '../background/boosts';
import { INVERT_CLASS, luminanceOf, needsInvert } from '../core/boost-css';
import { siteOf } from '../core/url';
import { boostKey } from '../storage/keys';

const SLOT = '__lifeboatBoost';
const scope = globalThis as unknown as Record<string, boolean | undefined>;
/** A page is never kept blank longer than this, whatever happens to storage. */
const HOLD_LIMIT_MS = 400;

function start(site: string, root: HTMLElement): void {
  const key = boostKey(site);
  let style: HTMLStyleElement | null = null;
  let current: CompiledBoost | null = null;
  let measuring: ReturnType<typeof setTimeout> | undefined;

  // Hold the first paint until the Boost is known.
  let hold: HTMLStyleElement | null = document.createElement('style');
  hold.textContent = ':root { visibility: hidden !important; }';
  root.appendChild(hold);
  const release = (): void => {
    hold?.remove();
    hold = null;
  };
  const limit = setTimeout(release, HOLD_LIMIT_MS);

  function apply(compiled: CompiledBoost | null | undefined): void {
    current = compiled && typeof compiled.css === 'string' && compiled.css ? compiled : null;
    if (!current) {
      style?.remove();
      style = null;
      root.classList.remove(INVERT_CLASS);
      return;
    }
    if (!style) {
      style = document.createElement('style');
      style.setAttribute('data-lifeboat-boost', site);
    }
    if (style.textContent !== current.css) style.textContent = current.css;
    // Last in the document, so it wins over the page's own rules of equal weight.
    if (style.parentNode !== root || root.lastElementChild !== style) root.appendChild(style);
    root.classList.toggle(INVERT_CLASS, current.invert === true);
  }

  /** Looks at the page as it is with only `color-scheme` applied, and tells the worker if it needs inverting. */
  function measure(): void {
    if (!current?.scheme || !document.body) return;
    const wasInverted = root.classList.contains(INVERT_CLASS);
    root.classList.remove(INVERT_CLASS);
    const body = getComputedStyle(document.body);
    const background = luminanceOf(body.backgroundColor) ?? luminanceOf(getComputedStyle(root).backgroundColor);
    const invert = needsInvert(current.scheme, { background, text: luminanceOf(body.color) ?? 0 });
    root.classList.toggle(INVERT_CLASS, wasInverted);
    if (invert !== (current.invert === true)) void request('boosts.measured', { invert }).catch(() => undefined);
  }

  function measureSoon(): void {
    clearTimeout(measuring);
    measuring = setTimeout(measure, 150);
  }

  chrome.storage.local.get(key).then(
    (stored) => {
      apply(stored[key] as CompiledBoost | undefined);
      clearTimeout(limit);
      release();
      if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', measureSoon, { once: true });
      else measureSoon();
      window.addEventListener('load', measureSoon, { once: true });
    },
    () => {
      clearTimeout(limit);
      release();
    },
  );

  chrome.storage.onChanged.addListener((changes, area) => {
    const change = area === 'local' ? changes[key] : undefined;
    if (!change) return;
    apply(change.newValue as CompiledBoost | undefined);
    measureSoon();
  });

  // A page that rebuilds its own <html> contents must not lose the Boost.
  new MutationObserver(() => {
    if (style && current && style.parentNode !== root) root.appendChild(style);
  }).observe(root, { childList: true });
}

const site = siteOf(location.href);
if (site && !scope[SLOT] && window === window.top) {
  scope[SLOT] = true;
  if (document.documentElement) {
    start(site, document.documentElement);
  } else {
    // Rare: the script ran before the root element existed.
    const observer = new MutationObserver(() => {
      if (!document.documentElement) return;
      observer.disconnect();
      start(site, document.documentElement);
    });
    observer.observe(document, { childList: true });
  }
}
