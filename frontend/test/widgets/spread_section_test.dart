import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/expenses_screen.dart' show spreadBadge;
import 'package:frontend/widgets/spread_section.dart';

import '../helpers/fake_api.dart';
import '../helpers/fonts.dart';

Map<String, dynamic> _expense({Map<String, dynamic>? spread}) =>
    {'id': 7, 'kind': 'expense', 'amount': -139.0, 'description': 'Amazon Prime', 'date': '2026-10-14', 'spread': spread};

Map<String, dynamic> _credit() => {'id': 9, 'kind': 'credit', 'amount': 139.0, 'description': 'Amazon refund', 'date': '2026-12-02'};

Map<String, dynamic> _plan({String status = 'active'}) => {
      'transaction_id': 7, 'amount': 139.0, 'refunded': 0.0, 'net': 139.0, 'start_month': '2026-10', 'months': 12, 'monthly': 11.58, 'last_month': 11.62,
      'ends': '2027-09', 'month_number': 3, 'months_left': 9, 'counted_so_far': 34.74, 'still_to_come': 104.26, 'status': status,
      'schedule': [
        for (var i = 0; i < 12; i++) {'month': '${i < 3 ? 2026 : 2027}-${(((i + 9) % 12) + 1).toString().padLeft(2, '0')}', 'share': 11.58, 'state': i < 2 ? 'past' : (i == 2 ? 'current' : 'future')},
      ],
    };

