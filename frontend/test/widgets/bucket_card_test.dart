import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/money.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/donut_ring.dart';
import 'package:frontend/widgets/goal/bucket_card.dart';

import '../helpers/fonts.dart';

Widget _host(Map<String, dynamic> bucket, {VoidCallback? onTap, double width = 358}) => MaterialApp(
      theme: AppTheme.darkTheme,
      home: Scaffold(
        body: SingleChildScrollView(
          child: Center(
            child: SizedBox(width: width, child: BucketGoalCard(bucket: bucket, color: AppTheme.brand, fmt: usd2, onTap: onTap ?? () {})),
          ),
        ),
      ),
    );

Map<String, dynamic> _goal({String status = 'active', String pace = 'behind', double balance = 15000, List<dynamic>? allocations, double? maxLimit}) => {
      'name': 'House down payment',
      'balance': balance,
      'status': status,
      'is_split_routing': false,
      'max_limit': maxLimit,
      'target_amount': 60000.0,
      'target_date': '2029-01-01',
      'icon': 'home',
      'allocations': allocations ??
          [
            {'account_name': 'Checking', 'percentage': 15, 'income_source_name': 'Sam paycheck'},
            {'account_name': 'Checking', 'percentage': null, 'fixed_amount': 150.0},
          ],
      'pace': {'pace': pace, 'progress_pct': balance / 600, 'remaining': 60000 - balance, 'expected_amount': 20000.0},
    };

void main() {
  setUpAll(loadAppFonts);

  testWidgets('a plain bucket looks as before: balance, cap ring and allocation chips', (tester) async {
    await tester.pumpWidget(_host({
      'name': 'Vacation',
      'balance': 250.0,
      'max_limit': 1000.0,
      'allocations': [{'account_name': 'Checking', 'percentage': 20}],
      'pace': {'pace': 'no_target'},
    }));
    expect(find.text('Vacation'), findsOneWidget);
    expect(find.text('\$250.00'), findsOneWidget);
    expect(find.textContaining('cap'), findsOneWidget);
    expect(find.text('Checking  20%'), findsOneWidget);
    expect(find.byKey(const ValueKey('pace-marker')), findsNothing);
  });

  testWidgets('a goal shows its status, target, what is left and the pace marker', (tester) async {
    await tester.pumpWidget(_host(_goal()));
    expect(find.text('Behind'), findsOneWidget);
    expect(find.text('of \$60,000'), findsOneWidget);
    expect(find.text('\$45,000 to go · by Jan 2029'), findsOneWidget);
    expect(find.text('2 sources'), findsOneWidget);
    // v0.13.0: progress is a ring (MoneyMan's chart), with the share saved written in the middle (colour is never the only signal)
    expect(find.byKey(const ValueKey('goal-ring')), findsOneWidget);
    expect(find.text('25%'), findsOneWidget);
    final ring = tester.widget<DonutRing>(find.byKey(const ValueKey('goal-ring')));
    expect(ring.marker, closeTo(20000 / 60000, 1e-9));   // the tick where the goal should be today
  });

  testWidgets('allocation chips name the income source and show dollars for fixed rules', (tester) async {
    await tester.pumpWidget(_host(_goal()));
    expect(find.text('Sam paycheck  15%'), findsOneWidget);
    expect(find.text('Checking  \$150'), findsOneWidget);
  });

  testWidgets('one source is singular', (tester) async {
    await tester.pumpWidget(_host(_goal(allocations: [{'account_name': 'Checking', 'percentage': 5}])));
    expect(find.text('1 source'), findsOneWidget);
  });

  testWidgets('a completed goal says so and an archived one is badged and dimmed', (tester) async {
    await tester.pumpWidget(_host(_goal(status: 'completed', pace: 'complete', balance: 60000)));
    expect(find.text('Completed'), findsOneWidget);
    await tester.pumpWidget(_host(_goal(status: 'archived')));
    expect(find.text('Archived'), findsOneWidget);
    expect(tester.widget<Opacity>(find.byType(Opacity).first).opacity, lessThan(1));
  });

  testWidgets('a goal that reached its target without being marked says so', (tester) async {
    await tester.pumpWidget(_host(_goal(pace: 'complete', balance: 60000)));
    expect(find.text('Target reached'), findsOneWidget);
  });

  testWidgets('a goal whose routing paused at the target says so', (tester) async {
    await tester.pumpWidget(_host(_goal(pace: 'complete', balance: 60000, maxLimit: 60000)));
    expect(find.text('Contributions paused at target'), findsOneWidget);
  });

  testWidgets('tapping the card calls back', (tester) async {
    var taps = 0;
    await tester.pumpWidget(_host(_goal(), onTap: () => taps++));
    await tester.tap(find.text('House down payment'));
    expect(taps, 1);
  });

  testWidgets('a big balance and a long name fit a narrow card', (tester) async {
    await tester.pumpWidget(_host({..._goal(balance: 1234567.89), 'name': 'A very long goal name that keeps going and going'}, width: 300));
    expect(tester.takeException(), isNull);
  });
}
