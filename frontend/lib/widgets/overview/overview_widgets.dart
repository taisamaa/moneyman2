/// The cards on the Dashboard Overview (v0.11.0). Each one is presentational: it takes the data it shows as plain maps (the same JSON the
/// API returns) and draws it, so it can be tested without a server. Loading, errors and the layout live in dashboard_overview.dart.
library;

import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:frontend/widgets/donut_ring.dart';
import 'package:frontend/core/goal_style.dart';
import 'package:frontend/core/money.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/app_badge.dart';
import 'package:frontend/widgets/app_card.dart';
import 'package:frontend/widgets/goal/goal_progress.dart';

double _d(dynamic v) => (v as num?)?.toDouble() ?? 0.0;

/// The frame every Overview card shares: a title row (with an optional "more" link) over the content.
class OverviewCard extends StatelessWidget {
  final String title;
  final Widget child;
  final String? moreLabel;
  final VoidCallback? onMore;
  final EdgeInsetsGeometry padding;

  const OverviewCard({
    super.key,
    required this.title,
    required this.child,
    this.moreLabel,
    this.onMore,
    this.padding = const EdgeInsets.fromLTRB(16, 16, 16, 16),
  });

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppTheme.textMuted),
                ),
              ),
              if (moreLabel != null)
                GestureDetector(
                  onTap: onMore,
                  behavior: HitTestBehavior.opaque,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 12, bottom: 4),
                    child: Text(moreLabel!,
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: AppTheme.brandLight)),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }
}

/// A small card for a single figure ("4.2 months"), used by the half-width widgets.
class _KpiBody extends StatelessWidget {
  final String value;
  final String? unit;
  final String note;
  final Widget? bar;
  const _KpiBody({required this.value, this.unit, required this.note, this.bar});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text.rich(TextSpan(children: [
            TextSpan(text: value, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w600)),
            if (unit != null) TextSpan(text: ' $unit', style: TextStyle(fontSize: 14, color: AppTheme.textMuted)),
          ])),
        ),
        const SizedBox(height: 4),
        Text(note, style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.35)),
        if (bar != null) ...[const SizedBox(height: 12), bar!],
      ],
    );
  }
}

/// A short empty or not-yet message inside a card.
class _Hint extends StatelessWidget {
  final String text;
  const _Hint(this.text);
  @override
  Widget build(BuildContext context) =>
      Text(text, style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.4));
}

// ── Runway ──────────────────────────────────────────────────────────────────

/// How many months of spending the emergency fund covers. [runway] is the server's `runway` block, or null when there is no emergency
/// fund or no spending to compare with.
class RunwayCard extends StatelessWidget {
  final Map<String, dynamic>? runway;
  const RunwayCard({super.key, required this.runway});

  @override
  Widget build(BuildContext context) {
    final r = runway;
    if (r == null) {
      return const OverviewCard(
        title: 'Runway',
        child: _Hint('Name a goal "Emergency fund" and MoneyMan shows how many months it would cover.'),
      );
    }
    final months = _d(r['months']);
    return OverviewCard(
      title: 'Runway',
      child: _KpiBody(
        value: months.toStringAsFixed(1),
        unit: 'months',
        note: '${r['bucket_name']} ÷ your monthly spending',
        bar: GoalProgressBar(progress: (months / 6 * 100).clamp(0, 100), expected: 100, color: AppTheme.green),
      ),
    );
  }
}

// ── Savings rate ────────────────────────────────────────────────────────────

class SavingsRateCard extends StatelessWidget {
  final Map<String, dynamic>? lastThirty;
  const SavingsRateCard({super.key, required this.lastThirty});

  @override
  Widget build(BuildContext context) {
    final rate = (lastThirty?['savings_rate'] as num?)?.toDouble();
    if (rate == null) {
      return const OverviewCard(title: 'Savings rate', child: _Hint('Shows once you have income in the last 30 days.'));
    }
    return OverviewCard(
      title: 'Savings rate',
      child: _KpiBody(
        value: '${rate.round() < 0 ? '−' : ''}${rate.round().abs()}%',
        note: 'of income kept, last 30 days',
        bar: GoalProgressBar(progress: rate.clamp(0, 100), color: AppTheme.brandLight),
      ),
    );
  }
}

// ── Goals ───────────────────────────────────────────────────────────────────

