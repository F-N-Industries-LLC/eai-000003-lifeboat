import { describe, expect, it } from 'vitest';
import { REGEX_PORTABILITY_WARNING, patternUsesUnicodeSensitiveEscape, ruleHasUnportablePattern } from '../../src/core/routing';
import { readJson, REGEX_PORTABILITY } from '../helpers/fixtures';

const fixture = readJson<{ patterns: { pattern: string; warn: boolean }[] }>(REGEX_PORTABILITY);

describe('regex portability warning: shared/fixtures/routing/regex-portability.json (routing rule 5)', () => {
  it('has rows', () => {
    expect(fixture.patterns.length).toBeGreaterThan(0);
  });

  for (const row of fixture.patterns) {
    it(`${JSON.stringify(row.pattern)} ${row.warn ? 'gets' : 'does not get'} the warning`, () => {
      expect(patternUsesUnicodeSensitiveEscape(row.pattern)).toBe(row.warn);
    });
  }

  it('applies only to regex rules, and never to an empty pattern', () => {
    expect(ruleHasUnportablePattern({ matchType: 'regex', matchValue: '\\d+' })).toBe(true);
    expect(ruleHasUnportablePattern({ matchType: 'contains', matchValue: '\\d+' })).toBe(false);
    expect(ruleHasUnportablePattern({ matchType: 'regex', matchValue: '' })).toBe(false);
  });

  it('a trailing lone backslash is no escape', () => {
    expect(patternUsesUnicodeSensitiveEscape('abc\\')).toBe(false);
  });

  it('is worded the same as on Mac and Windows', () => {
    expect(REGEX_PORTABILITY_WARNING).toBe(
      '\\w, \\d and \\b match only ASCII letters and digits in the browser extension but letters and digits of every language on Mac and Windows. Use [A-Za-z0-9_] or [0-9] for a rule that works the same everywhere.',
    );
  });
});
