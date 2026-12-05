/**
 * Link routing (F6), exactly as fixed by shared/schema/README.md and proved by
 * shared/fixtures/routing/routing-table.json. Pure: no browser calls.
 */
import type { DestinationKind, FallbackKind, Id, Rule, RoutingFallback } from './model';
import { hostOf } from './url';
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
      const host = hostOf(address);
      if (host === null) return false;
      return stripWww(host) === stripWww(value.trim().toLowerCase());
    }
    case 'hostEndsWith': {
      const host = hostOf(address);
      if (host === null) return false;
      const suffix = value.trim().toLowerCase().replace(/^\./, '');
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
 * What a host typed into a rule is stored as (shared/schema/README.md, routing
 * rule 9): the scheme, any sign-in part, the path and a trailing slash go, a
 * leading `*.` and a leading `www.` go, and the rest is lowercased. So
 * `https://www.Example.com/x`, `example.com` and `*.example.com` are all kept
 * as `example.com`. Matching itself is unchanged.
 */
export function normalizeRuleHost(value: string): string {
  let host = value.trim();
  host = host.replace(/^[a-z][a-z0-9+.-]*:\/\//i, '');
  host = host.replace(/[/?#].*$/, '');
  host = host.replace(/^[^@]*@/, '');
  host = host.toLowerCase();
  host = host.replace(/^\*\./, '');
  host = host.replace(/^www\./, '');
  return host;
}

/** A rule's value as it is saved: host rules are normalised, the others are kept as typed. */
export function ruleValueForSaving(matchType: Rule['matchType'], value: string): string {
  return matchType === 'hostIs' || matchType === 'hostEndsWith' ? normalizeRuleHost(value) : value;
}
