import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/theme_extensions.dart';

/// Chart colours for the insights screens, one step per theme.
///
/// Validated with the dataviz palette checker against the app's surfaces
/// (dark #0E3232, light #FFFFFF): lightness band, chroma, colour-blind
/// separation and normal-vision separation all pass. The status trio sits in
/// the colour-blind "floor" band on dark, so every status mark also carries a
/// text label and an icon — colour is never the only cue.
class InsightPalette {
  final Color previous, current, good, warn, critical, neutral;
  const InsightPalette._(this.previous, this.current, this.good, this.warn,
      this.critical, this.neutral);

  static InsightPalette of(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
          ? const InsightPalette._(
              Color(0xFF7484F5),
              Color(0xFF11B5AD),
              Color(0xFF26AD6A),
              Color(0xFFD58A12),
              Color(0xFFE5484D),
              Color(0xFF5F7A7A))
          : const InsightPalette._(
              Color(0xFF7C8CFF),
              Color(0xFF14C9C0),
              Color(0xFF2DBE78),
              Color(0xFFE0951A),
              Color(0xFFE5484D),
              Color(0xFF9AA3AE));

  Color risk(String risk) => switch (risk) {
        'high' => critical,
        'medium' => warn,
        'low' => good,
        _ => neutral,
      };
}

String riskLabel(String risk) => switch (risk) {
      'high' => 'High risk',
      'medium' => 'Medium risk',
      'low' => 'Low risk',
      _ => 'Not enough data',
    };

IconData riskIcon(String risk) => switch (risk) {
      'high' => Icons.error_rounded,
      'medium' => Icons.warning_amber_rounded,
      'low' => Icons.check_circle_rounded,
      _ => Icons.help_outline_rounded,
    };

final NumberFormat _money = NumberFormat('#,##0', 'en_US');

/// `Rs 12,500` — the academy's fees are recorded in PKR.
String formatMoney(num value) => 'Rs ${_money.format(value.round())}';

/// Compact axis label: `Rs 1.2M`, `Rs 45k`.
String formatMoneyShort(num value) {
  final v = value.abs();
  if (v >= 1e6) return 'Rs ${(value / 1e6).toStringAsFixed(1)}M';
  if (v >= 1e3) return 'Rs ${(value / 1e3).toStringAsFixed(0)}k';
  return 'Rs ${value.round()}';
}

String formatPct(double? value) =>
    value == null ? '—' : '${value.toStringAsFixed(value % 1 == 0 ? 0 : 1)}%';

// --- Layout -----------------------------------------------------------------

/// Lays children out in [columns] equal columns (wrapping), with even gaps.
class ResponsiveGrid extends StatelessWidget {
  final List<Widget> children;
  final int Function(double width) columns;
  final double gap;
  const ResponsiveGrid(
      {super.key,
      required this.children,
      required this.columns,
      this.gap = 16});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final n = math.max(1, columns(c.maxWidth));
      final w = (c.maxWidth - gap * (n - 1)) / n;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          for (final child in children) SizedBox(width: w, child: child)
        ],
      );
    });
  }
}

/// The standard card every insight sits in.
class InsightCard extends StatelessWidget {
  final String title;
  final String? subtitle;
  final IconData icon;
  final Widget child;
  final Widget? trailing;
  const InsightCard({
    super.key,
    required this.title,
    required this.icon,
    required this.child,
    this.subtitle,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    return Semantics(
      container: true,
      label: title,
      child: Container(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
        decoration: BoxDecoration(
          color: c.surface.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: c.border.withValues(alpha: 0.6)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.all(7),
                  decoration: BoxDecoration(
                    color: AppColors.accent.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Icon(icon, size: 18, color: c.accentText),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title,
                          style: TextStyle(
                              color: c.textPrimary,
                              fontSize: 15,
                              fontWeight: FontWeight.w700)),
                      if (subtitle != null) ...[
                        const SizedBox(height: 2),
                        Text(subtitle!,
                            style: TextStyle(
                                color: c.textMuted, fontSize: 12, height: 1.3)),
                      ],
                    ],
                  ),
                ),
                if (trailing != null) ...[const SizedBox(width: 8), trailing!],
              ],
            ),
            const SizedBox(height: 16),
            child,
          ],
        ),
      ),
    );
  }
}

