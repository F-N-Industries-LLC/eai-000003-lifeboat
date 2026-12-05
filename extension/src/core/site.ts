/**
 * What one "site" is, for Peek (E2): the registrable domain. Kept apart from
 * url.ts because it carries the Public Suffix List (from tldts, about 100 kB),
 * which only the code that compares sites should load: not every page script
 * that needs a host.
 */
import { getDomain } from 'tldts';
import { hostOf } from './url';

/**
 * The registrable domain (the public suffix plus one label, "eTLD+1") of an
 * address: what the web means by one "site" (E2: links to the same site
 * behave normally). Suffixes come from the Public Suffix List bundled in
 * tldts, private section included, so `alice.github.io` and `bob.github.io`
 * stay apart. Nothing is fetched at run time.
 *
 * IP literals, single-label hosts (`localhost`, `intranet`) and hosts under
 * `.localhost` are their own site and compare as the exact host. A host that
 * is itself a public suffix is returned as it is.
 */
export function registrableDomain(raw: string | null | undefined): string | null {
  let host = hostOf(raw);
  if (!host) return null;
  if (host.endsWith('.')) host = host.slice(0, -1);
  if (!host) return null;
  if (host.startsWith('[') || /^\d{1,3}(\.\d{1,3}){3}$/.test(host)) return host;
  if (!host.includes('.') || host.endsWith('.localhost')) return host;
  return getDomain(host, { allowPrivateDomains: true, extractHostname: false, validateHostname: false }) ?? host;
}
