import '../../../core/theme/theme_extensions.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/web/web_breakpoints.dart';
import '../../../data/remote/ai_text_service.dart';
import '../../../logic/auth_provider.dart';
import '../../../logic/offline_study_tools.dart';
import '../../../logic/session_provider.dart';
import '../../../logic/text_cleaner.dart';
import '../../../widgets/gradient_background.dart';
import '../../../widgets/web/web_nav_items.dart';
import '../../../widgets/web/web_shell.dart';
import '../../ocr/engine/ocr_engine.dart';
import '../../ocr/services/document_text_extractor.dart';
import '../services/summary_pdf.dart';

/// AI Notes Summarizer.
///
/// Upload → file validation → text extraction (server AI vision model for
/// images and scanned PDF pages, on-device OCR as fallback; DOCX/TXT read
/// directly) → clean-up → readability check → AI summary (short and detailed
/// summary, important points, exam notes, definitions, dates, questions —
/// every item checked against the document by the server) → formatted result
/// with copy, PDF download and regenerate.
///
/// Honesty rules: an unreadable document produces no summary; an offline
/// TextRank summary is only offered when the server has no AI, and is
/// labelled as such; an AI failure is shown with a retry, not replaced by a
/// silent fallback. Raw OCR text is never presented as a summary.
class AiSummarizerScreen extends StatefulWidget {
  final DocumentTextExtractor? extractor;
  final AiTextService? ai;
  const AiSummarizerScreen({super.key, this.extractor, this.ai});

  @override
  State<AiSummarizerScreen> createState() => AiSummarizerScreenState();
}

class AiSummarizerScreenState extends State<AiSummarizerScreen> {
  late final AiTextService _ai = widget.ai ?? AiTextService();
  late final DocumentTextExtractor _extractor =
      widget.extractor ?? DocumentTextExtractor(ai: _ai);

  OcrLanguage _language = OcrLanguage.english;
  ExtractedDocument? _document;
  StudySummary? _result;
  String? _fallbackReason; // AI not enabled → offline summary shown
  String? _aiError; // AI failed → shown with a retry
  bool _unreadable = false;
  bool _isProcessing = false;
  String _status = '';

  @override
  void dispose() {
    if (widget.extractor == null) _extractor.dispose();
    super.dispose();
  }

  Future<void> _pick(Future<SourceFile?> Function() picker) async {
    final session = context.read<SessionProvider>();
    session.suppressBackgroundLogout();
    SourceFile? picked;
    try {
      picked = await picker();
    } catch (e) {
      _showSnackBar('Could not open the file: $e', isError: true);
    } finally {
      session.resumeBackgroundLogoutTracking();
    }
    if (!mounted || picked == null) return;
    await process(picked);
  }

  static const _maxBytes = 25 * 1024 * 1024;

  /// Extracts text from [doc] and summarizes it (public for tests).
  Future<void> process(SourceFile doc) async {
    if (doc.bytes.length > _maxBytes) {
      _showSnackBar('${doc.name} is larger than 25 MB. Upload a smaller file.',
          isError: true);
      return;
    }
    setState(() {
      _isProcessing = true;
      _status = 'Reading ${doc.name}…';
      _result = null;
      _document = null;
      _fallbackReason = null;
      _aiError = null;
      _unreadable = false;
    });
    try {
      final extracted =
          await _extractor.extract(doc, language: _language, onProgress: (s) {
        if (mounted) setState(() => _status = s);
      });
      if (!mounted) return;
      _document = extracted;
      if (extracted.isEmpty || !TextCleaner.isReadable(extracted.text)) {
        setState(() {
          _unreadable = true;
          _isProcessing = false;
        });
        return;
      }
      await _summarize();
    } catch (e) {
      if (!mounted) return;
      setState(() => _isProcessing = false);
      _showSnackBar('Could not read ${doc.name}: $e', isError: true);
    }
  }

  String get _lang => switch (_language) {
        OcrLanguage.english => 'en',
        OcrLanguage.urdu => 'ur',
        OcrLanguage.englishAndUrdu => 'auto',
      };

