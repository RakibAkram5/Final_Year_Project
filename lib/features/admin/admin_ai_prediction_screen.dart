import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/theme_extensions.dart';
import '../../core/web/web_breakpoints.dart';
import '../../data/remote/insights_service.dart';
import '../../logic/admin_ai_provider.dart';
import '../../logic/auth_provider.dart';
import '../../widgets/gradient_background.dart';
import '../../widgets/web/web_nav_items.dart';
import '../../widgets/web/web_shell.dart';
import 'insights/ask_insights_panel.dart';
import 'insights/insight_widgets.dart';
import 'insights/student_risk_detail_screen.dart';
import 'insights/student_risk_screen.dart';

/// Admin "AI Insights" dashboard: academic, risk and fee analytics computed
/// from the academy's own records, plain-language recommendations, and an
/// assistant that answers questions from the same data. No technical model
/// metrics are shown here.
class AdminAiPredictionScreen extends StatefulWidget {
  const AdminAiPredictionScreen({super.key});

  @override
  State<AdminAiPredictionScreen> createState() =>
      _AdminAiPredictionScreenState();
}

class _AdminAiPredictionScreenState extends State<AdminAiPredictionScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ai = context.read<AdminAiProvider>();
      ai.load(sectionId: ai.sectionId, refresh: true);
    });
  }

  Future<void> _reload() {
    final ai = context.read<AdminAiProvider>();
    return ai.load(sectionId: ai.sectionId, refresh: true);
  }

  @override
  Widget build(BuildContext context) {
    final wideWeb = kIsWeb && !WebBreakpoints.isCompact(context);
    if (wideWeb) {
      return WebAppShell(
        title: 'AI Insights',
        titleIcon: Icons.auto_awesome_rounded,
        navSections: buildAdminNavSections(context,
            onDashboard: () =>
                Navigator.of(context).popUntil((r) => r.isFirst)),
        activeNavId: 'ai_prediction',
        user: context.watch<AuthProvider>().currentUser,
        onLogout: () => performWebLogout(context),
        body: _body(),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('AI Insights',
            style: TextStyle(fontWeight: FontWeight.w700)),
        backgroundColor: Colors.transparent,
        elevation: 0,
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _reload,
          ),
        ],
      ),
      body: GradientBackground(child: SafeArea(child: _body())),
    );
  }

  Widget _body() {
    return Consumer<AdminAiProvider>(builder: (context, ai, _) {
      final data = ai.data;
      return RefreshIndicator(
        onRefresh: _reload,
        child: LayoutBuilder(builder: (context, box) {
          final pad = box.maxWidth < 600 ? 14.0 : 24.0;
          return ListView(
            padding: EdgeInsets.fromLTRB(pad, 12, pad, 40),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1320),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _Header(ai: ai, onRefresh: _reload),
                      const SizedBox(height: 16),
                      if (data == null && ai.loading)
                        const _DashboardSkeleton()
                      else if (data == null && ai.error != null)
                        InsightError(message: ai.error!, onRetry: _reload)
                      else if (data != null) ...[
                        if (ai.error != null) ...[
                          _Banner(
                              'Showing the last loaded insights — refresh failed: ${ai.error}',
                              AppColors.danger,
                              Icons.error_outline_rounded),
                          const SizedBox(height: 12),
                        ],
                        _Dashboard(data: data),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          );
        }),
      );
    });
  }
}

// --- Header -----------------------------------------------------------------

class _Header extends StatelessWidget {
  final AdminAiProvider ai;
  final VoidCallback onRefresh;
  const _Header({required this.ai, required this.onRefresh});

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final data = ai.data;
    final updated = data?.generatedAt == null
        ? null
        : DateFormat('d MMM, h:mm a').format(data!.generatedAt!);
    final sections = data?.sections ?? const <SectionOption>[];
    return Wrap(
      spacing: 12,
      runSpacing: 12,
      crossAxisAlignment: WrapCrossAlignment.center,
      alignment: WrapAlignment.spaceBetween,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Academy insights',
                  style: TextStyle(
                      color: c.textPrimary,
                      fontSize: 22,
                      fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              Text(
                  updated == null
                      ? 'Performance, risk and fee analytics from your academy records.'
                      : 'Calculated from your academy records · updated $updated',
                  style: TextStyle(color: c.textMuted, fontSize: 12.5)),
            ],
          ),
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (sections.isNotEmpty)
              Container(
                constraints: const BoxConstraints(maxWidth: 230),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  color: c.surface.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: c.border.withValues(alpha: 0.6)),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String?>(
                    value: sections.any((s) => s.id == ai.sectionId)
                        ? ai.sectionId
                        : null,
                    isExpanded: true,
                    isDense: true,
                    dropdownColor: c.surface,
                    hint: Text('All classes',
                        style: TextStyle(color: c.textPrimary, fontSize: 13)),
                    style: TextStyle(color: c.textPrimary, fontSize: 13),
                    items: [
                      const DropdownMenuItem<String?>(
                          value: null, child: Text('All classes')),
                      for (final s in sections)
                        DropdownMenuItem<String?>(
                            value: s.id,
                            child: Text('${s.label} (${s.students})',
                                overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: ai.loading
                        ? null
                        : (v) => ai.load(sectionId: v, refresh: false),
                  ),
                ),
              ),
            const SizedBox(width: 8),
            IconButton.filledTonal(
              tooltip: 'Refresh insights',
              onPressed: ai.loading ? null : onRefresh,
              icon: ai.loading
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
      ],
    );
  }
}