class KpiTile extends StatelessWidget {
  final String label;
  final String value;
  final String? caption;
  final IconData icon;
  final Color tint;
  const KpiTile({
    super.key,
    required this.label,
    required this.value,
    required this.icon,
    required this.tint,
    this.caption,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    return Semantics(
      label: '$label: $value${caption == null ? '' : ', $caption'}',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: c.surface.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: c.border.withValues(alpha: 0.6)),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(9),
              decoration: BoxDecoration(
                  color: tint.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(10)),
              child: Icon(icon, color: tint, size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color: c.textSecondary,
                          fontSize: 12,
                          fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(value,
                        style: TextStyle(
                            color: c.textPrimary,
                            fontSize: 22,
                            fontWeight: FontWeight.w800)),
                  ),
                  if (caption != null)
                    Text(caption!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: c.textMuted, fontSize: 11)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// --- States -----------------------------------------------------------------

class EmptyInsight extends StatelessWidget {
  final String text;
  final IconData icon;
  const EmptyInsight(this.text,
      {super.key, this.icon = Icons.insert_chart_outlined_rounded});
  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Column(
        children: [
          Icon(icon, color: c.textMuted, size: 32),
          const SizedBox(height: 8),
          Text(text,
              textAlign: TextAlign.center,
              style: TextStyle(color: c.textMuted, fontSize: 13, height: 1.4)),
        ],
      ),
    );
  }
}

class InsightError extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  const InsightError({super.key, required this.message, required this.onRetry});
  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: AppColors.danger.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.danger.withValues(alpha: 0.35)),
      ),
      child: Column(
        children: [
          const Icon(Icons.cloud_off_rounded,
              color: AppColors.danger, size: 30),
          const SizedBox(height: 10),
          Text('Insights could not be loaded',
              style: TextStyle(
                  color: c.textPrimary,
                  fontWeight: FontWeight.w700,
                  fontSize: 15)),
          const SizedBox(height: 6),
          Text(message,
              textAlign: TextAlign.center,
              style: TextStyle(color: c.textSecondary, fontSize: 12)),
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('Try again'),
          ),
        ],
      ),
    );
  }
}

/// A pulsing placeholder block for loading skeletons.
class SkeletonBlock extends StatefulWidget {
  final double height;
  final double? width;
  final double radius;
  const SkeletonBlock(
      {super.key, required this.height, this.width, this.radius = 14});
  @override
  State<SkeletonBlock> createState() => _SkeletonBlockState();
}

class _SkeletonBlockState extends State<SkeletonBlock>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1100))
    ..repeat(reverse: true);
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final base = context.appColors.border;
    return Semantics(
      label: 'Loading',
      child: FadeTransition(
        opacity: Tween(begin: 0.35, end: 0.8).animate(_c),
        child: Container(
          height: widget.height,
          width: widget.width,
          decoration: BoxDecoration(
            color: base.withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(widget.radius),
          ),
        ),
      ),
    );
  }
}

// --- Legend -----------------------------------------------------------------

class LegendItem {
  final String label;
  final Color color;
  final String? value;
  final IconData? icon;
  const LegendItem(this.label, this.color, {this.value, this.icon});
}

