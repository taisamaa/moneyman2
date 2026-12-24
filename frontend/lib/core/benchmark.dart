/// Putting a portfolio beside the S&P 500, Dow and Nasdaq. Pure Dart so the arithmetic is tested without a screen.
///
/// Every line is drawn as "percent change since the first date of the chart" so they start together at 0%. The portfolio's own line is
/// computed by the server with the member's deposits taken out (see backend `portfolio_performance_service`); the index lines are rebased
/// here from the daily closes.
class SeriesPoint {
  final DateTime date;
  final double pct;
  const SeriesPoint(this.date, this.pct);
}

DateTime parseDay(String s) {
  final p = s.split('-');
  return DateTime.utc(int.parse(p[0]), int.parse(p[1]), int.parse(p[2]));
}

/// The first day of a chart range: the 1st of the month for ranges counted in months from today, January 1 for YTD, null for "all".
DateTime? benchmarkRangeStart(String range, DateTime now) {
  final today = DateTime.utc(now.year, now.month, now.day);
  switch (range) {
    case '1m':
      return DateTime.utc(today.year, today.month - 1, today.day);
    case '3m':
      return DateTime.utc(today.year, today.month - 3, today.day);
    case '6m':
      return DateTime.utc(today.year, today.month - 6, today.day);
    case 'ytd':
      return DateTime.utc(today.year, 1, 1);
    case '1y':
      return DateTime.utc(today.year - 1, today.month, today.day);
    default:
      return null;
  }
}

String dayString(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// The server's portfolio series, [{date, return_pct}], as chart points.
List<SeriesPoint> portfolioSeries(List<dynamic> points) => [
      for (final p in points)
        if (p['return_pct'] is num) SeriesPoint(parseDay(p['date'] as String), (p['return_pct'] as num).toDouble()),
    ];

/// An index's closes, [[date, close], ...] oldest first, as percent change since [from] (the close on that day, or the last close before it
/// when the market was shut, or the first close after it if the data begins later), up to [to] if given.
/// Empty if there is nothing to measure against.
List<SeriesPoint> rebaseIndex(List<dynamic> closes, DateTime from, {DateTime? to}) {
  double? base;
  DateTime? baseDate;
  for (final c in closes) {
    final d = parseDay(c[0] as String);
    if (!d.isAfter(from)) {
      base = (c[1] as num).toDouble();
      baseDate = d;
    } else {
      break;
    }
  }
  if (base == null) {
    // The data starts after `from`: measure from its first close, and the line simply starts later than the portfolio's.
    if (closes.isEmpty) return const [];
    base = (closes.first[1] as num).toDouble();
    baseDate = parseDay(closes.first[0] as String);
  }
  if (base <= 0) return const [];
  final out = <SeriesPoint>[SeriesPoint(from.isBefore(baseDate!) ? baseDate : from, 0.0)];
  for (final c in closes) {
    final d = parseDay(c[0] as String);
    if (!d.isAfter(out.first.date) || (to != null && d.isAfter(to))) continue;
    out.add(SeriesPoint(d, ((c[1] as num).toDouble() / base - 1.0) * 100.0));
  }
  return out;
}

/// The value of a series on [day]: its last point on or before that day, or null if it has not started yet.
double? valueOnOrBefore(List<SeriesPoint> series, DateTime day) {
  double? v;
  for (final p in series) {
    if (p.date.isAfter(day)) break;
    v = p.pct;
  }
  return v;
}

class Comparison {
  final String name;
  final double portfolioPct;
  final double indexPct;
  const Comparison(this.name, this.portfolioPct, this.indexPct);

  /// Percentage points ahead (+) or behind (-) the index.
  double get difference => portfolioPct - indexPct;
}

/// The portfolio against one index at the portfolio's last date. Null when either has no value there.
Comparison? compare(String name, List<SeriesPoint> portfolio, List<SeriesPoint> index) {
  if (portfolio.length < 2 || index.isEmpty) return null;
  final last = portfolio.last;
  final idx = valueOnOrBefore(index, last.date);
  if (idx == null) return null;
  return Comparison(name, last.pct, idx);
}

/// "+3.1%" / "-0.4%" / "0.0%", always with its sign so gains and losses read at a glance.
String signedPct(double v, {int digits = 1}) {
  final s = v.abs().toStringAsFixed(digits);
  if (double.parse(s) == 0) return '${0.0.toStringAsFixed(digits)}%';
  return '${v < 0 ? '-' : '+'}$s%';
}

/// "ahead by 3.1 points" / "behind by 0.4 points" / "level".
String differenceText(double diff) {
  final s = diff.abs().toStringAsFixed(1);
  if (double.parse(s) == 0) return 'level with it';
  return diff > 0 ? 'ahead by $s points' : 'behind by $s points';
}
