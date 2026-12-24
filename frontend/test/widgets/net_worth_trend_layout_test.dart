import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/net_worth_widgets.dart';

import '../helpers/fonts.dart';

void main() {
  setUpAll(loadAppFonts);

  // Found on a device: the title and six range chips shared one row and overflowed a phone-width card by 29 px.
  testWidgets('the trend card, title and six range chips, fits a 360 px phone with a real font', (tester) async {
    tester.view.physicalSize = const Size(360 * 3, 800 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final today = DateTime.now();
    final points = [
      for (var i = 0; i < 10; i++)
        {'date': today.subtract(Duration(days: 9 - i)).toIso8601String().substring(0, 10), 'net_worth': 1000.0 + i * 100}
    ];
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.darkTheme,
      home: Scaffold(
        body: SingleChildScrollView(
          child: NetWorthTrendSection(points: points, range: '3M', fmt: (v) => '\$${v.round()}', onRangeChanged: (_) {}),
        ),
      ),
    ));
    expect(tester.takeException(), isNull);
    expect(find.text('Net worth trend'), findsOneWidget);
    for (final r in ['1M', '3M', '6M', 'YTD', '1Y', 'All']) {
      expect(find.text(r), findsOneWidget);
    }
  });

  // Found in review: with the wider font a six-figure change was cut to "+$123,4…" and "Last 12 months" wrapped, so one tile grew taller.
  testWidgets('the three stat tiles keep a six-figure change whole and stay one height on a 360 px phone', (tester) async {
    tester.view.physicalSize = const Size(360 * 3, 800 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final now = DateTime(2026, 12, 23);
    final points = [
      {'date': '2026-11-01', 'net_worth': 100000.0},
      {'date': '2026-12-23', 'net_worth': 223456.0},
    ];
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.darkTheme,
      home: Scaffold(body: Padding(padding: const EdgeInsets.all(16), child: NetWorthStatsStrip(points: points, now: now))),
    ));
    expect(tester.takeException(), isNull);
    expect(find.text('Last 12 months'), findsOneWidget);
    final heights = {for (final l in ['Past month', 'Year to date', 'Last 12 months']) tester.getSize(find.ancestor(of: find.text(l), matching: find.byType(Container)).first).height};
    expect(heights.length, 1, reason: 'the tiles are different heights: $heights');
    for (final t in tester.widgetList<Text>(find.textContaining('+\$'))) {
      expect(t.overflow, isNot(TextOverflow.ellipsis));
    }
  });
}
