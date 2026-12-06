import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/theme_extensions.dart';
import '../../../data/remote/insights_service.dart';
import 'insight_widgets.dart';
import 'insights_scaffold.dart';

/// One student's risk details: why they are flagged (each reason quotes the
/// record behind it), what to do, and their academic, attendance and fee
/// history.
class StudentRiskDetailScreen extends StatefulWidget {
  final String studentId;
  final String studentName;
  final InsightsService? service;
  const StudentRiskDetailScreen(
      {super.key,
      required this.studentId,
      required this.studentName,
      this.service});

  @override
  State<StudentRiskDetailScreen> createState() =>
      _StudentRiskDetailScreenState();
}

class _StudentRiskDetailScreenState extends State<StudentRiskDetailScreen> {
  late final InsightsService _service = widget.service ?? InsightsService();
  StudentRiskDetail? _data;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final d = await _service.student(widget.studentId);
      if (mounted) setState(() => _data = d);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget body;
    if (_loading && _data == null) {
      body = ListView(
        padding: const EdgeInsets.all(16),
        children: const [
          SkeletonBlock(height: 110),
          SizedBox(height: 14),
          SkeletonBlock(height: 160),
          SizedBox(height: 14),
          SkeletonBlock(height: 240),
        ],
      );
    } else if (_data == null) {
      body = ListView(padding: const EdgeInsets.all(16), children: [
        InsightError(message: _error ?? 'Unknown error', onRetry: _load),
      ]);
    } else {
      body = RefreshIndicator(onRefresh: _load, child: _content(_data!));
    }
    return insightsScaffold(context, title: widget.studentName, body: body);
  }

  Widget _content(StudentRiskDetail d) {
    final c = context.appColors;
    final p = InsightPalette.of(context);
    final s = d.summary;
    return LayoutBuilder(builder: (context, box) {
      final pad = box.maxWidth < 600 ? 14.0 : 24.0;
      return ListView(
        padding: EdgeInsets.fromLTRB(pad, 12, pad, 40),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1100),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Identity
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(s.name,
                          style: TextStyle(
                              color: c.textPrimary,
                              fontSize: 22,
                              fontWeight: FontWeight.w800)),
                      StatusPill(riskLabel(s.risk), p.risk(s.risk),
                          icon: riskIcon(s.risk)),
                      if (s.isDemo)
                        StatusPill('Demo record', p.neutral,
                            icon: Icons.science_outlined),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                      [
                        s.classLabel,
                        if (s.rollNumber != null) 'Roll ${s.rollNumber}'
                      ].where((x) => x.isNotEmpty).join(' · '),
                      style: TextStyle(color: c.textMuted, fontSize: 13)),
                  const SizedBox(height: 16),
                  ResponsiveGrid(
                    gap: 12,
                    columns: (w) => w >= 900 ? 4 : 2,
                    children: [
                      KpiTile(
                          label: 'Average',
                          value: formatPct(s.average),
                          caption: '${s.assessments} results',
                          icon: Icons.school_rounded,
                          tint: AppColors.accent),
                      KpiTile(
                          label: 'Attendance',
                          value: formatPct(d.attPct),
                          caption: d.attTotal == 0
                              ? 'Not marked in ${d.windowDays} days'
                              : 'last ${d.windowDays} days · ${d.attTotal} sessions',
                          icon: Icons.event_available_rounded,
                          tint: AppColors.success),
                      KpiTile(
                          label: 'Overdue fees',
                          value: formatMoney(d.overdueAmount),
                          caption: 'Open: ${formatMoney(d.outstanding)}',
                          icon: Icons.receipt_long_rounded,
                          tint: d.overdueAmount > 0
                              ? AppColors.danger
                              : AppColors.success),
                      KpiTile(
                          label: 'Bills paid late',
                          value: d.paidChallans == 0
                              ? '—'
                              : '${d.paidLate} of ${d.paidChallans}',
                          caption: d.averageDaysLate == null
                              ? null
                              : '${d.averageDaysLate!.toStringAsFixed(0)} days late on average',
                          icon: Icons.schedule_rounded,
                          tint: AppColors.warning),
                    ],
                  ),
                  const SizedBox(height: 16),
                  ResponsiveGrid(
                    columns: (w) => w >= 900 ? 2 : 1,
                    children: [
                      _whyCard(d),
                      _actionsCard(d),
                    ],
                  ),
                  const SizedBox(height: 16),
                  ResponsiveGrid(
                    columns: (w) => w >= 900 ? 2 : 1,
                    children: [
                      _academicCard(d),
                      _subjectsCard(d),
                      _attendanceCard(d),
                      _feesCard(d),
                    ],
                  ),
                  const SizedBox(height: 16),
                  _recentResultsCard(d),
                ],
              ),
            ),
          ),
        ],
      );
    });
  }

  Widget _whyCard(StudentRiskDetail d) {
    final c = context.appColors;
    IconData icon(String category) => switch (category) {
          'attendance' => Icons.event_busy_rounded,
          'fees' => Icons.receipt_long_rounded,
          _ => Icons.school_rounded,
        };
    return InsightCard(
      title: 'Why this student is flagged',
      subtitle: 'Each reason is taken from the student\'s records.',
      icon: Icons.manage_search_rounded,
      child: d.concerns.isEmpty
          ? EmptyInsight(
              d.summary.risk == 'insufficient_data'
                  ? 'Not enough marks or attendance are recorded to judge this student yet.'
                  : 'No concerns: results and attendance are on track.',
              icon: Icons.verified_rounded)
          : Column(
              children: [
                for (final x in d.concerns)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(icon(x.category),
                            size: 18,
                            color: x.severity == 'high'
                                ? AppColors.danger
                                : AppColors.warning),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(x.text,
                              style: TextStyle(
                                  color: c.textPrimary,
                                  fontSize: 13,
                                  height: 1.35)),
                        ),
                      ],
                    ),
                  ),
                if (d.forecastSubject != null &&
                    d.academicForecast.summary.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                        'About the AI forecast: ${d.academicForecast.summary}',
                        style: TextStyle(color: c.textMuted, fontSize: 11.5)),
                  ),
              ],
            ),
    );
  }

  Widget _actionsCard(StudentRiskDetail d) {
    final c = context.appColors;
    return InsightCard(
      title: 'Recommended intervention',
      icon: Icons.tips_and_updates_rounded,
      child: Column(
        children: [
          for (var i = 0; i < d.actions.length; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CircleAvatar(
                    radius: 11,
                    backgroundColor: AppColors.accent.withValues(alpha: 0.18),
                    child: Text('${i + 1}',
                        style: TextStyle(
                            color: c.accentText,
                            fontSize: 11,
                            fontWeight: FontWeight.w800)),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(d.actions[i],
                        style: TextStyle(
                            color: c.textPrimary, fontSize: 13, height: 1.35)),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _academicCard(StudentRiskDetail d) {
    final p = InsightPalette.of(context);
    final points = [
      for (final m in d.monthlyAverage)
        if (m.average != null)
          LinePoint(m.label, m.average!, note: '${m.assessments} results'),
    ];
    return InsightCard(
      title: 'Academic history',
      subtitle: 'Monthly average of this student\'s results.',
      icon: Icons.show_chart_rounded,
      child: points.isEmpty
          ? const EmptyInsight('No results recorded yet.')
          : PercentLineChart(points: points, color: p.current, height: 200),
    );
  }

  Widget _subjectsCard(StudentRiskDetail d) {
    final p = InsightPalette.of(context);
    return InsightCard(
      title: 'Subjects',
      subtitle: 'Average per subject; tooltip shows previous → latest.',
      icon: Icons.menu_book_rounded,
      child: d.subjects.where((x) => x.average != null).isEmpty
          ? const EmptyInsight('No subject results yet.')
          : HorizontalBars(
              marker: 50,
              markerLabel: 'Pass mark (50%)',
              bars: [
                for (final x in d.subjects)
                  if (x.average != null)
                    HBar(x.subject, x.average!, formatPct(x.average),
                        x.average! < 50 ? p.critical : p.current,
                        note: x.previous == null
                            ? '${x.assessments} result'
                            : 'Previous ${formatPct(x.previous)} → latest ${formatPct(x.latest)}'),
              ],
            ),
    );
  }

  Widget _attendanceCard(StudentRiskDetail d) {
    final c = context.appColors;
    final p = InsightPalette.of(context);
    return InsightCard(
      title: 'Attendance history',
      subtitle: 'Sessions per month (last 6 months with records).',
      icon: Icons.event_available_rounded,
      child: d.attendanceMonthly.isEmpty
          ? const EmptyInsight('No attendance recorded.')
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                VerticalBars(
                  stacked: true,
                  height: 190,
                  series: [
                    BarSeries('Present', p.good),
                    BarSeries('Late', p.warn),
                    BarSeries('Absent', p.critical),
                  ],
                  groups: [
                    for (final m in d.attendanceMonthly)
                      BarGroup(m.label, [
                        m.present.toDouble(),
                        m.late.toDouble(),
                        m.absent.toDouble()
                      ]),
                  ],
                  axisLabel: (v) => '${v.round()}',
                  valueLabel: (v) => '${v.round()} sessions',
                ),
                const SizedBox(height: 8),
                ChartLegend([
                  LegendItem('Present', p.good,
                      icon: Icons.check_circle_rounded),
                  LegendItem('Late', p.warn, icon: Icons.schedule_rounded),
                  LegendItem('Absent', p.critical, icon: Icons.cancel_rounded),
                ]),
                if (d.recentAbsences.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text('Recent absences',
                      style: TextStyle(
                          color: c.textSecondary,
                          fontSize: 12,
                          fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final day in d.recentAbsences)
                        Chip(
                          visualDensity: VisualDensity.compact,
                          label: Text(_day(day),
                              style: const TextStyle(fontSize: 11.5)),
                        ),
                    ],
                  ),
                ],
              ],
            ),
    );
  }

  static String _day(String iso) {
    final d = DateTime.tryParse(iso);
    return d == null ? iso : DateFormat('d MMM').format(d);
  }

  Widget _feesCard(StudentRiskDetail d) {
    final c = context.appColors;
    final p = InsightPalette.of(context);
    Color color(String status) => switch (status) {
          'PAID' => p.good,
          'OVERDUE' => p.critical,
          _ => p.warn,
        };
    return InsightCard(
      title: 'Fee record',
      subtitle: 'Most recent challans.',
      icon: Icons.receipt_long_rounded,
      child: d.challans.isEmpty
          ? const EmptyInsight('No fee challans recorded.')
          : Column(
              children: [
                for (final ch in d.challans.take(6))
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(ch.label,
                                  style: TextStyle(
                                      color: c.textPrimary, fontSize: 13)),
                              Text(
                                  ch.paidAt != null
                                      ? 'Paid ${DateFormat('d MMM y').format(ch.paidAt!)}'
                                      : ch.dueDate == null
                                          ? ''
                                          : 'Due ${DateFormat('d MMM y').format(ch.dueDate!)}',
                                  style: TextStyle(
                                      color: c.textMuted, fontSize: 11.5)),
                            ],
                          ),
                        ),
                        Text(formatMoney(ch.amount),
                            style: TextStyle(
                                color: c.textPrimary,
                                fontWeight: FontWeight.w700,
                                fontSize: 13)),
                        const SizedBox(width: 10),
                        StatusPill(
                            ch.status == 'PAID'
                                ? 'Paid'
                                : ch.status == 'OVERDUE'
                                    ? 'Overdue'
                                    : 'Pending',
                            color(ch.status)),
                      ],
                    ),
                  ),
              ],
            ),
    );
  }

  Widget _recentResultsCard(StudentRiskDetail d) {
    final c = context.appColors;
    final recent = d.history.reversed.take(10).toList();
    return InsightCard(
      title: 'Recent results',
      icon: Icons.fact_check_rounded,
      child: recent.isEmpty
          ? const EmptyInsight('No results recorded yet.')
          : Column(
              children: [
                for (final r in recent)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(r.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      color: c.textPrimary, fontSize: 13)),
                              Text(
                                  [
                                    r.subject,
                                    if (r.date != null)
                                      DateFormat('d MMM y').format(r.date!)
                                  ].join(' · '),
                                  style: TextStyle(
                                      color: c.textMuted, fontSize: 11.5)),
                            ],
                          ),
                        ),
                        Text(r.marks,
                            style: TextStyle(
                                color: c.textSecondary, fontSize: 12)),
                        const SizedBox(width: 12),
                        SizedBox(
                          width: 52,
                          child: Text(formatPct(r.percentage),
                              textAlign: TextAlign.right,
                              style: TextStyle(
                                  color: (r.percentage ?? 0) < 50
                                      ? AppColors.danger
                                      : c.textPrimary,
                                  fontWeight: FontWeight.w800,
                                  fontSize: 13)),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
    );
  }
}