  /// Summarizes the extracted text (also used by Regenerate — no re-scan).
  Future<void> _summarize() async {
    final doc = _document;
    if (doc == null) return;
    setState(() {
      _isProcessing = true;
      _status = doc.text.length > 12000
          ? 'Summarizing a long document with AI — this can take a minute or two…'
          : 'Summarizing with AI…';
      _aiError = null;
      _fallbackReason = null;
    });
    final ai =
        await _ai.summarize(doc.text, language: _lang, fileName: doc.fileName);
    if (!mounted) return;
    setState(() {
      _isProcessing = false;
      if (ai != null) {
        _result = ai;
      } else if (_ai.lastErrorCode == 'UNREADABLE') {
        _result = null;
        _unreadable = true;
      } else if (_ai.lastFailureWasNotConfigured) {
        _result = OfflineStudyTools.summarize(doc.text);
        _fallbackReason = _ai.lastFallbackReason;
        _unreadable = _result == null;
      } else {
        _aiError = _ai.lastFallbackReason;
      }
    });
  }

  void _useOffline() {
    final doc = _document;
    if (doc == null) return;
    setState(() {
      _result = OfflineStudyTools.summarize(doc.text);
      _fallbackReason = _aiError;
      _aiError = null;
      _unreadable = _result == null;
    });
  }

  String _asText(StudySummary r) {
    final sb = StringBuffer();
    if (r.title.isNotEmpty) sb.writeln(r.title.toUpperCase());
    if (_document != null) sb.writeln('Source: ${_document!.fileName}');
    sb
      ..writeln()
      ..writeln('SHORT SUMMARY')
      ..writeln(r.summary);
    void list(String title, List<String> items) {
      if (items.isEmpty) return;
      sb
        ..writeln()
        ..writeln(title);
      for (final p in items) {
        sb.writeln('• $p');
      }
    }

    if (r.detailedSummary.isNotEmpty) {
      sb
        ..writeln()
        ..writeln('DETAILED SUMMARY')
        ..writeln(r.detailedSummary.join('\n\n'));
    }
    list('IMPORTANT POINTS', r.keyPoints);
    list('EXAM PREPARATION NOTES', r.examNotes);
    list('DEFINITIONS',
        [for (final d in r.definitions) '${d.term}: ${d.definition}']);
    list('IMPORTANT DATES',
        [for (final d in r.dates) '${d.date} — ${d.detail}']);
    if (r.revisionQuestions.isNotEmpty) {
      sb
        ..writeln()
        ..writeln('IMPORTANT QUESTIONS');
      for (var i = 0; i < r.revisionQuestions.length; i++) {
        sb.writeln('${i + 1}. ${r.revisionQuestions[i].question}');
        sb.writeln('   ${r.revisionQuestions[i].answer}');
      }
    }
    return sb.toString();
  }

  Future<void> _downloadPdf(StudySummary r) async {
    try {
      await SummaryPdf.share(r, fileName: _document?.fileName ?? 'notes');
    } catch (e) {
      _showSnackBar('Could not create the PDF: $e', isError: true);
    }
  }