// --- Dashboard body ------------------------------------------------------------

int _cols(double w) => w >= 1000 ? 2 : 1;

class _Dashboard extends StatelessWidget {
  final InsightsDashboard data;
  const _Dashboard({required this.data});

  void _openList(BuildContext context, {String? risk}) => Navigator.push(
      context,
      MaterialPageRoute(
          builder: (_) => StudentRiskScreen(
              initialRisk: risk, initialSectionId: data.sectionId)));

  @override
  Widget build(BuildContext context) {
    final p = InsightPalette.of(context);
    final o = data.overview;
    final r = data.risk;
    final attention = r.high + r.medium;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ResponsiveGrid(
          gap: 12,
          columns: (w) => w >= 1000 ? 4 : (w >= 560 ? 2 : 1),
          children: [
            KpiTile(
                label: 'Enrolled students',
                value: '${o.totalStudents}',
                caption: '${o.assessed} with assessment results',
                icon: Icons.groups_rounded,
                tint: AppColors.accent),
            KpiTile(
                label: 'Need academic attention',
                value: '$attention',
                caption: '${r.high} high · ${r.medium} medium risk',
                icon: Icons.person_search_rounded,
                tint: attention > 0 ? AppColors.warning : AppColors.success),
            KpiTile(
                label: 'Academy average',
                value: formatPct(o.academyAverage),
                caption: '${o.totalAssessments} results recorded',
                icon: Icons.school_rounded,
                tint: AppColors.accent),
            KpiTile(
                label: 'Fee collection rate',
                value: formatPct(data.fees.collectionRate),
                caption: data.fees.challans == 0
                    ? 'No challans recorded'
                    : '${formatMoney(data.fees.collected)} of ${formatMoney(data.fees.billed)}',
                icon: Icons.account_balance_wallet_rounded,
                tint: AppColors.success),
          ],
        ),
        if (data.notes.isNotEmpty) ...[
          const SizedBox(height: 12),
          for (final n in data.notes)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: _Banner(n, AppColors.accent, Icons.info_outline_rounded),
            ),
        ],
        const SizedBox(height: 16),
        ResponsiveGrid(columns: _cols, children: [
          InsightCard(
            title: 'Student performance overview',
            subtitle:
                'Students grouped by their average across all recorded results.',
            icon: Icons.donut_large_rounded,
            child: DonutChart(
              centerLabel: 'students',
              emptyText: 'No enrolled students yet.',
              segments: [
                DonutSegment('Excellent', o.excellent, p.good,
                    icon: Icons.star_rounded,
                    hint: o.bands['excellent'] ?? '80% and above'),
                DonutSegment('Average', o.average, p.current,
                    icon: Icons.trending_flat_rounded,
                    hint: o.bands['average'] ?? '50–79%'),
                DonutSegment(
                    'Needs improvement', o.needsImprovement, p.critical,
                    icon: Icons.trending_down_rounded,
                    hint: o.bands['needs_improvement'] ?? 'below 50%'),
                DonutSegment('No results yet', o.notAssessed, p.neutral,
                    icon: Icons.hourglass_empty_rounded),
              ],
            ),
          ),
          InsightCard(
            title: 'Student risk analysis',
            subtitle: 'Based on marks, falling results and attendance.',
            icon: Icons.shield_outlined,
            trailing: TextButton(
                onPressed: () => _openList(context, risk: 'attention'),
                child: const Text('View details')),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DonutChart(
                  centerLabel: 'students',
                  emptyText: 'No enrolled students yet.',
                  onSegmentTap: (i) => _openList(context,
                      risk: const [
                        'high',
                        'medium',
                        'low',
                        'insufficient_data'
                      ][i]),
                  segments: [
                    DonutSegment('High risk', r.high, p.critical,
                        icon: riskIcon('high')),
                    DonutSegment('Medium risk', r.medium, p.warn,
                        icon: riskIcon('medium')),
                    DonutSegment('Low risk', r.low, p.good,
                        icon: riskIcon('low')),
                    DonutSegment(
                        'Not enough data', r.insufficientData, p.neutral,
                        icon: riskIcon('insufficient_data')),
                  ],
                ),
                if (r.rule.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  _Explainer(r.rule),
                ],
              ],
            ),
          ),
        ]),
        const SizedBox(height: 16),
        _RecommendationsCard(
            data: data, onViewAll: () => _openList(context, risk: 'attention')),
        const SizedBox(height: 16),
        AskInsightsPanel(suggestions: data.suggestedQuestions),
        const SizedBox(height: 16),
        const _SectionTitle('Academic performance trends'),
        ResponsiveGrid(columns: _cols, children: [
          InsightCard(
            title: 'Monthly academic progress',
            subtitle: 'Average of all results recorded each month.',
            icon: Icons.show_chart_rounded,
            child: data.monthly.where((m) => m.average != null).isEmpty
                ? const EmptyInsight('No dated assessment results yet.')
                : PercentLineChart(
                    color: p.current,
                    points: [
                      for (final m in data.monthly)
                        if (m.average != null)
                          LinePoint(m.label, m.average!,
                              note:
                                  '${m.assessments} results · ${m.students} students'),
                    ],
                  ),
          ),
          InsightCard(
            title: 'Previous vs latest assessment',
            subtitle:
                "Each student's latest result compared with their previous one, by subject.",
            icon: Icons.compare_arrows_rounded,
            child: data.examComparison.isEmpty
                ? const EmptyInsight(
                    'Needs at least two results per student in a subject.')
                : Column(
                    children: [
                      VerticalBars(
                        series: [
                          BarSeries('Previous', p.previous),
                          BarSeries('Latest', p.current),
                        ],
                        groups: [
                          for (final e in data.examComparison)
                            BarGroup(e.subject, [e.previous, e.current]),
                        ],
                        maxY: 100,
                        axisLabel: (v) => '${v.round()}%',
                        valueLabel: formatPct,
                      ),
                      const SizedBox(height: 10),
                      ChartLegend([
                        LegendItem('Previous', p.previous),
                        LegendItem('Latest', p.current),
                      ]),
                    ],
                  ),
          ),
          InsightCard(
            title: 'Class-wise performance',
            subtitle: 'Average result per class section.',
            icon: Icons.class_rounded,
            child: data.classes.where((x) => x.average != null).isEmpty
                ? const EmptyInsight('No class results yet.')
                : HorizontalBars(
                    marker: 50,
                    markerLabel: 'Pass mark (50%)',
                    bars: [
                      for (final x in [...data.classes]..sort(
                          (a, b) => (a.average ?? 0).compareTo(b.average ?? 0)))
                        if (x.average != null)
                          HBar(x.label, x.average!, formatPct(x.average),
                              x.average! < 50 ? p.critical : p.current,
                              note:
                                  '${x.students} students · ${x.assessments} results'),
                    ],
                  ),
          ),
          _SubjectCard(data: data),
        ]),
        const SizedBox(height: 16),
        const _SectionTitle('Fee collection insights'),
        _FeeCard(fees: data.fees),
        const SizedBox(height: 16),
        _AiStatusCard(data: data),
      ],
    );
  }
}

