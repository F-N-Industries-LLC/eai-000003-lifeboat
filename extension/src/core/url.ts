/**
 * Address normalisation, used for matching only and never for storage
 * (shared/schema/README.md): lowercase the scheme and host, drop a leading
 * `www.`, drop the fragment, drop a trailing `/` from the path, keep the query
 * as it is. `http` and `https` stay different addresses.
 *
 * This is done on the string, not with the URL class, so that the three
 * products agree byte for byte: the URL class also re-encodes paths, strips
 * default ports and resolves dots, none of which the contract asks for.
 */
export function normalizeUrl(raw: string | null | undefined): string {
  if (!raw) return '';
  let rest = raw.trim();
  const hash = rest.indexOf('#');
  if (hash >= 0) rest = rest.slice(0, hash);

  const schemeMatch = /^([A-Za-z][A-Za-z0-9+.-]*):\/\//.exec(rest);
  if (!schemeMatch) return rest;
  const scheme = (schemeMatch[1] as string).toLowerCase();
  rest = rest.slice(schemeMatch[0].length);

  let query = '';
  const q = rest.indexOf('?');
  if (q >= 0) {
    query = rest.slice(q);
    rest = rest.slice(0, q);
  }

  const slash = rest.indexOf('/');
  let authority = slash >= 0 ? rest.slice(0, slash) : rest;
  let path = slash >= 0 ? rest.slice(slash) : '';

  // Only the host is lowercased; a user name before `@` keeps its case.
  const at = authority.lastIndexOf('@');
  const userInfo = at >= 0 ? authority.slice(0, at + 1) : '';
  let host = (at >= 0 ? authority.slice(at + 1) : authority).toLowerCase();
  if (host.startsWith('www.')) host = host.slice(4);
  authority = userInfo + host;

  if (path.endsWith('/')) path = path.slice(0, -1);
  return `${scheme}://${authority}${path}${query}`;
}

export function sameAddress(a: string | null | undefined, b: string | null | undefined): boolean {
  return normalizeUrl(a) === normalizeUrl(b);
}