class ChartLegend extends StatelessWidget {
  final List<LegendItem> items;
  const ChartLegend(this.items, {super.key});
  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    return Wrap(
      spacing: 16,
      runSpacing: 8,
      children: [
        for (final i in items)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (i.icon != null)
                Icon(i.icon, size: 14, color: i.color)
              else
                Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                        color: i.color,
                        borderRadius: BorderRadius.circular(3))),
              const SizedBox(width: 6),
              Text(i.label,
                  style: TextStyle(color: c.textSecondary, fontSize: 12)),
              if (i.value != null) ...[
                const SizedBox(width: 4),
                Text(i.value!,
                    style: TextStyle(
                        color: c.textPrimary,
                        fontSize: 12,
                        fontWeight: FontWeight.w700)),
              ],
            ],
          ),
      ],
    );
  }
}

// --- Donut ------------------------------------------------------------------

class DonutSegment {
  final String label;
  final int value;
  final Color color;
  final IconData? icon;
  final String? hint;
  const DonutSegment(this.label, this.value, this.color,
      {this.icon, this.hint});
}

/// Donut with a centre total, an interactive highlight and a legend that
/// lists every segment's count and share (so identity never relies on colour).
class DonutChart extends StatefulWidget {
  final List<DonutSegment> segments;
  final String centerLabel;
  final String emptyText;
  final ValueChanged<int>? onSegmentTap;
  const DonutChart({
    super.key,
    required this.segments,
    required this.centerLabel,
    required this.emptyText,
    this.onSegmentTap,
  });
  @override
  State<DonutChart> createState() => _DonutChartState();
}

class _DonutChartState extends State<DonutChart> {
  int _touched = -1;

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final total = widget.segments.fold<int>(0, (s, e) => s + e.value);
    if (total == 0) return EmptyInsight(widget.emptyText);
    final focus = _touched >= 0 && _touched < widget.segments.length
        ? widget.segments[_touched]
        : null;
    String share(int v) => '${(100 * v / total).round()}%';

    final chart = SizedBox(
      width: 170,
      height: 170,
      child: Stack(
        alignment: Alignment.center,
        children: [
          PieChart(PieChartData(
            sectionsSpace: 2,
            centerSpaceRadius: 52,
            startDegreeOffset: -90,
            pieTouchData: PieTouchData(
              touchCallback: (event, response) {
                final i = response?.touchedSection?.touchedSectionIndex ?? -1;
                if (event is FlTapUpEvent && i >= 0) {
                  widget.onSegmentTap?.call(i);
                }
                if (!event.isInterestedForInteractions) {
                  if (_touched != -1) setState(() => _touched = -1);
                  return;
                }
                if (i != _touched) setState(() => _touched = i);
              },
            ),
            sections: [
              for (var i = 0; i < widget.segments.length; i++)
                if (widget.segments[i].value > 0)
                  PieChartSectionData(
                    value: widget.segments[i].value.toDouble(),
                    color: widget.segments[i].color,
                    radius: i == _touched ? 30 : 24,
                    showTitle: false,
                  ),
            ],
          )),
          IgnorePointer(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(focus == null ? '$total' : '${focus.value}',
                    style: TextStyle(
                        color: c.textPrimary,
                        fontSize: 24,
                        fontWeight: FontWeight.w800)),
                Text(
                    focus == null
                        ? widget.centerLabel
                        : '${focus.label} · ${share(focus.value)}',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: c.textMuted, fontSize: 11)),
              ],
            ),
          ),
        ],
      ),
    );

    final legend = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < widget.segments.length; i++)
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: widget.onSegmentTap == null
                ? null
                : () => widget.onSegmentTap!(i),
            onHover: (h) => setState(() => _touched = h ? i : -1),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(widget.segments[i].icon ?? Icons.circle,
                      size: 15, color: widget.segments[i].color),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(widget.segments[i].label,
                            style: TextStyle(
                                color: c.textSecondary, fontSize: 12.5)),
                        if (widget.segments[i].hint != null)
                          Text(widget.segments[i].hint!,
                              style: TextStyle(
                                  color: c.textMuted, fontSize: 10.5)),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                      '${widget.segments[i].value} · ${share(widget.segments[i].value)}',
                      style: TextStyle(
                          color: c.textPrimary,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700)),
                ],
              ),
            ),
          ),
      ],
    );

    return LayoutBuilder(builder: (context, box) {
      if (box.maxWidth < 380) {
        return Column(children: [chart, const SizedBox(height: 14), legend]);
      }
      return Row(
        children: [
          chart,
          const SizedBox(width: 20),
          Expanded(child: legend),
        ],
      );
    });
  }
}