class _SubjectCard extends StatelessWidget {
  final InsightsDashboard data;
  const _SubjectCard({required this.data});
  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final p = InsightPalette.of(context);
    final s = data.subjects;
    final list = [...s.list.where((x) => x.average != null)]
      ..sort((a, b) => b.average!.compareTo(a.average!));
    return InsightCard(
      title: 'Subject strength analysis',
      subtitle:
          'Average result per subject. Flagged subjects need teacher attention.',
      icon: Icons.menu_book_rounded,
      child: list.isEmpty
          ? const EmptyInsight('No subject results yet.')
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(spacing: 8, runSpacing: 8, children: [
                  if (s.strongest != null)
                    StatusPill(
                        'Strongest: ${s.strongest!.subject} ${formatPct(s.strongest!.average)}',
                        p.good,
                        icon: Icons.arrow_upward_rounded),
                  if (s.weakest != null)
                    StatusPill(
                        'Weakest: ${s.weakest!.subject} ${formatPct(s.weakest!.average)}',
                        p.critical,
                        icon: Icons.arrow_downward_rounded),
                ]),
                const SizedBox(height: 10),
                HorizontalBars(
                  marker: 50,
                  markerLabel: 'Pass mark (50%)',
                  bars: [
                    for (final x in list)
                      HBar(x.subject, x.average!, formatPct(x.average),
                          x.needsAttention ? p.warn : p.current,
                          flag: x.needsAttention ? Icons.flag_rounded : null,
                          note:
                              '${x.belowPass} of ${x.students} students below 50%'),
                  ],
                ),
                if (s.needsAttention.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Row(children: [
                    const Icon(Icons.flag_rounded,
                        size: 14, color: AppColors.warning),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                          'Needs teacher attention: ${s.needsAttention.join(', ')}',
                          style:
                              TextStyle(color: c.textSecondary, fontSize: 12)),
                    ),
                  ]),
                ],
              ],
            ),
    );
  }
}

