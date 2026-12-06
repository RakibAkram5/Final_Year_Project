import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/theme_extensions.dart';
import '../../../data/remote/insights_service.dart';
import 'insight_widgets.dart';
import 'insights_scaffold.dart';
import '../screens/unpaid_students_screen.dart';
import 'student_risk_detail_screen.dart';

/// Searchable, filterable, paginated list of students with their risk level,
/// the record-level reasons and a recommended action.
///
/// With [recommendation] it is the drill-down of one "Recommended actions"
/// card: it lists exactly the students behind that action (computed by the
/// same server rules as the card) and, for each, the facts it is based on —
/// subject marks, falling results, attendance with parent contacts, open fee
/// challans or the AI forecast.
class StudentRiskScreen extends StatefulWidget {
  final String? initialRisk;
  final String? initialSectionId;
  final Recommendation? recommendation;
  final InsightsService? service;
  const StudentRiskScreen(
      {super.key,
      this.initialRisk,
      this.initialSectionId,
      this.recommendation,
      this.service});

  @override
  State<StudentRiskScreen> createState() => _StudentRiskScreenState();
}

class _StudentRiskScreenState extends State<StudentRiskScreen> {
  late final InsightsService _service = widget.service ?? InsightsService();
  final _search = TextEditingController();
  final _scroll = ScrollController();
  Timer? _debounce;

  String? _risk;
  String? _sectionId;
  late String _sort =
      widget.recommendation == null ? 'priority' : 'recommendation';
  final List<StudentRiskSummary> _items = [];
  StudentRiskPage? _page;
  bool _loading = false;
  String? _error;
  int _token = 0;

  static const _filters = <(String?, String)>[
    ('attention', 'Need attention'),
    ('high', 'High'),
    ('medium', 'Medium'),
    ('low', 'Low'),
    ('insufficient_data', 'Not enough data'),
    (null, 'All'),
  ];

  @override
  void initState() {
    super.initState();
    _risk = widget.initialRisk;
    _sectionId = widget.initialSectionId;
    _scroll.addListener(() {
      if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 300 &&
          !_loading &&
          (_page?.hasMore ?? false)) {
        _load(append: true);
      }
    });
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load({bool append = false}) async {
    final token = ++_token;
    setState(() {
      _loading = true;
      _error = null;
      if (!append) {
        _items.clear();
        _page = null;
      }
    });
    try {
      final page = await _service.students(
        search: _search.text.trim(),
        risk: _risk,
        recommendation: widget.recommendation?.id,
        sectionId: _sectionId,
        sort: _sort,
        page: append ? (_page?.page ?? 0) + 1 : 1,
      );
      if (!mounted || token != _token) return;
      setState(() {
        _page = page;
        _items.addAll(page.items);
      });
    } catch (e) {
      if (!mounted || token != _token) return;
      setState(() => _error = e.toString());
    } finally {
      if (mounted && token == _token) setState(() => _loading = false);
    }
  }

