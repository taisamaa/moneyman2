/// Net worth over time: the trend chart with its range chips (1M ... YTD, 1Y, All), the "made up of" split, and the
/// past-month / year-to-date / 12-month change strip. Moved out of the dashboard screen in v0.11.0 so the Dashboard Overview can reuse it.
library;

import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:frontend/core/money.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/app_card.dart';
import 'package:frontend/widgets/section_header.dart';

// Net-worth trend chart range options: label → lookback in days (null = all time, no filtering). "YTD" is special: it
// runs from January 1 of the current year, so its number here is unused.
const Map<String, int?> netWorthRanges = {
  '1M': 30,
  '3M': 90,
  '6M': 180,
  'YTD': 0,
  '1Y': 365,
  'All': null,
};

/// Filters [points] (each a decoded net-worth-history JSON object with a `date` key) down to those within the lookback window named
/// by [range] relative to [now] (defaults to the current time). "YTD" keeps everything since January 1 of [now]'s year. A [range]
/// mapped to `null` (e.g. "All") or otherwise not present in [netWorthRanges] returns [points] unfiltered.
List<dynamic> filterNetWorthPoints(List<dynamic> points, String range, {DateTime? now}) {
  final today = now ?? DateTime.now();
  final DateTime cutoff;
  if (range == 'YTD') {
    cutoff = DateTime(today.year, 1, 1);
  } else {
    final days = netWorthRanges[range];
    if (days == null) return points;
    cutoff = today.subtract(Duration(days: days));
  }
  return points.where((p) {
    final d = DateTime.tryParse(p['date'] as String? ?? '');
    return d != null && !d.isBefore(cutoff);
  }).toList();
}

/// How much net worth changed across [points] (oldest first): dollars and percent, or null with fewer than two points or no starting value.
/// The percent is left out when the change is over ten times where it started: that start was mostly accounts not added yet.
({double amount, double? pct})? netWorthChange(List<dynamic> points) {
  if (points.length < 2) return null;
  final first = points.first['net_worth'];
  final last = points.last['net_worth'];
  if (first is! num || last is! num) return null;
  final amount = (last - first).toDouble();
  return (amount: amount, pct: amount.abs() > first.abs() * 10 ? null : amount / first.abs() * 100);
}

/// Three small tiles: the change over the past month, the year to date, and the last 12 months.
class NetWorthStatsStrip extends StatelessWidget {
  final List<dynamic> points;
  final DateTime? now;
  const NetWorthStatsStrip({super.key, required this.points, this.now});

  @override
  Widget build(BuildContext context) {
    final tiles = [
      ('Past month', filterNetWorthPoints(points, '1M', now: now)),
      ('Year to date', filterNetWorthPoints(points, 'YTD', now: now)),
      ('Last 12 months', filterNetWorthPoints(points, '1Y', now: now)),
    ];
    return Row(
      children: [
        for (var i = 0; i < tiles.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(child: _StatTile(label: tiles[i].$1, change: netWorthChange(tiles[i].$2))),
        ]
      ],
    );
  }
}

Widget _fit(Widget child) => Align(alignment: Alignment.centerLeft, child: FittedBox(fit: BoxFit.scaleDown, child: child));

class _StatTile extends StatelessWidget {
  final String label;
  final ({double amount, double? pct})? change;
  const _StatTile({required this.label, required this.change});

  @override
  Widget build(BuildContext context) {
    final c = change;
    final up = (c?.amount ?? 0) >= 0;
    final color = c == null ? AppTheme.textFaint : (up ? AppTheme.green : AppTheme.red);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.fg.withValues(alpha: AppTheme.isDark ? 0.08 : 0.09)),
        boxShadow: AppTheme.lift,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Each line shrinks to fit instead of wrapping or being cut: three tiles share a 360px phone, and Plex digits are wide.
          _fit(Text(label, maxLines: 1, style: TextStyle(fontSize: 12, color: AppTheme.textMuted))),
          const SizedBox(height: 6),
          _fit(Text(
            c == null ? '—' : '${up ? '+' : '−'}${usd(c.amount.abs())}',
            maxLines: 1,
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: color),
          )),
          const SizedBox(height: 2),
          Text(
            c?.pct == null ? ' ' : '${up ? '▲' : '▼'} ${c!.pct!.abs().toStringAsFixed(1)}%',
            style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
          ),
        ],
      ),
    );
  }
}

class NetWorthTrendSection extends StatelessWidget {
  final List<dynamic> points;
  final String range;
  final String Function(double) fmt;
  final ValueChanged<String> onRangeChanged;
  final EdgeInsetsGeometry outerPadding;

  const NetWorthTrendSection({
    super.key,
    required this.points,
    required this.range,
    required this.fmt,
    required this.onRangeChanged,
    this.outerPadding = const EdgeInsets.fromLTRB(16, 12, 16, 4),
  });

  List<dynamic> get _filteredPoints => filterNetWorthPoints(points, range);

  @override
  Widget build(BuildContext context) {
    final filtered = _filteredPoints;
    if (filtered.length < 2) return const SizedBox.shrink();

    return Padding(
      padding: outerPadding,
      child: AppCard(
        radius: 20,
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Six range chips beside the title overflow a phone-width card, so they sit on their own row.
            const SectionHeader(title: 'Net worth trend'),
            const SizedBox(height: 8),
            NetWorthRangeChips(range: range, onChanged: onRangeChanged),
            const SizedBox(height: 16),
            NetWorthLineChart(points: filtered, fmt: fmt),
          ],
        ),
      ),
    );
  }
}