/// Sort key for the Goals card: goals that need attention first.
int _goalRank(Map<String, dynamic> b) => switch ((b['pace'] as Map?)?['pace']) {
      'past_due' => 0,
      'behind' => 1,
      'on_track' => 2,
      'ahead' => 3,
      'no_date' => 4,
      _ => 5,
    };

/// The goals worth showing: active buckets with a target, those behind pace first. Up to [limit].
List<Map<String, dynamic>> goalsForOverview(List<dynamic> buckets, {int limit = 3}) {
  final active = buckets
      .map((b) => Map<String, dynamic>.from(b as Map))
      .where((b) => (b['status'] ?? 'active') == 'active' && hasTarget(b))
      .toList();
  active.sort((a, b) => _goalRank(a).compareTo(_goalRank(b)));
  return active.take(limit).toList();
}

class GoalsCard extends StatelessWidget {
  final List<dynamic> buckets;
  final ValueChanged<Map<String, dynamic>> onOpen;
  final VoidCallback? onSeeAll;
  const GoalsCard({super.key, required this.buckets, required this.onOpen, this.onSeeAll});

  @override
  Widget build(BuildContext context) {
    final goals = goalsForOverview(buckets);
    return OverviewCard(
      title: 'Goals',
      moreLabel: 'All goals ›',
      onMore: onSeeAll,
      child: goals.isEmpty
          ? const _Hint('Give a goal a target amount and date to see whether you are on pace.')
          : Column(
              children: [
                for (var i = 0; i < goals.length; i++) ...[
                  if (i > 0) const Divider(height: 20),
                  _GoalRow(goal: goals[i], index: i, onTap: () => onOpen(goals[i])),
                ]
              ],
            ),
    );
  }
}

class _GoalRow extends StatelessWidget {
  final Map<String, dynamic> goal;
  final int index;
  final VoidCallback onTap;
  const _GoalRow({required this.goal, required this.index, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final pace = goal['pace'] as Map<String, dynamic>? ?? {};
    final color = goalColor(goal, index);
    final needed = (pace['needed_per_month'] as num?)?.toDouble();
    final paceName = pace['pace'] as String?;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // MoneyMan's chart: the share saved, with a tick where the goal should be today (the same ring as on the Goals tab).
          DonutRing(
            key: ValueKey('goal-ring-${goal['id']}'),
            size: 54,
            thickness: 8,
            total: 100,
            segments: [DonutSegment(_d(pace['progress_pct']).clamp(0, 100).toDouble(), color)],
            marker: expectedPct(goal) == null ? null : (expectedPct(goal)! / 100).clamp(0.0, 1.0),
            semanticsLabel: '${goal['name']}, ${_d(pace['progress_pct']).round()} percent saved',
            center: Text('${_d(pace['progress_pct']).round()}%', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 26,
                      height: 26,
                      decoration: BoxDecoration(color: color.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(8)),
                      child: Icon(goalIcon(goal), size: 14, color: color),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(goal['name'] as String, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w500)),
                    ),
                    PaceBadge(pace: paceName),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('${usd(_d(goal['balance']))} of ${usd(_d(goal['target_amount']))}', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
                    if (needed != null && paceName != 'complete')
                      Text('${usd(needed)}/mo needed', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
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

// ── Cash flow ───────────────────────────────────────────────────────────────

String _monthLabel(String key) {
  const names = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final m = int.tryParse(key.length >= 7 ? key.substring(5, 7) : '') ?? 1;
  return names[(m - 1).clamp(0, 11)];
}

/// Income and spending: the last 30 days as three figures, and six months as paired bars.
class CashFlowCard extends StatelessWidget {
  final Map<String, dynamic> cashFlow;
  const CashFlowCard({super.key, required this.cashFlow});

  @override
  Widget build(BuildContext context) {
    final last = cashFlow['last_30'] as Map<String, dynamic>? ?? {};
    final months = (cashFlow['months'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final income = _d(last['income']);
    final spend = _d(last['expense']);
    final net = income - spend;
    final empty = months.every((m) => _d(m['income']) == 0 && _d(m['expense']) == 0);
    return OverviewCard(
      title: 'Cash flow · last 30 days',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _figure('Income', '+${usd(income)}', AppTheme.green),
              _figure('Spending', '−${usd(spend)}', AppTheme.brandLight),
              _figure('Left over', usd(net), net >= 0 ? AppTheme.text : AppTheme.red, end: true),
            ],
          ),
          const SizedBox(height: 12),
          if (empty)
            const _Hint('Income and spending appear here once transactions are added or synced.')
          else
            SizedBox(height: 120, child: _FlowChart(months: months)),
        ],
      ),
    );
  }

  Widget _figure(String label, String value, Color color, {bool end = false}) {
    return Expanded(
      child: Column(
        crossAxisAlignment: end ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(value, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: color)),
          ),
          Text(label, style: TextStyle(fontSize: 12, color: AppTheme.textFaint)),
        ],
      ),
    );
  }
}