  void _onSearch(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), _load);
  }

  @override
  Widget build(BuildContext context) {
    return insightsScaffold(context,
        title: widget.recommendation == null
            ? 'Student risk details'
            : 'Recommended action',
        actions: [
          IconButton(
              tooltip: 'Refresh',
              onPressed: _loading ? null : _load,
              icon: const Icon(Icons.refresh_rounded)),
        ],
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1100),
            child: CustomScrollView(
              controller: _scroll,
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
                  sliver: SliverToBoxAdapter(child: _controls(context)),
                ),
                ..._results(context),
              ],
            ),
          ),
        ));
  }

  Widget _controls(BuildContext context) {
    final c = context.appColors;
    final counts = _page?.counts ?? const <String, int>{};
    int? count(String? risk) => switch (risk) {
          null =>
            counts.isEmpty ? null : counts.values.fold<int>(0, (s, v) => s + v),
          'attention' => counts.isEmpty
              ? null
              : (counts['high'] ?? 0) + (counts['medium'] ?? 0),
          _ => counts[risk],
        };
    final sections = _page?.sections ?? const <SectionOption>[];
    final focused = widget.recommendation != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (focused) ...[
          RecommendationHeader(
            // The server's current version once loaded (counts can change
            // after the dashboard was opened); the card's until then.
            recommendation: _page == null
                ? widget.recommendation!
                : (_page!.recommendation ?? widget.recommendation!),
            applies: _page == null || _page!.recommendation != null,
            loading: _loading && _page == null,
          ),
          const SizedBox(height: 12),
        ],
        TextField(
          controller: _search,
          onChanged: _onSearch,
          style: TextStyle(color: c.textPrimary, fontSize: 14),
          decoration: InputDecoration(
            hintText: 'Search by name or roll number',
            hintStyle: TextStyle(color: c.textMuted, fontSize: 13),
            prefixIcon: Icon(Icons.search_rounded, color: c.textMuted),
            filled: true,
            fillColor: c.inputFill,
            border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none),
          ),
        ),
        if (!focused) const SizedBox(height: 10),
        if (!focused)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final (value, label) in _filters)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: Text(count(value) == null
                          ? label
                          : '$label (${count(value)})'),
                      avatar: value == null || value == 'attention'
                          ? null
                          : Icon(riskIcon(value),
                              size: 15,
                              color: InsightPalette.of(context).risk(value)),
                      selected: _risk == value,
                      onSelected: (_) {
                        setState(() => _risk = value);
                        _load();
                      },
                    ),
                  ),
              ],
            ),
          ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _dropdown<String?>(
              context,
              value:
                  sections.any((s) => s.id == _sectionId) ? _sectionId : null,
              items: [
                const DropdownMenuItem(value: null, child: Text('All classes')),
                for (final s in sections)
                  DropdownMenuItem(
                      value: s.id,
                      child: Text('${s.label} (${s.students})',
                          overflow: TextOverflow.ellipsis)),
              ],
              onChanged: (v) {
                setState(() => _sectionId = v);
                _load();
              },
            ),
            _dropdown<String>(
              context,
              value: _sort,
              items: [
                if (focused)
                  const DropdownMenuItem(
                      value: 'recommendation',
                      child: Text('As ranked by this action')),
                const DropdownMenuItem(
                    value: 'priority', child: Text('Most urgent first')),
                const DropdownMenuItem(
                    value: 'average', child: Text('Lowest average first')),
                const DropdownMenuItem(
                    value: 'name', child: Text('Name (A–Z)')),
              ],
              onChanged: (v) {
                setState(() =>
                    _sort = v ?? (focused ? 'recommendation' : 'priority'));
                _load();
              },
            ),
            if (_page != null)
              Text('${_page!.total} student${_page!.total == 1 ? '' : 's'}',
                  style: TextStyle(color: c.textMuted, fontSize: 12.5)),
          ],
        ),
      ],
    );
  }

  Widget _dropdown<T>(BuildContext context,
      {required T value,
      required List<DropdownMenuItem<T>> items,
      required ValueChanged<T?> onChanged}) {
    final c = context.appColors;
    return Container(
      constraints: const BoxConstraints(maxWidth: 260),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      decoration: BoxDecoration(
        color: c.surface.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.border.withValues(alpha: 0.6)),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: value,
          isExpanded: true,
          isDense: true,
          dropdownColor: c.surface,
          style: TextStyle(color: c.textPrimary, fontSize: 13),
          items: items,
          onChanged: _loading ? null : onChanged,
        ),
      ),
    );
  }

  List<Widget> _results(BuildContext context) {
    if (_error != null && _items.isEmpty) {
      return [
        SliverPadding(
          padding: const EdgeInsets.all(14),
          sliver: SliverToBoxAdapter(
              child: InsightError(message: _error!, onRetry: _load)),
        ),
      ];
    }
    if (_loading && _items.isEmpty) {
      return [
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          sliver: SliverList.separated(
            itemCount: 5,
            separatorBuilder: (_, __) => const SizedBox(height: 10),
            itemBuilder: (_, __) => const SkeletonBlock(height: 120),
          ),
        ),
      ];
    }
    if (_items.isEmpty) {
      final rec = widget.recommendation;
      final query = _search.text.trim();
      final String message;
      if (query.isNotEmpty) {
        message = 'No students match "$query".';
      } else if (rec != null) {
        message = _page?.recommendation == null
            ? 'This action no longer applies — no student currently meets it'
                '${_sectionId == null ? '' : ' in this class'}. '
                'The records may have changed since the dashboard was loaded.'
            : 'No students in this class need this action.';
      } else if (_risk == 'attention' || _risk == 'high' || _risk == 'medium') {
        message =
            'No students in this group — none have academic or attendance concerns.';
      } else {
        message = 'No students in this group.';
      }
      return [
        SliverToBoxAdapter(
          child: EmptyInsight(message, icon: Icons.person_search_rounded),
        ),
      ];
    }
    return [
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(14, 4, 14, 24),
        sliver: SliverList.separated(
          itemCount: _items.length + 1,
          separatorBuilder: (_, __) => const SizedBox(height: 10),
          itemBuilder: (context, i) {
            if (i == _items.length) {
              if (_page?.hasMore ?? false) {
                return Center(
                  child: _loading
                      ? const Padding(
                          padding: EdgeInsets.all(12),
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : TextButton(
                          onPressed: () => _load(append: true),
                          child: const Text('Load more')),
                );
              }
              return const SizedBox(height: 8);
            }
            return StudentRiskCard(
              student: _items[i],
              recommendation: widget.recommendation,
              onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) => StudentRiskDetailScreen(
                          studentId: _items[i].studentId,
                          studentName: _items[i].name,
                          service: widget.service))),
            );
          },
        ),
      ),
    ];
  }
}

