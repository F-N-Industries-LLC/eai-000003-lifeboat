import { describe, expect, it } from 'vitest';
import type { Rule } from '../../src/core/model';
import { createRule } from '../../src/core/document';
import { emptyDocument } from '../../src/core/model';
import { normalizeRuleHost, route } from '../../src/core/routing';
import { readJson, RULE_HOSTS } from '../helpers/fixtures';

type HostMatch = 'hostIs' | 'hostEndsWith';

const fixture = readJson<{
  normalize: { input: string; saved: string }[];
  matches: { matchType: HostMatch; typed: string; url: string; expect: boolean }[];
  stored: { matchType: HostMatch; value: string; url: string; expect: boolean }[];
}>(RULE_HOSTS);

const RULE_ID = 'aaaaaaaa-0000-4000-8000-000000000a01';

function matched(matchType: HostMatch, matchValue: string, url: string): boolean {
  const rule: Rule = { id: RULE_ID, matchType, matchValue, destinationKind: 'miniWindow', enabled: true, order: 1 };
  return route({ url, rules: [rule], spaceIds: [], fallback: { kind: 'activeSpace' } }).ruleId === RULE_ID;
}

describe('host rule values: shared/fixtures/routing/rule-hosts.json (routing rules 5 and 9)', () => {
  it('has rows in every section', () => {
    expect(fixture.normalize.length).toBeGreaterThan(0);
    expect(fixture.matches.length).toBeGreaterThan(0);
    expect(fixture.stored.length).toBeGreaterThan(0);
  });

  for (const row of fixture.normalize) {
    it(`saves ${JSON.stringify(row.input)} as ${JSON.stringify(row.saved)}`, () => {
      expect(normalizeRuleHost(row.input)).toBe(row.saved);
    });
  }

  for (const row of fixture.matches) {
    it(`${row.matchType} typed ${JSON.stringify(row.typed)} ${row.expect ? 'matches' : 'does not match'} ${row.url}`, () => {
      expect(matched(row.matchType, normalizeRuleHost(row.typed), row.url)).toBe(row.expect);
    });
  }

  for (const row of fixture.stored) {
    it(`${row.matchType} stored as ${JSON.stringify(row.value)} ${row.expect ? 'matches' : 'does not match'} ${row.url}`, () => {
      expect(matched(row.matchType, row.value, row.url)).toBe(row.expect);
    });
  }

  it('the rule editor path (createRule) saves the same normalised value', () => {
    const doc = emptyDocument();
    for (const row of fixture.normalize) {
      expect(createRule(doc, { matchType: 'hostIs', matchValue: row.input, destinationKind: 'miniWindow' }, 0).matchValue, row.input).toBe(row.saved);
    }
  });
});

describe('the host an address is routed by', () => {
  const to = (value: string, url: string) => matched('hostIs', value, url);

  it('takes the host of any scheme, after the last @ and before the last colon', () => {
    expect(to('example.com', 'ftp://www.example.com/j/1')).toBe(true);
    expect(to('abcdefghijklmnop', 'chrome-extension://ABCDEFGHIJKLMNOP/page.html')).toBe(true);
    expect(to('example.com', 'https://a@b@example.com:443/')).toBe(true);
  });

  it('has no host when the address has none to parse', () => {
    expect(to('example.com', 'example.com/no-scheme')).toBe(false);
    expect(to('[zz::1]', 'http://[zz::1]/')).toBe(false);
    expect(to('exa mple.com', 'http://exa mple.com/')).toBe(false);
    expect(to('a{b}.com', 'http://a{b}.com/')).toBe(false);
  });
});