class _FlowChart extends StatelessWidget {
  final List<Map<String, dynamic>> months;
  const _FlowChart({required this.months});

  @override
  Widget build(BuildContext context) {
    final top = months.fold<double>(1, (m, e) => math.max(m, math.max(_d(e['income']), _d(e['expense']))));
    return BarChart(
      BarChartData(
        maxY: top * 1.1,
        gridData: const FlGridData(show: false),
        borderData: FlBorderData(show: false),
        barTouchData: BarTouchData(enabled: false),
        titlesData: FlTitlesData(
          leftTitles: const AxisTitles(),
          rightTitles: const AxisTitles(),
          topTitles: const AxisTitles(),
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 20,
              getTitlesWidget: (v, meta) {
                final i = v.toInt();
                if (i < 0 || i >= months.length) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(_monthLabel(months[i]['month'] as String),
                      style: TextStyle(fontSize: 11, color: AppTheme.text.withValues(alpha: i == months.length - 1 ? 0.7 : 0.38))),
                );
              },
            ),
          ),
        ),
        barGroups: [
          for (var i = 0; i < months.length; i++)
            BarChartGroupData(x: i, barsSpace: 3, barRods: [
              BarChartRodData(
                toY: _d(months[i]['income']),
                width: 9,
                color: AppTheme.green.withValues(alpha: i == months.length - 1 ? 1 : 0.55),
                borderRadius: BorderRadius.circular(4),
              ),
              BarChartRodData(
                toY: _d(months[i]['expense']),
                width: 9,
                color: AppTheme.brandLight.withValues(alpha: i == months.length - 1 ? 1 : 0.55),
                borderRadius: BorderRadius.circular(4),
              ),
            ]),
        ],
      ),
    );
  }
}

// ── Budget ──────────────────────────────────────────────────────────────────

/// This month against the budget: total spent vs budgeted with a marker for how far through the month it is, then the categories
/// closest to (or over) their limits.
class BudgetCard extends StatelessWidget {
  final Map<String, dynamic> budgets;
  final DateTime? now;
  final VoidCallback? onMore;
  const BudgetCard({super.key, required this.budgets, this.now, this.onMore});

  @override
  Widget build(BuildContext context) {
    final today = now ?? DateTime.now();
    final daysInMonth = DateUtils.getDaysInMonth(today.year, today.month);
    final monthFraction = today.day / daysInMonth * 100;
    final totalSpent = _d(budgets['total_spent']);
    final totalBudgeted = _d(budgets['total_budgeted']);
    final rows = (budgets['budget_categories'] as List<dynamic>? ?? [])
        .cast<Map<String, dynamic>>()
        .where((r) => r['monthly_limit'] != null)
        .toList()
      ..sort((a, b) => _d(b['pct']).compareTo(_d(a['pct'])));

    return OverviewCard(
      title: 'Budget · ${budgets['month'] ?? ''}',
      moreLabel: 'Budgets ›',
      onMore: onMore,
      child: totalBudgeted <= 0
          ? const _Hint('Set a monthly limit on a budget category to track it here.')
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text.rich(TextSpan(children: [
                      TextSpan(text: usd(totalSpent), style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w600)),
                      TextSpan(text: '  of ${usd(totalBudgeted)}', style: TextStyle(fontSize: 14, color: AppTheme.textMuted)),
                    ])),
                    Text('Day ${today.day} of $daysInMonth', style: TextStyle(fontSize: 12, color: AppTheme.textFaint)),
                  ],
                ),
                const SizedBox(height: 8),
                GoalProgressBar(
                  progress: totalSpent / totalBudgeted * 100,
                  expected: monthFraction,
                  color: totalSpent / totalBudgeted * 100 > monthFraction + 5 ? AppTheme.amber : AppTheme.green,
                ),
                const SizedBox(height: 8),
                Text(_paceNote(totalSpent, totalBudgeted, monthFraction),
                    style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
                const SizedBox(height: 8),
                // A category over its own budget is only a real overspend once the overall budget is blown too (the MoneyMap's rule).
                for (final r in rows.take(4)) _BudgetRow(row: r, withinOverall: totalSpent <= totalBudgeted),
              ],
            ),
    );
  }

  static String _paceNote(double spent, double budgeted, double monthFraction) {
    final expected = budgeted * monthFraction / 100;
    final diff = spent - expected;
    if (spent > budgeted) return 'Over budget by ${usd(spent - budgeted)}.';
    if (diff > budgeted * 0.05) return 'Spending a little fast: ${usd(diff)} past where you would be by now.';
    if (diff < -budgeted * 0.05) return 'Under pace by ${usd(-diff)}.';
    return 'About where you should be this far into the month.';
  }
}

