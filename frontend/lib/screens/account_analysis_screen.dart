import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/investments_screen.dart' show fmtMoney;
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/skeleton.dart';

/// Per-account trend + % change analysis. Shows a balance-over-time graph and
/// four framings of the change: month-to-month, year-to-date, all-time (total),
/// and a specific year the user can pick. Built from the account's recorded
/// balance history on the backend.
class AccountAnalysisScreen extends StatefulWidget {
  final Map<String, dynamic> account;
  const AccountAnalysisScreen({super.key, required this.account});

  @override
  State<AccountAnalysisScreen> createState() => _AccountAnalysisScreenState();
}

enum _View { month, ytd, total, year }

class _AccountAnalysisScreenState extends State<AccountAnalysisScreen> {
  final _api = ApiService();

  bool _loading = true;
  String? _error;
  Map<String, dynamic>? _analysis;
  List<dynamic> _history = [];
  // Deposits/withdrawals — only for a HYSA carved out of a brokerage's cash
  // sweep (the sweep fund's buys and sells); empty for every other account.
  List<dynamic> _activity = [];
  int? _year;
  _View _view = _View.total;

  int get _accountId => widget.account['id'] as int;
  bool get _isHysa => widget.account['is_plaid_synced'] == true && widget.account['type'] == 'HYSA';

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
      final results = await Future.wait([
        _api.getAccountAnalysis(_accountId, year: _year),
        _api.getAccountHistory(_accountId),
        if (_isHysa) _api.getAccountActivity(_accountId) else Future.value(const <dynamic>[]),
      ]);
      final analysis = results[0] as Map<String, dynamic>;
      final hist = results[1] as Map<String, dynamic>;
      final activity = results[2] as List<dynamic>;
      if (!mounted) return;
      setState(() {
        _analysis = analysis;
        _year = analysis['selected_year'] as int?;
        _history = (hist['points'] as List?) ?? [];
        _activity = activity;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load analysis for this account.';
      });
    }
  }

  Future<void> _pickYear(int y) async {
    setState(() => _year = y);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final name = widget.account['name'].toString();
    return Scaffold(
      appBar: AppBar(title: Text(name)),
      body: _loading
          ? const _AnalysisSkeleton()
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(_error!,
                        textAlign: TextAlign.center,
                        style: TextStyle(color: AppTheme.textMuted)),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
                    children: _content(),
                  ),
                ),
    );
  }

  List<Widget> _content() {
    final a = _analysis!;
    final years = (a['available_years'] as List?)?.cast<int>() ?? [];
    return [
      _Hero(analysis: a, view: _view),
      const SizedBox(height: 16),
      _ChartCard(view: _view, analysis: a, history: _history),
      const SizedBox(height: 16),
      _ViewSelector(
        view: _view,
        year: _year,
        onChanged: (v) => setState(() => _view = v),
      ),
      if (_view == _View.year) ...[
        const SizedBox(height: 12),
        _YearPicker(years: years, selected: _year, onPick: _pickYear),
      ],
      const SizedBox(height: 20),
      _breakdown(a),
      if (_isHysa) ...[
        const SizedBox(height: 24),
        _ActivitySection(rows: _activity),
      ],
    ];
  }

  Widget _breakdown(Map<String, dynamic> a) {
    switch (_view) {
      case _View.month:
        final m2m = (a['month_to_month'] as List?) ?? [];
        if (m2m.isEmpty) {
          return const _EmptyNote('No monthly history yet for this year.');
        }
        return Column(
          children: [
            for (final row in m2m.reversed) _MonthRow(row: row as Map<String, dynamic>),
          ],
        );
      case _View.ytd:
        return _StatBlock(block: a['ytd'] as Map<String, dynamic>, title: 'Year to date');
      case _View.total:
        return _StatBlock(block: a['total'] as Map<String, dynamic>, title: 'All time');
      case _View.year:
        return _StatBlock(block: a['year'] as Map<String, dynamic>, title: 'Year ${a['selected_year']}');
    }
  }
}

// ---------------------------------------------------------------------------
// Formatting helpers
// ---------------------------------------------------------------------------

String _pct(num? v) {
  if (v == null) return '—';
  final sign = v > 0 ? '+' : '';
  return '$sign${v.toStringAsFixed(2)}%';
}