/// One student's row: identity, risk, key facts, reasons and the next action.
class StudentRiskCard extends StatelessWidget {
  final StudentRiskSummary student;
  final VoidCallback onTap;

  /// In a recommendation drill-down: shows the facts behind that action
  /// first, instead of the generic concern list.
  final Recommendation? recommendation;
  const StudentRiskCard(
      {super.key,
      required this.student,
      required this.onTap,
      this.recommendation});

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final p = InsightPalette.of(context);
    final s = student;
    final facts = <(String, String)>[
      ('Average', formatPct(s.average)),
      ('Attendance', formatPct(s.attendancePct)),
      if (s.trend != null)
        (
          'Trend',
          switch (s.trend) {
            'declining' => 'Falling',
            'improving' => 'Improving',
            _ => 'Stable',
          }
        ),
      if (s.overdueAmount > 0) ('Overdue fee', formatMoney(s.overdueAmount)),
    ];
    return Material(
      color: c.surface.withValues(alpha: 0.72),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: c.border.withValues(alpha: 0.6)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CircleAvatar(
                    radius: 18,
                    backgroundColor: p.risk(s.risk).withValues(alpha: 0.18),
                    child: Text(
                        s.name.trim().isEmpty
                            ? '?'
                            : s.name.trim()[0].toUpperCase(),
                        style: TextStyle(
                            color: c.textPrimary, fontWeight: FontWeight.w800)),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(s.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                color: c.textPrimary,
                                fontWeight: FontWeight.w700,
                                fontSize: 14.5)),
                        Text(
                            [
                              s.classLabel,
                              if (s.rollNumber != null) 'Roll ${s.rollNumber}'
                            ].where((x) => x.isNotEmpty).join(' · '),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: c.textMuted, fontSize: 12)),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      StatusPill(riskLabel(s.risk), p.risk(s.risk),
                          icon: riskIcon(s.risk)),
                      if (s.isDemo) ...[
                        const SizedBox(height: 4),
                        StatusPill('Demo record', p.neutral,
                            icon: Icons.science_outlined),
                      ],
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 14,
                runSpacing: 6,
                children: [
                  for (final (label, value) in facts)
                    RichText(
                      text: TextSpan(
                        style: TextStyle(color: c.textMuted, fontSize: 12),
                        children: [
                          TextSpan(text: '$label '),
                          TextSpan(
                              text: value,
                              style: TextStyle(
                                  color: c.textPrimary,
                                  fontWeight: FontWeight.w700)),
                        ],
                      ),
                    ),
                ],
              ),
              if (s.focus != null && recommendation != null) ...[
                const SizedBox(height: 10),
                RecommendationFocusPanel(
                    focus: s.focus!, recommendation: recommendation!),
              ] else if (s.concerns.isNotEmpty) ...[
                const SizedBox(height: 8),
                for (final concern in s.concerns.take(2))
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.circle, size: 6, color: c.textMuted),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(concern,
                              style: TextStyle(
                                  color: c.textSecondary, fontSize: 12.5)),
                        ),
                      ],
                    ),
                  ),
                if (s.concerns.length > 2)
                  Padding(
                    padding: const EdgeInsets.only(top: 2, left: 14),
                    child: Text('+${s.concerns.length - 2} more',
                        style: TextStyle(color: c.textMuted, fontSize: 11.5)),
                  ),
              ],
              if (s.primaryAction.isNotEmpty) ...[
                const SizedBox(height: 10),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.lightbulb_outline_rounded,
                        size: 16, color: AppColors.warning),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(s.primaryAction,
                          style: TextStyle(
                              color: c.textPrimary,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600)),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

// --- Recommendation drill-down ---------------------------------------------

IconData recommendationIcon(String category) => switch (category) {
      'attendance' => Icons.event_busy_rounded,
      'fees' => Icons.receipt_long_rounded,
      _ => Icons.school_rounded,
    };

