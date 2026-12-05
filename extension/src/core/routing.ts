/**
 * Link routing (F6), exactly as fixed by shared/schema/README.md and proved by
 * shared/fixtures/routing/routing-table.json. Pure: no browser calls.
 */
import type { DestinationKind, FallbackKind, Id, Rule, RoutingFallback } from './model';
import { asciiHost, routingHostOf } from './url';
import { sortedByOrder } from './util';

export interface SourceApp {
  /** Bundle identifier or executable name. */
  identifier?: string | null;
  /** The app's name as shown to the user. */
  name?: string | null;
}

export interface RouteResult {
  /** The rule that matched, or null when the fallback decided. */
  ruleId: Id | null;
  kind: DestinationKind | FallbackKind;
  value: string | null;
}

export interface RouteInput {
  url: string;
  sourceApp?: SourceApp | string | null;
  rules: readonly Rule[];
  spaceIds: ReadonlySet<Id> | readonly Id[];
  fallback: RoutingFallback;
}

function stripWww(host: string): string {
  return host.startsWith('www.') ? host.slice(4) : host;
}

/** Compiles a rule's pattern, or returns null when it is not a valid expression. */
export function compileRulePattern(pattern: string): RegExp | null {
  try {
    return new RegExp(pattern, 'i');
  } catch {
    return null;
  }
}

/** True when a `regex` rule's pattern does not compile; settings flag these. */
export function ruleHasBrokenPattern(rule: Pick<Rule, 'matchType' | 'matchValue'>): boolean {
  return rule.matchType === 'regex' && rule.matchValue !== '' && compileRulePattern(rule.matchValue) === null;
}

/**
 * The warning shown beside a regex rule whose pattern uses `\w`, `\W`, `\d`, `\D`, `\b` or
 * `\B` (shared/schema/README.md, routing rule 5). Worded the same in all three products.
 */
export const REGEX_PORTABILITY_WARNING =
  '\\w, \\d and \\b match only ASCII letters and digits in the browser extension but letters and digits of every language on Mac and Windows. Use [A-Za-z0-9_] or [0-9] for a rule that works the same everywhere.';

const UNICODE_SENSITIVE_ESCAPES = new Set(['w', 'W', 'd', 'D', 'b', 'B']);

/**
 * True when a pattern uses one of the escapes that are ASCII in ECMAScript and Unicode in
 * NSRegularExpression and .NET. Read left to right: a backslash and the character after it are
 * one escape, so in `\\w` (two backslashes, then w) the `w` is a plain letter. Only a warning: never a refusal, and
 * matching is unchanged (shared/fixtures/routing/regex-portability.json).
 */
export function patternUsesUnicodeSensitiveEscape(pattern: string): boolean {
  for (let i = 0; i < pattern.length; i++) {
    if (pattern[i] !== '\\') continue;
    const next = pattern[i + 1];
    if (next !== undefined && UNICODE_SENSITIVE_ESCAPES.has(next)) return true;
    i++;
  }
  return false;
}

/** True for a `regex` rule whose pattern earns the portability warning. */
export function ruleHasUnportablePattern(rule: Pick<Rule, 'matchType' | 'matchValue'>): boolean {
  return rule.matchType === 'regex' && patternUsesUnicodeSensitiveEscape(rule.matchValue);
}

