/**
 * Fuzzy matching for the command bar (F7), meeting the four rules in
 * shared/schema/README.md:
 *  - every whitespace-separated word of the query must be a case-insensitive
 *    subsequence of the title or of the address;
 *  - an in-order match ("q3 bud" in "Q3 budget") ranks above scattered letters;
 *  - an exact substring ranks above a scattered subsequence;
 *  - a match at a word start ranks above one mid-word.
 *
 * and the typing-mistake rule added by build document X6: a query word of four
 * or more letters that is not a subsequence still matches when one edit (a
 * letter wrong, missing or extra, or two neighbours swapped) makes it a
 * substring at a word start. Such a "near" match ranks below every exact one.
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

/** The shortest query word a typing mistake is forgiven in. */
export const TYPO_MIN_LENGTH = 4;

function isWordChar(code: number): boolean {
  // Digits, letters, and everything beyond ASCII (accented letters, other scripts).
  return (code >= 48 && code <= 57) || (code >= 97 && code <= 122) || (code >= 65 && code <= 90) || code > 127;
}

function sameFrom(word: string, wordAt: number, text: string, textAt: number): boolean {
  const rest = word.length - wordAt;
  if (textAt + rest > text.length) return false;
  for (let i = 0; i < rest; i++) if (word.charCodeAt(wordAt + i) !== text.charCodeAt(textAt + i)) return false;
  return true;
}

/**
 * Where, if anywhere, one edit makes `word` a substring of `text` starting at
 * a word start. Both must already be lowercase. Returns the position of that
 * word start, or -1. A word that needs no edit is not this function's business.
 */
export function nearWordAt(word: string, text: string): number {
  const m = word.length;
  if (m < TYPO_MIN_LENGTH) return -1;
  const w0 = word.charCodeAt(0);
  const w1 = word.charCodeAt(1);
  const n = text.length;
  for (let p = 0; p + m - 1 <= n; p++) {
    const here = text.charCodeAt(p);
    if (!isWordChar(here) || (p > 0 && isWordChar(text.charCodeAt(p - 1)))) continue;
    // One edit cannot fix a start that shares neither of the first two letters.
    const next = p + 1 < n ? text.charCodeAt(p + 1) : -1;
    if (here !== w0 && here !== w1 && next !== w0 && next !== w1) continue;
    let i = 0;
    while (i < m && p + i < n && word.charCodeAt(i) === text.charCodeAt(p + i)) i++;
    if (i === m) continue; // An exact substring here: not a near match.
    if (
      sameFrom(word, i + 1, text, p + i + 1) || // one letter wrong
      sameFrom(word, i + 1, text, p + i) || // one letter too many in what was typed
      sameFrom(word, i, text, p + i + 1) || // one letter missing from what was typed
      (i + 1 < m && p + i + 1 < n && word.charCodeAt(i) === text.charCodeAt(p + i + 1) && word.charCodeAt(i + 1) === text.charCodeAt(p + i) && sameFrom(word, i + 2, text, p + i + 2)) // two neighbours swapped
    ) {
      return p;
    }
  }
  return -1;
}

export interface FuzzyMatch {
  score: number;
  /** At least one word only matched by forgiving a typing mistake. */
  near: boolean;
}

/**
 * Scores a whole query against a title and address, forgiving one typing
 * mistake per word when `typos` is set. Returns null when a word matches
 * neither field either way.
 */
export function fuzzyMatch(query: string, target: FuzzyTarget, typos: boolean): FuzzyMatch | null {
  const exact = fuzzyScore(query, target);
  if (exact >= 0) return { score: exact, near: false };
  if (!typos) return null;
  const lowerTitle = (target.title ?? '').toLowerCase();
  const lowerUrl = (target.url ?? '').toLowerCase();
  const words = query.trim().toLowerCase().split(/\s+/);
  let score = 0;
  for (const word of words) {
    if (isSubsequence(word, lowerTitle) || (lowerUrl !== '' && isSubsequence(word, lowerUrl))) {
      score += 2;
      continue;
    }
    const inTitle = nearWordAt(word, lowerTitle);
    const at = inTitle >= 0 ? inTitle : lowerUrl !== '' ? nearWordAt(word, lowerUrl) : -1;
    if (at < 0) return null;
    // Earlier in the title is better; the title beats the address.
    score += 1 - Math.min(at, 200) / 400 - (inTitle >= 0 ? 0 : 0.25);
  }
  return { score: score / words.length, near: true };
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
  /** The match forgave a typing mistake; it is listed below every exact match. */
  near?: boolean;
}

export interface RankOptions {
  /** Forgive one typing mistake per word of four letters or more (build document X6). */
  typos?: boolean;
}

/**
 * Filters and ranks. Ties keep their original order, so callers can pass
 * most-recent-first lists and get sensible results for an empty query. Near
 * matches, when asked for, come after every exact match and only fill what
 * room `limit` leaves.
 */
export function fuzzyRank<T>(
  query: string,
  values: readonly T[],
  target: (value: T) => FuzzyTarget,
  limit = Number.POSITIVE_INFINITY,
  options: RankOptions = {},
): Ranked<T>[] {
  const trimmed = query.trim();
  if (!trimmed) {
    const all: Ranked<T>[] = [];
    for (let i = 0; i < values.length && all.length < limit; i++) all.push({ value: values[i] as T, score: 0 });
    return all;
  }
  const typos = options.typos === true;
  const hits: (Ranked<T> & { index: number })[] = [];
  const near: (Ranked<T> & { index: number })[] = [];
  for (let i = 0; i < values.length; i++) {
    const value = values[i] as T;
    const match = fuzzyMatch(trimmed, target(value), typos);
    if (!match) continue;
    if (match.near) near.push({ value, score: match.score, index: i, near: true });
    else hits.push({ value, score: match.score, index: i });
  }
  const order = (a: { score: number; index: number }, b: { score: number; index: number }): number => b.score - a.score || a.index - b.index;
  hits.sort(order);
  near.sort(order);
  const exact = hits.length > limit ? hits.slice(0, limit) : hits;
  const room = Math.max(0, limit - exact.length);
  return [...exact, ...(near.length > room ? near.slice(0, room) : near)].map(({ value, score, near: isNear }) => (isNear ? { value, score, near: true } : { value, score }));
}