/** The lowercase host of an address, or null when it cannot be parsed. */
export function hostOf(raw: string | null | undefined): string | null {
  if (!raw) return null;
  const match = /^[A-Za-z][A-Za-z0-9+.-]*:\/\/([^/?#]*)/.exec(raw.trim());
  if (!match) return null;
  let authority = match[1] as string;
  const at = authority.lastIndexOf('@');
  if (at >= 0) authority = authority.slice(at + 1);
  // Drop a port, leaving IPv6 literals in brackets alone.
  const host = authority.startsWith('[')
    ? authority.slice(0, authority.indexOf(']') + 1)
    : authority.replace(/:\d*$/, '');
  if (!host) return null;
  return host.toLowerCase();
}

function isAscii(text: string): boolean {
  for (let i = 0; i < text.length; i++) if (text.charCodeAt(i) > 0x7f) return false;
  return true;
}

/**
 * The ASCII form of a host, as the URL standard serialises it and browsers report it
 * (shared/schema/README.md, routing rule 5): lowercased, each label beyond ASCII written with
 * IDNA ToASCII (`café.example` is `xn--caf-dma.example`), an IPv6 literal kept in its brackets.
 * A host the URL parser refuses is only lowercased.
 */
export function asciiHost(host: string): string {
  const lower = host.toLowerCase();
  // An IPv6 literal and an all-ASCII host are only lowercased (the URL parser would also
  // rewrite IPv4 shorthands and percent escapes, which the other products do not).
  if (lower.startsWith('[') || isAscii(lower)) return lower;
  // Characters that would make the parser read something other than a host.
  if (/[\s/\\?#@:]/.test(lower)) return lower;
  try {
    return new URL(`http://${host}`).hostname || lower;
  } catch {
    return lower;
  }
}

const FORBIDDEN_HOST_CHARACTERS = /[\s()[\]<>\\"{}|^`]/;

/**
 * The host a host routing rule compares (shared/schema/README.md, routing rules 5 and 6), the
 * way the Mac's AddressNormalizer.asciiHost(of:) takes it: any scheme before `://` (`ftp://`,
 * `chrome-extension://`), cut at the first `/`, `?` or `#`, user info up to the last `@`
 * dropped, an IPv6 literal kept with its brackets (hex digits, `:` and `.` only), otherwise
 * cut at the last `:`; then put in ASCII form. Null when there is no host to compare.
 */
export function routingHostOf(address: string): string | null {
  const trimmed = address.trim();
  const schemeEnd = trimmed.indexOf('://');
  if (schemeEnd < 0) return null;
  let rest = trimmed.slice(schemeEnd + 3);
  const end = rest.search(/[/?#]/);
  if (end >= 0) rest = rest.slice(0, end);
  const at = rest.lastIndexOf('@');
  if (at >= 0) rest = rest.slice(at + 1);
  if (rest.startsWith('[')) {
    const close = rest.indexOf(']');
    if (close < 0) return null;
    const inner = rest.slice(1, close);
    if (!inner || !/^[0-9A-Fa-f:.]+$/.test(inner)) return null;
    return rest.slice(0, close + 1).toLowerCase();
  }
  const colon = rest.lastIndexOf(':');
  if (colon >= 0) rest = rest.slice(0, colon);
  if (!rest || FORBIDDEN_HOST_CHARACTERS.test(rest)) return null;
  return asciiHost(rest);
}

/** The host without a leading `www.`: what a Boost's `site` holds. */
export function siteOf(raw: string | null | undefined): string | null {
  const host = hostOf(raw);
  if (!host) return null;
  return host.startsWith('www.') ? host.slice(4) : host;
}

export function isWebAddress(raw: string | null | undefined): boolean {
  return typeof raw === 'string' && /^https?:\/\//i.test(raw.trim());
}

/**
 * Turns what a person typed into the command bar or the mini window's field
 * into an address, or null when it reads as a search.
 */
export function addressFromInput(input: string): string | null {
  const text = input.trim();
  if (!text || /\s/.test(text)) return null;
  if (/^[A-Za-z][A-Za-z0-9+.-]*:\/\//.test(text)) return text;
  if (/^localhost(:\d+)?(\/.*)?$/i.test(text)) return `http://${text}`;
  if (/^(\d{1,3}\.){3}\d{1,3}(:\d+)?(\/.*)?$/.test(text)) return `http://${text}`;
  if (/^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}(:\d+)?([/?#].*)?$/.test(text)) return `https://${text}`;
  return null;
}

/** Fills the `%s` of a search-engine template. */
export function searchUrl(template: string, query: string): string {
  const encoded = encodeURIComponent(query.trim());
  return template.includes('%s') ? template.replace(/%s/g, encoded) : template + encoded;
}

/** `[title](address)` with the characters Markdown would misread escaped. */
export function markdownLink(title: string, url: string): string {
  const text = (title.trim() || url).replace(/([\\[\]])/g, '\\$1');
  const target = url.replace(/[()\s]/g, (ch) => (ch === '(' ? '%28' : ch === ')' ? '%29' : encodeURIComponent(ch)));
  return `[${text}](${target})`;
}

/**
 * Whether a tab's title is only its address. The browser shows the address
 * (without its scheme, or just the host) while a page is loading and when it
 * could not be loaded, so such a "title" is not the page's own.
 */
export function isAddressTitle(title: string | null | undefined, url: string | null | undefined): boolean {
  const strip = (text: string): string => text.trim().toLowerCase().replace(/^[a-z][a-z0-9+.-]*:\/\//, '').replace(/^www\./, '');
  const shown = strip(title ?? '');
  if (!shown) return true;
  const address = strip(url ?? '');
  if (!address || !address.startsWith(shown)) return false;
  const next = address[shown.length];
  return next === undefined || next === '/' || next === '?' || next === '#' || shown.endsWith('/');
}
