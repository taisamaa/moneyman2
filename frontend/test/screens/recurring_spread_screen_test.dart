import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/recurring_spread_screen.dart';

import '../helpers/fake_api.dart';
import '../helpers/fonts.dart';

Map<String, dynamic> _overview() => {
      'month': '2026-12', 'total': 363.06, 'yearly': 4356.72, 'recurring_total': 141.48, 'spread_total': 221.58,
      'recurring': [
        {'merchant': 'Netflix', 'merchant_normalized': 'netflix', 'frequency': 'monthly', 'monthly': 15.49, 'next_expected': '2026-12-21'},
      ],
      'spread': [
        {'transaction_id': 7, 'description': 'Auto insurance', 'amount': 1260.0, 'monthly': 210.0, 'months': 6, 'month_number': 2, 'months_left': 4, 'status': 'active', 'start_month': '2026-11', 'ends': '2027-04'},
      ],
      'finished': [
        {'transaction_id': 8, 'description': 'Renters insurance', 'amount': 480.0, 'start_month': '2026-06', 'ends': '2026-11'},
      ],
      'found': [
        {'merchant': 'Costco membership', 'merchant_normalized': 'costco', 'frequency': 'yearly', 'average_amount': 65.0, 'transaction_id': 11, 'suggested_months': 12, 'suggested_start_month': '2026-09'},
      ],
      'next_up': [
        {'description': 'Auto insurance', 'renews': '2027-05', 'months_away': 5, 'last_amount': 1260.0},
      ],
    };

Future<void> _open(WidgetTester tester, FakeApi api) async {
  tester.view.physicalSize = const Size(390 * 3, 2600 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: RecurringSpreadScreen(api: api)));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('adds recurring and spread into one monthly number, with the yearly equivalent', (tester) async {
    await _open(tester, FakeApi()..responses['getSpreadOverview'] = _overview());
    expect(tester.widget<Text>(find.byKey(const ValueKey('rs-total'))).data, r'$363.06');
    expect(find.textContaining('about \$4,356.72 a year'), findsOneWidget);
    expect(find.textContaining(r'Recurring $141.48'), findsOneWidget);
    expect(find.textContaining(r'Spread $221.58'), findsOneWidget);
  });

  testWidgets('All shows spread plans, the found charge and recurring; Spread adds finished and what is next', (tester) async {
    await _open(tester, FakeApi()..responses['getSpreadOverview'] = _overview());
    expect(find.byKey(const ValueKey('rs-spread-row-7')), findsOneWidget);
    expect(find.textContaining('4 months left'), findsOneWidget);
    expect(find.byKey(const ValueKey('rs-found-costco')), findsOneWidget);
    expect(find.byKey(const ValueKey('rs-recurring-netflix')), findsOneWidget);
    expect(find.byKey(const ValueKey('rs-finished-8')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('rs-tab-spread')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('rs-finished-8')), findsOneWidget);
    expect(find.textContaining('Auto insurance renews'), findsOneWidget);
    expect(find.byKey(const ValueKey('rs-recurring-netflix')), findsNothing);
  });

  testWidgets('the Recurring tab hides spread plans', (tester) async {
    await _open(tester, FakeApi()..responses['getSpreadOverview'] = _overview());
    await tester.tap(find.byKey(const ValueKey('rs-tab-recurring')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('rs-recurring-netflix')), findsOneWidget);
    expect(find.byKey(const ValueKey('rs-spread-row-7')), findsNothing);
    expect(find.byKey(const ValueKey('rs-found-costco')), findsNothing);
  });

  testWidgets('a found charge opens the sheet with the suggestion filled in and spreads only after the member confirms', (tester) async {
    final api = FakeApi()..responses['getSpreadOverview'] = _overview();
    await _open(tester, api);
    await tester.tap(find.byKey(const ValueKey('rs-spread-costco')));
    await tester.pumpAndSettle();
    expect(api.spreadCalls, isEmpty, reason: 'nothing is spread until the member confirms the start month and months');
    expect(find.byKey(const ValueKey('spread-confirm')), findsOneWidget);
    expect(find.text('Spread this charge'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('spread-confirm')));
    await tester.pumpAndSettle();
    expect(api.spreadCalls.single, {'set': 11, 'start': '2026-09', 'months': 12});
    expect(api.count('getSpreadOverview'), 2);
  });

  testWidgets('the member can change the months in that sheet before confirming', (tester) async {
    final api = FakeApi()..responses['getSpreadOverview'] = _overview();
    await _open(tester, api);
    await tester.tap(find.byKey(const ValueKey('rs-spread-costco')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('spread-months-6')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('spread-confirm')));
    await tester.pumpAndSettle();
    expect(api.spreadCalls.single, {'set': 11, 'start': '2026-09', 'months': 6});
  });

  testWidgets('closing the sheet without confirming spreads nothing', (tester) async {
    final api = FakeApi()..responses['getSpreadOverview'] = _overview();
    await _open(tester, api);
    await tester.tap(find.byKey(const ValueKey('rs-spread-costco')));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(10, 10)); // the scrim
    await tester.pumpAndSettle();
    expect(api.spreadCalls, isEmpty);
  });

  testWidgets('Not now hides the suggestion without saving anything', (tester) async {
    final api = FakeApi()..responses['getSpreadOverview'] = _overview();
    await _open(tester, api);
    await tester.tap(find.byKey(const ValueKey('rs-notnow-costco')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('rs-found-costco')), findsNothing);
    expect(api.spreadCalls, isEmpty);
  });

  testWidgets('says what to do when nothing is there yet', (tester) async {
    await _open(tester, FakeApi()..responses['getSpreadOverview'] = {'total': 0.0, 'yearly': 0.0, 'recurring_total': 0.0, 'spread_total': 0.0});
    expect(find.byKey(const ValueKey('rs-empty')), findsOneWidget);
  });

  testWidgets('a failed load shows a plain message', (tester) async {
    await _open(tester, FakeApi()..failing.add('getSpreadOverview'));
    expect(find.byKey(const ValueKey('rs-error')), findsOneWidget);
  });
}
