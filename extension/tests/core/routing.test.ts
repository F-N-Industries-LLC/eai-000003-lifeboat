import { describe, expect, it } from 'vitest';
import type { Rule, RoutingFallback } from '../../src/core/model';
import { extensionRuleSupport, route, ruleHasBrokenPattern } from '../../src/core/routing';
import { readJson, ROUTING_TABLE } from '../helpers/fixtures';

interface Case {
  name: string;
  url: string;
  sourceApp: string | null;
  fallback?: RoutingFallback;
  expect: { ruleId: string | null; kind: string; value: string | null };
}

const table = readJson<{
  spaces: { id: string }[];
  fallback: RoutingFallback;
  rules: Rule[];
  cases: Case[];
  fallbackCases: Case[];
}>(ROUTING_TABLE);

const spaceIds = table.spaces.map((s) => s.id);

describe('link routing: every case in the shared table (F6)', () => {
  it('has the 26 cases and the fallback case', () => {
    expect(table.cases).toHaveLength(26);
    expect(table.fallbackCases.length).toBeGreaterThan(0);
  });

  for (const c of table.cases) {
    it(c.name, () => {
      expect(route({ url: c.url, sourceApp: c.sourceApp, rules: table.rules, spaceIds, fallback: table.fallback })).toEqual(c.expect);
    });
  }

  for (const c of table.fallbackCases) {
    it(c.name, () => {
      expect(route({ url: c.url, sourceApp: c.sourceApp, rules: table.rules, spaceIds, fallback: c.fallback ?? table.fallback })).toEqual(c.expect);
    });
  }

  it('compares a source app against both its identifier and its display name', () => {
    const rule = table.rules.find((r) => r.sourceApp === 'Mail') as Rule;
    const base = { url: 'https://figma.com/file/1', rules: [rule], spaceIds, fallback: table.fallback };
    expect(route({ ...base, sourceApp: { identifier: 'com.apple.mail', name: 'Mail' } }).ruleId).toBe(rule.id);
    expect(route({ ...base, sourceApp: { identifier: 'com.apple.mail', name: 'Post' } }).ruleId).toBeNull();
    expect(route({ ...base, sourceApp: null }).ruleId).toBeNull();
  });

  it('a rule with neither an address part nor a source app never matches', () => {
    const rule: Rule = { id: 'aaaaaaaa-0000-4000-8000-0000000000ff', matchType: 'contains', matchValue: '', destinationKind: 'miniWindow', enabled: true, order: 1 };
    expect(route({ url: 'https://example.com/', rules: [rule], spaceIds, fallback: { kind: 'activeSpace' } })).toEqual({ ruleId: null, kind: 'activeSpace', value: null });
  });

  it('flags a pattern that does not compile', () => {
    expect(table.rules.filter(ruleHasBrokenPattern).map((r) => r.matchValue)).toEqual(['([unclosed']);
  });

  it('says which rules the extension cannot honour (E1 requirement 7)', () => {
    const support = Object.fromEntries(table.rules.map((r) => [r.order, extensionRuleSupport(r)]));
    expect(support[1]).toBe('ok');
    expect(support[4]).toBe('needsSourceApp');
    expect(support[5]).toBe('browserDestination');
    expect(support[11]).toBe('needsSourceApp');
    expect(extensionRuleSupport({ sourceApp: null, destinationKind: 'profile' })).toBe('profileDestination');
  });
});