  void _showSnackBar(String msg, {bool isError = false}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
          content: Text(msg),
          backgroundColor: isError ? AppColors.danger : AppColors.success),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (kIsWeb && !WebBreakpoints.isCompact(context)) {
      return _buildWebLayout(context);
    }
    return _buildMobileLayout(context);
  }

  Widget _buildMobileLayout(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('AI Notes Summarizer',
            style: TextStyle(fontWeight: FontWeight.w700)),
        backgroundColor: Colors.transparent,
        elevation: 0,
      ),
      body: GradientBackground(
        child: SafeArea(
          child: _body(),
        ),
      ),
    );
  }

  Widget _buildWebLayout(BuildContext context) {
    final navSections = buildStudentNavSections(context,
        onDashboard: () => Navigator.of(context).popUntil((r) => r.isFirst));
    return WebAppShell(
      title: 'AI Notes Summarizer',
      titleIcon: Icons.auto_awesome_rounded,
      navSections: navSections,
      activeNavId: 'ai_summarizer',
      user: context.watch<AuthProvider>().currentUser,
      onLogout: () => performWebLogout(context),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: _body(),
        ),
      ),
    );
  }

  Widget _body() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildLanguagePicker(),
          const SizedBox(height: 12),
          _buildActionButtons(),
          const SizedBox(height: 20),
          if (_isProcessing)
            Center(
              child: Column(children: [
                const CircularProgressIndicator(color: AppColors.accent),
                const SizedBox(height: 10),
                Text(_status,
                    style: TextStyle(color: context.appColors.textSecondary)),
              ]),
            )
          else if (_unreadable)
            _buildUnreadableCard()
          else if (_aiError != null)
            _buildAiErrorCard()
          else if (_result != null)
            _buildSummaryCard(_result!)
          else
            _buildEmptyState(),
        ],
      ),
    );
  }

  Widget _buildLanguagePicker() {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text('Notes language:',
            style: TextStyle(
                color: context.appColors.textSecondary, fontSize: 13)),
        for (final l in OcrLanguage.values)
          ChoiceChip(
            label: Text(l.label),
            selected: _language == l,
            onSelected:
                _isProcessing ? null : (_) => setState(() => _language = l),
          ),
      ],
    );
  }

  Widget _buildActionButtons() {
    final primary = ElevatedButton.styleFrom(
      backgroundColor: AppColors.accent,
      foregroundColor: AppColors.textOnAccent,
      padding: const EdgeInsets.symmetric(vertical: 16),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    );
    final outlined = OutlinedButton.styleFrom(
      foregroundColor: AppColors.accent,
      side: const BorderSide(color: AppColors.accent),
      padding: const EdgeInsets.symmetric(vertical: 16),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: ElevatedButton.icon(
                onPressed: _isProcessing
                    ? null
                    : () => _pick(() =>
                        DocumentTextExtractor.pickImage(ImageSource.camera)),
                icon: const Icon(Icons.camera_alt_rounded),
                label: const Text("SCAN NOTES"),
                style: primary,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _isProcessing
                    ? null
                    : () => _pick(() =>
                        DocumentTextExtractor.pickImage(ImageSource.gallery)),
                icon: const Icon(Icons.image_rounded),
                label: const Text("GALLERY"),
                style: outlined,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: _isProcessing
              ? null
              : () => _pick(() =>
                  DocumentTextExtractor.pickDocument(includeImages: false)),
          icon: const Icon(Icons.upload_file_rounded),
          label: const Text("UPLOAD PDF / DOCX"),
          style: outlined,
        ),
      ],
    );
  }

  Widget _section(String title, IconData icon, List<Widget> children) =>
      Padding(
        padding: const EdgeInsets.only(top: 18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Icon(icon, size: 16, color: context.appColors.accentText),
              const SizedBox(width: 6),
              Text(title,
                  style: TextStyle(
                      color: context.appColors.accentText,
                      fontWeight: FontWeight.bold,
                      fontSize: 12,
                      letterSpacing: 0.8)),
            ]),
            const SizedBox(height: 8),
            ...children,
          ],
        ),
      );

  Widget _bullet(String text, TextStyle style) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 7, right: 8),
              child: Icon(Icons.circle,
                  size: 6, color: context.appColors.accentText),
            ),
            Expanded(child: Text(text, style: style)),
          ],
        ),
      );

  BoxDecoration get _cardDecoration => BoxDecoration(
        color: context.appColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.accent.withValues(alpha: 0.3)),
      );

  Widget _docLine() {
    final doc = _document;
    if (doc == null) return const SizedBox.shrink();
    final how = switch (doc.method) {
      'ai-vision' => 'read by AI',
      'mixed' => 'read by AI and on-device OCR',
      'docx' || 'text' => 'text file',
      _ => 'read by on-device OCR',
    };
    return Text(
        '${doc.fileName} · ${doc.kind.toUpperCase()}'
        '${doc.pages > 1 ? ' · ${doc.pages} pages' : ''} · $how',
        style: TextStyle(color: context.appColors.textMuted, fontSize: 12));
  }

  Widget _buildUnreadableCard() {
    final c = context.appColors;
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: _cardDecoration,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(children: [
            Icon(Icons.visibility_off_rounded, color: AppColors.warning),
            SizedBox(width: 8),
            Expanded(
              child: Text('Not enough readable text',
                  style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 15,
                      color: AppColors.warning)),
            ),
          ]),
          const SizedBox(height: 6),
          _docLine(),
          const SizedBox(height: 10),
          Text(
              'No summary was made, so nothing is guessed from an unreadable page. '
              'Try a sharper, well-lit photo taken straight on, a higher-resolution '
              'scan, or the original PDF/DOCX file.',
              style: TextStyle(color: c.textSecondary, height: 1.45)),
          for (final w in _document?.warnings ?? const <String>[])
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(w,
                  style:
                      const TextStyle(color: AppColors.warning, fontSize: 12)),
            ),
        ],
      ),
    );
  }

  Widget _buildAiErrorCard() {
    final c = context.appColors;
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: _cardDecoration,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(children: [
            Icon(Icons.cloud_off_rounded, color: AppColors.danger),
            SizedBox(width: 8),
            Expanded(
              child: Text('The AI summary could not be created',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
            ),
          ]),
          const SizedBox(height: 6),
          _docLine(),
          const SizedBox(height: 10),
          Text(_aiError ?? '', style: TextStyle(color: c.textSecondary)),
          const SizedBox(height: 14),
          Wrap(spacing: 10, runSpacing: 8, children: [
            ElevatedButton.icon(
              onPressed: _isProcessing ? null : _summarize,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Try again'),
              style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.accent,
                  foregroundColor: AppColors.textOnAccent),
            ),
            OutlinedButton.icon(
              onPressed: _isProcessing ? null : _useOffline,
              icon: const Icon(Icons.offline_bolt_outlined),
              label: const Text('Use offline summary instead'),
            ),
          ]),
        ],
      ),
    );
  }

  Widget _buildSummaryCard(StudySummary r) {
    final c = context.appColors;
    final doc = _document;
    final body = TextStyle(color: c.textPrimary, fontSize: 14, height: 1.55);
    final wide = MediaQuery.sizeOf(context).width >= 520;
    final actions = [
      IconButton(
        tooltip: 'Copy',
        icon: Icon(Icons.copy_rounded, color: c.textMuted, size: 20),
        onPressed: () async {
          await Clipboard.setData(ClipboardData(text: _asText(r)));
          if (mounted) _showSnackBar('Summary copied to clipboard.');
        },
      ),
      IconButton(
        tooltip: 'Download PDF',
        icon: Icon(Icons.picture_as_pdf_rounded, color: c.textMuted, size: 20),
        onPressed: () => _downloadPdf(r),
      ),
      IconButton(
        tooltip: r.isAi ? 'Regenerate' : 'Try AI again',
        icon: Icon(Icons.refresh_rounded, color: c.textMuted, size: 20),
        onPressed: _isProcessing ? null : _summarize,
      ),
    ];
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: _cardDecoration,
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(r.isAi ? Icons.auto_awesome : Icons.offline_bolt_outlined,
                    color: c.accentText, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                      r.isAi
                          ? 'AI SUMMARY (checked against your document)'
                          : 'OFFLINE SUMMARY (TextRank — sentences copied from your notes, not AI)',
                      style: TextStyle(
                          color: c.accentText,
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                          letterSpacing: 0.5)),
                ),
                if (wide) ...actions,
              ],
            ),
            if (!wide) Row(children: actions),
            const SizedBox(height: 8),
            Text(
                r.title.isNotEmpty
                    ? r.title
                    : (doc?.fileName ?? 'Study summary'),
                style: TextStyle(
                    color: c.textPrimary,
                    fontSize: 19,
                    fontWeight: FontWeight.w800)),
            const SizedBox(height: 4),
            _docLine(),
            for (final w in [
              ...?doc?.warnings,
              if (_fallbackReason != null)
                '$_fallbackReason Showing the offline summary.',
              if (r.truncated)
                'The document is very long; only its first part was summarized.',
            ])
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(w,
                    style: const TextStyle(
                        color: AppColors.warning, fontSize: 12)),
              ),
            if (r.dropped > 0)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                    '${r.dropped} AI item(s) were removed because the document does not support them.',
                    style: TextStyle(color: c.textMuted, fontSize: 12)),
              ),
            Divider(color: c.border, height: 24),
            _section('SHORT SUMMARY', Icons.short_text_rounded, [
              Text(
                  r.summary.isEmpty ? 'No summary could be formed.' : r.summary,
                  style: body)
            ]),
            if (r.detailedSummary.isNotEmpty)
              _section('DETAILED SUMMARY', Icons.subject_rounded, [
                for (final p in r.detailedSummary)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Text(p, style: body),
                  ),
              ]),
            if (r.keyPoints.isNotEmpty)
              _section(r.isAi ? 'IMPORTANT POINTS' : 'KEY POINTS',
                  Icons.checklist_rounded, [
                for (final p in r.keyPoints) _bullet(p, body),
              ]),
            if (r.examNotes.isNotEmpty)
              _section('EXAM PREPARATION NOTES', Icons.school_rounded, [
                for (final p in r.examNotes) _bullet(p, body),
              ]),
            if (r.definitions.isNotEmpty)
              _section('DEFINITIONS AND KEY TERMS', Icons.menu_book_rounded, [
                for (final d in r.definitions)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text.rich(TextSpan(style: body, children: [
                      TextSpan(
                          text: '${d.term}: ',
                          style: const TextStyle(fontWeight: FontWeight.w800)),
                      TextSpan(text: d.definition),
                    ])),
                  ),
              ]),
            if (r.dates.isNotEmpty)
              _section('IMPORTANT DATES AND FACTS', Icons.event_rounded, [
                for (final d in r.dates)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          constraints: const BoxConstraints(minWidth: 96),
                          margin: const EdgeInsets.only(right: 10),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: AppColors.accent.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(d.date,
                              style: TextStyle(
                                  color: c.accentText,
                                  fontWeight: FontWeight.w800,
                                  fontSize: 12.5)),
                        ),
                        Expanded(child: Text(d.detail, style: body)),
                      ],
                    ),
                  ),
              ]),
            if (r.revisionQuestions.isNotEmpty)
              _section(r.isAi ? 'IMPORTANT QUESTIONS' : 'REVISION QUESTIONS',
                  Icons.quiz_rounded, [
                for (var i = 0; i < r.revisionQuestions.length; i++)
                  Theme(
                    data: Theme.of(context)
                        .copyWith(dividerColor: Colors.transparent),
                    child: ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      title: Text(
                          '${i + 1}. ${r.revisionQuestions[i].question}',
                          style: body.copyWith(fontWeight: FontWeight.w600)),
                      childrenPadding: const EdgeInsets.only(bottom: 8),
                      expandedCrossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(r.revisionQuestions[i].answer,
                            style:
                                TextStyle(color: c.textSecondary, height: 1.5)),
                      ],
                    ),
                  ),
              ]),
            if (doc != null)
              Theme(
                data: Theme.of(context)
                    .copyWith(dividerColor: Colors.transparent),
                child: ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: Text('Text read from the document',
                      style: TextStyle(color: c.textSecondary, fontSize: 13)),
                  children: [
                    SelectableText(doc.text,
                        style: TextStyle(color: c.textMuted, fontSize: 12.5)),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Column(
        children: [
          const SizedBox(height: 60),
          Icon(Icons.description_outlined,
              size: 80,
              color: context.appColors.textMuted.withValues(alpha: 0.2)),
          const SizedBox(height: 20),
          Text(
            "Scan or upload your notes, slides or a calendar (image, PDF or DOCX)\n"
            "to get a summary, key points, exam notes, definitions, dates and questions.",
            textAlign: TextAlign.center,
            style:
                TextStyle(color: context.appColors.textSecondary, fontSize: 15),
          ),
        ],
      ),
    );
  }
}
