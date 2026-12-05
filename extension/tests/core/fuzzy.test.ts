import { describe, expect, it } from 'vitest';
import { fuzzyRank, fuzzyScore } from '../../src/core/fuzzy';

const t = (title: string, url = ''): { title: string; url: string } => ({ title, url });

describe('fuzzy matching (shared/schema/README.md)', () => {
  it('every word must be a case-insensitive subsequence of the title or the address', () => {
    expect(fuzzyScore('q3 bud', t('Q3 budget'))).toBeGreaterThan(0);
    expect(fuzzyScore('BUDGET', t('q3 budget'))).toBeGreaterThan(0);
    expect(fuzzyScore('q3 zebra', t('Q3 budget'))).toBe(-1);
    expect(fuzzyScore('docs budget', t('Q3 budget', 'https://docs.example.com/q3'))).toBeGreaterThan(0);
    expect(fuzzyScore('qbg', t('Q3 budget'))).toBeGreaterThan(0);
    expect(fuzzyScore('gbq', t('Q3 budget'))).toBe(-1);
  });

  it('a query in order ranks above scattered letters', () => {
    const inOrder = fuzzyScore('q3 bud', t('Q3 budget'));
    const scattered = fuzzyScore('q3 bud', t('Quick 3D build guide', 'https://example.com/'));
    expect(scattered).toBeGreaterThan(0);
    expect(inOrder).toBeGreaterThan(scattered);
  });

  it('an exact substring ranks above a scattered subsequence', () => {
    expect(fuzzyScore('budget', t('Annual budget'))).toBeGreaterThan(fuzzyScore('budget', t('Build guide and tips')));
    expect(fuzzyScore('budget', t('x', 'https://example.com/zzbudgetzz'))).toBeGreaterThan(fuzzyScore('budget', t('Build guide and tips')));
  });

  it('a match at a word start ranks above one mid-word', () => {
    expect(fuzzyScore('bud', t('Q3 budget'))).toBeGreaterThan(fuzzyScore('bud', t('Q3 rosebud')));
    expect(fuzzyScore('get', t('Get started'))).toBeGreaterThan(fuzzyScore('get', t('Budget')));
  });

  it('ranks, keeps ties in their original order, and returns everything for an empty query', () => {
    const tabs = [t('Budget review'), t('Q3 budget'), t('Rosebud'), t('Unrelated')];
    expect(fuzzyRank('bud', tabs, (x) => x).map((r) => r.value.title)).toEqual(['Budget review', 'Q3 budget', 'Rosebud']);
    expect(fuzzyRank('', tabs, (x) => x)).toHaveLength(4);
    expect(fuzzyRank('  ', tabs, (x) => x, 2)).toHaveLength(2);
  });

  it('F7 scenario: "q3 bud" finds the tab titled "Q3 budget" first among 500 tabs', () => {
    const tabs = Array.from({ length: 499 }, (_, i) => t(`Quarterly build ${i} update`, `https://example.com/q/${i}/3/bud`));
    tabs.splice(250, 0, t('Q3 budget', 'https://docs.example.com/sheets/1'));
    expect(fuzzyRank('q3 bud', tabs, (x) => x)[0]?.value.title).toBe('Q3 budget');
  });

  it('answers within 50 ms for 500 tabs and 10,000 archive entries', () => {
    const entries = Array.from({ length: 10_500 }, (_, i) =>
      t(`Page ${i} about ${['budgets', 'travel', 'recipes', 'release notes', 'design'][i % 5]}`, `https://site${i % 97}.example.com/path/${i}?ref=${i * 7}`),
    );
    const timings: number[] = [];
    for (const query of ['q', 'q3', 'q3 b', 'q3 bud', 'release no', 'site42 design']) {
      // The first run includes JIT warm-up; take the best of three, as a person typing would see.
      let best = Number.POSITIVE_INFINITY;
      for (let run = 0; run < 3; run++) {
        const started = performance.now();
        fuzzyRank(query, entries, (x) => x, 50);
        best = Math.min(best, performance.now() - started);
      }
      timings.push(best);
    }
    expect(Math.max(...timings)).toBeLessThan(50);
  });
});
