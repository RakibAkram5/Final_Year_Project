import '../models/quiz_model.dart';
import '../models/quiz_submission_model.dart';
import '../models/test_mark_model.dart';
import '../exam/curriculum_bank.dart';
import 'ai_text_service.dart';
import 'api_client.dart';
import 'live_query.dart';

/// Quizzes and test marks over REST (`/quizzes`, `/quizzes/marks`).
///
/// Streams re-fetch after any local quiz/mark change and deliver failures
/// as stream errors rather than empty lists.
class QuizService {
  final ApiClient _api = ApiClient();

  List<QuizModel> _quizzes(dynamic res) => (res as List)
      .map((item) => QuizModel.fromMap(
          (item['id'] ?? '').toString(), Map<String, dynamic>.from(item)))
      .toList();

  List<TestMarkModel> _marks(dynamic res) => (res as List)
      .map((item) => TestMarkModel.fromMap(
          (item['id'] ?? '').toString(), Map<String, dynamic>.from(item)))
      .toList();

  Future<QuizModel> createQuiz(QuizModel quiz) async {
    final res = await _api.post('/quizzes', {
      'classId': quiz.classId,
      'classLabel': quiz.classLabel,
      'title': quiz.title,
      'subject': quiz.subject,
      'month': quiz.month,
      'session': quiz.session,
      'chapter': quiz.chapter,
      'difficulty': quiz.difficulty,
      'testDate': quiz.testDate.toUtc().toIso8601String(),
      'totalMarks': quiz.totalMarks.round(),
      'instructions': quiz.instructions,
      'questions': quiz.questions.map((q) => q.toMap()).toList(),
      // Exam-paper layout + teacher answer key. Backend persists it into the
      // Quiz.paperMeta JSON column when present; older backends ignore it and
      // the paper still saves (layout then falls back to type-grouping on
      // reopen).
      'paperMeta': quiz.paperMeta,
      // Online attempt settings (ignored by backends that predate them).
      'attemptMode': quiz.attemptMode,
      'availableFrom': quiz.availableFrom?.toUtc().toIso8601String(),
      'availableUntil': quiz.availableUntil?.toUtc().toIso8601String(),
      'durationMinutes': quiz.durationMinutes,
    });
    DataChanges.notify(DataTopics.quizzes);
    return QuizModel.fromMap(
        (res['id'] ?? '').toString(), Map<String, dynamic>.from(res as Map));
  }

  /// AI question generation from the server (validated items, see
  /// `aiQuestionService.js`). Never throws: failures come back in
  /// [AiPaperItems.errorCode] / [AiPaperItems.message] so the screen can say
  /// what happened instead of silently switching generators.
  Future<AiPaperItems> aiGenerateItems({
    required String subject,
    required String classLabel,
    required List<String> chapters,
    required String difficulty,
    required int mcqCount,
    required int shortCount,
    required int longCount,
    double marksPerMcq = 1,
    double marksPerShort = 2,
    double marksPerLong = 8,
    String language = 'en',
    String? sourceText,
  }) async {
    try {
      final res = await _api.post(
          '/quizzes/ai-generate',
          {
            if (sourceText != null && sourceText.trim().isNotEmpty)
              'sourceText': sourceText,
            'subject': subject,
            'classLabel': classLabel,
            'chapters': chapters,
            'difficulty': difficulty,
            'language': language,
            'mcqCount': mcqCount,
            'shortCount': shortCount,
            'longCount': longCount,
            'marksPerMcq': marksPerMcq,
            'marksPerShort': marksPerShort,
            'marksPerLong': marksPerLong,
          },
          timeout: const Duration(seconds: 290));
      final items = (res is Map ? res['items'] : null) as List?;
      if (items == null) {
        return const AiPaperItems.failed(
            'AI_ERROR', 'The AI service returned an unexpected response.');
      }
      final report = res is Map && res['report'] is Map
          ? Map<String, dynamic>.from(res['report'] as Map)
          : const <String, dynamic>{};
      return AiPaperItems(
        items: items
            .whereType<Map>()
            .map((m) => bankItemFromJson(Map<String, dynamic>.from(m)))
            .whereType<BankItem>()
            .toList(),
        report: report,
        model: res is Map ? res['model']?.toString() : null,
      );
    } on ApiException catch (e) {
      if (e.statusCode == 501) {
        return const AiPaperItems.failed(
            'AI_NOT_CONFIGURED', 'AI generation is not enabled on the server.');
      }
      final code = e.code ?? (e.statusCode == null ? 'NETWORK' : 'AI_ERROR');
      return AiPaperItems.failed(
          code, AiTextService.friendlyError(code, e.message));
    } catch (_) {
      return const AiPaperItems.failed('NETWORK',
          'Could not reach the AI service. Check the connection and try again.');
    }
  }

