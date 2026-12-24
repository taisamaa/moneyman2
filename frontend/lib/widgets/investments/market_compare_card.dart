import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:frontend/core/benchmark.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';

const _ranges = {'1m': '1M', '3m': '3M', '6m': '6M', 'ytd': 'YTD', '1y': '1Y', 'all': 'All'};

/// One index the card can draw, in the order and colours used everywhere on the card.
List<(String, String, Color)> get _indices => [
  ('sp500', 'S&P 500', AppTheme.p.goalAmber),
  ('dow', 'Dow', AppTheme.p.goalCyan),
  ('nasdaq', 'Nasdaq', AppTheme.p.goalPink),
];

/// "Compare with the market": the portfolio's return beside the S&P 500, Dow and Nasdaq over the same dates, every line starting at 0%.
///
/// Two things keep it honest. The portfolio line is the server's *deposit-adjusted* return where the deposits are known (otherwise it says
/// so), so adding money never looks like beating the market. And the notes under the chart state what the indices are (price only, no
/// dividends; the Nasdaq Composite; a day behind) and where the numbers come from.
class MarketCompareCard extends StatefulWidget {
  final ApiService? api;
  final DateTime Function()? clock;
  const MarketCompareCard({super.key, this.api, this.clock});

  @override
  State<MarketCompareCard> createState() => _MarketCompareCardState();
}

class _MarketCompareCardState extends State<MarketCompareCard> {
  late final ApiService _api = widget.api ?? ApiService();
  String _range = 'ytd';
  final Set<String> _shown = {'sp500'};
  bool _loading = true;
  bool _failed = false;
  Map<String, dynamic>? _perf;
  Map<String, dynamic>? _market;

