/**
 * Fuzzy matching for the command bar (F7), meeting the four rules in
 * shared/schema/README.md:
 *  - every whitespace-separated word of the query must be a case-insensitive
 *    subsequence of the title or of the address;
 *  - an in-order match ("q3 bud" in "Q3 budget") ranks above scattered letters;
 *  - an exact substring ranks above a scattered subsequence;
 *  - a match at a word start ranks above one mid-word.
 *
 * Built for 500 tabs plus 10,000 archive entries per keystroke: one linear
 * pass per word and field, no allocation in the hot loop beyond the result.
 */

export interface FuzzyTarget {
  title: string;
  url?: string | null;
}

const WORD_BREAK = /[\s\-_/.:?#&=+,;()[\]{}|@~'"!]/;

function isWordStart(text: string, index: number): boolean {
  if (index === 0) return true;
  const previous = text[index - 1] as string;
  if (WORD_BREAK.test(previous)) return true;
  const current = text[index] as string;
  // camelCase and letter/digit boundaries start a word too.
  return (
    (previous === previous.toLowerCase() && current !== current.toLowerCase() && current === current.toUpperCase()) ||
    (/\d/.test(current) && !/\d/.test(previous))
  );
}

/** Scores one word against one field. Returns -1 when it is not a subsequence. */
export function scoreWord(word: string, text: string, lowerText: string = text.toLowerCase()): number {
  if (!word) return 0;
  const lowerWord = word.toLowerCase();

  // Exact substring: best at a word start, then anywhere.
  let at = lowerText.indexOf(lowerWord);
  if (at >= 0) {
    let best = -1;
    while (at >= 0) {
      const start = isWordStart(text, at);
      const score = (start ? 1000 : 700) - Math.min(at, 200) * 0.5 + (lowerWord.length === lowerText.length ? 100 : 0);
      if (score > best) best = score;
      if (start) break;
      at = lowerText.indexOf(lowerWord, at + 1);
    }
    return best;
  }

  // Scattered subsequence: greedy from the left, rewarding runs and word starts.
  let score = 100;
  let from = 0;
  let previous = -2;
  let first = -1;
  for (let i = 0; i < lowerWord.length; i++) {
    const ch = lowerWord[i] as string;
    const found = lowerText.indexOf(ch, from);
    if (found < 0) return -1;
    if (first < 0) first = found;
    if (found === previous + 1) score += 15;
    else if (isWordStart(text, found)) score += 10;
    else score -= Math.min(found - previous, 10);
    previous = found;
    from = found + 1;
  }
  score -= Math.min(first, 50) * 0.5;
  // A scattered match never reaches an exact substring's score.
  return Math.max(1, Math.min(score, 400));
}

/**
 * Scores a whole query against a title and address. Returns -1 when any word
 * matches neither. Higher is better.
 */
export function fuzzyScore(query: string, target: FuzzyTarget): number {
  const trimmed = query.trim();
  if (!trimmed) return 0;
  const title = target.title ?? '';
  const url = target.url ?? '';
  const lowerTitle = title.toLowerCase();
  const lowerUrl = url.toLowerCase();
  const words = trimmed.split(/\s+/);

  let total = 0;
  for (const word of words) {
    const inTitle = scoreWord(word, title, lowerTitle);
    // The address counts a little less, so a title match wins a tie.
    const inUrl = url ? scoreWord(word, url, lowerUrl) : -1;
    const best = Math.max(inTitle, inUrl >= 0 ? inUrl * 0.9 : -1);
    if (best < 0) return -1;
    total += best;
  }
  total /= words.length;

  // The whole query, in order: as a substring, then as an ordered run of words.
  const lowerQuery = trimmed.toLowerCase();
  const phraseInTitle = lowerTitle.indexOf(lowerQuery);
  if (phraseInTitle >= 0) {
    total += isWordStart(title, phraseInTitle) ? 2000 : 1600;
  } else if (url && lowerUrl.includes(lowerQuery)) {
    total += 1400;
  } else if (words.length > 1 && (wordsInOrder(words, lowerTitle) || (url !== '' && wordsInOrder(words, lowerUrl)))) {
    total += 1000;
  } else if (isSubsequence(lowerQuery.replace(/\s+/g, ''), lowerTitle)) {
    total += 100;
  }
  return total;
}

function wordsInOrder(words: readonly string[], lowerText: string): boolean {
  let from = 0;
  for (const word of words) {
    const at = lowerText.indexOf(word.toLowerCase(), from);
    if (at < 0) return false;
    from = at + word.length;
  }
  return true;
}

function isSubsequence(needle: string, haystack: string): boolean {
  let from = 0;
  for (const ch of needle) {
    const at = haystack.indexOf(ch, from);
    if (at < 0) return false;
    from = at + 1;
  }
  return true;
}

export interface Ranked<T> {
  value: T;
  score: number;
}

/**
 * Filters and ranks. Ties keep their original order, so callers can pass
 * most-recent-first lists and get sensible results for an empty query.
 */
export function fuzzyRank<T>(
  query: string,
  values: readonly T[],
  target: (value: T) => FuzzyTarget,
  limit = Number.POSITIVE_INFINITY,
): Ranked<T>[] {
  const trimmed = query.trim();
  if (!trimmed) {
    const all: Ranked<T>[] = [];
    for (let i = 0; i < values.length && all.length < limit; i++) all.push({ value: values[i] as T, score: 0 });
    return all;
  }
  const hits: (Ranked<T> & { index: number })[] = [];
  for (let i = 0; i < values.length; i++) {
    const value = values[i] as T;
    const score = fuzzyScore(trimmed, target(value));
    if (score >= 0) hits.push({ value, score, index: i });
  }
  hits.sort((a, b) => b.score - a.score || a.index - b.index);
  return (hits.length > limit ? hits.slice(0, limit) : hits).map(({ value, score }) => ({ value, score }));
}
