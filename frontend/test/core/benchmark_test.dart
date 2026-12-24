import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/benchmark.dart';

DateTime d(int y, int m, int day) => DateTime.utc(y, m, day);

/// Percent values rounded to 6 places, so the checks are about the arithmetic and not about floating-point noise.
List<double> pcts(List<SeriesPoint> s) => [for (final p in s) double.parse(p.pct.toStringAsFixed(6))];

void main() {
  group('range start', () {
    final now = DateTime.utc(2026, 10, 6, 15, 30);
    test('months count back from today and YTD starts on January 1', () {
      expect(benchmarkRangeStart('1m', now), d(2026, 9, 6));
      expect(benchmarkRangeStart('3m', now), d(2026, 7, 6));
      expect(benchmarkRangeStart('6m', now), d(2026, 4, 6));
      expect(benchmarkRangeStart('ytd', now), d(2026, 1, 1));
      expect(benchmarkRangeStart('1y', now), d(2025, 10, 6));
    });
    test('"all" has no start', () => expect(benchmarkRangeStart('all', now), isNull));
    test('counting months back across a year boundary', () {
      expect(benchmarkRangeStart('3m', DateTime.utc(2026, 2, 10)), d(2025, 11, 10));
    });
    test('dayString zero-pads', () => expect(dayString(d(2026, 3, 4)), '2026-03-04'));
  });

  group('rebasing an index', () {
    final closes = [
      ['2026-01-02', 100.0],
      ['2026-01-05', 110.0],
      ['2026-01-06', 99.0],
      ['2026-01-07', 121.0],
    ];

    test('starts at 0% on the chosen day and is the percent change from that close', () {
      final s = rebaseIndex(closes, d(2026, 1, 2));
      expect(pcts(s), [0.0, 10.0, -1.0, 21.0]);
      expect(s.first.date, d(2026, 1, 2));
    });

    test('a start day with no close (weekend) uses the last close before it', () {
      final s = rebaseIndex(closes, d(2026, 1, 4)); // Sunday: base is Friday Jan 2 = 100
      expect(s.first.date, d(2026, 1, 4));
      expect(pcts(s), [0.0, 10.0, -1.0, 21.0]);
    });

    test('a start after some closes drops the earlier ones and rebases to the one before', () {
      final s = rebaseIndex(closes, d(2026, 1, 5)); // base 110
      expect([for (final p in s) p.pct.toStringAsFixed(2)], ['0.00', '-10.00', '10.00']);
    });

    test('if the data starts after the requested start, the line begins at its first close', () {
      final s = rebaseIndex(closes, d(2025, 12, 1));
      expect(s.first.date, d(2026, 1, 2));
      expect(s.first.pct, 0.0);
    });

    test('an end day trims the tail', () {
      final s = rebaseIndex(closes, d(2026, 1, 2), to: d(2026, 1, 5));
      expect(pcts(s), [0.0, 10.0]);
    });

    test('no closes or a zero base is an empty line, not a crash', () {
      expect(rebaseIndex(const [], d(2026, 1, 1)), isEmpty);
      expect(rebaseIndex([['2026-01-02', 0.0]], d(2026, 1, 2)), isEmpty);
    });
  });

  group('reading values', () {
    final s = [SeriesPoint(d(2026, 1, 2), 0), SeriesPoint(d(2026, 1, 5), 10), SeriesPoint(d(2026, 1, 7), 20)];
    test('the last point on or before a day', () {
      expect(valueOnOrBefore(s, d(2026, 1, 5)), 10);
      expect(valueOnOrBefore(s, d(2026, 1, 6)), 10);
      expect(valueOnOrBefore(s, d(2026, 2, 1)), 20);
    });
    test('before the series starts there is no value', () => expect(valueOnOrBefore(s, d(2025, 12, 31)), isNull));
  });

  group('comparison', () {
    final portfolio = [SeriesPoint(d(2026, 1, 2), 0), SeriesPoint(d(2026, 1, 7), 8.2)];
    test('the difference is in percentage points at the portfolio\'s last date', () {
      final c = compare('S&P 500', portfolio, [SeriesPoint(d(2026, 1, 2), 0), SeriesPoint(d(2026, 1, 8), 9.9), SeriesPoint(d(2026, 1, 6), 6.1)]
        ..sort((a, b) => a.date.compareTo(b.date)));
      expect(c!.portfolioPct, 8.2);
      expect(c.indexPct, 6.1);                          // the Jan 8 close is after the portfolio's last date, so it does not count
      expect(c.difference, closeTo(2.1, 1e-9));
    });
    test('nothing to compare when the portfolio has under two points or the index is empty', () {
      expect(compare('x', [SeriesPoint(d(2026, 1, 2), 0)], [SeriesPoint(d(2026, 1, 2), 0)]), isNull);
      expect(compare('x', portfolio, const []), isNull);
    });
    test('an index that starts after the portfolio\'s last date has no value to compare', () {
      expect(compare('x', portfolio, [SeriesPoint(d(2026, 2, 1), 0)]), isNull);
    });
  });

  group('wording', () {
    test('signedPct always shows a sign and never a negative zero', () {
      expect(signedPct(3.14), '+3.1%');
      expect(signedPct(-0.44), '-0.4%');
      expect(signedPct(-0.04), '0.0%');
      expect(signedPct(0), '0.0%');
      expect(signedPct(12.345, digits: 2), '+12.35%');
    });
    test('differenceText', () {
      expect(differenceText(2.14), 'ahead by 2.1 points');
      expect(differenceText(-0.44), 'behind by 0.4 points');
      expect(differenceText(0.01), 'level with it');
    });
  });

  test('the server portfolio series becomes chart points and skips rows without a return', () {
    final s = portfolioSeries([
      {'date': '2026-01-02', 'value': 100.0, 'return_pct': 0.0},
      {'date': '2026-01-05', 'value': 110.0, 'return_pct': 10.0},
      {'date': '2026-01-06', 'value': 1.0},
    ]);
    expect(s.map((p) => p.pct), [0.0, 10.0]);
    expect(s.last.date, d(2026, 1, 5));
  });
}
