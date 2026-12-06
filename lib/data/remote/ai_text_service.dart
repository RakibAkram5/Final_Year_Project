import 'dart:convert';
import 'dart:typed_data';

import 'api_client.dart';

List<String> _strings(dynamic v) => (v as List? ?? const [])
    .map((e) => e.toString().trim())
    .where((e) => e.isNotEmpty)
    .toList();

List<Map<String, String>> _pairs(dynamic v, String a, String b) => [
      for (final e in (v as List? ?? const []))
        if (e is Map && e[a] != null && e[b] != null)
          {a: e[a].toString(), b: e[b].toString()}
    ];

/// A study summary. From the server's AI every item has been checked against
/// the document (dates must be written in it); the offline fallback is an
/// extractive TextRank summary and says so via [isAi].
class StudySummary {
  final String title;
  final String summary; // short summary (2-3 sentences)
  final List<String> detailedSummary;
  final List<String> keyPoints;
  final List<String> examNotes;
  final List<({String term, String definition})> definitions;
  final List<({String date, String detail})> dates;
  final List<({String question, String answer})> revisionQuestions;
  final int dropped; // AI items rejected as not supported by the document
  final String method; // 'huggingface' | 'gateway' | 'offline'
  final String? model;
  final bool truncated;

  const StudySummary({
    this.title = '',
    required this.summary,
    this.detailedSummary = const [],
    required this.keyPoints,
    this.examNotes = const [],
    this.definitions = const [],
    this.dates = const [],
    required this.revisionQuestions,
    this.dropped = 0,
    required this.method,
    this.model,
    this.truncated = false,
  });

  bool get isAi => method != 'offline';

  factory StudySummary.fromJson(Map res) => StudySummary(
        title: (res['title'] ?? '').toString(),
        summary: (res['short_summary'] ?? res['summary'] ?? '').toString(),
        detailedSummary: _strings(res['detailed_summary']),
        keyPoints: _strings(res['key_points']),
        examNotes: _strings(res['exam_notes']),
        definitions: [
          for (final d in _pairs(res['definitions'], 'term', 'definition'))
            (term: d['term']!, definition: d['definition']!)
        ],
        dates: [
          for (final d in _pairs(res['dates'], 'date', 'detail'))
            (date: d['date']!, detail: d['detail']!)
        ],
        revisionQuestions: [
          for (final q in _pairs(res['questions'] ?? res['revision_questions'],
              'question', 'answer'))
            (question: q['question']!, answer: q['answer']!)
        ],
        dropped: (res['dropped'] as num?)?.toInt() ?? 0,
        method: (res['provider'] ?? 'huggingface').toString(),
        model: res['model']?.toString(),
        truncated: res['truncated'] == true,
      );
}

/// A grading *suggestion* for one answer. Never published without teacher
/// approval; when [manualRequired] the teacher must enter the marks.
class GradeSuggestion {
  final double suggestedMarks;
  final double maxMarks;
  final String? verdict; // correct | partially_correct | incorrect | irrelevant
  final List<String> correctConcepts;
  final List<String> missingConcepts;
  final List<String> incorrectPoints;
  final String reasoning;

  /// What the confidence rests on: 'two-models' (a second AI model graded
  /// independently), 'single-model' (one model, not cross-checked) or 'rule'.
  final String confidenceBasis;
  final List<String> matchedKeywords;
  final List<String> missingKeywords;
  final String confidence; // high | medium | low
  final bool needsReview;
  final bool manualRequired;
  final List<String> reviewReasons;
  final String feedback;
  final String method; // 'semantic' | 'offline-keyword'
  final String? model;

  const GradeSuggestion({
    required this.suggestedMarks,
    required this.maxMarks,
    this.verdict,
    this.correctConcepts = const [],
    this.missingConcepts = const [],
    this.incorrectPoints = const [],
    this.reasoning = '',
    this.confidenceBasis = 'single-model',
    this.matchedKeywords = const [],
    this.missingKeywords = const [],
    required this.confidence,
    required this.needsReview,
    this.manualRequired = false,
    this.reviewReasons = const [],
    required this.feedback,
    required this.method,
    this.model,
  });

