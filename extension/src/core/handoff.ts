/**
 * Leftover hand-off tabs (build document X9.5): a tab whose only job was to
 * launch another app, such as a Zoom join link. Pure pattern matching; the
 * worker does the waiting and the closing (src/background/features/handoff.ts).
 *
 * A pattern is `host/path`. The host matches itself and its subdomains; in the
 * path `*` stands for anything, and a pattern with no path matches every page
 * of the host. Only http and https pages are ever matched.
 */

export interface BuiltInHandoff {
  id: string;
  name: string;
  /** How settings writes the pattern down for the user. */
  shown: string;
  test(host: string, path: string): boolean;
}

function hostIs(host: string, base: string): boolean {
  return host === base || host.endsWith(`.${base}`);
}

export const BUILT_IN_HANDOFFS: readonly BuiltInHandoff[] = [
  {
    id: 'zoom',
    name: 'Zoom join links',
    shown: 'zoom.us/j/<digits>',
    test: (host, path) => hostIs(host, 'zoom.us') && /^\/j\/\d+\/?$/.test(path),
  },
];

function parse(url: string | null | undefined): { host: string; path: string; rest: string } | null {
  if (!url) return null;
  try {
    const parsed = new URL(url);
    if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') return null;
    return { host: parsed.hostname.toLowerCase().replace(/^www\./, ''), path: parsed.pathname, rest: `${parsed.pathname}${parsed.search}` };
  } catch {
    return null;
  }
}

/**
 * What a pattern the user typed is saved as: no scheme, no `www.`, the host in
 * lowercase. Returns null when there is no host to match, or the host is so
 * broad (a bare `*`, a single label) that it would close ordinary tabs.
 */
export function cleanHandoffPattern(input: string): string | null {
  let text = input.trim().replace(/^[a-z][a-z0-9+.-]*:\/\//i, '').replace(/^[^/@]*@/, '');
  if (!text) return null;
  const slash = text.indexOf('/');
  let host = (slash < 0 ? text : text.slice(0, slash)).toLowerCase().replace(/^\*\./, '').replace(/^www\./, '').replace(/:\d+$/, '');
  const path = slash < 0 ? '' : text.slice(slash).replace(/#.*$/, '');
  if (!/^[a-z0-9-]+(\.[a-z0-9-]+)+$/.test(host)) return null;
  host = host.replace(/\.$/, '');
  text = path === '' || path === '/' || path === '/*' ? host : `${host}${path}`;
  return text.length <= 200 ? text : null;
}

function globToRegExp(glob: string): RegExp {
  const escaped = glob.split('*').map((part) => part.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'));
  return new RegExp(`^${escaped.join('.*')}$`);
}

/** Whether one saved pattern matches an address. */
export function matchesHandoffPattern(pattern: string, url: string | null | undefined): boolean {
  const target = parse(url);
  const clean = cleanHandoffPattern(pattern);
  if (!target || !clean) return false;
  const slash = clean.indexOf('/');
  const host = slash < 0 ? clean : clean.slice(0, slash);
  if (!hostIs(target.host, host)) return false;
  if (slash < 0) return true;
  const path = clean.slice(slash);
  // A pattern without a query matches the path whatever follows the question mark.
  return globToRegExp(path).test(path.includes('?') ? target.rest : target.path) || globToRegExp(path.replace(/\/$/, '')).test(target.path.replace(/\/$/, ''));
}

/** Whether an address is a hand-off page: a built-in kind, or one of the user's patterns. */
export function isHandoffUrl(url: string | null | undefined, userPatterns: readonly string[] = []): boolean {
  const target = parse(url);
  if (!target) return false;
  if (BUILT_IN_HANDOFFS.some((kind) => kind.test(target.host, target.path))) return true;
  return userPatterns.some((pattern) => matchesHandoffPattern(pattern, url));
}

/** The user's patterns as they are saved: cleaned, without repeats, in the order given. */
export function cleanHandoffPatterns(patterns: readonly unknown[]): string[] {
  const out: string[] = [];
  for (const raw of patterns) {
    const clean = typeof raw === 'string' ? cleanHandoffPattern(raw) : null;
    if (clean && !out.includes(clean)) out.push(clean);
  }
  return out.slice(0, 50);
}