/// Cash / investments / debt split of the same accounts and total the hero
/// above already shows — "what is net worth made of", not a trend. Silent
/// (renders nothing) until the fetch resolves or if there's nothing to show
/// yet, matching NetWorthTrendSection's own "not enough data" posture.
class NetWorthBreakdownCard extends StatelessWidget {
  final Map<String, dynamic>? breakdown;
  final String Function(double) fmt;
  final EdgeInsetsGeometry outerPadding;
  const NetWorthBreakdownCard({
    super.key,
    required this.breakdown,
    required this.fmt,
    this.outerPadding = const EdgeInsets.fromLTRB(16, 12, 16, 4),
  });

  @override
  Widget build(BuildContext context) {
    final b = breakdown;
    if (b == null) return const SizedBox.shrink();
    final cash = (b['cash'] as num).toDouble();
    final investments = (b['investments'] as num).toDouble();
    final debt = (b['debt'] as num).toDouble();
    final assets = cash + investments;
    if (assets <= 0 && debt <= 0) return const SizedBox.shrink();

    final cashFrac = assets > 0 ? cash / assets : 0.0;
    final debtFrac = assets > 0 ? (debt / assets).clamp(0.0, 1.0) : (debt > 0 ? 1.0 : 0.0);

    return Padding(
      padding: outerPadding,
      child: AppCard(
        radius: 20,
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SectionHeader(title: 'Made up of'),
            const SizedBox(height: 12),
            if (assets > 0) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(99),
                child: SizedBox(
                  height: 12,
                  child: Row(
                    children: [
                      if (cashFrac > 0)
                        Expanded(flex: (cashFrac * 1000).round().clamp(1, 1000), child: Container(color: AppTheme.green)),
                      if (cashFrac < 1)
                        Expanded(flex: ((1 - cashFrac) * 1000).round().clamp(1, 1000), child: Container(color: AppTheme.brand)),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
            ],
            // Debt drawn on its own bar, growing from the right — "underwater",
            // separate from the assets bar above rather than netted into it.
            if (debt > 0) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(99),
                child: SizedBox(
                  height: 12,
                  child: Row(
                    children: [
                      Expanded(flex: (1000 - (debtFrac * 1000).round()).clamp(1, 1000), child: const SizedBox()),
                      Expanded(flex: (debtFrac * 1000).round().clamp(1, 1000), child: Container(color: AppTheme.red)),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ] else
              const SizedBox(height: 8),
            _breakdownRow('Cash', AppTheme.green, cash),
            const SizedBox(height: 8),
            _breakdownRow('Investments', AppTheme.brand, investments),
            if (debt > 0) ...[
              const SizedBox(height: 8),
              _breakdownRow('Debt', AppTheme.red, -debt),
            ],
          ],
        ),
      ),
    );
  }

  Widget _breakdownRow(String label, Color color, double amount) {
    return Row(
      children: [
        Container(width: 10, height: 10, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(4))),
        const SizedBox(width: 8),
        Expanded(child: Text(label, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500))),
        Text(
          amount < 0 ? '−${fmt(amount.abs())}' : fmt(amount),
          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: amount < 0 ? AppTheme.red : AppTheme.text),
        ),
      ],
    );
  }
}

class NetWorthRangeChips extends StatelessWidget {
  final String range;
  final ValueChanged<String> onChanged;
  const NetWorthRangeChips({super.key, required this.range, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: netWorthRanges.keys.map((r) {
        final active = r == range;
        return GestureDetector(
          onTap: () => onChanged(r),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: active ? AppTheme.brand.withValues(alpha: 0.16) : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: active
                    ? AppTheme.brand.withValues(alpha: 0.5)
                    : AppTheme.fg.withValues(alpha: 0.1),
              ),
            ),
            child: Text(
              r,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w500,
                color: active ? AppTheme.text : AppTheme.textMuted,
              ),
            ),
          ),
        );
      }).toList(),
    );
  }
}

class NetWorthLineChart extends StatelessWidget {
  final List<dynamic> points;
  final String Function(double) fmt;
  const NetWorthLineChart({super.key, required this.points, required this.fmt});

  @override
  Widget build(BuildContext context) {
    final spots = <FlSpot>[];
    for (int i = 0; i < points.length; i++) {
      final v = points[i]['net_worth'];
      if (v is num) spots.add(FlSpot(i.toDouble(), v.toDouble()));
    }
    if (spots.length < 2) return const SizedBox.shrink();

    final values = spots.map((s) => s.y).toList();
    final minV = values.reduce(math.min);
    final maxV = values.reduce(math.max);
    final pad = (maxV - minV) * 0.12 + 1;
    final rising = spots.last.y >= spots.first.y;
    final line = rising ? AppTheme.green : AppTheme.red;

    return SizedBox(
      height: 140,
      child: LineChart(
        LineChartData(
          minY: minV - pad,
          maxY: maxV + pad,
          gridData: const FlGridData(show: false),
          titlesData: const FlTitlesData(show: false),
          borderData: FlBorderData(show: false),
          lineTouchData: LineTouchData(
            touchTooltipData: LineTouchTooltipData(
              getTooltipColor: (_) => AppTheme.surfaceHigher,
              getTooltipItems: (items) => items
                  .map((it) => LineTooltipItem(
                        fmt(it.y),
                        TextStyle(color: AppTheme.text, fontWeight: FontWeight.w600),
                      ))
                  .toList(),
            ),
          ),
          lineBarsData: [
            LineChartBarData(
              spots: spots,
              isCurved: true,
              curveSmoothness: 0.28,
              color: line,
              barWidth: 2.5,
              dotData: const FlDotData(show: false),
              belowBarData: BarAreaData(
                show: true,
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [line.withValues(alpha: 0.28), line.withValues(alpha: 0.0)],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

