import 'api_client.dart';

/// Result of the server-side (Hugging Face) summarizer. Every sentence has
/// already been checked against the source text by the backend.
class StudySummary {
  final String summary;
  final List<String> keyPoints;
  final List<({String question, String answer})> revisionQuestions;
  final int dropped; // model sentences rejected as not supported by the notes
  final String method; // 'huggingface' | 'offline'
  const StudySummary({
    required this.summary,
    required this.keyPoints,
    required this.revisionQuestions,
    this.dropped = 0,
    required this.method,
  });
}

/// A grading *suggestion* for one answer. Never published without teacher
/// approval.
class GradeSuggestion {
  final double suggestedMarks;
  final double maxMarks;
  final double? similarity;
  final List<String> matchedKeywords;
  final List<String> missingKeywords;
  final String confidence; // high | medium | low
  final bool needsReview;
  final List<String> reviewReasons;
  final String feedback;
  final String method; // 'semantic' | 'offline-keyword'
  const GradeSuggestion({
    required this.suggestedMarks,
    required this.maxMarks,
    this.similarity,
    this.matchedKeywords = const [],
    this.missingKeywords = const [],
    required this.confidence,
    required this.needsReview,
    this.reviewReasons = const [],
    required this.feedback,
    required this.method,
  });

  GradeSuggestion withMarks(double marks) => GradeSuggestion(
      suggestedMarks: marks,
      maxMarks: maxMarks,
      similarity: similarity,
      matchedKeywords: matchedKeywords,
      missingKeywords: missingKeywords,
      confidence: confidence,
      needsReview: needsReview,
      reviewReasons: reviewReasons,
      feedback: feedback,
      method: method);
}

/// Client for `/api/v2/ai/*`. Methods return `null` when the server has no
/// AI configured (HTTP 501) or the AI call fails, so callers use their
/// offline algorithm and label the result as offline. Nothing is invented on
/// the client.
class AiTextService {
  final ApiClient _api;
  AiTextService({ApiClient? api}) : _api = api ?? ApiClient();

  /// Why the last call fell back to offline (null when it did not).
  String? lastFallbackReason;

  Future<StudySummary?> summarize(String text,
      {String language = 'auto'}) async {
    lastFallbackReason = null;
    try {
      final res = await _api.post(
          '/ai/summarize', {'text': text, 'language': language},
          timeout: const Duration(seconds: 45));
      if (res is! Map) return null;
      final questions = <({String question, String answer})>[];
      for (final q in (res['revision_questions'] as List? ?? const [])) {
        if (q is Map && q['question'] != null && q['answer'] != null) {
          questions.add((
            question: q['question'].toString(),
            answer: q['answer'].toString()
          ));
        }
      }
      return StudySummary(
        summary: (res['summary'] ?? '').toString(),
        keyPoints: (res['key_points'] as List? ?? const [])
            .map((e) => e.toString())
            .toList(),
        revisionQuestions: questions,
        dropped: (res['dropped'] as num?)?.toInt() ?? 0,
        method: 'huggingface',
      );
    } on ApiException catch (e) {
      lastFallbackReason = e.statusCode == 501
          ? 'AI summarization is not enabled on the server.'
          : 'The AI service is unavailable (${e.message}).';
      return null;
    } catch (e) {
      lastFallbackReason = 'The AI service is unavailable.';
      return null;
    }
  }

  Future<GradeSuggestion?> grade({
    required String question,
    required String answerKey,
    required List<String> keywords,
    required double maxMarks,
    required String studentAnswer,
  }) async {
    lastFallbackReason = null;
    try {
      final res = await _api.post(
          '/ai/grade',
          {
            'question': question,
            'answerKey': answerKey,
            'keywords': keywords,
            'maxMarks': maxMarks,
            'studentAnswer': studentAnswer,
          },
          timeout: const Duration(seconds: 45));
      if (res is! Map) return null;
      List<String> strings(dynamic v) =>
          (v as List? ?? const []).map((e) => e.toString()).toList();
      return GradeSuggestion(
        suggestedMarks: (res['suggested_marks'] as num?)?.toDouble() ?? 0,
        maxMarks: (res['max_marks'] as num?)?.toDouble() ?? maxMarks,
        similarity: (res['similarity'] as num?)?.toDouble(),
        matchedKeywords: strings(res['matched_keywords']),
        missingKeywords: strings(res['missing_keywords']),
        confidence: (res['confidence'] ?? 'low').toString(),
        needsReview: res['needs_review'] != false,
        reviewReasons: strings(res['review_reasons']),
        feedback: (res['feedback'] ?? '').toString(),
        method: 'semantic',
      );
    } on ApiException catch (e) {
      lastFallbackReason = e.statusCode == 501
          ? 'Semantic AI grading is not enabled on the server.'
          : 'The AI service is unavailable (${e.message}).';
      return null;
    } catch (_) {
      lastFallbackReason = 'The AI service is unavailable.';
      return null;
    }
  }
}
