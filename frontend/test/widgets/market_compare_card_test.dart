import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/investments/market_compare_card.dart';

import '../helpers/fake_api.dart';
import '../helpers/fonts.dart';

DateTime _clock() => DateTime.utc(2026, 10, 6, 15);

Map<String, dynamic> _perf({bool adjusted = true, List<String> excluded = const [], List<Map<String, dynamic>>? points}) => {
      'adjusted': adjusted,
      'included': ['Brokerage'],
      'excluded': excluded,
      'flows': 2,
      'points': points ??
          [
            {'date': '2026-01-02', 'value': 1000.0, 'return_pct': 0.0},
            {'date': '2026-01-05', 'value': 1050.0, 'return_pct': 5.0},
            {'date': '2026-01-07', 'value': 1082.0, 'return_pct': 8.2},
          ],
    };

Map<String, dynamic> _market({bool stale = false, bool truncated = false}) => {
      'source': 'FRED',
      'notes': <String>[],
      'as_of': '2026-10-05',
      'stale': stale,
      'truncated': truncated,
      'series': [
        {'key': 'sp500', 'name': 'S&P 500', 'points': [['2026-01-02', 5000.0], ['2026-01-05', 5100.0], ['2026-01-06', 5200.0], ['2026-01-07', 5305.0]]},
        {'key': 'dow', 'name': 'Dow', 'points': [['2026-01-02', 40000.0], ['2026-01-05', 40400.0], ['2026-01-07', 41600.0]]},
        {'key': 'nasdaq', 'name': 'Nasdaq', 'points': [['2026-01-02', 16000.0], ['2026-01-07', 16160.0]]},
      ],
    };

FakeApi _api({Map<String, dynamic>? perf, Map<String, dynamic>? market}) => FakeApi()
  ..responses['getPortfolioPerformance'] = perf ?? _perf()
  ..responses['getMarketIndices'] = market ?? _market();