  /// One validated server item as a [BankItem]. MCQs without a valid answer
  /// key are rejected (never defaulted to option A). The teacher-only answer
  /// keeps the MCQ explanation and the long-question marking scheme.
  static BankItem? bankItemFromJson(Map<String, dynamic> m) {
    final typeStr = (m['type'] ?? '').toString();
    final type =
        QuestionType.values.where((t) => t.name == typeStr).firstOrNull;
    if (type == null) return null;
    final text = (m['text'] ?? '').toString().trim();
    if (text.isEmpty) return null;
    final options = (m['options'] as List?)?.map((e) => e.toString()).toList();
    final correct = (m['correctIndex'] as num?)?.toInt();
    if (type == QuestionType.mcq &&
        (options == null ||
            options.length != 4 ||
            correct == null ||
            correct < 0 ||
            correct > 3)) {
      return null;
    }
    var answer = (m['answer'] ?? '').toString().trim();
    final explanation = (m['explanation'] ?? '').toString().trim();
    if (type == QuestionType.mcq) {
      answer = '${String.fromCharCode(65 + correct!)}) ${options![correct]}'
          '${explanation.isEmpty ? '' : '\nExplanation: $explanation'}';
    }
    final scheme = (m['markingScheme'] as List?)
            ?.whereType<Map>()
            .where((p) => p['point'] != null && p['marks'] is num)
            .map((p) =>
                '• ${p['point']} (${_fmtMarks((p['marks'] as num).toDouble())} marks)')
            .toList() ??
        const <String>[];
    if (type == QuestionType.long && scheme.isNotEmpty) {
      answer = '$answer\n\nMarking scheme:\n${scheme.join('\n')}';
    }
    if (type != QuestionType.mcq && answer.isEmpty) return null;
    return BankItem(
      type: type,
      chapter: (m['chapter'] ?? '').toString(),
      text: text,
      options: type == QuestionType.mcq ? options : null,
      correctIndex: type == QuestionType.mcq ? correct : null,
      answer: answer,
      keywords: (m['keywords'] as List?)?.map((e) => e.toString()).toList() ??
          const [],
      difficulty: ['Easy', 'Medium', 'Hard'].contains(m['difficulty'])
          ? m['difficulty'].toString()
          : 'Medium',
    );
  }

  static String _fmtMarks(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1);

  Future<void> updateQuestions(
      String quizId, List<QuizQuestion> questions) async {
    await _api.put('/quizzes/$quizId/questions', {
      'questions': questions.map((q) => q.toMap()).toList(),
    });
    DataChanges.notify(DataTopics.quizzes);
  }

  Future<QuizModel> getQuiz(String quizId) async => QuizModel.fromMap(quizId,
      Map<String, dynamic>.from(await _api.get('/quizzes/$quizId') as Map));

  Stream<List<QuizModel>> watchQuizzesByClass(
          String classId, String academyId) =>
      liveQuery(
          DataTopics.quizzes,
          () async => _quizzes(await _api
              .get('/quizzes?classId=${Uri.encodeComponent(classId)}')));

  Stream<List<QuizModel>> watchQuizzesForClasses(
      List<String> classIds, String academyId) {
    final wanted = classIds.toSet();
    return liveQuery(DataTopics.quizzes, () async {
      // The server already limits the list to classes the caller may see.
      final all = _quizzes(await _api.get('/quizzes'));
      return all.where((q) => wanted.contains(q.classId)).toList();
    });
  }

  Future<void> deleteQuiz(String quizId, String academyId) async {
    await _api.delete('/quizzes/$quizId');
    DataChanges.notify(DataTopics.quizzes);
    DataChanges.notify(DataTopics.marks);
  }

  Future<void> saveTestMark(TestMarkModel mark) async {
    await _api.post('/quizzes/marks', {
      'quizId': mark.quizId,
      'studentId': mark.studentId,
      'marksObtained': mark.marksObtained,
      'teacherFeedback': mark.teacherFeedback,
    });
    DataChanges.notify(DataTopics.marks);
  }

  Stream<List<TestMarkModel>> watchStudentMarks(
          String studentId, String academyId) =>
      liveQuery(
          DataTopics.marks,
          () async =>
              _marks(await _api.get('/quizzes/marks/student/$studentId')));

  Future<List<TestMarkModel>> getAllAcademyMarks(String academyId,
      {String? month}) async {
    final path = month == null || month.isEmpty
        ? '/quizzes/marks/academy'
        : '/quizzes/marks/academy?month=${Uri.encodeComponent(month)}';
    return _marks(await _api.get(path));
  }