// --- Horizontal bars --------------------------------------------------------

class HBar {
  final String label;
  final double value;
  final String valueText;
  final Color color;
  final String? note;
  final IconData? flag;
  const HBar(this.label, this.value, this.valueText, this.color,
      {this.note, this.flag});
}

/// Horizontal bar list: readable labels at any width, value printed at the
/// end of each bar, hover/long-press tooltip with the supporting count.
class HorizontalBars extends StatelessWidget {
  final List<HBar> bars;
  final double max;
  final double? marker; // e.g. the 50% pass mark
  final String? markerLabel;
  const HorizontalBars(
      {super.key,
      required this.bars,
      this.max = 100,
      this.marker,
      this.markerLabel});

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    return Column(
      children: [
        for (final b in bars)
          Tooltip(
            message: b.note == null
                ? '${b.label}: ${b.valueText}'
                : '${b.label}: ${b.valueText}\n${b.note}',
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (b.flag != null) ...[
                        Icon(b.flag, size: 14, color: AppColors.warning),
                        const SizedBox(width: 4),
                      ],
                      Expanded(
                        child: Text(b.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                color: c.textSecondary, fontSize: 12.5)),
                      ),
                      const SizedBox(width: 8),
                      Text(b.valueText,
                          style: TextStyle(
                              color: c.textPrimary,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700)),
                    ],
                  ),
                  const SizedBox(height: 5),
                  LayoutBuilder(builder: (context, box) {
                    final f = max <= 0 ? 0.0 : (b.value / max).clamp(0.0, 1.0);
                    return Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Container(
                          height: 10,
                          decoration: BoxDecoration(
                            color: c.border.withValues(alpha: 0.35),
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                        Container(
                          height: 10,
                          width: box.maxWidth * f,
                          decoration: BoxDecoration(
                            color: b.color,
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                        if (marker != null)
                          Positioned(
                            left:
                                box.maxWidth * (marker! / max).clamp(0.0, 1.0) -
                                    1,
                            top: -3,
                            child: Container(
                                width: 2, height: 16, color: c.textMuted),
                          ),
                      ],
                    );
                  }),
                ],
              ),
            ),
          ),
        if (marker != null && markerLabel != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(
              children: [
                Container(width: 2, height: 12, color: c.textMuted),
                const SizedBox(width: 6),
                Text(markerLabel!,
                    style: TextStyle(color: c.textMuted, fontSize: 11)),
              ],
            ),
          ),
      ],
    );
  }
}

// --- Line -------------------------------------------------------------------

class LinePoint {
  final String label;
  final double value;
  final String? note;
  const LinePoint(this.label, this.value, {this.note});
}