Future<void> _open(WidgetTester tester, FakeApi api, Map<String, dynamic> txn, {VoidCallback? onChanged}) async {
  tester.view.physicalSize = const Size(390 * 3, 2400 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(const SizedBox());
  await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: Scaffold(body: SingleChildScrollView(child: SpreadSection(transaction: txn, api: api, onChanged: onChanged)))));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadAppFonts);

  test('splitShares adds up exactly and the last month takes the odd cents', () {
    final s = splitShares(139, 12);
    expect(s.first, 11.58);
    expect(s.last, 11.62);
    expect(double.parse(s.fold<double>(0, (a, b) => a + b).toStringAsFixed(2)), 139.0);
    expect(splitShares(1260, 6), everyElement(210.0));
  });

  test('monthLabel names the month', () => expect(monthLabel('2026-10'), 'Oct 2026'));

  group('an expense that is not spread', () {
    testWidgets('offers to spread it and nothing else', (tester) async {
      await _open(tester, FakeApi(), _expense());
      expect(find.byKey(const ValueKey('spread-open')), findsOneWidget);
      expect(find.byKey(const ValueKey('spread-chip')), findsNothing);
    });

    testWidgets('asks for the start month and length, previews the monthly share, and saves what was chosen', (tester) async {
      var changed = 0;
      final api = FakeApi()..responses['getSpread'] = _plan();
      await _open(tester, api, _expense(), onChanged: () => changed++);
      await tester.tap(find.byKey(const ValueKey('spread-open')));
      await tester.pumpAndSettle();
      // 12 months is the first guess, shown as $11.58 a month, never hidden: the member can see and change both
      expect(find.byKey(const ValueKey('spread-monthly')), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const ValueKey('spread-monthly'))).data, r'$11.58');
      await tester.tap(find.byKey(const ValueKey('spread-months-6')));
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(find.byKey(const ValueKey('spread-monthly'))).data, r'$23.17');
      await tester.tap(find.byKey(const ValueKey('spread-confirm')));
      await tester.pumpAndSettle();
      expect(api.spreadCalls.single, {'set': 7, 'start': '2026-10', 'months': 6});
      expect(changed, 1);
      expect(find.byKey(const ValueKey('spread-chip')), findsOneWidget); // now shows the plan
    });

    testWidgets('Other lets the member type a length, and refuses one outside 2 to 60', (tester) async {
      final api = FakeApi()..responses['getSpread'] = _plan();
      await _open(tester, api, _expense());
      await tester.tap(find.byKey(const ValueKey('spread-open')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('spread-months-other')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('spread-other-field')), '1');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('spread-invalid')), findsOneWidget);
      expect(tester.widget<FilledButton>(find.byKey(const ValueKey('spread-confirm'))).onPressed, isNull);
      await tester.enterText(find.byKey(const ValueKey('spread-other-field')), '18');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('spread-invalid')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('spread-confirm')));
      await tester.pumpAndSettle();
      expect(api.spreadCalls.single['months'], 18);
    });

    testWidgets('cancel saves nothing', (tester) async {
      final api = FakeApi();
      await _open(tester, api, _expense());
      await tester.tap(find.byKey(const ValueKey('spread-open')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(api.spreadCalls, isEmpty);
    });
  });

  group('an expense that is spread', () {
    testWidgets('shows month x of N, the monthly share and how much is counted', (tester) async {
      await _open(tester, FakeApi()..responses['getSpread'] = _plan(), _expense(spread: {'start_month': '2026-10', 'months': 12, 'monthly': 11.58}));
      expect(find.text('Month 3 of 12'), findsOneWidget);
      expect(find.byKey(const ValueKey('spread-plan-monthly')), findsOneWidget);
      expect(find.textContaining(r'$34.74 counted so far'), findsOneWidget);
      expect(find.textContaining(r'$104.26 still to come'), findsOneWidget);
    });

    testWidgets('Stop spreading asks first, then removes it', (tester) async {
      final api = FakeApi()..responses['getSpread'] = _plan();
      await _open(tester, api, _expense(spread: {'start_month': '2026-10', 'months': 12, 'monthly': 11.58}));
      await tester.tap(find.byKey(const ValueKey('spread-stop')));
      await tester.pumpAndSettle();
      expect(api.spreadCalls, isEmpty); // not yet
      await tester.tap(find.byKey(const ValueKey('spread-stop-confirm')));
      await tester.pumpAndSettle();
      expect(api.spreadCalls.single, {'remove': 7});
      expect(find.byKey(const ValueKey('spread-open')), findsOneWidget);
    });

    testWidgets('Change months opens the sheet with the current plan', (tester) async {
      final api = FakeApi()..responses['getSpread'] = _plan();
      await _open(tester, api, _expense(spread: {'start_month': '2026-10', 'months': 12, 'monthly': 11.58}));
      await tester.tap(find.byKey(const ValueKey('spread-change')));
      await tester.pumpAndSettle();
      expect(find.text('Change the spread'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('spread-months-24')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('spread-confirm')));
      await tester.pumpAndSettle();
      expect(api.spreadCalls.single, {'set': 7, 'start': '2026-10', 'months': 24});
    });

    testWidgets('a failed save says so and keeps the plan', (tester) async {
      final api = FakeApi()..responses['getSpread'] = _plan()..failing.add('removeSpread');
      await _open(tester, api, _expense(spread: {'start_month': '2026-10', 'months': 12, 'monthly': 11.58}));
      await tester.tap(find.byKey(const ValueKey('spread-stop')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('spread-stop-confirm')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('spread-error')), findsOneWidget);
      expect(find.byKey(const ValueKey('spread-chip')), findsOneWidget);
    });
  });

  group('a credit', () {
    testWidgets('shows nothing when it is not a refund of a spread charge', (tester) async {
      await _open(tester, FakeApi(), _credit());
      expect(find.byKey(const ValueKey('spread-section')), findsNothing);
    });

    testWidgets('offers to match a likely refund, and matching sends the credit id', (tester) async {
      var changed = 0;
      final api = FakeApi()
        ..responses['getRefundSuggestions'] = {
          'suggestions': [
            {'expense_id': 7, 'description': 'Amazon Prime', 'date': '2026-10-14', 'amount': 139.0, 'left': 139.0, 'months': 12, 'start_month': '2026-10', 'exact': true, 'same_merchant': true}
          ]
        };
      await _open(tester, api, _credit(), onChanged: () => changed++);
      expect(find.textContaining('This looks like a refund of Amazon Prime'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('match-refund-7')));
      await tester.pumpAndSettle();
      expect(api.spreadCalls.single, {'refund': 7, 'credit': 9, 'amount': null});
      expect(changed, 1);
      expect(find.byKey(const ValueKey('spread-notice')), findsOneWidget);
    });
  });

  group('the list badge', () {
    test('only a spread expense gets one', () {
      expect(spreadBadge({'id': 1, 'kind': 'expense', 'spread': null}), isNull);
      expect(spreadBadge({'id': 1, 'kind': 'credit', 'spread': {'monthly': 1.0, 'months': 2}}), isNull);
      expect(spreadBadge({'id': 1, 'kind': 'expense', 'spread': {'monthly': 11.58, 'months': 12}}), isNotNull);
    });
  });
}