class _BudgetRow extends StatelessWidget {
  final Map<String, dynamic> row;
  /// True while total spending is still within the overall budget, so a category over its own limit is "covered" by the rest.
  final bool withinOverall;
  const _BudgetRow({required this.row, this.withinOverall = false});

  @override
  Widget build(BuildContext context) {
    final status = row['status'] as String?;
    final covered = status == 'over' && withinOverall;
    final color = covered ? AppTheme.brandLight : (status == 'over' ? AppTheme.red : (status == 'warning' ? AppTheme.amber : AppTheme.green));
    final label = covered ? 'Over, covered' : (status == 'over' ? 'Over' : (status == 'warning' ? 'Close' : 'OK'));
    final pct = _d(row['pct']);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(child: Text(row['name'] as String, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14))),
              Text('${usd(_d(row['spent']))} / ${usd(_d(row['monthly_limit']))}',
                  style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
              const SizedBox(width: 8),
              Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: color)),
            ],
          ),
          const SizedBox(height: 4),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: (pct / 100).clamp(0.0, 1.0),
              minHeight: 5,
              backgroundColor: AppTheme.surfaceHigher,
              valueColor: AlwaysStoppedAnimation(color),
            ),
          ),
        ],
      ),
    );
  }
}

// ── Coming up ───────────────────────────────────────────────────────────────

/// One line of the Coming up card: a bill or an expected income.
class UpcomingItem {
  final DateTime date;
  final String name;
  final double amount; // negative for a bill
  const UpcomingItem(this.date, this.name, this.amount);
}

/// Detected recurring bills and income that are due within [days] of [now], soonest first.
List<UpcomingItem> upcomingItems(List<dynamic> expense, List<dynamic> income, {required DateTime now, int days = 14}) {
  final start = DateTime(now.year, now.month, now.day);
  final end = start.add(Duration(days: days));
  final out = <UpcomingItem>[];
  void add(List<dynamic> list, double sign) {
    for (final r in list) {
      final m = Map<String, dynamic>.from(r as Map);
      final d = DateTime.tryParse(m['next_expected'] as String? ?? '');
      if (d == null || d.isBefore(start) || d.isAfter(end)) continue;
      out.add(UpcomingItem(d, (m['merchant'] ?? m['merchant_normalized'] ?? '').toString(), sign * _d(m['average_amount']).abs()));
    }
  }

  add(expense, -1);
  add(income, 1);
  out.sort((a, b) => a.date.compareTo(b.date));
  return out;
}

class UpcomingCard extends StatelessWidget {
  final List<UpcomingItem> items;
  final DateTime now;
  final VoidCallback? onMore;
  const UpcomingCard({super.key, required this.items, required this.now, this.onMore});

  @override
  Widget build(BuildContext context) {
    final start = DateTime(now.year, now.month, now.day);
    final week = start.add(const Duration(days: 7));
    final billsThisWeek = items.where((i) => i.amount < 0 && !i.date.isAfter(week)).fold<double>(0, (s, i) => s + i.amount);
    return OverviewCard(
      title: 'Coming up',
      moreLabel: 'Recurring ›',
      onMore: onMore,
      child: items.isEmpty
          ? const _Hint('Bills and paychecks MoneyMan has seen repeat will show here when they are due.')
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Next 7 days: ${usd(billsThisWeek)} in bills', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
                const SizedBox(height: 8),
                for (final i in items.take(5)) _UpcomingRow(item: i),
              ],
            ),
    );
  }
}