class _FeeCard extends StatelessWidget {
  final FeeInsights fees;
  const _FeeCard({required this.fees});
  @override
  Widget build(BuildContext context) {
    final p = InsightPalette.of(context);
    if (fees.challans == 0) {
      return const InsightCard(
        title: 'Fee collection',
        icon: Icons.payments_rounded,
        child: EmptyInsight('No fee challans are recorded yet.'),
      );
    }
    return InsightCard(
      title: 'Fee collection',
      subtitle: 'From issued challans. Overdue = unpaid after the due date.',
      icon: Icons.payments_rounded,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ResponsiveGrid(
            gap: 10,
            columns: (w) => w >= 900 ? 4 : 2,
            children: [
              _MiniStat('Collected', formatMoney(fees.collected), p.good,
                  Icons.check_circle_rounded),
              _MiniStat('Pending (not yet due)', formatMoney(fees.pending),
                  p.warn, Icons.schedule_rounded),
              _MiniStat('Overdue', formatMoney(fees.overdue), p.critical,
                  Icons.error_rounded,
                  caption: '${fees.overdueChallans} challans'),
              _MiniStat('Collection rate', formatPct(fees.collectionRate),
                  AppColors.accent, Icons.percent_rounded,
                  caption: 'of ${formatMoney(fees.billed)} billed'),
            ],
          ),
          const SizedBox(height: 18),
          if (fees.monthly.isNotEmpty) ...[
            VerticalBars(
              stacked: true,
              series: [
                BarSeries('Collected', p.good),
                BarSeries('Pending', p.warn),
                BarSeries('Overdue', p.critical),
              ],
              groups: [
                for (final m in fees.monthly.length > 12
                    ? fees.monthly.sublist(fees.monthly.length - 12)
                    : fees.monthly)
                  BarGroup(m.label, [m.collected, m.pending, m.overdue]),
              ],
              axisLabel: formatMoneyShort,
              valueLabel: formatMoney,
            ),
            const SizedBox(height: 10),
            ChartLegend([
              LegendItem('Collected', p.good, icon: Icons.check_circle_rounded),
              LegendItem('Pending', p.warn, icon: Icons.schedule_rounded),
              LegendItem('Overdue', p.critical, icon: Icons.error_rounded),
            ]),
          ],
        ],
      ),
    );
  }
}

class _MiniStat extends StatelessWidget {
  final String label, value;
  final String? caption;
  final Color color;
  final IconData icon;
  const _MiniStat(this.label, this.value, this.color, this.icon,
      {this.caption});
  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 6),
            Expanded(
              child: Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: c.textSecondary, fontSize: 11.5)),
            ),
          ]),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(value,
                style: TextStyle(
                    color: c.textPrimary,
                    fontSize: 17,
                    fontWeight: FontWeight.w800)),
          ),
          if (caption != null)
            Text(caption!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: c.textMuted, fontSize: 10.5)),
        ],
      ),
    );
  }
}

// --- Recommendations -----------------------------------------------------------

class _RecommendationsCard extends StatelessWidget {
  final InsightsDashboard data;
  final VoidCallback onViewAll;
  const _RecommendationsCard({required this.data, required this.onViewAll});

  static IconData _icon(String category) => recommendationIcon(category);

