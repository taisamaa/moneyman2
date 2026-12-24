import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/screens/dashboard_screen.dart';

void main() {
  group('filterNetWorthPoints', () {
    // A fixed "now" so range cutoffs are deterministic regardless of when
    // the test suite runs. Kept local (matching production's `DateTime.now()`
    // and `DateTime.tryParse` of a date-only string, which are both local),
    // and pinned to midnight so day-boundary edge cases below aren't
    // sensitive to the local UTC offset.
    final now = DateTime(2026, 8, 12);

    Map<String, dynamic> point(String date, double netWorth) =>
        {'date': date, 'net_worth': netWorth};

    final points = [
      point('2024-01-01', 1000), // ~586 days before now — outside every window but All
      point('2025-08-13', 1200), // ~364 days before now — inside 1Y, outside 6M
      point('2026-02-13', 1400), // ~180 days before now — right at the 6M edge
      point('2026-05-14', 1600), // ~90 days before now — right at the 3M edge
      point('2026-07-13', 1800), // ~30 days before now — right at the 1M edge
      point('2026-08-12', 2000), // today
    ];

    test('"All" (range mapped to null) returns every point unfiltered', () {
      final result = filterNetWorthPoints(points, 'All', now: now);
      expect(result, points);
    });

    test('an unrecognized range key also returns every point unfiltered', () {
      final result = filterNetWorthPoints(points, 'not-a-real-range', now: now);
      expect(result, points);
    });

    test('"1M" keeps only points within the last 30 days', () {
      final result = filterNetWorthPoints(points, '1M', now: now);
      expect(result.map((p) => p['date']), ['2026-07-13', '2026-08-12']);
    });

    test('"3M" keeps only points within the last 90 days', () {
      final result = filterNetWorthPoints(points, '3M', now: now);
      expect(result.map((p) => p['date']), ['2026-05-14', '2026-07-13', '2026-08-12']);
    });

    test('"6M" keeps only points within the last 180 days', () {
      final result = filterNetWorthPoints(points, '6M', now: now);
      expect(result.map((p) => p['date']),
          ['2026-02-13', '2026-05-14', '2026-07-13', '2026-08-12']);
    });

    test('"1Y" keeps only points within the last 365 days', () {
      final result = filterNetWorthPoints(points, '1Y', now: now);
      expect(result.map((p) => p['date']),
          ['2025-08-13', '2026-02-13', '2026-05-14', '2026-07-13', '2026-08-12']);
    });

    test('a point with a missing/unparseable date is dropped, not crashed on', () {
      final withBadDate = [
        point('2026-08-12', 2000),
        {'date': null, 'net_worth': 1500},
        {'date': 'not-a-date', 'net_worth': 1500},
        {'net_worth': 1500}, // no 'date' key at all
      ];
      final result = filterNetWorthPoints(withBadDate, '1M', now: now);
      expect(result, [point('2026-08-12', 2000)]);
    });

    test('empty input returns empty output for any range', () {
      expect(filterNetWorthPoints([], '1M', now: now), isEmpty);
      expect(filterNetWorthPoints([], 'All', now: now), isEmpty);
    });

    test('defaults "now" to DateTime.now() when not provided', () {
      // Not asserting exact cutoffs here (that would be racy) — just that a
      // point dated "today" survives every windowed range when no explicit
      // `now` override is supplied.
      final today = DateTime.now();
      final todayIso = '${today.year.toString().padLeft(4, '0')}-'
          '${today.month.toString().padLeft(2, '0')}-'
          '${today.day.toString().padLeft(2, '0')}';
      final result = filterNetWorthPoints([point(todayIso, 999)], '1M');
      expect(result, [point(todayIso, 999)]);
    });
  });
}