class _UpcomingRow extends StatelessWidget {
  final UpcomingItem item;
  const _UpcomingRow({required this.item});

  @override
  Widget build(BuildContext context) {
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final income = item.amount > 0;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Container(
            width: 40,
            padding: const EdgeInsets.symmetric(vertical: 4),
            decoration: BoxDecoration(color: AppTheme.surfaceHigh, borderRadius: BorderRadius.circular(8)),
            child: Column(
              children: [
                Text('${item.date.day}', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16, height: 1.1)),
                Text(months[item.date.month - 1], style: TextStyle(fontSize: 11, color: AppTheme.textFaint)),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(child: Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis)),
          Text('${income ? '+' : '−'}${usd2(item.amount.abs())}',
              style: TextStyle(fontWeight: FontWeight.w500, fontSize: 14, color: income ? AppTheme.green : AppTheme.text)),
        ],
      ),
    );
  }
}

// ── Where it went ───────────────────────────────────────────────────────────

class SpendingCard extends StatelessWidget {
  final List<dynamic> rows;
  const SpendingCard({super.key, required this.rows});

  @override
  Widget build(BuildContext context) {
    final list = rows.cast<Map<String, dynamic>>();
    final top = list.fold<double>(1, (m, r) => math.max(m, _d(r['amount'])));
    return OverviewCard(
      title: 'Where it went · 30 days',
      child: list.isEmpty
          ? const _Hint('Spending by category appears here once you have expenses.')
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final r in list) _SpendingRow(row: r, top: top),
                const SizedBox(height: 8),
                const _Hint('Percent change is against the 30 days before.'),
              ],
            ),
    );
  }
}

class _SpendingRow extends StatelessWidget {
  final Map<String, dynamic> row;
  final double top;
  const _SpendingRow({required this.row, required this.top});

  @override
  Widget build(BuildContext context) {
    final delta = (row['delta_pct'] as num?)?.toDouble();
    final color = _hexColor(row['color'] as String?) ?? AppTheme.brandLight;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(child: Text(row['category_name'] as String, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14))),
              Text(usd(_d(row['amount'])), style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
              if (delta != null) ...[
                const SizedBox(width: 8),
                Text('${delta > 0 ? '▲' : '▼'} ${delta.abs().round()}%',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: delta > 0 ? AppTheme.red : AppTheme.green)),
              ],
            ],
          ),
          const SizedBox(height: 4),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: (_d(row['amount']) / top).clamp(0.0, 1.0),
              minHeight: 5,
              backgroundColor: AppTheme.surfaceHigher,
              valueColor: AlwaysStoppedAnimation(color),
            ),
          ),
        ],
      ),
    );
  }
}

/// "#RRGGBB" from a category colour, or null.
Color? _hexColor(String? hex) {
  if (hex == null) return null;
  final h = hex.replaceFirst('#', '');
  if (h.length != 6) return null;
  final v = int.tryParse(h, radix: 16);
  return v == null ? null : Color(0xFF000000 | v);
}

// ── Recent transactions ─────────────────────────────────────────────────────

class RecentCard extends StatelessWidget {
  final List<dynamic> transactions;
  final VoidCallback? onMore;
  const RecentCard({super.key, required this.transactions, this.onMore});

  @override
  Widget build(BuildContext context) {
    final list = transactions.cast<Map<String, dynamic>>().take(5).toList();
    return OverviewCard(
      title: 'Recent transactions',
      moreLabel: 'See all ›',
      onMore: onMore,
      child: list.isEmpty
          ? const _Hint('Transactions show here once an account is connected or you add one.')
          : Column(children: [for (final t in list) _TxRow(t: t)]),
    );
  }
}

class _TxRow extends StatelessWidget {
  final Map<String, dynamic> t;
  const _TxRow({required this.t});

  @override
  Widget build(BuildContext context) {
    final amount = _d(t['amount']);
    final income = amount > 0;
    final sub = [t['category_name'], t['account_name']].where((e) => e != null && e.toString().isNotEmpty).join(' · ');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text((t['description'] ?? '').toString(), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14)),
                if (sub.isNotEmpty) Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: AppTheme.textFaint)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text('${income ? '+' : '−'}${usd2(amount.abs())}',
              style: TextStyle(fontWeight: FontWeight.w500, fontSize: 14, color: income ? AppTheme.green : AppTheme.text)),
        ],
      ),
    );
  }
}