export function addressMatches(rule: Pick<Rule, 'matchType' | 'matchValue'>, url: string): boolean {
  const value = rule.matchValue;
  const address = url;
  switch (rule.matchType) {
    case 'contains':
      return address.toLowerCase().includes(value.toLowerCase());
    case 'startsWith': {
      const lowerValue = value.toLowerCase();
      const lowerAddress = address.toLowerCase();
      if (lowerValue.includes('://')) return lowerAddress.startsWith(lowerValue);
      const bare = stripWww(lowerAddress.replace(/^[a-z][a-z0-9+.-]*:\/\//, ''));
      return bare.startsWith(stripWww(lowerValue));
    }
    case 'hostIs': {
      const host = routingHostOf(address);
      if (host === null) return false;
      return stripWww(host) === stripWww(ruleHostForMatching(value));
    }
    case 'hostEndsWith': {
      const host = routingHostOf(address);
      if (host === null) return false;
      const suffix = ruleHostForMatching(value).replace(/^\./, '');
      if (!suffix) return false;
      return host === suffix || host.endsWith(`.${suffix}`);
    }
    case 'regex': {
      const pattern = compileRulePattern(value);
      return pattern !== null && pattern.test(address);
    }
    default:
      return false;
  }
}

function sourceMatches(ruleSource: string, source: SourceApp | string | null | undefined): boolean {
  if (source === null || source === undefined) return false;
  const wanted = ruleSource.toLowerCase();
  if (typeof source === 'string') return source.toLowerCase() === wanted;
  return source.identifier?.toLowerCase() === wanted || source.name?.toLowerCase() === wanted;
}

/** Whether one rule matches, following steps 2 to 6 of the contract. */
export function ruleMatches(
  rule: Rule,
  url: string,
  sourceApp: SourceApp | string | null | undefined,
  spaceIds: ReadonlySet<Id>,
): boolean {
  if (!rule.enabled) return false;
  if (rule.destinationKind === 'space' && !(typeof rule.destinationValue === 'string' && spaceIds.has(rule.destinationValue))) {
    return false;
  }
  const hasSource = typeof rule.sourceApp === 'string' && rule.sourceApp !== '';
  if (hasSource && !sourceMatches(rule.sourceApp as string, sourceApp)) return false;
  if (rule.matchValue === '') return hasSource;
  return addressMatches(rule, url);
}

/** The first matching rule's destination, or the fallback. */
export function route(input: RouteInput): RouteResult {
  const spaceIds = input.spaceIds instanceof Set ? (input.spaceIds as ReadonlySet<Id>) : new Set(input.spaceIds as readonly Id[]);
  for (const rule of sortedByOrder(input.rules)) {
    if (ruleMatches(rule, input.url, input.sourceApp, spaceIds)) {
      return { ruleId: rule.id, kind: rule.destinationKind, value: rule.destinationValue ?? null };
    }
  }
  return { ruleId: null, kind: input.fallback.kind, value: null };
}

/**
 * What the extension can do with a rule (E1 requirement 7). It cannot see
 * which app a link came from and cannot hand a tab to another browser or
 * profile, so those rules are kept, shown as not available here, and never
 * silently reinterpreted.
 */
export type ExtensionRuleSupport = 'ok' | 'needsSourceApp' | 'browserDestination' | 'profileDestination';

export function extensionRuleSupport(rule: Pick<Rule, 'sourceApp' | 'destinationKind'>): ExtensionRuleSupport {
  if (typeof rule.sourceApp === 'string' && rule.sourceApp !== '') return 'needsSourceApp';
  if (rule.destinationKind === 'browser') return 'browserDestination';
  if (rule.destinationKind === 'profile') return 'profileDestination';
  return 'ok';
}

/**
 * A host without its port: an IPv6 literal keeps everything up to its closing `]`
 * (`[::1]:8080` is `[::1]`); any other host loses a trailing `:` and ASCII digits
 * (`localhost:3000` is `localhost`). A host is never compared with its port.
 */
export function hostWithoutPort(host: string): string {
  if (host.startsWith('[')) {
    const close = host.indexOf(']');
    return close < 0 ? host : host.slice(0, close + 1);
  }
  return host.replace(/:[0-9]*$/, '');
}

/**
 * A host rule's stored value as it is compared (routing rule 5): lowercased, without a port,
 * in ASCII form, whatever an earlier version saved.
 */
function ruleHostForMatching(value: string): string {
  return asciiHost(hostWithoutPort(value.toLowerCase()));
}

/**
 * What a host typed into a rule is stored as (shared/schema/README.md, routing
 * rule 9): the scheme, the path with any query and fragment, the user info and
 * the port go, the rest is lowercased, a leading `*.` and a leading `www.` go,
 * and the host is written in ASCII form (routing rule 5). So
 * `https://www.Example.com:8443/x`, `example.com` and `*.example.com` are all
 * kept as `example.com`, and `café.example` as `xn--caf-dma.example`.
 */
export function normalizeRuleHost(value: string): string {
  let host = value.trim();
  const scheme = host.indexOf('://');
  if (scheme >= 0) host = host.slice(scheme + 3);
  const end = host.search(/[/?#]/);
  if (end >= 0) host = host.slice(0, end);
  const at = host.lastIndexOf('@');
  if (at >= 0) host = host.slice(at + 1);
  host = hostWithoutPort(host).toLowerCase();
  if (host.startsWith('*.')) host = host.slice(2);
  if (host.startsWith('www.')) host = host.slice(4);
  return asciiHost(host);
}

/** A rule's value as it is saved: host rules are normalised, the others are kept as typed. */
export function ruleValueForSaving(matchType: Rule['matchType'], value: string): string {
  return matchType === 'hostIs' || matchType === 'hostEndsWith' ? normalizeRuleHost(value) : value;
}
