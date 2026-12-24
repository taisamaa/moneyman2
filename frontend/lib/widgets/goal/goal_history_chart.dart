import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:frontend/core/money.dart';
import 'package:frontend/core/theme.dart';

/// One balance point on the goal's history chart.
class BalancePoint {
  final DateTime date;
  final double balance;
  const BalancePoint(this.date, this.balance);
}

/// Balance points oldest first, built from the history rows the server returns (newest first), ending with today's balance.
List<BalancePoint> historyPoints(
  List<dynamic> rowsNewestFirst,
  double currentBalance,
  DateTime now,
) {
  final pts = <BalancePoint>[
    for (final r in rowsNewestFirst.reversed)
      if (DateTime.tryParse(r['created_at'] as String? ?? '') != null)
        BalancePoint(
          DateTime.parse(r['created_at'] as String),
          (r['balance_after'] as num).toDouble(),
        ),
  ];
  if (pts.isEmpty || pts.last.date.isBefore(now)) {
    pts.add(BalancePoint(now, currentBalance));
  }
  return pts;
}

/// The goal's balance over time, with its target as a dotted line and, when it has a date, the straight line it should follow
/// (dashed) from where it started to the target on the target date.
class GoalHistoryChart extends StatelessWidget {
  final List<BalancePoint> points;
  final Color color;
  final double? target;
  final DateTime? targetDate;
  final DateTime? startedOn;
  final double startBalance;

  const GoalHistoryChart({
    super.key,
    required this.points,
    required this.color,
    this.target,
    this.targetDate,
    this.startedOn,
    this.startBalance = 0,
  });

  @override
  Widget build(BuildContext context) {
    if (points.length < 2) {
      return SizedBox(
        height: 60,
        child: Center(
          child: Text(
            'The chart fills in as money moves.',
            style: TextStyle(color: AppTheme.textFaint, fontSize: 12),
          ),
        ),
      );
    }
    final origin = points.first.date;
    double x(DateTime d) => d.difference(origin).inHours / 24.0;
    final spots = [for (final p in points) FlSpot(x(p.date), p.balance)];
    final hasPace = targetDate != null && target != null && startedOn != null;
    final paceSpots = hasPace
        ? [FlSpot(x(startedOn!), startBalance), FlSpot(x(targetDate!), target!)]
        : <FlSpot>[];
    final maxX = hasPace && paceSpots.last.x > spots.last.x
        ? paceSpots.last.x
        : spots.last.x;
    final minX = hasPace && paceSpots.first.x < spots.first.x
        ? paceSpots.first.x
        : spots.first.x;
    final highest = spots.map((s) => s.y).reduce((a, b) => a > b ? a : b);
    final maxY =
        (target != null && target! > highest ? target! : highest) * 1.08;
    final minY = [
      0.0,
      ...spots.map((s) => s.y),
    ].reduce((a, b) => a < b ? a : b);

    final lastX = maxX <= minX ? minX + 1 : maxX;
    return Column(
      children: [
        SizedBox(
          height: 150,
          child: LineChart(
            LineChartData(
              minX: minX,
              maxX: maxX <= minX ? minX + 1 : maxX,
              minY: minY,
              maxY: maxY <= minY ? minY + 1 : maxY,
              gridData: FlGridData(
                drawVerticalLine: false,
                horizontalInterval: (maxY - minY) / 3 <= 0
                    ? 1
                    : (maxY - minY) / 3,
                getDrawingHorizontalLine: (_) => FlLine(
                  color: AppTheme.fg.withValues(alpha: 0.06),
                  strokeWidth: 1,
                ),
              ),
              borderData: FlBorderData(show: false),
              titlesData: FlTitlesData(
                topTitles: const AxisTitles(),
                rightTitles: const AxisTitles(),
                leftTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: 44,
                    getTitlesWidget: (v, meta) => v == meta.min || v == meta.max
                        ? const SizedBox.shrink()
                        : Text(
                            v >= 1000
                                ? '${(v / 1000).toStringAsFixed(v >= 10000 ? 0 : 1)}k'
                                : v.toStringAsFixed(0),
                            style: TextStyle(
                              fontSize: 11,
                              color: AppTheme.textFaint,
                            ),
                          ),
                  ),
                ),
                // Date labels are drawn below the chart (see _DateRow): fl_chart's own bottom titles doubled the first
                // label on a narrow range and let the last one run past the card.
                bottomTitles: const AxisTitles(),
              ),
              extraLinesData: ExtraLinesData(
                horizontalLines: [
                  if (target != null)
                    HorizontalLine(
                      y: target!,
                      color: color.withValues(alpha: 0.5),
                      strokeWidth: 1.2,
                      dashArray: [2, 5],
                    ),
                ],
              ),
              lineTouchData: LineTouchData(
                touchTooltipData: LineTouchTooltipData(
                  getTooltipColor: (_) => AppTheme.surfaceHigher,
                  getTooltipItems: (items) => [
                    for (final it in items)
                      LineTooltipItem(
                        usd(it.y),
                        TextStyle(
                          color: AppTheme.text,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                  ],
                ),
              ),
              lineBarsData: [
                if (hasPace)
                  LineChartBarData(
                    spots: paceSpots,
                    color: AppTheme.textMuted,
                    barWidth: 1.5,
                    dashArray: [4, 4],
                    dotData: const FlDotData(show: false),
                  ),
                LineChartBarData(
                  spots: spots,
                  isCurved: false,
                  color: color,
                  barWidth: 2.5,
                  dotData: FlDotData(
                    show: true,
                    checkToShowDot: (s, b) => s == spots.last,
                  ),
                  belowBarData: BarAreaData(
                    show: true,
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        color.withValues(alpha: 0.3),
                        color.withValues(alpha: 0),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(left: 44, top: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (var i = 0; i < 4; i++)
                Text(
                  // A range under four months needs days ("Oct 6"); a longer one reads better as months.
                  (lastX - minX < 120 ? monthDay : monthYear)(
                    origin.add(
                      Duration(
                        hours: ((minX + (lastX - minX) * i / 3) * 24).round(),
                      ),
                    ),
                  ),
                  style: TextStyle(fontSize: 11, color: AppTheme.textFaint),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
