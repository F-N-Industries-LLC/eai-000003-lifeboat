namespace Lifeboat.Core.Search;

/// <summary>
/// Fuzzy matching for the command bar (F7), meeting the rules in shared/schema/README.md: every
/// word of the query must be a case-insensitive subsequence of the title or of the address; a word
/// found whole ranks above one found as scattered letters; a word found at the start of a word
/// ranks above one found in the middle of a word.
/// </summary>
public static class Fuzzy
{
    private const int Substring = 1000;
    private const int WordStartBonus = 300;
    private const int ScatteredMax = 800;
    private const int PhraseBonus = 2000;
    private const int AddressPenalty = 20;

    /// <summary>Split a query into its words, lower-cased.</summary>
    public static string[] Words(string query) =>
        query.ToLowerInvariant().Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);

    /// <summary>
    /// The score of a candidate, or 0 when it does not match. Higher is better.
    /// </summary>
    /// <param name="words">The query's words, lower-cased (see <see cref="Words"/>).</param>
    /// <param name="phrase">The words joined by single spaces.</param>
    /// <param name="title">The candidate's title, lower-cased.</param>
    /// <param name="address">The candidate's address, lower-cased.</param>
    public static int Score(ReadOnlySpan<string> words, string phrase, string title, string address)
    {
        if (words.Length == 0) return 0;
        var total = 0;
        foreach (var word in words)
        {
            var inTitle = ScoreWord(word, title);
            var inAddress = ScoreWord(word, address);
            if (inAddress > 0) inAddress -= AddressPenalty;
            var best = Math.Max(inTitle, inAddress);
            if (best <= 0) return 0;
            total += best;
        }
        if (words.Length > 1)
        {
            var at = title.IndexOf(phrase, StringComparison.Ordinal);
            if (at >= 0) total += PhraseBonus + (IsWordStart(title, at) ? WordStartBonus : 0);
        }
        return total;
    }

    /// <summary>A word must have this many letters before a typing mistake in it is forgiven.</summary>
    public const int MinTypoLength = 4;
    private const int NearWord = 40;

    /// <summary>
    /// The score of a candidate and whether it needed a typing mistake forgiven (X6). A word of four
    /// or more letters that is not a subsequence of the title or address still matches when one edit
    /// (a letter wrong, missing, extra, or two neighbours swapped) makes it a substring at a word
    /// start. A near match always ranks below every exact one: order by <c>Near</c> first.
    /// </summary>
    public static (int Score, bool Near) Match(ReadOnlySpan<string> words, string phrase, string title, string address, bool typos = true)
    {
        if (words.Length == 0) return (0, false);
        var total = 0;
        var near = false;
        foreach (var word in words)
        {
            var inTitle = ScoreWord(word, title);
            var inAddress = ScoreWord(word, address);
            if (inAddress > 0) inAddress -= AddressPenalty;
            var best = Math.Max(inTitle, inAddress);
            if (best <= 0)
            {
                if (!typos || word.Length < MinTypoLength) return (0, false);
                var at = NearWordAt(word, title);
                var penalty = 0;
                if (at < 0)
                {
                    at = NearWordAt(word, address);
                    penalty = AddressPenalty;
                }
                if (at < 0) return (0, false);
                best = NearWord - Math.Min(at, 15) - penalty;
                near = true;
            }
            total += best;
        }
        if (!near && words.Length > 1)
        {
            var at = title.IndexOf(phrase, StringComparison.Ordinal);
            if (at >= 0) total += PhraseBonus + (IsWordStart(title, at) ? WordStartBonus : 0);
        }
        return (Math.Max(total, 1), near);
    }

    /// <summary>
    /// Where one edit makes the word a substring of the text at a word start, or -1. The four edits:
    /// one letter wrong, one letter too many, one letter missing, two neighbours swapped.
    /// </summary>
    public static int NearWordAt(string word, string text)
    {
        var w = word.AsSpan();
        for (var start = 0; start < text.Length; start++)
        {
            if (!IsWordStart(text, start)) continue;
            var t = text.AsSpan(start);
            var k = w.CommonPrefixLength(t);
            if (k == w.Length) return start; // Whole: not a mistake at all.
            var afterWord = w[(k + 1)..];
            // One letter wrong: the rest lines up one further on in both.
            if (k + 1 <= t.Length && t[(k + 1)..].StartsWith(afterWord)) return start;
            // One letter too many in the word: drop it.
            if (t[k..].StartsWith(afterWord)) return start;
            // One letter missing from the word: the text has it.
            if (k + 1 <= t.Length && t[(k + 1)..].StartsWith(w[k..])) return start;
            // Two neighbours swapped.
            if (k + 1 < w.Length && k + 1 < t.Length && w[k] == t[k + 1] && w[k + 1] == t[k] && t[(k + 2)..].StartsWith(w[(k + 2)..])) return start;
        }
        return -1;
    }

    /// <summary>Convenience for one-off use and tests: scores a query against a title and address as typed.</summary>
    public static int Score(string query, string title, string address)
    {
        var words = Words(query);
        return Score(words, string.Join(' ', words), title.ToLowerInvariant(), address.ToLowerInvariant());
    }

    private static int ScoreWord(string word, string text)
    {
        if (text.Length == 0 || word.Length > text.Length) return 0;

        // Whole, somewhere: prefer an occurrence at a word start, then the earliest.
        var first = text.IndexOf(word, StringComparison.Ordinal);
        if (first >= 0)
        {
            for (var at = first; at >= 0; at = at + 1 < text.Length ? text.IndexOf(word, at + 1, StringComparison.Ordinal) : -1)
                if (IsWordStart(text, at))
                    return Substring + WordStartBonus + (at == 0 ? 100 : 0) - Math.Min(at, 50);
            return Substring - Math.Min(first, 50);
        }

        // Scattered letters, in order.
        var score = 100;
        var position = 0;
        var previous = -2;
        foreach (var c in word)
        {
            var found = text.IndexOf(c, position);
            if (found < 0) return 0;
            if (found == previous + 1) score += 15;
            else score -= Math.Min(found - previous - 1, 10);
            if (IsWordStart(text, found)) score += 30;
            previous = found;
            position = found + 1;
        }
        return Math.Clamp(score, 1, ScatteredMax);
    }

    private static bool IsWordStart(string text, int index) => index == 0 || !char.IsLetterOrDigit(text[index - 1]);
}