  DateTime get _now => (widget.clock ?? () => DateTime.now().toUtc())();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    final start = benchmarkRangeStart(_range, _now);
    final startText = start == null ? null : dayString(start);
    try {
      final results = await Future.wait([
        _api.getPortfolioPerformance(start: startText),
        _api.getMarketIndices(start: startText),
      ]);
      if (!mounted) return;
      setState(() {
        _perf = results[0];
        _market = results[1];
        _loading = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _failed = true;
          _loading = false;
        });
      }
    }
  }

  List<SeriesPoint> get _portfolio => portfolioSeries((_perf?['points'] as List<dynamic>?) ?? const []);

  List<SeriesPoint> _indexLine(String key) {
    final portfolio = _portfolio;
    if (portfolio.length < 2) return const [];
    final series = (_market?['series'] as List<dynamic>?)?.cast<Map<String, dynamic>>().where((s) => s['key'] == key).firstOrNull;
    if (series == null) return const [];
    return rebaseIndex(series['points'] as List<dynamic>, portfolio.first.date, to: portfolio.last.date);
  }

  Widget _frame(List<Widget> children) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppTheme.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
      );

  @override
  Widget build(BuildContext context) {
    final portfolio = _portfolio;
    final marketMissing = !_loading && !_failed && _market != null && _market!['series'] == null;
    final enough = portfolio.length >= 2;
    return _frame([
      Row(children: [
        Icon(Icons.stacked_line_chart_rounded, size: 18, color: AppTheme.textMuted),
        SizedBox(width: 8),
        Expanded(child: Text('Compare with the market', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16))),
      ]),
      const SizedBox(height: 12),
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final e in _ranges.entries)
          ChoiceChip(
            key: ValueKey('cmp-range-${e.key}'),
            label: Text(e.value),
            labelStyle: const TextStyle(fontSize: 12),
            labelPadding: const EdgeInsets.symmetric(horizontal: 2),
            padding: const EdgeInsets.symmetric(horizontal: 4),
            showCheckmark: false,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            selected: _range == e.key,
            visualDensity: VisualDensity.compact,
            onSelected: (_) {
              if (_range == e.key) return;
              setState(() => _range = e.key);
              _load();
            },
          ),
      ]),
      const SizedBox(height: 8),
      Text('Your portfolio is always shown. Add an index to compare:', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final (key, label, color) in _indices)
          FilterChip(
            key: ValueKey('cmp-line-$key'),
            label: Text(label),
            avatar: Icon(Icons.circle, size: 10, color: color),
            labelStyle: const TextStyle(fontSize: 12),
            labelPadding: const EdgeInsets.symmetric(horizontal: 2),
            padding: const EdgeInsets.symmetric(horizontal: 4),
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            selected: _shown.contains(key),
            showCheckmark: false,
            visualDensity: VisualDensity.compact,
            onSelected: (on) => setState(() => on ? _shown.add(key) : _shown.remove(key)),
          ),
      ]),
      const SizedBox(height: 12),
      if (_loading)
        const SizedBox(height: 190, child: Center(child: CircularProgressIndicator()))
      else if (_failed)
        _message('Could not load the comparison right now.', retry: true)
      else if (!enough)
        _message('Not enough history yet. The comparison appears once your portfolio has at least two recorded values in this range.')
      else if (marketMissing)
        _message('Market data is not available right now, so there is nothing to compare with. Your own return is below.', then: _chart(portfolio))
      else ...[
        _chart(portfolio),
        const SizedBox(height: 12),
        ..._summaries(portfolio),
      ],
      if (!_loading && !_failed && enough) ..._notes(),
    ]);
  }

  Widget _message(String text, {bool retry = false, Widget? then}) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(text, key: const ValueKey('cmp-message'), style: TextStyle(color: AppTheme.textMuted, height: 1.4)),
        if (retry) TextButton(key: const ValueKey('cmp-retry'), onPressed: _load, child: const Text('Try again')),
        if (then != null) ...[const SizedBox(height: 12), then],
      ]);

  Widget _chart(List<SeriesPoint> portfolio) {
    final from = portfolio.first.date;
    double x(DateTime d) => d.difference(from).inDays.toDouble();
    List<FlSpot> spots(List<SeriesPoint> s) => [for (final p in s) FlSpot(x(p.date), p.pct)];
    final lines = <(String, Color, List<FlSpot>)>[('You', AppTheme.brand, spots(portfolio))];
    for (final (key, label, color) in _indices) {
      if (_shown.contains(key)) {
        final line = spots(_indexLine(key));
        if (line.length >= 2) lines.add((label, color, line));
      }
    }
    final all = lines.expand((l) => l.$3).toList();
    var minY = all.map((s) => s.y).reduce((a, b) => a < b ? a : b);
    var maxY = all.map((s) => s.y).reduce((a, b) => a > b ? a : b);
    if (minY > 0) minY = 0;
    if (maxY < 0) maxY = 0;
    final pad = (maxY - minY) * 0.12 + 0.5;
    return SizedBox(
      key: const ValueKey('cmp-chart'),
      height: 200,
      child: LineChart(
        LineChartData(
          minY: minY - pad,
          maxY: maxY + pad,
          minX: 0,
          maxX: x(portfolio.last.date) <= 0 ? 1 : x(portfolio.last.date),
          borderData: FlBorderData(show: false),
          gridData: FlGridData(
            drawVerticalLine: false,
            getDrawingHorizontalLine: (v) => FlLine(color: AppTheme.text.withValues(alpha: v == 0 ? 0.25 : 0.06), strokeWidth: v == 0 ? 1.2 : 1),
          ),
          titlesData: FlTitlesData(
            topTitles: const AxisTitles(),
            rightTitles: const AxisTitles(),
            bottomTitles: const AxisTitles(),
            leftTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 44,
                getTitlesWidget: (v, meta) => v == meta.min || v == meta.max
                    ? const SizedBox.shrink()
                    : Text(signedPct(v, digits: 0), style: TextStyle(fontSize: 11, color: AppTheme.textFaint)),
              ),
            ),
          ),
          lineTouchData: LineTouchData(
            touchTooltipData: LineTouchTooltipData(
              getTooltipColor: (_) => AppTheme.surfaceHigher,
              getTooltipItems: (touched) => [
                for (final t in touched)
                  LineTooltipItem(
                    '${lines[t.barIndex].$1} ${signedPct(t.y)}',
                    TextStyle(color: lines[t.barIndex].$2, fontWeight: FontWeight.w600, fontSize: 12),
                  ),
              ],
            ),
          ),
          lineBarsData: [
            for (var i = 0; i < lines.length; i++)
              LineChartBarData(
                spots: lines[i].$3,
                color: lines[i].$2,
                barWidth: i == 0 ? 3 : 2,
                isCurved: false,
                dotData: const FlDotData(show: false),
              ),
          ],
        ),
      ),
    );
  }

  List<Widget> _summaries(List<SeriesPoint> portfolio) {
    final rows = <Widget>[
      _line(AppTheme.brand, 'Your portfolio', signedPct(portfolio.last.pct), key: const ValueKey('cmp-you')),
    ];
    for (final (key, label, color) in _indices) {
      if (!_shown.contains(key)) continue;
      final c = compare(label, portfolio, _indexLine(key));
      if (c == null) {
        rows.add(_line(color, label, 'no data for these dates', key: ValueKey('cmp-$key')));
      } else {
        rows.add(_line(color, label, '${signedPct(c.indexPct)}  ·  you are ${differenceText(c.difference)}',
            key: ValueKey('cmp-$key'), emphasis: c.difference >= 0 ? AppTheme.green : AppTheme.amber));
      }
    }
    return rows;
  }

  Widget _line(Color dot, String name, String value, {Key? key, Color? emphasis}) => Padding(
        key: key,
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(children: [
          Icon(Icons.circle, size: 9, color: dot),
          const SizedBox(width: 8),
          Text(name, style: TextStyle(color: AppTheme.textMuted, fontSize: 14)),
          const SizedBox(width: 8),
          Expanded(child: Text(value, textAlign: TextAlign.right, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: emphasis ?? AppTheme.text))),
        ]),
      );

  List<Widget> _notes() {
    final adjusted = _perf?['adjusted'] == true;
    final excluded = ((_perf?['excluded'] as List<dynamic>?) ?? const []).cast<String>();
    final asOf = _market?['as_of'] as String?;
    final stale = _market?['stale'] == true;
    final truncated = _market?['truncated'] == true;
    final small = TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.4);
    return [
      const SizedBox(height: 8),
      Text(
        adjusted
            ? 'Your line is your return with the money you added taken out, so adding money never counts as beating the market.'
            : 'Your line is the change in value, which includes money you added. It is not a true return, so read the gap with care.',
        key: const ValueKey('cmp-basis'),
        style: small,
      ),
      if (excluded.isNotEmpty)
        Text('Left out because their deposits are not known: ${excluded.join(', ')}.', key: const ValueKey('cmp-excluded'), style: small),
      if (truncated) Text('The market lines are only kept for the last five years, so they start later than your portfolio.', style: small),
      Text(
        'Indexes are price only (dividends are not included). Nasdaq is the Nasdaq Composite. Closing values from FRED'
        '${asOf == null ? '' : ', as of $asOf'}${stale ? ' (out of date: could not refresh)' : ''}.',
        key: const ValueKey('cmp-source'),
        style: small,
      ),
    ];
  }
}