  /// Opens the drill-down: exactly the students behind this action, in the
  /// class section the dashboard is showing.
  void _open(BuildContext context, Recommendation r) => Navigator.push(
      context,
      MaterialPageRoute(
          settings: RouteSettings(name: 'recommendation:${r.id}'),
          builder: (_) => StudentRiskScreen(
              recommendation: r, initialSectionId: data.sectionId)));

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final p = InsightPalette.of(context);
    final recs = data.recommendations;
    return InsightCard(
      title: 'Recommended actions',
      subtitle: data.attentionCount == 0
          ? 'Every recommendation is backed by the named students\' records.'
          : '${data.attentionCount} student${data.attentionCount == 1 ? ' needs' : 's need'} academic attention. Each action lists the students it is based on.',
      icon: Icons.tips_and_updates_rounded,
      trailing: data.attentionCount > 0
          ? TextButton(onPressed: onViewAll, child: const Text('All students'))
          : null,
      child: recs.isEmpty
          ? const EmptyInsight(
              'No action needed right now — no attendance, academic or fee concerns were found in the records.',
              icon: Icons.verified_rounded)
          : ResponsiveGrid(
              columns: (w) => w >= 900 ? 2 : 1,
              gap: 12,
              children: [
                for (final r in recs)
                  _RecommendationTile(
                    accent: r.priority == 'high' ? p.critical : p.warn,
                    semanticLabel: 'Open: ${r.title}',
                    onOpen: () => _open(context, r),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(_icon(r.category),
                                size: 18, color: c.accentText),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(r.title,
                                  style: TextStyle(
                                      color: c.textPrimary,
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700)),
                            ),
                            const SizedBox(width: 6),
                            StatusPill(
                                r.priority == 'high'
                                    ? 'High priority'
                                    : 'Medium',
                                r.priority == 'high' ? p.critical : p.warn),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(r.detail,
                            style: TextStyle(
                                color: c.textSecondary,
                                fontSize: 12,
                                height: 1.35)),
                        if (r.students.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final s in r.students)
                                Tooltip(
                                  message: s.detail,
                                  child: ActionChip(
                                    visualDensity: VisualDensity.compact,
                                    avatar: Icon(riskIcon(s.risk),
                                        size: 14, color: p.risk(s.risk)),
                                    label: Text(s.name,
                                        style: const TextStyle(fontSize: 12)),
                                    onPressed: () => Navigator.push(
                                        context,
                                        MaterialPageRoute(
                                            builder: (_) =>
                                                StudentRiskDetailScreen(
                                                    studentId: s.studentId,
                                                    studentName: s.name))),
                                  ),
                                ),
                              if (r.count > r.students.length)
                                Padding(
                                  padding: const EdgeInsets.only(top: 6),
                                  child: Text(
                                      '+${r.count - r.students.length} more',
                                      style: TextStyle(
                                          color: c.textMuted, fontSize: 12)),
                                ),
                            ],
                          ),
                        ],
                        const SizedBox(height: 10),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            Text(
                                r.count == 0
                                    ? 'View details'
                                    : 'View ${r.count} student${r.count == 1 ? '' : 's'}',
                                style: TextStyle(
                                    color: c.accentText,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700)),
                            const SizedBox(width: 2),
                            Icon(Icons.arrow_forward_rounded,
                                size: 16, color: c.accentText),
                          ],
                        ),
                      ],
                    ),
                  ),
              ],
            ),
    );
  }
}

/// A recommendation card: the whole card opens its drill-down. Keeps the
/// card's look; adds a hover lift, a click cursor, focus/keyboard support and
/// an ink ripple. Student chips inside stay separately tappable.
class _RecommendationTile extends StatefulWidget {
  final Color accent;
  final String semanticLabel;
  final VoidCallback onOpen;
  final Widget child;
  const _RecommendationTile(
      {required this.accent,
      required this.semanticLabel,
      required this.onOpen,
      required this.child});

  @override
  State<_RecommendationTile> createState() => _RecommendationTileState();
}

class _RecommendationTileState extends State<_RecommendationTile> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final radius = BorderRadius.circular(12);
    return Semantics(
      button: true,
      label: widget.semanticLabel,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        decoration: BoxDecoration(
          borderRadius: radius,
          boxShadow: _hover
              ? [
                  BoxShadow(
                      color: widget.accent.withValues(alpha: 0.18),
                      blurRadius: 14,
                      offset: const Offset(0, 4))
                ]
              : const [],
        ),
        child: Material(
          color: c.surfaceAlt.withValues(alpha: _hover ? 0.85 : 0.6),
          borderRadius: radius,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: widget.onOpen,
            onHover: (v) => setState(() => _hover = v),
            mouseCursor: SystemMouseCursors.click,
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                border:
                    Border(left: BorderSide(color: widget.accent, width: 3)),
              ),
              child: widget.child,
            ),
          ),
        ),
      ),
    );
  }
}

