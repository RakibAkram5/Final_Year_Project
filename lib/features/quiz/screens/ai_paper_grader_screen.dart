import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/theme_extensions.dart';
import '../../../data/models/quiz_model.dart';
import '../../../data/models/test_mark_model.dart';
import '../../../data/models/class_entity.dart';
import '../../../data/remote/ai_text_service.dart';
import '../../ocr/services/document_text_extractor.dart';
import '../../../logic/offline_study_tools.dart';
import '../../../logic/quiz_provider.dart';
import '../../../logic/class_provider.dart';
import '../../../logic/session_provider.dart';
import '../../../widgets/gradient_background.dart';
import '../../../widgets/responsive/responsive_row.dart';
import '../../../widgets/app_widgets.dart';

/// Grades short/long answers from a scanned answer sheet.
///
/// Pipeline: answer-sheet upload → text extraction ([DocumentTextExtractor]:
/// the server's AI vision model, which reads handwriting, or on-device OCR)
/// → semantic AI evaluation against the expected answer (rubric marks,
/// concepts found and missing, feedback, and a confidence level that says
/// whether one AI model or two independent models stand behind it) → teacher review → approval → publish.
///
/// Every score is a suggestion. Medium confidence is highlighted for review;
/// low confidence (or no AI) requires the teacher to enter the marks; the
/// teacher approves each answer and confirms before marks are published.
/// Marks are never published automatically.
class AiPaperGraderScreen extends StatefulWidget {
  final QuizModel quiz;
  final DocumentTextExtractor? extractor;
  final AiTextService? ai;
  const AiPaperGraderScreen(
      {super.key, required this.quiz, this.extractor, this.ai});

  @override
  State<AiPaperGraderScreen> createState() => AiPaperGraderScreenState();
}

class AiPaperGraderScreenState extends State<AiPaperGraderScreen> {
  String? _selectedStudentId;
  String? _selectedStudentName;
  bool _isProcessing = false;

  // Grading state
  final Map<String, double> _suggestedMarks = {}; // questionId: suggestedScore
  final Map<String, String> _extractedText = {}; // questionId: text
  final Map<String, GradeSuggestion> _suggestions = {}; // AI/offline detail
  final Set<String> _approved = {}; // questions the teacher has approved
  late List<QuizQuestion> _questions;
  late final AiTextService _ai = widget.ai ?? AiTextService();
  late final DocumentTextExtractor _extractor =
      widget.extractor ?? DocumentTextExtractor(ai: _ai);

  @override
  void initState() {
    super.initState();
    _questions = List.of(widget.quiz.questions);
  }

  @override
  void dispose() {
    if (widget.extractor == null) _extractor.dispose();
    super.dispose();
  }

  bool get _allApproved =>
      _suggestedMarks.keys.every((id) => _approved.contains(id));

