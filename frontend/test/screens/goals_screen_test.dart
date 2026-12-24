import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/goals_screen.dart';
import 'package:frontend/widgets/donut_ring.dart';

import '../helpers/fake_api.dart';
import '../helpers/fonts.dart';

Map<String, dynamic> _goal(int id, String name, {double balance = 1000, double? target, String? date, String? pace, String status = 'active'}) => {
      'id': id,
      'name': name,
      'status': status,
      'balance': balance,
      'is_split_routing': false,
      'icon': 'shield',
      'allocations': [
        {'account_name': 'Checking', 'percentage': 10, 'income_source_name': 'Sam paycheck'},
      ],
      if (target != null) 'target_amount': target,
      if (date != null) 'target_date': date,
      'pace': {if (pace != null) 'pace': pace, if (target != null) 'progress_pct': balance / target * 100, 'remaining': target == null ? null : target - balance, 'expected_amount': target == null ? null : target / 2},
    };

FakeApi _api(List<Map<String, dynamic>> buckets) {
  final api = FakeApi();
  api.responses['getBuckets'] = buckets;
  api.responses['getRouting'] = {
    'streams': [],
    'issues': [],
    'summary': {'base_monthly': 0.0, 'routed_monthly': 0.0, 'routed_pct': null},
  };
  api.responses['getAccounts'] = [
    {'id': 1, 'name': 'Checking', 'balance': 5000.0, 'is_liability': false}
  ];
  api.responses['getCategories:income'] = [
    {'id': 10, 'name': 'Paycheck'}
  ];
  return api;
}

Future<void> _open(WidgetTester tester, FakeApi api) async {
  tester.view.physicalSize = const Size(390 * 3, 3000 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(const SizedBox());
  await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: GoalsScreen(api: api)));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('one tab, two views of the same goals: the list with a ring for each goal, and the income flow behind a switch', (tester) async {
    final api = _api([
      _goal(1, 'House', balance: 15000, target: 60000, date: '2029-01-01', pace: 'on_track'),
      _goal(2, 'Vacation', balance: 900, target: 3000, date: '2027-03-01', pace: 'on_track'),
    ]);
    await _open(tester, api);
    expect(find.text('Goals'), findsWidgets);
    expect(find.text('Goals  2'), findsOneWidget);
    expect(find.text('Income flow'), findsOneWidget);
    expect(find.text('House'), findsOneWidget);
    expect(find.text('Vacation'), findsOneWidget);
    expect(find.byKey(const ValueKey('goal-ring')), findsNWidgets(2));
    expect(find.text('25%'), findsOneWidget);         // House: 15,000 of 60,000
    expect(find.text('30%'), findsOneWidget);         // Vacation: 900 of 3,000
  });

  testWidgets('says all goals are on pace when none is behind, and nothing when no goal has a date', (tester) async {
    await _open(tester, _api([_goal(1, 'House', target: 60000, date: '2029-01-01', pace: 'on_track')]));
    expect(find.byKey(const ValueKey('on-pace-banner')), findsOneWidget);
    expect(find.text('All goals are on pace'), findsOneWidget);
    await _open(tester, _api([_goal(1, 'Laptop')]));
    expect(find.byKey(const ValueKey('on-pace-banner')), findsNothing);
    expect(find.byKey(const ValueKey('behind-banner')), findsNothing);
  });

  testWidgets('counts goals that are behind pace or past due, and Review opens the income flow where they are fixed', (tester) async {
    final api = _api([
      _goal(1, 'House', target: 60000, date: '2029-01-01', pace: 'behind'),
      _goal(2, 'Car', target: 8000, date: '2027-11-01', pace: 'past_due'),
      _goal(3, 'Vacation', target: 3000, date: '2027-03-01', pace: 'on_track'),
      _goal(4, 'Old', target: 100, date: '2020-01-01', pace: 'behind', status: 'archived'),    // not counted
    ]);
    await _open(tester, api);
    expect(find.text('2 goals are behind pace'), findsOneWidget);
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    expect(find.text('Income reaching your goals'), findsNothing, reason: 'no routing data to show, but the flow view is the one on screen');
    expect(find.text('Nothing to route yet'), findsOneWidget);
  });

  testWidgets('one goal behind reads in the singular', (tester) async {
    await _open(tester, _api([_goal(1, 'House', target: 60000, date: '2029-01-01', pace: 'behind')]));
    expect(find.text('1 goal is behind pace'), findsOneWidget);
  });

  testWidgets('switching to Income flow loads the routing and switching back keeps the goals', (tester) async {
    final api = _api([_goal(1, 'House', target: 60000, date: '2029-01-01', pace: 'on_track')]);
    await _open(tester, api);
    expect(api.count('getRouting'), 0, reason: 'the flow is only loaded when it is looked at');
    await tester.tap(find.text('Income flow'));
    await tester.pumpAndSettle();
    expect(api.count('getRouting'), 1);
    expect(find.text('Nothing to route yet'), findsOneWidget);
    await tester.tap(find.text('Goals  1'));
    await tester.pumpAndSettle();
    expect(find.text('House'), findsOneWidget);
  });

  testWidgets('no goals yet shows an invitation instead of an empty list', (tester) async {
    await _open(tester, _api([]));
    expect(find.text('No goals yet'), findsOneWidget);
    expect(find.text('Add a goal'), findsWidgets);
  });

  testWidgets('a failed load says so and Try again recovers', (tester) async {
    final api = _api([_goal(1, 'House')])..failing.add('getBuckets');
    await _open(tester, api);
    expect(find.text('Could not load your goals.'), findsOneWidget);
    api.failing.clear();
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.text('House'), findsOneWidget);
  });

  testWidgets('the ring of a goal is MoneyMan\'s donut, not a bar', (tester) async {
    await _open(tester, _api([_goal(1, 'House', balance: 15000, target: 60000, date: '2029-01-01', pace: 'on_track')]));
    expect(find.byType(DonutRing), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });
}
