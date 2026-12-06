/// OCR text clean-up and a readability check — the same rules the server
/// applies before AI processing (`aiTextService.cleanText` / `readability`),
/// so offline results get the same protection against scan noise.
class TextCleaner {
  const TextCleaner._();

  static final _letterOrDigit = RegExp(r'[\p{L}\p{N}]', unicode: true);
  static final _letter = RegExp(r'\p{L}', unicode: true);
  static final _wordSplit = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
  static final _wordish = RegExp(r"^\p{L}[\p{L}'-]*$", unicode: true);

  static const _stop = {
    'the',
    'and',
    'but',
    'for',
    'with',
    'from',
    'are',
    'was',
    'were',
    'been',
    'this',
    'that',
    'these',
    'those',
    'they',
    'them',
    'his',
    'her',
    'their',
    'not',
    'does',
    'did',
    'can',
    'could',
    'will',
    'would',
    'should',
    'may',
    'has',
    'have',
    'had',
    'than',
    'then',
    'into',
    'about',
    'also',
    'which',
    'who',
    'what',
    'when',
    'where',
    'why',
    'how',
    'all',
    'any',
    'each',
  };

  /// Unifies quotes/dashes, re-joins words hyphenated across lines, drops
  /// lines that are mostly symbols and repeated running headers. Line breaks
  /// are kept, so table rows and list items are never merged.
  static String clean(String raw) {
    var text = raw
        .replaceAll(RegExp('[‘’‚′]'), "'")
        .replaceAll(RegExp('[“”„″]'), '"')
        .replaceAll(RegExp('[–—−]'), '-')
        .replaceAll(' ', ' ')
        .replaceAll(RegExp(r'\r\n?'), '\n');
    text = text.replaceAllMapped(
        RegExp(r'(\p{L})-\n(\p{Ll})', unicode: true), (m) => '${m[1]}${m[2]}');
    final seen = <String, int>{};
    final lines = <String>[];
    for (final rawLine in text.split('\n')) {
      final line = rawLine.replaceAll(RegExp(r'[ \t]+'), ' ').trim();
      if (line.isEmpty) {
        if (lines.isNotEmpty && lines.last.isNotEmpty) lines.add('');
        continue;
      }
      final letters = _letterOrDigit.allMatches(line).length;
      if (letters == 0 || (line.length >= 4 && letters / line.length < 0.4)) {
        continue;
      }
      final key = line.toLowerCase();
      seen[key] = (seen[key] ?? 0) + 1;
      if (seen[key]! > 2 && line.length < 80) continue;
      lines.add(line);
    }
    return lines.join('\n').replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
  }

  static List<String> contentWords(String text) => text
      .toLowerCase()
      .split(_wordSplit)
      .where((w) => w.length >= 3 && !_stop.contains(w))
      .toList();

  /// Enough real words to work from (not a blurred photo's noise).
  static bool isReadable(String text) {
    final words = contentWords(text);
    if (words.length < 12) return false;
    final visible = text.replaceAll(RegExp(r'\s'), '').length;
    if (visible == 0) return false;
    final letters = _letter.allMatches(text).length;
    final wordish =
        words.where((w) => _wordish.hasMatch(w) && w.length <= 20).length;
    return letters / visible >= 0.55 && wordish / words.length >= 0.6;
  }
}