  @override
  Widget build(BuildContext context) {
    final classProv = context.watch<ClassProvider>();
    final clsList =
        classProv.classes.where((c) => c.id == widget.quiz.classId).toList();

    if (clsList.isEmpty) {
      return Scaffold(
          appBar: AppBar(),
          body: const Center(child: Text("Class data not found.")));
    }
    final cls = clsList.first;

    return Scaffold(
      appBar: AppBar(
        title: const Text('AI Smart Grader',
            style: TextStyle(fontWeight: FontWeight.w700)),
        backgroundColor: Colors.transparent,
        elevation: 0,
      ),
      body: GradientBackground(
        child: SafeArea(
          child: Column(
            children: [
              _buildStudentSelector(cls),
              Expanded(
                child: _selectedStudentId == null
                    ? _buildNoStudentState()
                    : _buildQuestionList(),
              ),
              if (_selectedStudentId != null) _buildSaveButton(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStudentSelector(ClassEntity cls) {
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text("SELECT STUDENT TO GRADE",
              style: TextStyle(
                  color: context.appColors.textSecondary,
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1)),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            decoration: BoxDecoration(
              color: context.appColors.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: context.appColors.border),
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                value: _selectedStudentId,
                isExpanded: true,
                dropdownColor: context.appColors.surfaceAlt,
                hint: const Text("Choose a student"),
                items: cls.studentIds.map((sid) {
                  final name = cls.studentNames[sid] ?? 'Student';
                  return DropdownMenuItem(
                      value: sid, child: DropdownLabel(name));
                }).toList(),
                onChanged: (val) {
                  setState(() {
                    _selectedStudentId = val;
                    _selectedStudentName = cls.studentNames[val];
                    _suggestedMarks.clear();
                    _extractedText.clear();
                    _suggestions.clear();
                    _approved.clear();
                  });
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildQuestionList() {
    final gradableQuestions = _questions
        .where(
            (q) => q.type == QuestionType.short || q.type == QuestionType.long)
        .toList();

    if (gradableQuestions.isEmpty) {
      return const Center(
          child: Text(
              "Only 'Short Answer' and 'Long Answer' questions support AI grading."));
    }

    return ListView.separated(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      itemCount: gradableQuestions.length,
      separatorBuilder: (_, __) => const SizedBox(height: 16),
      itemBuilder: (context, index) => _gradingCard(gradableQuestions[index]),
    );
  }

  Widget _gradingCard(QuizQuestion q) {
    final hasResult = _suggestedMarks.containsKey(q.id);

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: context.appColors.surface.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
            color: hasResult
                ? AppColors.success.withValues(alpha: 0.3)
                : context.appColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(q.text,
                    style: const TextStyle(
                        fontWeight: FontWeight.w800, fontSize: 15)),
              ),
              const SizedBox(width: 10),
              Text("${q.marks} Pts",
                  style: TextStyle(
                      color: context.appColors.accentText,
                      fontWeight: FontWeight.bold)),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                    [
                      if ((q.answerText ?? '').trim().isNotEmpty)
                        "Answer key: ${q.answerText!.trim()}",
                      if (q.gradingKeywords.isNotEmpty)
                        "Keywords: ${q.gradingKeywords.join(', ')}",
                    ].join('\n').ifEmpty(
                        "No answer key or grading keywords set — add keywords to grade this question."),
                    style: TextStyle(
                        color: q.gradingKeywords.isEmpty &&
                                (q.answerText ?? '').trim().isEmpty
                            ? AppColors.danger
                            : context.appColors.textMuted,
                        fontSize: 11,
                        fontStyle: FontStyle.italic)),
              ),
              InkWell(
                onTap: () => _editKeywords(q),
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Icon(Icons.edit_rounded,
                      size: 16, color: context.appColors.accentText),
                ),
              ),
            ],
          ),
          const Divider(height: 32),
          if (hasResult) ...[
            _resultPreview(q),
            const SizedBox(height: 16),
          ],
          Row(
            children: [
              Expanded(
                child: PrimaryButton(
                  label: hasResult ? "RE-SCAN PAPER" : "SCAN ANSWER SHEET",
                  icon: Icons.camera_alt_rounded,
                  loading: _isProcessing,
                  onPressed: () => _chooseSource(q),
                ),
              ),
              const SizedBox(width: 10),
              OutlinedButton.icon(
                onPressed: _isProcessing ? null : () => _enterMarksManually(q),
                icon: Icon(Icons.edit_note_rounded,
                    size: 18, color: context.appColors.accentText),
                label: Text('Manual',
                    style: TextStyle(color: context.appColors.accentText)),
                style: OutlinedButton.styleFrom(
                  side: const BorderSide(color: AppColors.accent),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _label(String text) => Padding(
        padding: const EdgeInsets.only(top: 10, bottom: 4),
        child: Text(text,
            style: TextStyle(
                color: context.appColors.textMuted,
                fontSize: 10,
                fontWeight: FontWeight.bold,
                letterSpacing: 0.6)),
      );

  Widget _box(String text, {Color? tint}) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
            color: tint?.withValues(alpha: 0.08) ?? context.appColors.inputFill,
            borderRadius: BorderRadius.circular(12)),
        child: Text(text, style: const TextStyle(fontSize: 13, height: 1.4)),
      );

  Widget _conceptList(
          String title, List<String> items, IconData icon, Color color) =>
      items.isEmpty
          ? const SizedBox.shrink()
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _label(title),
                for (final item in items)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 3),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(icon, size: 15, color: color),
                        const SizedBox(width: 6),
                        Expanded(
                            child: Text(item,
                                style: const TextStyle(fontSize: 12.5))),
                      ],
                    ),
                  ),
              ],
            );

  static String _verdictLabel(String? v) => switch (v) {
        'correct' => 'Correct',
        'partially_correct' => 'Partially correct',
        'incorrect' => 'Incorrect',
        'irrelevant' => 'Irrelevant / blank',
        _ => '',
      };