// --- AI status (plain language) ------------------------------------------------

class _AiStatusCard extends StatelessWidget {
  final InsightsDashboard data;
  const _AiStatusCard({required this.data});

  static String _reliability(String? r) => switch (r) {
        'good' => 'Good reliability',
        'moderate' => 'Moderate reliability',
        'limited' => 'Limited reliability',
        'unverified' => 'Unverified',
        _ => 'Not active',
      };

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final p = InsightPalette.of(context);
    return Consumer<AdminAiProvider>(builder: (context, ai, _) {
      Widget row(String title, AiModelState m, IconData icon) {
        final color = !m.active
            ? p.neutral
            : (m.reliability == 'good'
                ? p.good
                : (m.reliability == 'moderate' ? p.current : p.warn));
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 20, color: c.accentText),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(title,
                            style: TextStyle(
                                color: c.textPrimary,
                                fontWeight: FontWeight.w700,
                                fontSize: 13.5)),
                        StatusPill(
                            _reliability(m.active ? m.reliability : null),
                            color,
                            icon: m.active
                                ? Icons.check_rounded
                                : Icons.pause_circle_outline_rounded),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(m.summary,
                        style: TextStyle(
                            color: c.textSecondary,
                            fontSize: 12,
                            height: 1.35)),
                  ],
                ),
              ),
            ],
          ),
        );
      }

      return InsightCard(
        title: 'AI forecasting',
        subtitle:
            'Forecasts add early-warning signals; every figure above comes from your records.',
        icon: Icons.auto_awesome_rounded,
        trailing: TextButton.icon(
          onPressed: ai.updatingModels ? null : ai.updateModels,
          icon: ai.updatingModels
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.sync_rounded, size: 16),
          label: const Text('Update models'),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            row('Academic forecast', data.academicForecast,
                Icons.trending_up_rounded),
            Divider(color: c.border.withValues(alpha: 0.5)),
            row('Fee payment forecast', data.feeForecast,
                Icons.receipt_long_rounded),
            if (ai.modelMessage != null) ...[
              const SizedBox(height: 8),
              _Banner(ai.modelMessage!, AppColors.accent,
                  Icons.info_outline_rounded),
            ],
          ],
        ),
      );
    });
  }
}

// --- Small pieces ---------------------------------------------------------------

class _SectionTitle extends StatelessWidget {
  final String text;
  const _SectionTitle(this.text);
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(2, 4, 2, 10),
        child: Text(text,
            style: TextStyle(
                color: context.appColors.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.w800)),
      );
}

class _Explainer extends StatelessWidget {
  final String text;
  const _Explainer(this.text);
  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    return Material(
      type: MaterialType.transparency,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: EdgeInsets.zero,
          dense: true,
          leading:
              Icon(Icons.help_outline_rounded, size: 18, color: c.textMuted),
          title: Text('How is risk decided?',
              style: TextStyle(color: c.textSecondary, fontSize: 12.5)),
          children: [
            Text(text,
                style:
                    TextStyle(color: c.textMuted, fontSize: 12, height: 1.4)),
          ],
        ),
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  final String text;
  final Color color;
  final IconData icon;
  const _Banner(this.text, this.color, this.icon);
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withValues(alpha: 0.3)),
        ),
        child: Row(children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Text(text,
                style: TextStyle(
                    color: context.appColors.textSecondary, fontSize: 12.5)),
          ),
        ]),
      );
}

class _DashboardSkeleton extends StatelessWidget {
  const _DashboardSkeleton();
  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ResponsiveGrid(
          gap: 12,
          columns: (w) => w >= 1000 ? 4 : (w >= 560 ? 2 : 1),
          children: List.generate(4, (_) => const SkeletonBlock(height: 82)),
        ),
        const SizedBox(height: 16),
        ResponsiveGrid(
          columns: _cols,
          children: List.generate(2, (_) => const SkeletonBlock(height: 250)),
        ),
        const SizedBox(height: 16),
        const SkeletonBlock(height: 200),
        const SizedBox(height: 16),
        ResponsiveGrid(
          columns: _cols,
          children: List.generate(2, (_) => const SkeletonBlock(height: 260)),
        ),
      ],
    );
  }
}