/// Breadcrumb, title and explanation of the recommendation being drilled into.
class RecommendationHeader extends StatelessWidget {
  final Recommendation recommendation;
  final bool applies;
  final bool loading;
  const RecommendationHeader(
      {super.key,
      required this.recommendation,
      this.applies = true,
      this.loading = false});

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final p = InsightPalette.of(context);
    final r = recommendation;
    final high = r.priority == 'high';
    final crumb = TextStyle(color: c.textMuted, fontSize: 12);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: () => Navigator.of(context).maybePop(),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
                child: Text('AI Insights',
                    style: crumb.copyWith(
                        color: c.accentText, fontWeight: FontWeight.w600)),
              ),
            ),
            Icon(Icons.chevron_right_rounded, size: 16, color: c.textMuted),
            Text('Recommended actions', style: crumb),
            Icon(Icons.chevron_right_rounded, size: 16, color: c.textMuted),
            Text(
                switch (r.category) {
                  'attendance' => 'Attendance',
                  'fees' => 'Fees',
                  _ => 'Academic',
                },
                style: crumb.copyWith(color: c.textPrimary)),
          ],
        ),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: c.surface.withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(14),
            border: Border(
                left: BorderSide(color: high ? p.critical : p.warn, width: 3)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(recommendationIcon(r.category),
                      size: 20, color: c.accentText),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(r.title,
                        style: TextStyle(
                            color: c.textPrimary,
                            fontSize: 15.5,
                            fontWeight: FontWeight.w800)),
                  ),
                  const SizedBox(width: 6),
                  StatusPill(high ? 'High priority' : 'Medium',
                      high ? p.critical : p.warn),
                ],
              ),
              if (r.detail.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(r.detail,
                    style: TextStyle(
                        color: c.textSecondary, fontSize: 12.5, height: 1.35)),
              ],
              if (!applies) ...[
                const SizedBox(height: 6),
                Text('No student meets this action any more.',
                    style: TextStyle(color: c.textMuted, fontSize: 12)),
              ],
              if (r.category == 'fees') ...[
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => const UnpaidStudentsScreen())),
                  icon: const Icon(Icons.receipt_long_rounded, size: 16),
                  label: const Text('Open unpaid fee challans'),
                ),
              ],
              if (loading) ...[
                const SizedBox(height: 10),
                const LinearProgressIndicator(minHeight: 2),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

final DateFormat _day = DateFormat('d MMM yyyy');

/// Why this student is on the recommendation's list, from their records.
class RecommendationFocusPanel extends StatelessWidget {
  final RecommendationFocus focus;
  final Recommendation recommendation;
  const RecommendationFocusPanel(
      {super.key, required this.focus, required this.recommendation});

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final p = InsightPalette.of(context);
    final f = focus;
    final label = TextStyle(color: c.textMuted, fontSize: 11.5);
    final value = TextStyle(
        color: c.textPrimary, fontSize: 12.5, fontWeight: FontWeight.w600);
    Widget section(String title, List<Widget> children) => Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title.toUpperCase(),
                  style: label.copyWith(
                      fontWeight: FontWeight.w700, letterSpacing: 0.4)),
              const SizedBox(height: 4),
              ...children,
            ],
          ),
        );
    Widget marks(List<RecentMark> list) => Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final m in list)
              Tooltip(
                message: [
                  m.title,
                  if (m.date != null) _day.format(m.date!.toLocal()),
                ].where((x) => x.isNotEmpty).join(' · '),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: c.surface.withValues(alpha: 0.8),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                      '${m.subject} ${formatPct(m.percentage)}'
                      '${m.date == null ? '' : ' · ${DateFormat('d MMM').format(m.date!.toLocal())}'}',
                      style: TextStyle(
                          color: (m.percentage ?? 100) < 50
                              ? p.critical
                              : c.textPrimary,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600)),
                ),
              ),
          ],
        );
    final parts = <Widget>[];
    final id = recommendation.id;

    if (f.attendance != null) {
      final a = f.attendance!;
      parts.add(section('Attendance (last 90 days)', [
        Text(
            '${formatPct(a.pct)} · ${a.present} present, ${a.late} late, '
            '${a.absent} absent of ${a.total} sessions',
            style: value),
      ]));
    }
    if (f.challans.isNotEmpty) {
      parts.add(section('Unpaid fee challans', [
        for (final ch in f.challans)
          Padding(
            padding: const EdgeInsets.only(bottom: 3),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                      '${ch.number == null ? '' : 'No. ${ch.number} · '}'
                      '${ch.label.isEmpty ? 'Challan' : ch.label} · ${formatMoney(ch.amount)}'
                      '${ch.dueDate == null ? '' : ' · due ${_day.format(ch.dueDate!.toLocal())}'}',
                      style: value),
                ),
                StatusPill(ch.status == 'OVERDUE' ? 'Overdue' : 'Pending',
                    ch.status == 'OVERDUE' ? p.critical : p.warn),
              ],
            ),
          ),
        Text(
            'Outstanding ${formatMoney(f.outstanding)}'
            '${f.overdueAmount > 0 ? ' · overdue ${formatMoney(f.overdueAmount)}' : ''}'
            '${f.feeRisk != null ? ' · AI late-payment risk: ${f.feeRisk}' : ''}',
            style: label),
      ]));
    }
    if (f.declines.isNotEmpty) {
      parts.add(section('Falling marks', [
        for (final d in f.declines)
          Text('${d.subject}: ${d.values.map((v) => formatPct(v)).join(' → ')}',
              style: value.copyWith(color: p.critical)),
      ]));
    }
    if (f.subject != null) {
      final s = f.subject!;
      parts.add(section(s.subject, [
        Text(
            'Average ${formatPct(s.average)} over ${s.assessments} assessment${s.assessments == 1 ? '' : 's'}'
            ' · latest ${formatPct(s.latest)}',
            style: value),
        if (f.teachers.isNotEmpty)
          Text('Subject teacher: ${f.teachers.join(', ')}', style: label),
      ]));
    }
    if (f.forecast != null) {
      final fc = f.forecast!;
      parts.add(section('AI forecast', [
        Text(
            'Next ${fc.subject} assessment: about ${formatPct(fc.predicted?.roundToDouble())}'
            '${fc.reliability == null ? '' : ' · ${fc.reliability} reliability'}',
            style: value),
        Text('A forecast, not a recorded result.', style: label),
      ]));
    }
    if (f.recentMarks.isNotEmpty) {
      parts.add(section(
          id == 'declining' ? 'Assessment history' : 'Recent results',
          [marks(f.recentMarks)]));
    }
    if (recommendation.category == 'academic' && f.subjects.isNotEmpty) {
      parts.add(section('All subjects', [
        Text(
            f.subjects
                .map((s) => '${s.subject} ${formatPct(s.average)}')
                .join(' · '),
            style: TextStyle(color: c.textSecondary, fontSize: 12)),
      ]));
    }
    if (recommendation.category == 'attendance' ||
        recommendation.category == 'fees') {
      parts.add(section('Parent contact', [
        if (f.parents.isEmpty)
          Text('No parent account is linked to this student.', style: label)
        else
          for (final parent in f.parents) _ParentContactRow(parent: parent),
      ]));
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
      decoration: BoxDecoration(
        color: c.surfaceAlt.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (f.reason.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(recommendationIcon(recommendation.category),
                      size: 15, color: c.accentText),
                  const SizedBox(width: 6),
                  Expanded(
                      child: Text(f.reason,
                          style: value.copyWith(fontWeight: FontWeight.w700))),
                ],
              ),
            ),
          ...parts,
        ],
      ),
    );
  }
}