// ── Investments ─────────────────────────────────────────────────────────────

/// Total value and the year-to-date change across investment accounts (the `/investments` list), plus the largest few accounts.
class InvestCard extends StatelessWidget {
  final List<dynamic> accounts;
  final VoidCallback? onMore;
  const InvestCard({super.key, required this.accounts, this.onMore});

  @override
  Widget build(BuildContext context) {
    final list = accounts.cast<Map<String, dynamic>>().toList()
      ..sort((a, b) => _d(b['current_value']).compareTo(_d(a['current_value'])));
    final total = list.fold<double>(0, (s, a) => s + _d(a['current_value']));
    final gain = list.fold<double>(0, (s, a) => s + _d(a['period_gain']));
    final startValue = list.fold<double>(0, (s, a) => s + _d(a['period_start_value']));
    final pct = startValue > 0 ? gain / startValue * 100 : null;
    return OverviewCard(
      title: 'Investments',
      moreLabel: 'Invest ›',
      onMore: onMore,
      child: list.isEmpty
          ? const _Hint('Add an investment account to see its value here.')
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(usd(total), style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w600)),
                        Text('Across ${list.length} account${list.length == 1 ? '' : 's'}',
                            style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
                      ],
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text('${gain >= 0 ? '+' : '−'}${usd(gain.abs())}',
                            style: TextStyle(fontWeight: FontWeight.w600, color: gain >= 0 ? AppTheme.green : AppTheme.red)),
                        Text(pct == null ? 'This year' : 'This year · ${pct.abs().toStringAsFixed(1)}%',
                            style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                for (final a in list.take(3))
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Row(
                      children: [
                        Expanded(child: Text(a['name'] as String, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14))),
                        Text(usd(_d(a['current_value'])), style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
                      ],
                    ),
                  ),
              ],
            ),
    );
  }
}

// ── Trips ───────────────────────────────────────────────────────────────────

/// The trip to show: the soonest one that has not ended, else the most recent. [trips] is the `/trips` list.
Map<String, dynamic>? tripToShow(List<dynamic> trips, DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  final list = trips.map((t) => Map<String, dynamic>.from(t as Map)).toList();
  DateTime? end(Map<String, dynamic> t) => DateTime.tryParse(t['end_date'] as String? ?? '');
  DateTime? start(Map<String, dynamic> t) => DateTime.tryParse(t['start_date'] as String? ?? '');
  final upcoming = list.where((t) => end(t) != null && !end(t)!.isBefore(today)).toList()
    ..sort((a, b) => (start(a) ?? today).compareTo(start(b) ?? today));
  if (upcoming.isNotEmpty) return upcoming.first;
  if (list.isEmpty) return null;
  list.sort((a, b) => (end(b) ?? today).compareTo(end(a) ?? today));
  return list.first;
}

class TripsCard extends StatelessWidget {
  final Map<String, dynamic>? trip;
  final Map<String, dynamic>? linkedBucket;
  final DateTime now;
  final bool half;
  final VoidCallback? onMore;
  const TripsCard({super.key, required this.trip, required this.linkedBucket, required this.now, this.half = false, this.onMore});

  @override
  Widget build(BuildContext context) {
    final t = trip;
    if (t == null) {
      return const OverviewCard(title: 'Trips', child: _Hint('Create a trip to track what you spend on it.'));
    }
    final start = DateTime.tryParse(t['start_date'] as String? ?? '');
    final today = DateTime(now.year, now.month, now.day);
    final days = start?.difference(today).inDays;
    final when = days == null
        ? ''
        : days > 0
            ? 'leaves in $days day${days == 1 ? '' : 's'}'
            : (days == 0 ? 'starts today' : 'under way or done');
    final left = linkedBucket == null ? null : _d(linkedBucket!['balance']);
    if (half) {
      return OverviewCard(
        title: left == null ? 'Trip' : 'Travel left',
        child: _KpiBody(
          value: left == null ? usd(_d(t['total_spend'])) : usd(left),
          note: '${t['name']}${when.isEmpty ? '' : ' · $when'}',
        ),
      );
    }
    return OverviewCard(
      title: 'Trips',
      moreLabel: 'Trips ›',
      onMore: onMore,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(child: Text(t['name'] as String, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500), overflow: TextOverflow.ellipsis)),
              if (left != null) AppBadge(label: 'Trip linked', color: AppTheme.brandLight),
            ],
          ),
          const SizedBox(height: 2),
          Text(when.isEmpty ? '' : when[0].toUpperCase() + when.substring(1), style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('${usd(_d(t['total_spend']))} spent', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
              if (left != null) Text('${usd(left)} left in ${linkedBucket!['name']}', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
            ],
          ),
        ],
      ),
    );
  }
}

