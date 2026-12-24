import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/shared_expense_section.dart';

import '../helpers/fake_api.dart';
import '../helpers/fonts.dart';

Map<String, dynamic> _expense({bool shared = false, num? owes}) =>
    {'id': 7, 'kind': 'expense', 'amount': -90.0, 'description': 'Phone plan', 'date': '2026-03-05', 'is_shared': shared, 'others_share': owes};

Map<String, dynamic> _credit() => {'id': 9, 'kind': 'credit', 'amount': 135.0, 'description': 'Zelle from Sam', 'date': '2026-03-20'};

Map<String, dynamic> _expenseView({String status = 'open', double repaid = 0, List<Map<String, dynamic>> repayments = const [], num? others = 45}) => {
      'expense_id': 7, 'is_shared': true, 'others_share': others, 'share_written_off': status == 'written_off', 'amount': 90.0, 'repaid': repaid,
      'net_spend': 90 - repaid, 'outstanding': 0, 'status': status, 'repayments': repayments,
    };

Future<void> _open(WidgetTester tester, FakeApi api, Map<String, dynamic> txn, {VoidCallback? onChanged}) async {
  tester.view.physicalSize = const Size(390 * 3, 2400 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(const SizedBox()); // a fresh State each time, even when a test opens the section more than once
  await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: Scaffold(body: SingleChildScrollView(child: SharedExpenseSection(transaction: txn, api: api, onChanged: onChanged)))));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadAppFonts);

  group('on an expense', () {
    testWidgets('starts off, explains itself, and shows nothing else until it is turned on', (tester) async {
      await _open(tester, FakeApi(), _expense());
      expect(tester.widget<Switch>(find.byKey(const ValueKey('shared-switch'))).value, isFalse);
      expect(find.textContaining('Turn this on if friends or family'), findsOneWidget);
      expect(find.byKey(const ValueKey('owes-field')), findsNothing);
      expect(find.byKey(const ValueKey('match-payment')), findsNothing);
    });

    testWidgets('turning it on flags the expense shared and reveals the amount and matching controls', (tester) async {
      var changed = 0;
      final api = FakeApi()..responses['getExpenseRepayments'] = _expenseView(others: null);
      await _open(tester, api, _expense(), onChanged: () => changed++);
      await tester.tap(find.byKey(const ValueKey('shared-switch')));
      await tester.pumpAndSettle();
      expect(api.transactionUpdates.single['isShared'], isTrue);
      expect(changed, 1);
      expect(find.byKey(const ValueKey('owes-field')), findsOneWidget);
      expect(find.byKey(const ValueKey('match-payment')), findsOneWidget);
    });

    testWidgets('saves what others owe, and clears it when the field is emptied', (tester) async {
      final api = FakeApi()..responses['getExpenseRepayments'] = _expenseView();
      await _open(tester, api, _expense(shared: true, owes: 45));
      await tester.enterText(find.byKey(const ValueKey('owes-field')), '50');
      await tester.tap(find.byKey(const ValueKey('owes-save')));
      await tester.pumpAndSettle();
      expect(api.transactionUpdates.last['othersShare'], 50.0);
      expect(find.text(r'Saved. Others owe $50.00.'), findsOneWidget);   // the member sees that it saved
      await tester.enterText(find.byKey(const ValueKey('owes-field')), '');
      await tester.tap(find.byKey(const ValueKey('owes-save')));
      await tester.pumpAndSettle();
      expect(api.transactionUpdates.last['clearOthersShare'], isTrue);
      expect(find.text('Saved. No amount set.'), findsOneWidget);
    });

    testWidgets('shows the status in plain words for each stage', (tester) async {
      for (final (status, repaid, text) in [
        ('open', 0.0, 'Waiting · nothing matched yet'),
        ('partly', 20.0, r'Partly repaid · $20.00 back of $45.00'),
        ('settled', 45.0, r'Settled · $45.00 repaid'),
        ('written_off', 0.0, 'Written off · you are no longer expecting this back'),
      ]) {
        final api = FakeApi()..responses['getExpenseRepayments'] = _expenseView(status: status, repaid: repaid);
        await _open(tester, api, _expense(shared: true, owes: 45));
        expect(find.text(text), findsOneWidget, reason: status);
      }
    });

    testWidgets('lists what has been matched and unmatches one', (tester) async {
      final api = FakeApi()
        ..responses['getExpenseRepayments'] = _expenseView(status: 'partly', repaid: 45, repayments: [
          {'id': 3, 'credit_id': 9, 'amount': 45.0, 'credit_date': '2026-03-20', 'credit_description': 'Zelle from Sam', 'credit_amount': 135.0},
        ]);
      await _open(tester, api, _expense(shared: true, owes: 45));
      expect(find.text(r'$45.00 from Zelle from Sam'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('remove-3')));
      await tester.pumpAndSettle();
      expect(api.repaymentsDeleted, [3]);
      expect(find.text('Unmatched.'), findsOneWidget);
    });

    testWidgets('matching a payment lists only payments with money left, says how much, and lets the server decide the amount', (tester) async {
      final api = FakeApi()
        ..responses['getExpenseRepayments'] = _expenseView(status: 'partly', repaid: 70)
        ..responses['getOpenCredits'] = [
          {'id': 9, 'description': 'Zelle from Sam', 'date': '2026-03-20', 'amount': 135.0, 'unallocated': 45.0},
          {'id': 10, 'description': 'Venmo from Priya', 'date': '2026-03-22', 'amount': 30.0, 'unallocated': 30.0},
        ];
      await _open(tester, api, _expense(shared: true, owes: 45));
      await tester.tap(find.byKey(const ValueKey('match-payment')));
      await tester.pumpAndSettle();
      expect(find.text(r'$45.00 left'), findsOneWidget);
      expect(find.text(r'of $135.00'), findsOneWidget);   // a partly used payment says what it started as
      expect(find.text(r'$30.00 left'), findsOneWidget);
      expect(find.text(r'of $30.00'), findsNothing);       // an untouched one does not repeat itself
      await tester.tap(find.byKey(const ValueKey('credit-9')));
      await tester.pumpAndSettle();
      // no amount is sent: the server takes what fits, so the app can never propose more than the payment has left
      expect(api.repaymentsCreated.single, {'expenseId': 7, 'creditId': 9, 'amount': null});
    });

    testWidgets('with no payment left to match it says so', (tester) async {
      final api = FakeApi()
        ..responses['getExpenseRepayments'] = _expenseView()
        ..responses['getOpenCredits'] = <dynamic>[];
      await _open(tester, api, _expense(shared: true, owes: 45));
      await tester.tap(find.byKey(const ValueKey('match-payment')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('shared-error')), findsOneWidget);
      expect(find.textContaining('No payments with money left to match'), findsOneWidget);
    });

    testWidgets("the server's refusal is shown in its own words and nothing changes", (tester) async {
      final api = FakeApi()
        ..responses['getExpenseRepayments'] = _expenseView()
        ..responses['getOpenCredits'] = [{'id': 9, 'description': 'Zelle', 'date': '2026-03-20', 'amount': 10.0, 'unallocated': 10.0}]
        ..failing.add('createRepayment');
      await _open(tester, api, _expense(shared: true, owes: 45));
      await tester.tap(find.byKey(const ValueKey('match-payment')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('credit-9')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('shared-error')), findsOneWidget);
    });

    testWidgets('writing a share off, and expecting it again', (tester) async {
      final api = FakeApi()..responses['getExpenseRepayments'] = _expenseView();
      await _open(tester, api, _expense(shared: true, owes: 45));
      await tester.tap(find.byKey(const ValueKey('write-off')));
      await tester.pumpAndSettle();
      expect(api.transactionUpdates.last['shareWrittenOff'], isTrue);
    });

    testWidgets('a written-off share cannot be matched until it is expected again', (tester) async {
      final api = FakeApi()..responses['getExpenseRepayments'] = _expenseView(status: 'written_off');
      await _open(tester, api, _expense(shared: true, owes: 45));
      expect(tester.widget<OutlinedButton>(find.byKey(const ValueKey('match-payment'))).onPressed, isNull);
      expect(find.text('Expect it again'), findsOneWidget);
    });

    testWidgets('stopping sharing asks first when payments are matched, and does nothing if you keep sharing', (tester) async {
      final api = FakeApi()..responses['getExpenseRepayments'] = _expenseView(status: 'partly', repaid: 20);
      await _open(tester, api, _expense(shared: true, owes: 45));
      await tester.tap(find.byKey(const ValueKey('shared-switch')));
      await tester.pumpAndSettle();
      expect(find.text('Stop sharing this?'), findsOneWidget);
      await tester.tap(find.text('Keep sharing'));
      await tester.pumpAndSettle();
      expect(api.transactionUpdates, isEmpty);
      await tester.tap(find.byKey(const ValueKey('shared-switch')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Stop sharing'));
      await tester.pumpAndSettle();
      expect(api.transactionUpdates.single['isShared'], isFalse);
    });

    testWidgets('stopping sharing with nothing matched needs no confirmation', (tester) async {
      final api = FakeApi()..responses['getExpenseRepayments'] = _expenseView();
      await _open(tester, api, _expense(shared: true, owes: 45));
      await tester.tap(find.byKey(const ValueKey('shared-switch')));
      await tester.pumpAndSettle();
      expect(find.text('Stop sharing this?'), findsNothing);
      expect(api.transactionUpdates.single['isShared'], isFalse);
      expect(find.byKey(const ValueKey('owes-field')), findsNothing);
    });
  });

  group('on a credit', () {
    Map<String, dynamic> suggestions({List<int> exact = const [], List<List<int>> combos = const []}) => {
          'credit_id': 9, 'unallocated': 135.0, 'exact': exact, 'combos': combos,
          'open_expenses': [
            for (final (i, d) in [(1, '2026-01-05'), (2, '2026-02-05'), (3, '2026-03-05')]) {'expense_id': i, 'date': d, 'description': 'Phone $d', 'amount': 130.0, 'remaining': 45.0},
          ],
        };

    FakeApi creditApi({Map<String, dynamic>? sug, double allocated = 0}) => FakeApi()
      ..responses['getCreditRepayments'] = {'credit_id': 9, 'amount': 135.0, 'allocated': allocated, 'unallocated': 135.0 - allocated, 'repayments': []}
      ..responses['getRepaymentSuggestions'] = sug ?? suggestions();

    testWidgets('shows how much is matched and lists the open shared expenses', (tester) async {
      await _open(tester, creditApi(), _credit());
      expect(find.text(r'$0.00 matched · $135.00 not matched yet'), findsOneWidget);
      expect(find.byKey(const ValueKey('open-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('open-3')), findsOneWidget);
    });

    testWidgets('matching one open expense gives it no more than it is still owed', (tester) async {
      final api = creditApi();
      await _open(tester, api, _credit());
      await tester.tap(find.byKey(const ValueKey('match-2')));
      await tester.pumpAndSettle();
      expect(api.repaymentsCreated.single, {'expenseId': 2, 'creditId': 9, 'amount': 45.0});
    });

    testWidgets('a suggested combination (three months at once) is only matched when tapped, and matches each expense what it is owed', (tester) async {
      final api = creditApi(sug: suggestions(combos: [[1, 2, 3]]));
      await _open(tester, api, _credit());
      expect(api.repaymentsCreated, isEmpty); // proposing never matches
      expect(find.textContaining('Looks like 3 expenses'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('combo-0')));
      await tester.pumpAndSettle();
      expect(api.repaymentsCreated.map((r) => (r['expenseId'], r['amount'])), [(1, 45.0), (2, 45.0), (3, 45.0)]);
    });

    testWidgets('an exact single match is labelled', (tester) async {
      await _open(tester, creditApi(sug: suggestions(exact: [2])), _credit());
      expect(find.textContaining('exact match'), findsOneWidget);
    });

    testWidgets('with no shared expenses waiting it says to share one first', (tester) async {
      final api = creditApi(sug: {'credit_id': 9, 'unallocated': 135.0, 'exact': [], 'combos': [], 'open_expenses': []});
      await _open(tester, api, _credit());
      expect(find.textContaining('No shared expenses are waiting'), findsOneWidget);
    });

    testWidgets('a fully matched credit offers nothing more to match', (tester) async {
      final api = creditApi(allocated: 135);
      await _open(tester, api, _credit());
      expect(find.byKey(const ValueKey('open-1')), findsNothing);
    });
  });

  testWidgets('other kinds of line show nothing at all', (tester) async {
    await _open(tester, FakeApi(), {'id': 1, 'kind': 'income', 'amount': 10.0});
    expect(find.byKey(const ValueKey('shared-section')), findsNothing);
  });

  testWidgets('fits a 360 px phone', (tester) async {
    tester.view.physicalSize = const Size(360 * 3, 2400 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final api = FakeApi()..responses['getExpenseRepayments'] = _expenseView(status: 'partly', repaid: 20, repayments: [
      {'id': 3, 'credit_id': 9, 'amount': 20.0, 'credit_date': '2026-03-20', 'credit_description': 'Zelle from a friend with a long name', 'credit_amount': 135.0},
    ]);
    await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: Scaffold(body: SingleChildScrollView(child: SharedExpenseSection(transaction: _expense(shared: true, owes: 45), api: api)))));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
