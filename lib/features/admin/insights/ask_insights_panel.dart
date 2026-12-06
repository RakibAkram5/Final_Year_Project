import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/theme_extensions.dart';
import '../../../data/remote/insights_service.dart';
import '../../../logic/admin_ai_provider.dart';
import 'insight_widgets.dart';
import 'student_risk_detail_screen.dart';

/// "Ask about your academy": answers come from `POST /admin/ml/insights/ask`,
/// which calculates every number with database queries. Unsupported questions
/// are declined with suggestions instead of a guessed answer.
class AskInsightsPanel extends StatefulWidget {
  final List<String> suggestions;
  const AskInsightsPanel({super.key, required this.suggestions});
  @override
  State<AskInsightsPanel> createState() => _AskInsightsPanelState();
}

class _AskInsightsPanelState extends State<AskInsightsPanel> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _ask(AdminAiProvider ai, String q) {
    _controller.text = q;
    FocusScope.of(context).unfocus();
    ai.ask(q);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    return Consumer<AdminAiProvider>(builder: (context, ai, _) {
      return InsightCard(
        title: 'Ask about your academy',
        subtitle:
            'Answers are calculated from your academy records — nothing is guessed.',
        icon: Icons.forum_rounded,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _controller,
              maxLength: 300,
              textInputAction: TextInputAction.search,
              onSubmitted: (q) => _ask(ai, q),
              style: TextStyle(color: c.textPrimary, fontSize: 14),
              decoration: InputDecoration(
                counterText: '',
                hintText: 'e.g. Which subject needs the most attention?',
                hintStyle: TextStyle(color: c.textMuted, fontSize: 13),
                filled: true,
                fillColor: c.inputFill,
                prefixIcon: Icon(Icons.search_rounded, color: c.textMuted),
                suffixIcon: ai.asking
                    ? const Padding(
                        padding: EdgeInsets.all(12),
                        child: SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2)))
                    : IconButton(
                        tooltip: 'Ask',
                        icon: const Icon(Icons.send_rounded),
                        color: c.accentText,
                        onPressed: () => _ask(ai, _controller.text),
                      ),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide.none),
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final q in widget.suggestions.take(6))
                  ActionChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(q, style: const TextStyle(fontSize: 12)),
                    onPressed: ai.asking ? null : () => _ask(ai, q),
                  ),
              ],
            ),
            if (ai.askError != null) ...[
              const SizedBox(height: 12),
              Text('Could not answer: ${ai.askError}',
                  style:
                      const TextStyle(color: AppColors.danger, fontSize: 12.5)),
            ],
            if (ai.answer != null) ...[
              const SizedBox(height: 14),
              _AnswerView(
                answer: ai.answer!,
                onClose: ai.clearAnswer,
                onSuggestion: (q) => _ask(ai, q),
              ),
            ],
          ],
        ),
      );
    });
  }
}

class _AnswerView extends StatelessWidget {
  final InsightAnswer answer;
  final VoidCallback onClose;
  final ValueChanged<String> onSuggestion;
  const _AnswerView(
      {required this.answer,
      required this.onClose,
      required this.onSuggestion});

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final p = InsightPalette.of(context);
    final money = answer.chartUnit == 'PKR';
    final unit = answer.chartUnit ?? '';
    final maxValue = answer.chart.isEmpty
        ? 0.0
        : answer.chart.map((e) => e.value).reduce((a, b) => a > b ? a : b);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.surfaceAlt.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.accent.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                  answer.available
                      ? Icons.auto_awesome_rounded
                      : Icons.info_outline_rounded,
                  size: 18,
                  color: c.accentText),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(answer.question,
                        style: TextStyle(color: c.textMuted, fontSize: 11.5)),
                    const SizedBox(height: 4),
                    SelectableText(answer.answer,
                        style: TextStyle(
                            color: c.textPrimary,
                            fontSize: 14,
                            height: 1.4,
                            fontWeight: FontWeight.w600)),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Close answer',
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.close_rounded, size: 18, color: c.textMuted),
                onPressed: onClose,
              ),
            ],
          ),
          if (answer.figures.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final f in answer.figures)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: c.surface.withValues(alpha: 0.7),
                      borderRadius: BorderRadius.circular(10),
                      border:
                          Border.all(color: c.border.withValues(alpha: 0.5)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(f.value,
                            style: TextStyle(
                                color: c.textPrimary,
                                fontWeight: FontWeight.w800,
                                fontSize: 15)),
                        Text(f.label,
                            style: TextStyle(color: c.textMuted, fontSize: 11)),
                      ],
                    ),
                  ),
              ],
            ),
          ],
          if (answer.chart.isNotEmpty) ...[
            const SizedBox(height: 12),
            HorizontalBars(
              max: unit == '%' ? 100 : (maxValue <= 0 ? 1 : maxValue),
              bars: [
                for (final pt in answer.chart)
                  HBar(
                      pt.label,
                      pt.value,
                      unit == '%'
                          ? formatPct(pt.value)
                          : money
                              ? formatMoney(pt.value)
                              : '${pt.value.round()}',
                      p.current),
              ],
            ),
          ],
          if (answer.students.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text('Students',
                style: TextStyle(
                    color: c.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w700)),
            for (final s in answer.students)
              Material(
                type: MaterialType.transparency,
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading:
                      Icon(riskIcon(s.risk), color: p.risk(s.risk), size: 20),
                  title: Text(s.name,
                      style: TextStyle(color: c.textPrimary, fontSize: 13)),
                  subtitle: Text(
                      [s.classLabel, s.detail]
                          .where((x) => x.isNotEmpty)
                          .join(' · '),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: c.textMuted, fontSize: 11.5)),
                  trailing:
                      Icon(Icons.chevron_right_rounded, color: c.textMuted),
                  onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => StudentRiskDetailScreen(
                              studentId: s.studentId, studentName: s.name))),
                ),
              ),
          ],
          if (answer.recommendations.isNotEmpty) ...[
            const SizedBox(height: 8),
            for (final r in answer.recommendations)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.lightbulb_outline_rounded,
                        size: 15, color: AppColors.warning),
                    const SizedBox(width: 8),
                    Expanded(
                        child: Text(r,
                            style: TextStyle(
                                color: c.textSecondary, fontSize: 12.5))),
                  ],
                ),
              ),
          ],
          if (answer.suggestions.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final q in answer.suggestions.take(6))
                  ActionChip(
                      visualDensity: VisualDensity.compact,
                      label: Text(q, style: const TextStyle(fontSize: 12)),
                      onPressed: () => onSuggestion(q)),
              ],
            ),
          ],
          const SizedBox(height: 10),
          Text('Source: academy database records',
              style: TextStyle(color: c.textMuted, fontSize: 10.5)),
        ],
      ),
    );
  }
}
