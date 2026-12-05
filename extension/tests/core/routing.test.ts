import { describe, expect, it } from 'vitest';
import type { Rule, RoutingFallback } from '../../src/core/model';
import { createRule, updateRule } from '../../src/core/document';
import { emptyDocument } from '../../src/core/model';
import { extensionRuleSupport, normalizeRuleHost, route, ruleHasBrokenPattern } from '../../src/core/routing';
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

describe('a host typed into a rule (X8, shared/schema/README.md routing rule 9)', () => {
  it('is saved as the bare lowercase host', () => {
    for (const typed of ['https://www.Example.com/x', 'example.com', '*.example.com', ' EXAMPLE.com/ ', 'http://example.com', 'www.example.com/path?q=1#top', 'https://user:secret@www.example.com/']) {
      expect(normalizeRuleHost(typed), typed).toBe('example.com');
    }
    expect(normalizeRuleHost('docs.example.com:8443/a')).toBe('docs.example.com:8443');
    expect(normalizeRuleHost('')).toBe('');
  });

  it('happens when a host rule is created or edited, and only for the two host match types', () => {
    const doc = emptyDocument();
    const now = Date.parse('2026-12-01T10:00:00Z');
    const host = createRule(doc, { matchType: 'hostIs', matchValue: 'https://www.Example.com/x', destinationKind: 'miniWindow' }, now);
    expect(host.matchValue).toBe('example.com');
    const ends = createRule(doc, { matchType: 'hostEndsWith', matchValue: '*.Example.com', destinationKind: 'miniWindow' }, now);
    expect(ends.matchValue).toBe('example.com');
    const contains = createRule(doc, { matchType: 'contains', matchValue: 'https://www.Example.com/x', destinationKind: 'miniWindow' }, now);
    expect(contains.matchValue).toBe('https://www.Example.com/x');

    expect(updateRule(doc, host.id, { matchValue: 'WWW.Other.example/' }, now).matchValue).toBe('other.example');
    // Changing the kind of match to a host one normalises what is already there.
    expect(updateRule(doc, contains.id, { matchType: 'hostIs' }, now).matchValue).toBe('example.com');
    // Switching a rule on or off leaves its value alone.
    expect(updateRule(doc, ends.id, { enabled: false }, now).matchValue).toBe('example.com');
  });

  it('the saved rule matches the addresses the user meant', () => {
    const doc = emptyDocument();
    const rule = createRule(doc, { matchType: 'hostEndsWith', matchValue: 'https://www.Example.com/x', destinationKind: 'miniWindow' }, 0);
    const to = (url: string) => route({ url, rules: [rule], spaceIds: [], fallback: { kind: 'activeSpace' } }).ruleId;
    expect(to('https://example.com/a')).toBe(rule.id);
    expect(to('https://docs.example.com/a')).toBe(rule.id);
    expect(to('https://notexample.com/')).toBeNull();
  });
});
