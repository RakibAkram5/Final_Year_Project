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
import '../../../widgets/gradient_background.dart';
import '../../../widgets/web/web_nav_items.dart';
import '../../../widgets/web/web_shell.dart';
import '../../ocr/engine/ocr_engine.dart';
import '../../ocr/services/document_text_extractor.dart';

/// Notes summarizer: images, PDF or DOCX → text (cross-platform OCR) →
/// summary, key points and revision questions.
///
/// Uses the server's Hugging Face model when enabled (its output is checked
/// against the notes by the backend); otherwise an offline TextRank summary
/// whose every sentence is copied from the notes. The result says which.
class AiSummarizerScreen extends StatefulWidget {
  final DocumentTextExtractor? extractor;
  final AiTextService? ai;
  const AiSummarizerScreen({super.key, this.extractor, this.ai});

  @override
  State<AiSummarizerScreen> createState() => AiSummarizerScreenState();
}

class AiSummarizerScreenState extends State<AiSummarizerScreen> {
  late final DocumentTextExtractor _extractor =
      widget.extractor ?? DocumentTextExtractor();
  late final AiTextService _ai = widget.ai ?? AiTextService();

  OcrLanguage _language = OcrLanguage.english;
  ExtractedDocument? _document;
  StudySummary? _result;
  String? _fallbackReason;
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

  /// Extracts text from [doc] and summarizes it (public for tests).
  Future<void> process(SourceFile doc) async {
    setState(() {
      _isProcessing = true;
      _status = 'Reading ${doc.name}…';
      _result = null;
      _document = null;
      _fallbackReason = null;
    });
    try {
      final extracted = await _extractor.extract(doc, language: _language);
      if (!mounted) return;
      if (extracted.isEmpty) {
        setState(() {
          _document = extracted;
          _isProcessing = false;
        });
        _showSnackBar('No text was found in ${doc.name}.', isError: true);
        return;
      }
      setState(() {
        _document = extracted;
        _status = 'Summarizing…';
      });
      final lang = switch (_language) {
        OcrLanguage.english => 'en',
        OcrLanguage.urdu => 'ur',
        OcrLanguage.englishAndUrdu => 'auto',
      };
      final ai = await _ai.summarize(extracted.text, language: lang);
      final result =
          (ai != null && (ai.summary.isNotEmpty || ai.keyPoints.isNotEmpty))
              ? ai
              : OfflineStudyTools.summarize(extracted.text);
      if (!mounted) return;
      setState(() {
        _result = result;
        _fallbackReason = ai == null ? _ai.lastFallbackReason : null;
        _isProcessing = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _isProcessing = false);
      _showSnackBar('Processing failed: $e', isError: true);
    }
  }

  String _asText(StudySummary r) {
    final sb = StringBuffer()
      ..writeln('SUMMARY')
      ..writeln(r.summary)
      ..writeln()
      ..writeln('KEY POINTS');
    for (final p in r.keyPoints) {
      sb.writeln('• $p');
    }
    if (r.revisionQuestions.isNotEmpty) {
      sb
        ..writeln()
        ..writeln('REVISION QUESTIONS');
      for (var i = 0; i < r.revisionQuestions.length; i++) {
        sb.writeln('${i + 1}. ${r.revisionQuestions[i].question}');
        sb.writeln('   ${r.revisionQuestions[i].answer}');
      }
    }
    return sb.toString();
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

  Widget _section(String title, List<Widget> children) => Padding(
        padding: const EdgeInsets.only(top: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title,
                style: TextStyle(
                    color: context.appColors.accentText,
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                    letterSpacing: 1)),
            const SizedBox(height: 8),
            ...children,
          ],
        ),
      );

  Widget _buildSummaryCard(StudySummary r) {
    final c = context.appColors;
    final doc = _document;
    final body = TextStyle(color: c.textPrimary, fontSize: 14, height: 1.55);
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.accent.withValues(alpha: 0.3)),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.auto_awesome, color: c.accentText, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                      r.method == 'huggingface'
                          ? 'AI SUMMARY (checked against your notes)'
                          : 'OFFLINE SUMMARY (TextRank — sentences from your notes)',
                      style: TextStyle(
                          color: c.accentText,
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                          letterSpacing: 0.5)),
                ),
                IconButton(
                  tooltip: 'Copy',
                  icon: Icon(Icons.copy_rounded, color: c.textMuted, size: 20),
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: _asText(r)));
                    if (mounted) _showSnackBar("Summary copied to clipboard!");
                  },
                ),
              ],
            ),
            if (doc != null)
              Text(
                  '${doc.fileName} · ${doc.kind.toUpperCase()}'
                  '${doc.pages > 1 ? ' · ${doc.pages} pages' : ''}',
                  style: TextStyle(color: c.textMuted, fontSize: 12)),
            for (final w in [
              ...?doc?.warnings,
              if (_fallbackReason != null)
                '$_fallbackReason Showing the offline summary.'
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
                    '${r.dropped} AI sentence(s) were removed because your notes do not support them.',
                    style: TextStyle(color: c.textMuted, fontSize: 12)),
              ),
            Divider(color: c.border, height: 24),
            _section('SUMMARY', [
              Text(
                  r.summary.isEmpty ? 'No summary could be formed.' : r.summary,
                  style: body)
            ]),
            if (r.keyPoints.isNotEmpty)
              _section('KEY POINTS', [
                for (final p in r.keyPoints)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text('• $p', style: body),
                  ),
              ]),
            if (r.revisionQuestions.isNotEmpty)
              _section('REVISION QUESTIONS', [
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
                  title: Text('Extracted text',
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
            "Scan or upload your notes (image, PDF or DOCX)\nto get a summary, key points and revision questions.",
            textAlign: TextAlign.center,
            style:
                TextStyle(color: context.appColors.textSecondary, fontSize: 15),
          ),
          const SizedBox(height: 8),
          Text(
            "WORKS OFFLINE · USES AI WHEN AVAILABLE",
            style: TextStyle(
                color: context.appColors.accentText,
                fontSize: 10,
                fontWeight: FontWeight.bold,
                letterSpacing: 1),
          ),
        ],
      ),
    );
  }
}