Future<void> _open(WidgetTester tester, FakeApi api, {double width = 390}) async {
  tester.view.physicalSize = Size(width * 3, 1500 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(const SizedBox());
  await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: Scaffold(body: SingleChildScrollView(child: MarketCompareCard(api: api, clock: _clock)))));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('shows the portfolio against the S&P 500 by default, with the gap in plain words', (tester) async {
    await _open(tester, _api());
    expect(find.text('Compare with the market'), findsOneWidget);
    expect(find.byKey(const ValueKey('cmp-chart')), findsOneWidget);
    expect(find.text('+8.2%'), findsOneWidget);                                   // your portfolio
    // S&P: 5000 -> 5305 by the portfolio's last date (Jan 7) = +6.1%; the portfolio is 2.1 points ahead.
    expect(find.textContaining('+6.1%'), findsOneWidget);
    expect(find.textContaining('ahead by 2.1 points'), findsOneWidget);
    expect(find.byKey(const ValueKey('cmp-dow')), findsNothing);                  // not chosen yet
  });

  testWidgets('turning on the Dow and Nasdaq adds their lines and summaries; behind is said as behind', (tester) async {
    await _open(tester, _api());
    await tester.tap(find.byKey(const ValueKey('cmp-line-dow')));
    await tester.tap(find.byKey(const ValueKey('cmp-line-nasdaq')));
    await tester.pumpAndSettle();
    // Dow 40000 -> 41600 = +4.0% (2.2 points ahead); Nasdaq 16000 -> 16160 = +1.0% (7.2 points ahead)
    expect(find.textContaining('+4.0%'), findsOneWidget);
    expect(find.textContaining('+1.0%'), findsOneWidget);
    final chart = tester.widget<LineChart>(find.byType(LineChart));
    expect(chart.data.lineBarsData.length, 4);
  });

  testWidgets('an index the portfolio is behind says behind', (tester) async {
    final market = _market();
    ((market['series'] as List).first as Map<String, dynamic>)['points'] = [['2026-01-02', 5000.0], ['2026-01-07', 5500.0]]; // +10% vs your 8.2%
    await _open(tester, _api(market: market));
    expect(find.textContaining('behind by 1.8 points'), findsOneWidget);
  });

  testWidgets('every line starts at 0% on the same day, and the chart has the portfolio plus the chosen indexes', (tester) async {
    await _open(tester, _api());
    final chart = tester.widget<LineChart>(find.byType(LineChart));
    expect(chart.data.lineBarsData.length, 2);
    for (final bar in chart.data.lineBarsData) {
      expect(bar.spots.first.x, 0.0);
      expect(bar.spots.first.y, 0.0);
    }
  });

  testWidgets('changing the range asks the server again with that range\'s start date', (tester) async {
    final api = _api();
    await _open(tester, api);
    expect(api.count('getPortfolioPerformance'), 1);
    await tester.tap(find.byKey(const ValueKey('cmp-range-1y')));
    await tester.pumpAndSettle();
    expect(api.count('getPortfolioPerformance'), 2);
    expect(api.count('getMarketIndices'), 2);
    await tester.tap(find.byKey(const ValueKey('cmp-range-1y')));        // the same range again does not refetch
    await tester.pumpAndSettle();
    expect(api.count('getPortfolioPerformance'), 2);
  });

  testWidgets('says when the line includes deposits, and which accounts were left out', (tester) async {
    await _open(tester, _api(perf: _perf(adjusted: false, excluded: ['401k total'])));
    expect(find.textContaining('includes money you added'), findsOneWidget);
    expect(find.text('Left out because their deposits are not known: 401k total.'), findsOneWidget);
  });

  testWidgets('says it removes deposits when it does', (tester) async {
    await _open(tester, _api());
    expect(find.textContaining('with the money you added taken out'), findsOneWidget);
    expect(find.byKey(const ValueKey('cmp-excluded')), findsNothing);
  });

  testWidgets('states what the indexes are and where the numbers come from, and flags stale data', (tester) async {
    await _open(tester, _api());
    expect(find.textContaining('price only'), findsOneWidget);
    expect(find.textContaining('Nasdaq Composite'), findsOneWidget);
    expect(find.textContaining('FRED, as of 2026-10-05'), findsOneWidget);
    expect(find.textContaining('out of date'), findsNothing);
    await _open(tester, _api(market: _market(stale: true, truncated: true)));
    expect(find.textContaining('out of date'), findsOneWidget);
    expect(find.textContaining('last five years'), findsOneWidget);
  });

  testWidgets('with no market data it still shows the portfolio and says there is nothing to compare with, never an invented line', (tester) async {
    await _open(tester, _api(market: {'source': 'FRED', 'notes': [], 'series': null, 'as_of': null, 'stale': true}));
    expect(find.textContaining('Market data is not available right now'), findsOneWidget);
    expect(find.byKey(const ValueKey('cmp-chart')), findsOneWidget);
    expect(find.byKey(const ValueKey('cmp-sp500')), findsNothing);
  });

  testWidgets('not enough portfolio history says so plainly', (tester) async {
    await _open(tester, _api(perf: _perf(points: [{'date': '2026-01-02', 'value': 1.0, 'return_pct': 0.0}])));
    expect(find.textContaining('Not enough history yet'), findsOneWidget);
    expect(find.byKey(const ValueKey('cmp-chart')), findsNothing);
  });

  testWidgets('a failure shows a retry that works', (tester) async {
    final api = _api()..failing.add('getMarketIndices');
    await _open(tester, api);
    expect(find.textContaining('Could not load the comparison'), findsOneWidget);
    api.failing.clear();
    await tester.tap(find.byKey(const ValueKey('cmp-retry')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cmp-chart')), findsOneWidget);
  });

  testWidgets('an index with no data for these dates says so instead of vanishing', (tester) async {
    final market = _market();
    ((market['series'] as List).first as Map<String, dynamic>)['points'] = [['2026-03-01', 5000.0], ['2026-03-02', 5001.0]]; // starts after the portfolio ends
    await _open(tester, _api(market: market));
    expect(find.textContaining('no data for these dates'), findsOneWidget);
  });

  testWidgets('the range chips and the line chips each fit on one row at a phone width (they wrapped onto extra rows on a device)', (tester) async {
    await _open(tester, _api());
    double top(String key) => tester.getTopLeft(find.byKey(ValueKey(key))).dy;
    final ranges = ['1m', '3m', '6m', 'ytd', '1y', 'all'].map((k) => top('cmp-range-$k')).toSet();
    expect(ranges.length, 1, reason: 'range chips wrapped onto more than one row: $ranges');
    final lines = ['sp500', 'dow', 'nasdaq'].map((k) => top('cmp-line-$k')).toSet();
    expect(lines.length, 1, reason: 'index chips wrapped onto more than one row: $lines');
  });

  testWidgets('fits a 360 px phone', (tester) async {
    await _open(tester, _api(), width: 360);
    await tester.tap(find.byKey(const ValueKey('cmp-line-dow')));
    await tester.tap(find.byKey(const ValueKey('cmp-line-nasdaq')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