Color _changeColor(num? v) {
  if (v == null || v == 0) return AppTheme.textMuted;
  return v > 0 ? AppTheme.green : AppTheme.red;
}

// ---------------------------------------------------------------------------
// Loading skeleton — mirrors the hero + chart + breakdown-row shape while
// the analysis fetch is in flight.
// ---------------------------------------------------------------------------

class _AnalysisSkeleton extends StatelessWidget {
  const _AnalysisSkeleton();

  @override
  Widget build(BuildContext context) {
    return Shimmer(
      child: ListView(
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        children: const [
          SkeletonHero(),
          SizedBox(height: 16),
          SkeletonBlock(height: 180),
          SizedBox(height: 16),
          SkeletonListRow(showLeading: false),
          SizedBox(height: 8),
          SkeletonListRow(showLeading: false),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Hero — the headline number for the active view
// ---------------------------------------------------------------------------

class _Hero extends StatelessWidget {
  final Map<String, dynamic> analysis;
  final _View view;
  const _Hero({required this.analysis, required this.view});

  @override
  Widget build(BuildContext context) {
    final current = (analysis['current_balance'] as num?)?.toDouble() ?? 0;
    num? changePct;
    num? change;
    String label;
    switch (view) {
      case _View.month:
        final m2m = (analysis['month_to_month'] as List?) ?? [];
        if (m2m.isNotEmpty) {
          final last = m2m.last as Map<String, dynamic>;
          changePct = last['change_pct'] as num?;
          change = last['change'] as num?;
        }
        label = 'Latest month';
        break;
      case _View.ytd:
        final b = analysis['ytd'] as Map<String, dynamic>;
        changePct = b['change_pct'] as num?;
        change = b['change'] as num?;
        label = 'Year to date';
        break;
      case _View.total:
        final b = analysis['total'] as Map<String, dynamic>;
        changePct = b['change_pct'] as num?;
        change = b['change'] as num?;
        label = 'All-time change';
        break;
      case _View.year:
        final b = analysis['year'] as Map<String, dynamic>;
        changePct = b['change_pct'] as num?;
        change = b['change'] as num?;
        label = 'Year ${analysis['selected_year']}';
        break;
    }
    final c = _changeColor(change);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: AppTheme.surfaceHigh,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Current balance',
              style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.textMuted)),
          const SizedBox(height: 8),
          Text(fmtMoney(current),
              style: const TextStyle(
                  fontSize: 36, fontWeight: FontWeight.w600)),
          const SizedBox(height: 12),
          Row(
            children: [
              Icon(
                (change ?? 0) >= 0 ? Icons.trending_up_rounded : Icons.trending_down_rounded,
                color: c,
                size: 20,
              ),
              const SizedBox(width: 8),
              Text(_pct(changePct),
                  style: TextStyle(color: c, fontSize: 20, fontWeight: FontWeight.w600)),
              const SizedBox(width: 8),
              Text('(${fmtMoney(change)})',
                  style: TextStyle(color: c.withValues(alpha: 0.85), fontSize: 14, fontWeight: FontWeight.w500)),
              const Spacer(),
              Text(label,
                  style: TextStyle(color: AppTheme.textMuted, fontSize: 12)),
            ],
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Chart — balance over time, or month-to-month bars
// ---------------------------------------------------------------------------

class _ChartCard extends StatelessWidget {
  final _View view;
  final Map<String, dynamic> analysis;
  final List<dynamic> history;
  const _ChartCard({required this.view, required this.analysis, required this.history});

  @override
  Widget build(BuildContext context) {
    if (view == _View.month) {
      final m2m = (analysis['month_to_month'] as List?) ?? [];
      return _MonthBars(m2m: m2m.cast<Map<String, dynamic>>());
    }
    return _BalanceLine(history: history);
  }
}

class _BalanceLine extends StatelessWidget {
  final List<dynamic> history;
  const _BalanceLine({required this.history});

  @override
  Widget build(BuildContext context) {
    final spots = <FlSpot>[];
    for (int i = 0; i < history.length; i++) {
      final v = history[i]['balance'];
      if (v is num) spots.add(FlSpot(i.toDouble(), v.toDouble()));
    }
    if (spots.length < 2) {
      return _ChartShell(child: Center(
        child: Text('Not enough history to chart yet.',
            style: TextStyle(color: AppTheme.textFaint, fontSize: 14)),
      ));
    }

    final values = spots.map((s) => s.y).toList();
    final minV = values.reduce(math.min);
    final maxV = values.reduce(math.max);
    final pad = (maxV - minV) * 0.12 + 1;
    final rising = spots.last.y >= spots.first.y;
    final line = rising ? AppTheme.green : AppTheme.red;

    return _ChartShell(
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
                        fmtMoney(it.y),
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

class _MonthBars extends StatelessWidget {
  final List<Map<String, dynamic>> m2m;
  const _MonthBars({required this.m2m});

  @override
  Widget build(BuildContext context) {
    if (m2m.isEmpty) {
      return _ChartShell(child: Center(
        child: Text('No monthly data for this year.',
            style: TextStyle(color: AppTheme.textFaint, fontSize: 14)),
      ));
    }
    final vals = m2m.map((m) => (m['balance'] as num).toDouble()).toList();
    final maxV = vals.reduce(math.max);
    final minV = vals.reduce(math.min);
    final top = maxV + (maxV - minV) * 0.15 + 1;

    return _ChartShell(
      child: BarChart(
        BarChartData(
          maxY: top,
          minY: 0,
          gridData: const FlGridData(show: false),
          borderData: FlBorderData(show: false),
          barTouchData: BarTouchData(
            touchTooltipData: BarTouchTooltipData(
              getTooltipColor: (_) => AppTheme.surfaceHigher,
              getTooltipItem: (group, _, rod, __) => BarTooltipItem(
                fmtMoney(rod.toY),
                TextStyle(color: AppTheme.text, fontWeight: FontWeight.w600),
              ),
            ),
          ),
          titlesData: FlTitlesData(
            leftTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
            topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
            rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
            bottomTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 22,
                getTitlesWidget: (value, _) {
                  final i = value.toInt();
                  if (i < 0 || i >= m2m.length) return const SizedBox.shrink();
                  final label = (m2m[i]['label'] as String).split(' ').first;
                  return Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(label,
                        style: TextStyle(color: AppTheme.textFaint, fontSize: 11)),
                  );
                },
              ),
            ),
          ),
          barGroups: [
            for (int i = 0; i < m2m.length; i++)
              BarChartGroupData(x: i, barRods: [
                BarChartRodData(
                  toY: vals[i],
                  width: 12,
                  borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
                  color: _changeColor(m2m[i]['change'] as num?) == AppTheme.textMuted
                      ? AppTheme.brandLight
                      : _changeColor(m2m[i]['change'] as num?),
                ),
              ]),
          ],
        ),
      ),
    );
  }
}

class _ChartShell extends StatelessWidget {
  final Widget child;
  const _ChartShell({required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 190,
      padding: const EdgeInsets.fromLTRB(8, 20, 16, 8),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07)),
      ),
      child: child,
    );
  }
}

// ---------------------------------------------------------------------------
// View selector + year picker
// ---------------------------------------------------------------------------

class _ViewSelector extends StatelessWidget {
  final _View view;
  final int? year;
  final ValueChanged<_View> onChanged;
  const _ViewSelector({required this.view, required this.year, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final items = <(_View, String)>[
      (_View.month, 'Monthly'),
      (_View.ytd, 'YTD'),
      (_View.year, 'Year'),
      (_View.total, 'Total'),
    ];
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.trackBorder),
      ),
      child: Row(
        children: [
          for (final it in items)
            Expanded(
              child: GestureDetector(
                onTap: () => onChanged(it.$1),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  decoration: BoxDecoration(
                    color: view == it.$1 ? AppTheme.selectedFill : Colors.transparent,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    it.$2,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: view == it.$1 ? AppTheme.text : AppTheme.textMuted,
                      fontWeight: FontWeight.w500,
                      fontSize: 14,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _YearPicker extends StatelessWidget {
  final List<int> years;
  final int? selected;
  final ValueChanged<int> onPick;
  const _YearPicker({required this.years, required this.selected, required this.onPick});

  @override
  Widget build(BuildContext context) {
    if (years.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: 40,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: years.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (_, i) {
          final y = years[i];
          final sel = y == selected;
          return GestureDetector(
            onTap: () => onPick(y),
            child: Container(
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              decoration: BoxDecoration(
                color: sel ? AppTheme.brand.withValues(alpha: 0.2) : AppTheme.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                    color: sel ? AppTheme.brand : AppTheme.fg.withValues(alpha: 0.08)),
              ),
              child: Text('$y',
                  style: TextStyle(
                      color: sel ? AppTheme.brandLight : AppTheme.textMuted,
                      fontWeight: FontWeight.w600)),
            ),
          );
        },
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Breakdown widgets
// ---------------------------------------------------------------------------

class _StatBlock extends StatelessWidget {
  final Map<String, dynamic> block;
  final String title;
  const _StatBlock({required this.block, required this.title});

  @override
  Widget build(BuildContext context) {
    final start = block['start'] as num?;
    final end = (block['end'] ?? block['current']) as num?;
    final change = block['change'] as num?;
    final pct = block['change_pct'] as num?;
    final c = _changeColor(change);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.textMuted)),
          const SizedBox(height: 12),
          _kv('Start', fmtMoney(start)),
          const SizedBox(height: 8),
          _kv('Now', fmtMoney(end)),
          const Divider(height: 26),
          Row(
            children: [
              Text('Change', style: TextStyle(color: AppTheme.textMuted)),
              const Spacer(),
              Text(_pct(pct),
                  style: TextStyle(color: c, fontWeight: FontWeight.w600, fontSize: 16)),
              const SizedBox(width: 8),
              Text('(${fmtMoney(change)})',
                  style: TextStyle(color: c.withValues(alpha: 0.85), fontWeight: FontWeight.w500)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _kv(String k, String v) => Row(
        children: [
          Text(k, style: TextStyle(color: AppTheme.textMuted)),
          const Spacer(),
          Text(v, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
        ],
      );
}

class _MonthRow extends StatelessWidget {
  final Map<String, dynamic> row;
  const _MonthRow({required this.row});

  @override
  Widget build(BuildContext context) {
    final change = row['change'] as num?;
    final pct = row['change_pct'] as num?;
    final c = _changeColor(change);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.06)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(row['label'] as String,
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                const SizedBox(height: 2),
                Text(fmtMoney(row['balance'] as num?),
                    style: TextStyle(color: AppTheme.textMuted, fontSize: 12)),
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(_pct(pct),
                  style: TextStyle(color: c, fontWeight: FontWeight.w600, fontSize: 14)),
              if (change != null)
                Text(fmtMoney(change),
                    style: TextStyle(color: c.withValues(alpha: 0.8), fontSize: 12)),
            ],
          ),
        ],
      ),
    );
  }
}

class _EmptyNote extends StatelessWidget {
  final String text;
  const _EmptyNote(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 32),
      child: Center(
        child: Text(text,
            textAlign: TextAlign.center,
            style: TextStyle(color: AppTheme.textMuted)),
      ),
    );
  }
}


/// Recent deposits and withdrawals for a HYSA (the brokerage's cash-sweep fund).
class _ActivitySection extends StatelessWidget {
  final List<dynamic> rows;
  const _ActivitySection({required this.rows});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 8),
          child: Text(
            'Activity',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: AppTheme.textMuted,
            ),
          ),
        ),
        if (rows.isEmpty)
          Text(
            'No activity yet — it appears after the next sync.',
            style: TextStyle(color: AppTheme.textMuted, fontSize: 14),
          )
        else
          for (final r in rows.cast<Map<String, dynamic>>())
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  Icon(
                    (r['amount'] as num) >= 0 ? Icons.south_west_rounded : Icons.north_east_rounded,
                    size: 16,
                    color: (r['amount'] as num) >= 0 ? AppTheme.green : AppTheme.red,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          r['description'] as String? ?? '',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
                        ),
                        Text(
                          r['date'] as String? ?? '',
                          style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                        ),
                      ],
                    ),
                  ),
                  Text(
                    '${(r['amount'] as num) >= 0 ? '+' : '-'}\$${(r['amount'] as num).abs().toStringAsFixed(2)}',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: (r['amount'] as num) >= 0 ? AppTheme.green : AppTheme.red,
                    ),
                  ),
                ],
              ),
            ),
      ],
    );
  }
}