  bool get isSemantic => method == 'semantic';

  /// Honest label for the confidence chip, e.g.
  /// "Confidence: medium · single AI model, not cross-checked".
  String get confidenceLabel => switch (confidenceBasis) {
        'two-models' => 'Confidence: $confidence · two AI models agree',
        'rule' => 'Confidence: $confidence',
        _ => 'Confidence: $confidence · single AI model, not cross-checked',
      };

  factory GradeSuggestion.fromJson(Map res, double maxMarks) => GradeSuggestion(
        suggestedMarks: (res['suggested_marks'] as num?)?.toDouble() ?? 0,
        maxMarks: (res['max_marks'] as num?)?.toDouble() ?? maxMarks,
        verdict: res['verdict']?.toString(),
        correctConcepts: _strings(res['correct_concepts']),
        missingConcepts: _strings(res['missing_concepts']),
        incorrectPoints: _strings(res['incorrect_points']),
        reasoning: (res['reasoning'] ?? '').toString(),
        confidenceBasis: (res['confidence_basis'] ?? 'single-model').toString(),
        matchedKeywords: _strings(res['matched_keywords']),
        missingKeywords: _strings(res['missing_keywords']),
        confidence: (res['confidence'] ?? 'low').toString(),
        needsReview: res['needs_review'] != false,
        manualRequired: res['manual_required'] == true,
        reviewReasons: _strings(res['review_reasons']),
        feedback: (res['feedback'] ?? '').toString(),
        method: 'semantic',
        model: res['model']?.toString(),
      );

  /// The teacher's own marks: their decision, so no review is pending.
  GradeSuggestion withMarks(double marks) => GradeSuggestion(
      suggestedMarks: marks,
      maxMarks: maxMarks,
      verdict: verdict,
      correctConcepts: correctConcepts,
      missingConcepts: missingConcepts,
      incorrectPoints: incorrectPoints,
      reasoning: reasoning,
      confidenceBasis: confidenceBasis,
      matchedKeywords: matchedKeywords,
      missingKeywords: missingKeywords,
      confidence: confidence,
      needsReview: false,
      manualRequired: false,
      reviewReasons: reviewReasons,
      feedback: feedback,
      method: method,
      model: model);
}

/// Text of one image read by the server's vision model.
class AiOcrResult {
  final String text;
  final bool readable;
  final String? model;
  const AiOcrResult(this.text, this.readable, this.model);
}

/// Which AI capabilities the server has (no secrets).
class AiCapabilities {
  final bool summarize, grade, ocr, generate, semanticSimilarity;
  final String? chatModel, visionModel;
  const AiCapabilities({
    this.summarize = false,
    this.grade = false,
    this.ocr = false,
    this.generate = false,
    this.semanticSimilarity = false,
    this.chatModel,
    this.visionModel,
  });
  static const none = AiCapabilities();
}

/// Client for `/api/v2/ai/*`. Methods return `null` on failure and set
/// [lastErrorCode] / [lastFallbackReason] so the screen can say exactly what
/// happened: `AI_NOT_CONFIGURED` (offline tools may be used, labelled as
/// such), `UNREADABLE` (nothing should be generated) or a provider error
/// (show it and offer a retry). Nothing is invented on the client.
class AiTextService {
  final ApiClient _api;
  AiTextService({ApiClient? api}) : _api = api ?? ApiClient();

  /// Why the last call failed (null when it succeeded).
  String? lastFallbackReason;

  /// The server's error code for the last failure, e.g. `AI_NOT_CONFIGURED`,
  /// `UNREADABLE`, `AI_RATE_LIMITED`, `AI_QUOTA`, `AI_TIMEOUT`, `NETWORK`.
  String? lastErrorCode;

  bool get lastFailureWasNotConfigured => lastErrorCode == 'AI_NOT_CONFIGURED';

  static AiCapabilities? _cachedStatus;
  static DateTime? _cachedAt;

  /// Clears the cached capabilities (tests, or after sign-in changes).
  static void resetStatusCache() {
    _cachedStatus = null;
    _cachedAt = null;
  }