  Widget _resultPreview(QuizQuestion q) {
    final c = context.appColors;
    final score = _suggestedMarks[q.id] ?? 0;
    final text = _extractedText[q.id] ?? '';
    final s = _suggestions[q.id];
    final approved = _approved.contains(q.id);
    final manual = s != null && s.manualRequired && !approved;
    final confColor = switch (s?.confidence) {
      'high' => AppColors.success,
      'medium' => AppColors.warning,
      _ => AppColors.danger,
    };
    final key = (q.answerText ?? '').trim();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _label('QUESTION'),
        Text(q.text,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
        if (key.isNotEmpty) ...[
          _label('EXPECTED ANSWER'),
          _box(key, tint: AppColors.success),
        ],
        _label('STUDENT ANSWER (READ FROM THE SCAN)'),
        _box(text),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: Text(manual ? 'MARKS: ENTER MANUALLY' : 'SUGGESTED MARKS',
                  style: const TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 13)),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                  color: (manual ? AppColors.warning : AppColors.success)
                      .withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8)),
              child: Text(
                  manual
                      ? '— / ${_fmtMarks(q.marks)}'
                      : '${_fmtMarks(score)} / ${_fmtMarks(q.marks)}',
                  style: TextStyle(
                      color: manual ? AppColors.warning : AppColors.success,
                      fontWeight: FontWeight.w900,
                      fontSize: 16)),
            ),
          ],
        ),
        if (s != null) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _chip(
                  s.isSemantic
                      ? 'Semantic AI evaluation'
                      : 'Keyword hint only — not AI',
                  s.isSemantic ? c.accentText : AppColors.warning,
                  s.isSemantic
                      ? Icons.auto_awesome
                      : Icons.text_fields_rounded),
              if (s.isSemantic)
                _chip(s.confidenceLabel, confColor, Icons.speed_rounded),
              if (s.verdict != null && _verdictLabel(s.verdict).isNotEmpty)
                _chip(_verdictLabel(s.verdict), c.textSecondary,
                    Icons.rule_rounded),
            ],
          ),
          if (s.reasoning.isNotEmpty) ...[
            _label('WHY THESE MARKS'),
            Text(s.reasoning, style: const TextStyle(fontSize: 12.5)),
          ],
          _conceptList('CORRECT CONCEPTS IDENTIFIED', s.correctConcepts,
              Icons.check_circle_rounded, AppColors.success),
          _conceptList('MISSING CONCEPTS', s.missingConcepts,
              Icons.remove_circle_outline_rounded, AppColors.warning),
          _conceptList('INCORRECT POINTS', s.incorrectPoints,
              Icons.cancel_rounded, AppColors.danger),
          if (!s.isSemantic &&
              (s.matchedKeywords.isNotEmpty || s.missingKeywords.isNotEmpty))
            _label('KEYWORDS FOUND: '
                '${s.matchedKeywords.isEmpty ? 'none' : s.matchedKeywords.join(', ')}'
                '${s.missingKeywords.isEmpty ? '' : ' · MISSING: ${s.missingKeywords.join(', ')}'}'),
          if (s.feedback.isNotEmpty) ...[
            _label('FEEDBACK FOR THE STUDENT'),
            Text(s.feedback, style: const TextStyle(fontSize: 13)),
          ],
          for (final r in s.reviewReasons)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.flag_rounded,
                      size: 14, color: AppColors.warning),
                  const SizedBox(width: 6),
                  Expanded(
                      child: Text(r,
                          style: const TextStyle(
                              color: AppColors.warning, fontSize: 12))),
                ],
              ),
            ),
        ],
        if (manual)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: OutlinedButton.icon(
              onPressed: () => _enterMarksManually(q),
              icon: const Icon(Icons.edit_note_rounded),
              label: Text(s.isSemantic
                  ? 'Low confidence — enter the marks yourself'
                  : 'Enter the marks yourself'),
            ),
          )
        else
          Material(
            type: MaterialType.transparency,
            child: CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              controlAffinity: ListTileControlAffinity.leading,
              value: approved,
              onChanged: (v) => setState(() =>
                  v == true ? _approved.add(q.id) : _approved.remove(q.id)),
              title: Text(
                  s != null && s.needsReview && !approved
                      ? 'Needs your review — check the answer, edit the marks if needed, then approve'
                      : 'I have reviewed and approve this score',
                  style: const TextStyle(fontSize: 12.5)),
            ),
          ),
      ],
    );
  }

  static String _fmtMarks(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1);

  Widget _chip(String text, Color color, IconData icon) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color.withValues(alpha: 0.35)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 4),
          Text(text,
              style: TextStyle(
                  color: color, fontSize: 11.5, fontWeight: FontWeight.w700)),
        ]),
      );

  Future<void> _editKeywords(QuizQuestion q) async {
    final ctrl = TextEditingController(text: q.gradingKeywords.join(', '));

    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.appColors.surface,
        title: const Text("Edit Grading Keywords"),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(q.text,
                style: TextStyle(
                    fontSize: 13, color: context.appColors.textMuted)),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              autofocus: true,
              minLines: 1,
              maxLines: 3,
              decoration: const InputDecoration(
                hintText: "comma, separated, keywords",
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text("CANCEL"),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: const Text("SAVE"),
          ),
        ],
      ),
    );

    if (result == null || !mounted) return;

    final keywords = result
        .split(',')
        .map((e) => e.trim().toLowerCase())
        .where((e) => e.isNotEmpty)
        .toList();

    final index = _questions.indexWhere((item) => item.id == q.id);
    if (index == -1) return;

    final updatedQuestions = List.of(_questions);
    updatedQuestions[index] = q.copyWith(gradingKeywords: keywords);

    setState(() => _questions = updatedQuestions);

    try {
      await context
          .read<QuizProvider>()
          .updateQuestions(widget.quiz.id, _questions);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text("Could not save keywords: $e")));
      }
    }
  }

  /// Fallback to OCR when the answer sheet can't be scanned (bad lighting,
  /// handwriting the AI can't parse, no camera access) — lets the teacher
  /// directly type the score, still saved through the same secured
  /// uploadBulkMarks path as an OCR-derived one.
  Future<void> _enterMarksManually(QuizQuestion q) async {
    final ctrl = TextEditingController(
        text: _suggestedMarks[q.id]?.toStringAsFixed(1) ?? '');

    final result = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.appColors.surface,
        title: const Text('Enter Marks Manually'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(hintText: 'Out of ${q.marks}'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('CANCEL')),
          TextButton(
            onPressed: () {
              final val = double.tryParse(ctrl.text.trim());
              if (val == null || val < 0 || val > q.marks) {
                ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(
                    content: Text('Enter a value between 0 and ${q.marks}'),
                    backgroundColor: AppColors.danger));
                return;
              }
              Navigator.pop(ctx, val);
            },
            child: const Text('SAVE'),
          ),
        ],
      ),
    );
    if (result == null || !mounted) return;

    setState(() {
      _suggestedMarks[q.id] = result;
      _extractedText.putIfAbsent(q.id, () => 'Entered manually by teacher.');
      final previous = _suggestions[q.id];
      if (previous != null) _suggestions[q.id] = previous.withMarks(result);
      // Marks typed by the teacher are already their decision.
      _approved.add(q.id);
    });
  }

  /// Camera, gallery or PDF — all read as bytes, so this works on web too.
  Future<void> _chooseSource(QuizQuestion q) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
              leading: const Icon(Icons.camera_alt_rounded),
              title: const Text('Take a photo'),
              onTap: () => Navigator.pop(ctx, 'camera')),
          ListTile(
              leading: const Icon(Icons.image_rounded),
              title: const Text('Choose an image'),
              onTap: () => Navigator.pop(ctx, 'gallery')),
          ListTile(
              leading: const Icon(Icons.picture_as_pdf_rounded),
              title: const Text('Upload a PDF or DOCX'),
              onTap: () => Navigator.pop(ctx, 'file')),
        ]),
      ),
    );
    if (choice == null || !mounted) return;
    final session = context.read<SessionProvider>();
    session.suppressBackgroundLogout();
    SourceFile? file;
    try {
      file = switch (choice) {
        'camera' => await DocumentTextExtractor.pickImage(ImageSource.camera),
        'gallery' => await DocumentTextExtractor.pickImage(ImageSource.gallery),
        _ => await DocumentTextExtractor.pickDocument(includeImages: true),
      };
    } finally {
      session.resumeBackgroundLogoutTracking();
    }
    if (file == null || !mounted) return;
    await gradeFile(q, file);
  }

  /// OCR [file] and grade it against [q] (public for tests).
  Future<void> gradeFile(QuizQuestion q, SourceFile file) async {
    setState(() => _isProcessing = true);
    try {
      final doc = await _extractor.extract(file);
      final answer = doc.text.trim();
      if (answer.isEmpty) throw Exception("No text detected!");

      final key = (q.answerText ?? '').trim();
      if (key.isEmpty && q.gradingKeywords.isEmpty) {
        throw Exception('Add an answer key or grading keywords first.');
      }
      var suggestion = await _ai.grade(
        question: q.text,
        answerKey: key,
        keywords: q.gradingKeywords,
        maxMarks: q.marks,
        studentAnswer: answer,
      );
      final fallbackReason = suggestion == null ? _ai.lastFallbackReason : null;
      suggestion ??= OfflineStudyTools.grade(
        keywords: q.gradingKeywords,
        answerKey: key,
        maxMarks: q.marks,
        studentAnswer: answer,
        corpusKeywordSets: widget.quiz.questions
            .where((question) => question.gradingKeywords.isNotEmpty)
            .map((question) => question.gradingKeywords)
            .toList(),
      );

      if (!mounted) return;
      setState(() {
        _suggestedMarks[q.id] = suggestion!.suggestedMarks;
        _extractedText[q.id] = answer;
        _suggestions[q.id] = suggestion;
        _approved.remove(q.id); // a new scan must be reviewed again
      });
      if (fallbackReason != null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            duration: const Duration(seconds: 6),
            content: Text('$fallbackReason Only a keyword hint is shown — '
                'please enter the marks for this answer yourself.')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text("Error: $e")));
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Widget _buildSaveButton() {
    return Padding(
      padding: const EdgeInsets.all(20),
      child: PrimaryButton(
        label: _allApproved
            ? "PUBLISH APPROVED MARKS"
            : "APPROVE EVERY SCORE TO PUBLISH",
        icon: Icons.check_circle_rounded,
        loading: _isProcessing,
        onPressed: (_suggestedMarks.isEmpty || _isProcessing || !_allApproved)
            ? null
            : _confirmAndSave,
      ),
    );
  }

  /// Teacher confirmation before results reach the student and parents.
  Future<void> _confirmAndSave() async {
    final gradable = _questions
        .where(
            (q) => q.type == QuestionType.short || q.type == QuestionType.long)
        .length;
    final obtained = _suggestedMarks.values.fold<double>(0, (a, b) => a + b);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.appColors.surface,
        title: const Text('Publish marks?'),
        content: Text(
            '$_selectedStudentName: ${obtained.toStringAsFixed(1)} / ${widget.quiz.totalMarks} '
            'from ${_suggestedMarks.length} of $gradable written questions.'
            '${_suggestedMarks.length < gradable ? '\nUngraded questions count as 0.' : ''}'
            '\n\nThe student and parents will see this result.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('CANCEL')),
          ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('PUBLISH')),
        ],
      ),
    );
    if (ok == true && mounted) await _saveTotalMarks();
  }

  Future<void> _saveTotalMarks() async {
    if (_selectedStudentId == null) return;

    setState(() => _isProcessing = true);

    try {
      // Calculate total
      double obtained = 0;
      _suggestedMarks.forEach((_, score) => obtained += score);

      final mark = TestMarkModel(
        id: "${widget.quiz.id}_$_selectedStudentId",
        academyId: widget.quiz.academyId,
        quizId: widget.quiz.id,
        studentId: _selectedStudentId!,
        studentName: _selectedStudentName!,
        classId: widget.quiz.classId,
        subject: widget.quiz.subject,
        month: widget.quiz.month,
        marksObtained: obtained,
        totalMarks: widget.quiz.totalMarks,
        percentage: (obtained / widget.quiz.totalMarks) * 100,
        gradeLetter: TestMarkModel.calculateGrade(
            (obtained / widget.quiz.totalMarks) * 100),
        updatedAt: DateTime.now(),
      );

      await context.read<QuizProvider>().uploadBulkMarks([mark]);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text("Marks published."),
            backgroundColor: AppColors.success));
        setState(() {
          _selectedStudentId = null;
          _suggestedMarks.clear();
          _extractedText.clear();
          _suggestions.clear();
          _approved.clear();
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text("Could not save marks: $e"),
            backgroundColor: AppColors.danger));
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Widget _buildNoStudentState() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.person_search_rounded,
              size: 64,
              color: context.appColors.textMuted.withValues(alpha: 0.3)),
          const SizedBox(height: 16),
          Text("Select a student to begin AI grading",
              style: TextStyle(color: context.appColors.textSecondary)),
        ],
      ),
    );
  }
}

extension on String {
  String ifEmpty(String fallback) => trim().isEmpty ? fallback : this;
}