class _ParentContactRow extends StatelessWidget {
  final ParentContact parent;
  const _ParentContactRow({required this.parent});

  Future<void> _open(BuildContext context, Uri uri) async {
    final ok = await launchUrl(uri);
    if (!ok && context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Could not open ${uri.path}.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final phone = parent.phone?.trim() ?? '';
    final email = parent.email?.trim() ?? '';
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      children: [
        Text(parent.name,
            style: TextStyle(
                color: c.textPrimary,
                fontSize: 12.5,
                fontWeight: FontWeight.w600)),
        if (phone.isNotEmpty)
          TextButton.icon(
            style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 6)),
            onPressed: () => _open(context, Uri(scheme: 'tel', path: phone)),
            icon: const Icon(Icons.call_rounded, size: 14),
            label: Text(phone, style: const TextStyle(fontSize: 12)),
          ),
        if (email.isNotEmpty)
          TextButton.icon(
            style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 6)),
            onPressed: () => _open(context, Uri(scheme: 'mailto', path: email)),
            icon: const Icon(Icons.mail_outline_rounded, size: 14),
            label: Text(email, style: const TextStyle(fontSize: 12)),
          ),
        if (phone.isEmpty && email.isEmpty)
          Text('no phone or email on record',
              style: TextStyle(color: c.textMuted, fontSize: 11.5)),
      ],
    );
  }
}