/// A single-series 0–100 % trend with a crosshair tooltip.
class PercentLineChart extends StatelessWidget {
  final List<LinePoint> points;
  final Color color;
  final double height;
  const PercentLineChart(
      {super.key,
      required this.points,
      required this.color,
      this.height = 220});

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final step = math.max(1, (points.length / 6).ceil());
    return SizedBox(
      height: height,
      child: LineChart(LineChartData(
        minY: 0,
        maxY: 100,
        minX: 0,
        maxX: math.max(1, points.length - 1).toDouble(),
        gridData: FlGridData(
          drawVerticalLine: false,
          horizontalInterval: 25,
          getDrawingHorizontalLine: (_) =>
              FlLine(color: c.border.withValues(alpha: 0.3), strokeWidth: 1),
        ),
        borderData: FlBorderData(show: false),
        titlesData: FlTitlesData(
          topTitles: const AxisTitles(),
          rightTitles: const AxisTitles(),
          leftTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 38,
              interval: 25,
              getTitlesWidget: (v, _) => Text('${v.toInt()}%',
                  style: TextStyle(color: c.textMuted, fontSize: 10)),
            ),
          ),
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 26,
              interval: 1,
              getTitlesWidget: (v, _) {
                final i = v.round();
                if (v != i || i < 0 || i >= points.length || i % step != 0) {
                  return const SizedBox.shrink();
                }
                return Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(points[i].label,
                      style: TextStyle(color: c.textMuted, fontSize: 10)),
                );
              },
            ),
          ),
        ),
        lineTouchData: LineTouchData(
          handleBuiltInTouches: true,
          getTouchedSpotIndicator: (bar, idx) => idx
              .map((_) => TouchedSpotIndicatorData(
                    FlLine(
                        color: c.textMuted, strokeWidth: 1, dashArray: [4, 4]),
                    const FlDotData(show: true),
                  ))
              .toList(),
          touchTooltipData: LineTouchTooltipData(
            fitInsideHorizontally: true,
            fitInsideVertically: true,
            getTooltipColor: (_) => const Color(0xEE0A1A1A),
            getTooltipItems: (spots) => spots.map((s) {
              final p = points[s.x.toInt()];
              return LineTooltipItem(
                '${p.label}\n${formatPct(p.value)}${p.note == null ? '' : '\n${p.note}'}',
                const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.w600),
              );
            }).toList(),
          ),
        ),
        lineBarsData: [
          LineChartBarData(
            spots: [
              for (var i = 0; i < points.length; i++)
                FlSpot(i.toDouble(), points[i].value),
            ],
            isCurved: true,
            preventCurveOverShooting: true,
            color: color,
            barWidth: 2.5,
            isStrokeCapRound: true,
            dotData: FlDotData(
              show: true,
              getDotPainter: (_, __, ___, ____) => FlDotCirclePainter(
                  radius: 4,
                  color: color,
                  strokeWidth: 2,
                  strokeColor: c.surface),
            ),
            belowBarData: BarAreaData(
              show: true,
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  color.withValues(alpha: 0.22),
                  color.withValues(alpha: 0)
                ],
              ),
            ),
          ),
        ],
      )),
    );
  }
}

// --- Vertical (grouped / stacked) bars ---------------------------------------

class BarSeries {
  final String name;
  final Color color;
  const BarSeries(this.name, this.color);
}

class BarGroup {
  final String label;
  final List<double?> values; // one per series (grouped) or per stack part
  const BarGroup(this.label, this.values);
}