// ── Needs attention ─────────────────────────────────────────────────────────

class AttentionCard extends StatelessWidget {
  final Map<String, dynamic> attention;
  final VoidCallback? onReview;
  final VoidCallback? onUpdateBalances;
  /// Called with the bank's attention entry (`item_id`, `title`, `action`...) when its button is tapped.
  final void Function(Map<String, dynamic> problem)? onFixBank;
  const AttentionCard({super.key, required this.attention, this.onReview, this.onUpdateBalances, this.onFixBank});

  @override
  Widget build(BuildContext context) {
    final uncategorized = (attention['uncategorized_count'] as num?)?.toInt() ?? 0;
    final stale = (attention['stale_accounts'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final plaid = (attention['plaid_problems'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final rows = <Widget>[
      if (uncategorized > 0)
        _AttentionRow(
          icon: Icons.sell_outlined,
          color: AppTheme.amber,
          title: uncategorized == 1 ? '1 transaction needs a decision' : '$uncategorized transactions need a decision',
          detail: 'Waiting in Uncategorized',
          action: 'Review',
          onTap: onReview,
        ),
      for (final s in stale.take(2))
        _AttentionRow(
          icon: Icons.refresh_rounded,
          color: AppTheme.amber,
          title: '${s['name']} balance is ${s['days']} days old',
          detail: 'Entered by hand',
          action: 'Update',
          onTap: onUpdateBalances,
        ),
      for (final p in plaid.take(3))
        _bankRow(p),
    ];
    return OverviewCard(
      title: 'Needs attention',
      child: rows.isEmpty
          ? Row(children: [
              Icon(Icons.check_circle_outline_rounded, size: 18, color: AppTheme.green),
              SizedBox(width: 8),
              Expanded(child: Text('Nothing needs your attention.', style: TextStyle(fontSize: 14))),
            ])
          : Column(children: rows),
    );
  }
  /// One bank that needs attention: its own plain title (from the server), what to do, and the button that does it.
  Widget _bankRow(Map<String, dynamic> p) {
    // An older server sends only a name and an error, and only for logins that need repair, so "repair" is the default.
    final action = p['action'] as String? ?? 'repair';
    final health = p['health'] as String? ?? '';
    final name = p['name'] as String? ?? 'A bank';
    final title = switch (health) {
      'expiring' => '$name access is about to expire',
      'revoked' => '$name connection was removed',
      'config' => 'Plaid settings need attention for $name',
      'delayed' => '$name is having trouble syncing',
      _ => '$name needs you to sign in again',
    };
    final (detail, button) = switch (action) {
      'repair' => (health == 'expiring' ? 'Confirm access before it ends' : 'Syncing is paused until you sign in', 'Fix'),
      'relink' => ('Connect it again; your history is kept', 'Connect'),
      'admin' => ('The server admin needs to check the Plaid settings', 'Details'),
      _ => ('MoneyMan keeps trying; nothing to do yet', 'Details'),
    };
    return _AttentionRow(
      icon: health == 'expiring' ? Icons.hourglass_bottom_rounded : Icons.warning_amber_rounded,
      color: health == 'expiring' || health == 'needs_login' || health == 'delayed' ? AppTheme.amber : AppTheme.red,
      title: title,
      detail: detail,
      action: button,
      onTap: onFixBank == null ? null : () => onFixBank!(p),
    );
  }
}

class _AttentionRow extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final String detail;
  final String action;
  final VoidCallback? onTap;
  const _AttentionRow({required this.icon, required this.color, required this.title, required this.detail, required this.action, this.onTap});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(color: color.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(8)),
            child: Icon(icon, size: 17, color: color),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontSize: 14, height: 1.3)),
                Text(detail, style: TextStyle(fontSize: 12, color: AppTheme.textFaint)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton(
            onPressed: onTap,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 34),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              side: BorderSide(color: AppTheme.fg.withValues(alpha: 0.14)),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              foregroundColor: AppTheme.textMuted,
              textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
            ),
            child: Text(action),
          ),
        ],
      ),
    );
  }
}
