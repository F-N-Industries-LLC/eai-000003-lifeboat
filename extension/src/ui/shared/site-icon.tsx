/**
 * A site's icon. Where the browser shares its own icon store with extensions
 * and the user has allowed it, the icon comes from there: a local read, never
 * a network request of ours. Everywhere else a coloured letter stands in.
 */
import { createContext } from 'preact';
import { useContext, useState } from 'preact/hooks';
import { hostOf } from '../../core/url';

/** Whether the browser's icon store may be used. Provided once, near the root. */
export const SiteIcons = createContext(false);

export function faviconUrl(pageUrl: string, size: number): string {
  const url = new URL(chrome.runtime.getURL('/_favicon/'));
  url.searchParams.set('pageUrl', pageUrl);
  url.searchParams.set('size', String(size));
  return url.toString();
}

/** A stable hue for a host, so the same site always gets the same colour. */
export function hueOf(text: string): number {
  let hash = 0;
  for (let i = 0; i < text.length; i++) hash = (hash * 31 + text.charCodeAt(i)) >>> 0;
  return hash % 360;
}

export function letterOf(url: string | null | undefined, title: string): string {
  const host = hostOf(url)?.replace(/^www\./, '');
  const source = host || title.trim();
  return ([...source][0] ?? '•').toUpperCase();
}

export function SiteIcon({ url, title, large }: { url: string | null | undefined; title: string; large?: boolean }) {
  const allowed = useContext(SiteIcons);
  const [failed, setFailed] = useState(false);
  const size = large ? 'site-icon large' : 'site-icon';
  if (allowed && !failed && url && /^https?:/i.test(url)) {
    return (
      <span class={size} aria-hidden="true">
        <img src={faviconUrl(url, large ? 64 : 32)} alt="" loading="lazy" draggable={false} onError={() => setFailed(true)} />
      </span>
    );
  }
  const host = hostOf(url) ?? title;
  return (
    <span class={`${size} letter`} style={{ '--hue': String(hueOf(host)) }} aria-hidden="true">
      {letterOf(url, title)}
    </span>
  );
}
