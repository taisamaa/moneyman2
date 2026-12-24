import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/widgets/goal/goal_history_chart.dart';

Future<void> _pump(WidgetTester tester, List<BalancePoint> pts, {DateTime? targetDate, DateTime? startedOn}) =>
    tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: GoalHistoryChart(points: pts, color: Colors.blue, target: 15000, targetDate: targetDate, startedOn: startedOn),
      ),
    ));

void main() {
  // Found on a phone: a goal a day old showed "Oct 2026" four times.
  testWidgets('a short range labels days, not four identical months', (tester) async {
    await _pump(tester, [BalancePoint(DateTime(2026, 10, 6), 300), BalancePoint(DateTime(2026, 10, 12), 865)]);
    expect(find.text('Oct 6'), findsOneWidget);
    expect(find.text('Oct 12'), findsOneWidget);
    expect(find.text('Oct 2026'), findsNothing);
  });

  testWidgets('a long range labels months and years', (tester) async {
    await _pump(tester, [BalancePoint(DateTime(2026, 1, 1), 0), BalancePoint(DateTime(2026, 10, 1), 5000)]);
    expect(find.text('Jan 2026'), findsOneWidget);
    expect(find.text('Oct 2026'), findsOneWidget);
  });
}
