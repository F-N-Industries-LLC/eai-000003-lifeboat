import { describe, expect, it } from 'vitest';
import { fuzzyMatch, fuzzyRank, fuzzyScore, nearWordAt } from '../../src/core/fuzzy';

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

  it('answers within 50 ms for 500 tabs and 10,000 archive entries with typing mistakes forgiven too (X6)', () => {
    const entries = Array.from({ length: 10_500 }, (_, i) =>
      t(`Page ${i} about ${['budgets', 'travel', 'recipes', 'release notes', 'design'][i % 5]}`, `https://site${i % 97}.example.com/path/${i}?ref=${i * 7}`),
    );
    const timings: number[] = [];
    // Misspelt words are the slow case: every entry that is not an exact match is looked at a second time.
    for (const query of ['budegts', 'relaese notes', 'desing site42', 'recipse', 'travle 77', 'zzzzzz', 'q3 budgte']) {
      let best = Number.POSITIVE_INFINITY;
      for (let run = 0; run < 3; run++) {
        const started = performance.now();
        fuzzyRank(query, entries, (x) => x, 50, { typos: true });
        best = Math.min(best, performance.now() - started);
      }
      timings.push(best);
    }
    expect(Math.max(...timings)).toBeLessThan(50);
  });
});

describe('typing mistakes (build document X6, shared/schema/README.md)', () => {
  it('one letter wrong, missing, extra, or two neighbours swapped still finds the word at a word start', () => {
    // wrong
    expect(nearWordAt('budqet', 'q3 budget')).toBe(3);
    // extra
    expect(nearWordAt('budgget', 'q3 budget')).toBe(3);
    expect(nearWordAt('budgetx', 'q3 budget')).toBe(3);
    // missing (a missing letter usually still is a subsequence; here the rest must line up as a substring)
    expect(nearWordAt('bdget', 'q3 budget')).toBe(3);
    // swapped
    expect(nearWordAt('budegt', 'q3 budget')).toBe(3);
    expect(nearWordAt('ubdget', 'q3 budget')).toBe(3);
    // the first letter wrong
    expect(nearWordAt('gudget', 'q3 budget')).toBe(3);
  });

  it('needs four letters, one edit only, and a word start', () => {
    expect(nearWordAt('bux', 'q3 budget')).toBe(-1); // three letters
    expect(nearWordAt('bxdqet', 'q3 budget')).toBe(-1); // two letters wrong
    expect(nearWordAt('udgte', 'q3 budget')).toBe(-1); // "udget" is not at a word start
    expect(nearWordAt('budget', 'q3 budget')).toBe(-1); // exact: not this function's business
    expect(nearWordAt('gets', 'q3 budget')).toBe(-1);
  });

  it('a near match is found in the title or in the address, and only when typos are forgiven', () => {
    expect(fuzzyMatch('budegt', t('Q3 budget'), false)).toBeNull();
    expect(fuzzyMatch('budegt', t('Q3 budget'), true)).toMatchObject({ near: true });
    expect(fuzzyMatch('exmaple', t('Welcome', 'https://docs.example.com/'), true)).toMatchObject({ near: true });
    expect(fuzzyMatch('q3 budegt', t('Q3 budget'), true)).toMatchObject({ near: true });
    expect(fuzzyMatch('q3 zebra', t('Q3 budget'), true)).toBeNull();
    // An exact match is never marked near, and scores as it always did.
    expect(fuzzyMatch('budget', t('Q3 budget'), true)).toEqual({ score: fuzzyScore('budget', t('Q3 budget')), near: false });
  });

  it('ranks every near match below every exact match, and near matches only fill the room left', () => {
    const tabs = [t('Budegt tracker'), t('Budget review'), t('A scattered b-u-d-e-g-t'), t('Unrelated')];
    // "budegt" is exact for the misspelt title and for the scattered one; "Budget review" needs the swap forgiven.
    const ranked = fuzzyRank('budegt', tabs, (x) => x, 10, { typos: true });
    expect(ranked.map((r) => [r.value.title, r.near === true])).toEqual([
      ['Budegt tracker', false],
      ['A scattered b-u-d-e-g-t', false],
      ['Budget review', true],
    ]);
    expect(fuzzyRank('budegt', tabs, (x) => x, 2, { typos: true }).map((r) => r.value.title)).toEqual(['Budegt tracker', 'A scattered b-u-d-e-g-t']);
    expect(fuzzyRank('budegt', tabs, (x) => x, 10).map((r) => r.value.title)).toEqual(['Budegt tracker', 'A scattered b-u-d-e-g-t']);
  });
});
