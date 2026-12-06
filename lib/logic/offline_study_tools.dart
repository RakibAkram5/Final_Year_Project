import '../data/remote/ai_text_service.dart';
import 'text_cleaner.dart';
import 'text_rank_summarizer.dart';
import 'tfidf_grader.dart';

/// Offline fallbacks used when the server has no AI configured. They are
/// purely extractive / lexical: every output sentence is copied from the
/// source text, so nothing can be invented.
class OfflineStudyTools {
  const OfflineStudyTools._();

  static final _definition = RegExp(
      r'^(.{3,60}?)\s+(is|are|was|were|means|refers to|is called|are called)\s+(.{8,})$',
      caseSensitive: false);

  /// TextRank summary + key points + revision questions built only from
  /// sentences found in [text], or null when the text is too noisy or short
  /// to summarize (so a blurred scan never produces a "summary").
  static StudySummary? summarize(String text) {
    final cleaned = TextCleaner.clean(text);
    if (!TextCleaner.isReadable(cleaned)) return null;
    final ranked = TextRankSummarizer.summarize(cleaned, maxSentences: 10);
    if (ranked.isEmpty) return null;
    final summary = ranked.take(4).join(' ');
    final keyPoints = ranked.take(6).toList();
    final questions = <({String question, String answer})>[];
    for (final s in ranked) {
      final sentence = s.trim().replaceAll(RegExp(r'[.۔]+$'), '');
      final m = _definition.firstMatch(sentence);
      if (m != null) {
        final subject = m.group(1)!.trim();
        final verb = m.group(2)!.toLowerCase();
        final q = verb.startsWith('is called') || verb.startsWith('are called')
            ? 'What is meant by "${m.group(3)!.trim()}"?'
            : '${verb == 'are' || verb == 'were' ? 'What are' : 'What is'} '
                '${subject[0].toLowerCase()}${subject.substring(1)}?';
        questions.add((question: q, answer: '$sentence.'));
      }
      if (questions.length >= 5) break;
    }
    // Every key point can be revised as "explain" with the source sentence as
    // the answer, when too few definitions were found.
    for (final s in ranked) {
      if (questions.length >= 3) break;
      if (questions.any((q) => q.answer.startsWith(s.trim()))) continue;
      final words = s.trim().split(RegExp(r'\s+'));
      if (words.length < 6) continue;
      questions.add((
        question: 'Explain: "${words.take(6).join(' ')}…"',
        answer: s.trim()
      ));
    }
    return StudySummary(
        summary: summary,
        keyPoints: keyPoints,
        revisionQuestions: questions,
        method: 'offline');
  }

  static final _word = RegExp(r'[\p{L}\p{N}]+', unicode: true);
  static Set<String> _content(String s) => _word
      .allMatches(s.toLowerCase())
      .map((m) => m[0]!)
      .where((w) => w.length >= 3)
      .toSet();

  /// Lexical grading: TF-IDF keyword similarity, combined with how much of the
  /// teacher's model answer vocabulary appears in the student answer. Flags
  /// mid-range or short answers for review. Not semantic.
  static GradeSuggestion grade({
    required List<String> keywords,
    required String answerKey,
    required double maxMarks,
    required String studentAnswer,
    required List<List<String>> corpusKeywordSets,
  }) {
    final answerWords = _content(studentAnswer);
    final keyWords = _content(answerKey);
    final keywordScore = keywords.isEmpty
        ? null
        : TfIdfGrader.score(
            keywords: keywords,
            answerText: studentAnswer.toLowerCase(),
            corpusKeywordSets: corpusKeywordSets);
    final keyRecall = keyWords.isEmpty
        ? null
        : keyWords.where(answerWords.contains).length / keyWords.length;
    final parts = [keywordScore, keyRecall].whereType<double>().toList();
    final score =
        parts.isEmpty ? 0.0 : parts.reduce((a, b) => a + b) / parts.length;
    final matched =
        keywords.where((k) => _content(k).any(answerWords.contains)).toList();
    final missing = keywords.where((k) => !matched.contains(k)).toList();
    final reasons = <String>[
      if (answerWords.length < 3)
        'The scanned answer is too short or unreadable.',
      if (score >= 0.3 && score <= 0.7)
        'The answer only partly matches the answer key.',
      'Offline keyword matching cannot judge meaning or paraphrases — '
          'grade this answer yourself.',
    ];
    final marks = (maxMarks * score * 2).round() / 2;
    return GradeSuggestion(
      suggestedMarks: marks.clamp(0, maxMarks).toDouble(),
      maxMarks: maxMarks,
      matchedKeywords: matched,
      missingKeywords: missing,
      confidence: 'low',
      needsReview: true,
      // A keyword count is only a hint: the teacher enters the marks.
      manualRequired: true,
      reviewReasons: reasons,
      feedback: missing.isEmpty
          ? 'All grading keywords were found in the answer.'
          : 'Key points not found in the answer: ${missing.join(', ')}.',
      method: 'offline-keyword',
    );
  }
}