  /// Saves every mark; stops at the first failure and reports how many
  /// were saved so the caller never shows a false "all saved".
  Future<void> uploadBulkMarks(List<TestMarkModel> marks) async {
    var saved = 0;
    try {
      for (final m in marks) {
        await _api.post('/quizzes/marks', {
          'quizId': m.quizId,
          'studentId': m.studentId,
          'marksObtained': m.marksObtained,
          'teacherFeedback': m.teacherFeedback,
        });
        saved++;
      }
    } catch (e) {
      throw ApiException(
          'Saved $saved of ${marks.length} marks before an error: $e');
    } finally {
      if (saved > 0) DataChanges.notify(DataTopics.marks);
    }
  }

  Future<void> deleteMark(String markId, String academyId) async {
    await _api.delete('/quizzes/marks/$markId');
    DataChanges.notify(DataTopics.marks);
  }

  Stream<List<TestMarkModel>> watchMarksByQuiz(
          String quizId, String academyId) =>
      liveQuery(DataTopics.marks,
          () async => _marks(await _api.get('/quizzes/marks/quiz/$quizId')));

  Stream<List<TestMarkModel>> watchClassMarks(
          String classId, String academyId) =>
      liveQuery(DataTopics.marks,
          () async => _marks(await _api.get('/quizzes/marks/class/$classId')));

  // --- Online attempts -----------------------------------------------------

  QuizSubmission _submission(dynamic res) =>
      QuizSubmission.fromMap(Map<String, dynamic>.from(res as Map));

  /// Starts (or resumes) the signed-in student's attempt.
  Future<QuizSubmission> startAttempt(String quizId) async =>
      _submission(await _api.post('/quizzes/$quizId/attempt', {}));

  /// Autosaves answers while the attempt is in progress.
  Future<QuizSubmission> saveAnswers(
      String quizId, List<QuizAnswer> answers) async {
    return _submission(await _api.put('/quizzes/$quizId/attempt/answers', {
      'answers': answers.map((a) => a.toPayload()).toList(),
    }));
  }

  /// Finalises the attempt. Safe to retry: a second call returns the
  /// already-graded submission unchanged.
  Future<QuizSubmission> submitAttempt(
      String quizId, List<QuizAnswer> answers) async {
    final res = await _api.post('/quizzes/$quizId/attempt/submit', {
      'answers': answers.map((a) => a.toPayload()).toList(),
    });
    DataChanges.notify(DataTopics.quizSubmissions);
    DataChanges.notify(DataTopics.marks);
    return _submission(res);
  }

  /// The attempt for [studentId] (own attempt when null). Returns null when
  /// the student has not started this quiz.
  Future<QuizSubmission?> getAttempt(String quizId, {String? studentId}) async {
    try {
      final suffix = studentId == null
          ? ''
          : '?studentId=${Uri.encodeQueryComponent(studentId)}';
      return _submission(await _api.get('/quizzes/$quizId/attempt$suffix'));
    } on ApiException catch (e) {
      if (e.statusCode == 404) return null;
      rethrow;
    }
  }

  /// Teacher/admin: every submission for a quiz, refreshed on changes.
  Stream<List<QuizSubmission>> watchSubmissions(String quizId) => liveQuery(
      DataTopics.quizSubmissions,
      () async => ((await _api.get('/quizzes/$quizId/submissions')) as List)
          .map((e) => _submission(e))
          .toList());

  /// Teacher/admin: award marks for written answers (and an optional note).
  Future<QuizSubmission> gradeSubmission(
    String quizId,
    String submissionId, {
    required Map<String, double> marksByQuestion,
    String? teacherNote,
  }) async {
    final res =
        await _api.put('/quizzes/$quizId/submissions/$submissionId/grade', {
      'marks': marksByQuestion.entries
          .map((e) => {'questionId': e.key, 'marksAwarded': e.value})
          .toList(),
      if (teacherNote != null) 'teacherNote': teacherNote,
    });
    DataChanges.notify(DataTopics.quizSubmissions);
    DataChanges.notify(DataTopics.marks);
    return _submission(res);
  }
}

/// Items from the AI question generator, or why there are none.
class AiPaperItems {
  final List<BankItem> items;

  /// Server report: requested / produced counts per type, rejected items by
  /// reason, whether the questions were grounded in uploaded material.
  final Map<String, dynamic> report;
  final String? model;
  final String? errorCode; // AI_NOT_CONFIGURED, AI_QUOTA, NETWORK, …
  final String? message;

  const AiPaperItems({required this.items, this.report = const {}, this.model})
      : errorCode = null,
        message = null;
  const AiPaperItems.failed(this.errorCode, this.message)
      : items = const [],
        report = const {},
        model = null;

  bool get ok => errorCode == null && items.isNotEmpty;
  bool get notConfigured => errorCode == 'AI_NOT_CONFIGURED';

  int produced(String type) =>
      ((report['produced'] as Map?)?[type] as num?)?.toInt() ?? 0;
  int requested(String type) =>
      ((report['requested'] as Map?)?[type] as num?)?.toInt() ?? 0;
  bool get groundedInSource => report['grounded_in_source'] == true;
}
