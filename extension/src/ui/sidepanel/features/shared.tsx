/** Small things the feature UI files share. */
import type { JSX } from 'preact';
import { useEffect, useState } from 'preact/hooks';

/** One key of storage.local, kept current. */
export function useKey<T>(key: string, fallback: () => T): T {
  const [value, setValue] = useState<T>(fallback);
  useEffect(() => {
    let alive = true;
    const listener = (changes: Record<string, chrome.storage.StorageChange>, area: string): void => {
      if (area === 'local' && key in changes) setValue((changes[key]?.newValue as T | undefined) ?? fallback());
    };
    chrome.storage.onChanged.addListener(listener);
    void chrome.storage.local.get(key).then((stored) => {
      if (alive) setValue((stored[key] as T | undefined) ?? fallback());
    });
    return () => {
      alive = false;
      chrome.storage.onChanged.removeListener(listener);
    };
    // `fallback` is a constant function at every call site, so only the key matters.
  }, [key]);
  return value;
}

/** The host patterns Lifeboat holds, kept current as access is given and taken away. */
export function useOrigins(): string[] {
  const [origins, setOrigins] = useState<string[]>([]);
  useEffect(() => {
    let alive = true;
    const refresh = (): void => {
      void chrome.permissions
        .getAll()
        .then((all) => {
          if (alive) setOrigins(all.origins ?? []);
        })
        .catch(() => undefined);
    };
    refresh();
    chrome.permissions?.onAdded?.addListener(refresh);
    chrome.permissions?.onRemoved?.addListener(refresh);
    return () => {
      alive = false;
      chrome.permissions?.onAdded?.removeListener(refresh);
      chrome.permissions?.onRemoved?.removeListener(refresh);
    };
  }, []);
  return origins;
}

/** Whether a host is covered by one of the patterns Lifeboat holds. */
export function hostAllowed(origins: readonly string[], host: string | null): boolean {
  if (!host) return false;
  return origins.some((pattern) => {
    if (pattern === '<all_urls>') return true;
    const match = /^(\*|https?):\/\/([^/]+)\//.exec(pattern);
    if (!match) return false;
    const wanted = (match[2] as string).toLowerCase();
    if (wanted === '*') return true;
    if (wanted.startsWith('*.')) return host === wanted.slice(2) || host.endsWith(wanted.slice(1));
    return host === wanted;
  });
}

function glyph(path: JSX.Element, filled = false) {
  return function Glyph() {
    return (
      <svg viewBox="0 0 16 16" width="16" height="16" fill={filled ? 'currentColor' : 'none'} stroke={filled ? 'none' : 'currentColor'} stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false">
        {path}
      </svg>
    );
  };
}

export const PlayIcon = glyph(<path d="M5 3.2v9.6L12.5 8z" />, true);
export const PauseIcon = glyph(<path d="M4.5 3.5h2.5v9H4.5zM9 3.5h2.5v9H9z" />, true);
export const NextIcon = glyph(<path d="M3.5 3.5v9L10 8zM11 3.5h1.5v9H11z" />, true);
export const PreviousIcon = glyph(<path d="M12.5 3.5v9L6 8zM3.5 3.5H5v9H3.5z" />, true);
export const SoundIcon = glyph(
  <>
    <path d="M2.5 6.2h2.2L8 3.5v9L4.7 9.8H2.5z" />
    <path d="M10.5 5.8a3 3 0 010 4.4M12.2 4a5.5 5.5 0 010 8" />
  </>,
);
export const MutedIcon = glyph(
  <>
    <path d="M2.5 6.2h2.2L8 3.5v9L4.7 9.8H2.5z" />
    <path d="M10.5 6l3 4M13.5 6l-3 4" />
  </>,
);
export const PipIcon = glyph(
  <>
    <rect x="2" y="3" width="12" height="10" rx="1.5" />
    <rect x="8" y="8" width="4.5" height="3.5" rx="0.6" fill="currentColor" stroke="none" />
  </>,
);
export const ExpandIcon = glyph(<path d="M9.5 3H13v3.5M13 3L8.5 7.5M6.5 13H3V9.5M3 13l4.5-4.5" />);
export const SplitIcon = glyph(<path d="M2.5 3.5h11v9h-11zM8 3.5v9" />);
