import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/theme_extensions.dart';
import '../../../data/remote/insights_service.dart';
import 'insight_widgets.dart';
import 'insights_scaffold.dart';
import 'student_risk_detail_screen.dart';

/// Searchable, filterable, paginated list of students with their risk level,
/// the record-level reasons and a recommended action.
class StudentRiskScreen extends StatefulWidget {
  final String? initialRisk;
  final String? initialSectionId;
  final InsightsService? service;
  const StudentRiskScreen(
      {super.key, this.initialRisk, this.initialSectionId, this.service});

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
  String _sort = 'priority';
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
        title: 'Student risk details',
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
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
        const SizedBox(height: 10),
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
              items: const [
                DropdownMenuItem(
                    value: 'priority', child: Text('Most urgent first')),
                DropdownMenuItem(
                    value: 'average', child: Text('Lowest average first')),
                DropdownMenuItem(value: 'name', child: Text('Name (A–Z)')),
              ],
              onChanged: (v) {
                setState(() => _sort = v ?? 'priority');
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
      return [
        SliverToBoxAdapter(
          child: EmptyInsight(
              _search.text.trim().isNotEmpty
                  ? 'No students match "${_search.text.trim()}".'
                  : (_risk == 'attention' ||
                          _risk == 'high' ||
                          _risk == 'medium')
                      ? 'No students in this group — none have academic or attendance concerns.'
                      : 'No students in this group.',
              icon: Icons.person_search_rounded),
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
  const StudentRiskCard(
      {super.key, required this.student, required this.onTap});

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
              if (s.concerns.isNotEmpty) ...[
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