/// Grouped (side by side) or stacked vertical bars with per-bar tooltips.
/// Always one value axis.
class VerticalBars extends StatelessWidget {
  final List<BarSeries> series;
  final List<BarGroup> groups;
  final bool stacked;
  final double? maxY;
  final String Function(double) axisLabel;
  final String Function(double) valueLabel;
  final double height;
  const VerticalBars({
    super.key,
    required this.series,
    required this.groups,
    required this.axisLabel,
    required this.valueLabel,
    this.stacked = false,
    this.maxY,
    this.height = 230,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    double top = maxY ?? 0;
    if (maxY == null) {
      for (final g in groups) {
        final v = stacked
            ? g.values.fold<double>(0, (s, e) => s + (e ?? 0))
            : g.values.fold<double>(0, (s, e) => math.max(s, e ?? 0));
        top = math.max(top, v);
      }
      top = top <= 0 ? 1 : top * 1.15;
    }
    final step = math.max(1, (groups.length / 7).ceil());
    return LayoutBuilder(builder: (context, box) {
      final slot = box.maxWidth / math.max(1, groups.length);
      final rodWidth = stacked
          ? (slot * 0.5).clamp(8.0, 34.0)
          : (slot * 0.7 / series.length).clamp(5.0, 18.0);
      return SizedBox(
        height: height,
        child: BarChart(BarChartData(
          maxY: top,
          alignment: BarChartAlignment.spaceAround,
          gridData: FlGridData(
            drawVerticalLine: false,
            horizontalInterval: top / 4,
            getDrawingHorizontalLine: (_) =>
                FlLine(color: c.border.withValues(alpha: 0.3), strokeWidth: 1),
          ),
          borderData: FlBorderData(show: false),
          titlesData: FlTitlesData(
            topTitles: const AxisTitles(),
            rightTitles: const AxisTitles(),
            leftTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 50,
                interval: top / 4,
                getTitlesWidget: (v, meta) => v == meta.max
                    ? const SizedBox.shrink()
                    : Text(axisLabel(v),
                        style: TextStyle(color: c.textMuted, fontSize: 10)),
              ),
            ),
            bottomTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 30,
                getTitlesWidget: (v, _) {
                  final i = v.toInt();
                  if (i < 0 || i >= groups.length || i % step != 0) {
                    return const SizedBox.shrink();
                  }
                  return Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: SizedBox(
                      width: math.max(40, slot * step - 4),
                      child: Text(groups[i].label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: TextStyle(color: c.textMuted, fontSize: 10)),
                    ),
                  );
                },
              ),
            ),
          ),
          barTouchData: BarTouchData(
            touchTooltipData: BarTouchTooltipData(
              fitInsideHorizontally: true,
              fitInsideVertically: true,
              getTooltipColor: (_) => const Color(0xEE0A1A1A),
              getTooltipItem: (group, gi, rod, ri) {
                final g = groups[group.x];
                final lines = <String>[g.label];
                for (var s = 0; s < series.length; s++) {
                  final v = s < g.values.length ? g.values[s] : null;
                  if (stacked || s == ri) {
                    lines.add(
                        '${series[s].name}: ${v == null ? '—' : valueLabel(v)}');
                  }
                }
                return BarTooltipItem(
                  lines.join('\n'),
                  const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w600),
                );
              },
            ),
          ),
          barGroups: [
            for (var i = 0; i < groups.length; i++)
              stacked
                  ? BarChartGroupData(x: i, barRods: [
                      () {
                        double from = 0;
                        final items = <BarChartRodStackItem>[];
                        for (var s = 0; s < series.length; s++) {
                          final v = groups[i].values.length > s
                              ? (groups[i].values[s] ?? 0)
                              : 0.0;
                          if (v <= 0) continue;
                          items.add(BarChartRodStackItem(
                              from,
                              from + v,
                              series[s].color,
                              BorderSide(color: c.surface, width: 1)));
                          from += v;
                        }
                        return BarChartRodData(
                          toY: from,
                          width: rodWidth,
                          rodStackItems: items,
                          color: Colors.transparent,
                          borderRadius: const BorderRadius.vertical(
                              top: Radius.circular(4)),
                        );
                      }(),
                    ])
                  : BarChartGroupData(x: i, barsSpace: 2, barRods: [
                      for (var s = 0; s < series.length; s++)
                        BarChartRodData(
                          toY: groups[i].values.length > s
                              ? (groups[i].values[s] ?? 0)
                              : 0,
                          color: series[s].color,
                          width: rodWidth,
                          borderRadius: const BorderRadius.vertical(
                              top: Radius.circular(4)),
                        ),
                    ]),
          ],
        )),
      );
    });
  }
}

/// A small tinted pill (risk level, status) with icon + text.
class StatusPill extends StatelessWidget {
  final String text;
  final Color color;
  final IconData? icon;
  const StatusPill(this.text, this.color, {super.key, this.icon});
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 4),
          ],
          Text(text,
              style: TextStyle(
                  color: context.appColors.textPrimary,
                  fontSize: 11,
                  fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }
}