  /// The server's AI capabilities (cached for 5 minutes; none on error).
  Future<AiCapabilities> status() async {
    final at = _cachedAt;
    if (_cachedStatus != null &&
        at != null &&
        DateTime.now().difference(at) < const Duration(minutes: 5)) {
      return _cachedStatus!;
    }
    try {
      final res =
          await _api.get('/ai/status', timeout: const Duration(seconds: 15));
      if (res is! Map) return AiCapabilities.none;
      _cachedStatus = AiCapabilities(
        summarize: res['summarize'] == true,
        grade: res['grade'] == true,
        ocr: res['ocr'] == true,
        generate: res['generate'] == true,
        semanticSimilarity: res['semantic_similarity'] == true,
        chatModel: res['chat_model']?.toString(),
        visionModel: res['vision_model']?.toString(),
      );
      _cachedAt = DateTime.now();
      return _cachedStatus!;
    } catch (_) {
      return AiCapabilities.none;
    }
  }

  static const timeoutMessage = 'Request timed out, please try again.';
  static const tooLargeMessage =
      'Document too large. Please upload a shorter document or split it into parts.';

  /// The message shown for an AI error code (shared by every AI screen).
  static String friendlyError(String? code, String message) => switch (code) {
        'UNREADABLE' => message,
        'AI_TIMEOUT' || 'TIMEOUT' => timeoutMessage,
        'DOCUMENT_TOO_LARGE' =>
          message.startsWith('Document too large') ? message : tooLargeMessage,
        'AI_RATE_LIMITED' =>
          'The AI service is busy right now. Please try again in a minute.',
        'AI_QUOTA' =>
          'The AI service has reached its usage limit. Please try again later.',
        'NETWORK' =>
          'Could not reach the AI service. Check the connection and try again.',
        _ => 'The AI service failed: $message',
      };

  void _fail(Object e, String notConfigured) {
    if (e is ApiException) {
      lastErrorCode = e.statusCode == 501
          ? 'AI_NOT_CONFIGURED'
          : (e.code ?? (e.statusCode == null ? 'NETWORK' : 'AI_ERROR'));
      lastFallbackReason = lastErrorCode == 'AI_NOT_CONFIGURED'
          ? notConfigured
          : friendlyError(lastErrorCode, e.message);
    } else {
      lastErrorCode = 'NETWORK';
      lastFallbackReason =
          'Could not reach the AI service. Check the connection and try again.';
    }
  }

  void _ok() {
    lastFallbackReason = null;
    lastErrorCode = null;
  }

  /// Text of an image (JPEG/PNG bytes) via the server's vision model.
  Future<AiOcrResult?> ocrImage(Uint8List bytes,
      {String mime = 'image/jpeg'}) async {
    try {
      final res = await _api.post(
          '/ai/ocr', {'image': 'data:$mime;base64,${base64Encode(bytes)}'},
          timeout: const Duration(seconds: 65));
      if (res is! Map) throw ApiException('Unexpected OCR response.');
      _ok();
      return AiOcrResult((res['text'] ?? '').toString(),
          res['readable'] == true, res['model']?.toString());
    } catch (e) {
      _fail(e, 'AI text recognition is not enabled on the server.');
      return null;
    }
  }

  Future<StudySummary?> summarize(String text,
      {String language = 'auto', String? fileName}) async {
    try {
      final res = await _api.post(
          '/ai/summarize',
          {
            'text': text,
            'language': language,
            if (fileName != null) 'fileName': fileName,
          },
          timeout: const Duration(seconds: 290));
      if (res is! Map) throw ApiException('Unexpected summary response.');
      _ok();
      return StudySummary.fromJson(res);
    } catch (e) {
      _fail(e, 'AI summarization is not enabled on the server.');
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
      if (res is! Map) throw ApiException('Unexpected grading response.');
      _ok();
      return GradeSuggestion.fromJson(res, maxMarks);
    } catch (e) {
      _fail(e, 'Semantic AI grading is not enabled on the server.');
      return null;
    }
  }
}
