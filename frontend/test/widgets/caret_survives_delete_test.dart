import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/goal_editor_screen.dart';
import 'package:frontend/screens/home_planner_screen.dart';
import 'package:frontend/screens/update_balances_screen.dart';
import 'package:frontend/widgets/goal/income_source_sheet.dart';
import 'package:frontend/widgets/record_debit_dialog.dart';

import '../helpers/caret.dart';
import '../helpers/fake_api.dart';
import '../helpers/fonts.dart';

// "Every time I delete a number the cursor goes away": the person has to tap the field again after each deletion. These tests type
// into every text field of the screens that can be built without a server and delete the text one character at a time.

final _accounts = [
  {'id': 1, 'name': 'Checking', 'type': 'Checking', 'balance': 5000.0, 'is_liability': false, 'plaid_account_id': null},
  {'id': 2, 'name': 'Savings', 'type': 'Savings', 'balance': 20000.0, 'is_liability': false, 'plaid_account_id': null},
];
final _sources = [
  {'id': 7, 'name': 'Sam paycheck', 'account_id': 1, 'account_name': 'Checking', 'monthly_amount': 4000.0},
  {'id': 8, 'name': 'Priya paycheck', 'account_id': 1, 'account_name': 'Checking', 'monthly_amount': 3000.0},
];

void _tall(WidgetTester tester, {double height = 5000}) {
  tester.view.physicalSize = Size(390 * 3, height * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
}

FakeApi _api() {
  final api = FakeApi();
  api.responses['getAccounts'] = _accounts;
  api.responses['getBuckets'] = [
    {'id': 1, 'name': 'Emergency fund', 'balance': 9400.0, 'allocations': [], 'pace': {'sources_monthly': 897.0}},
  ];
  api.responses['getIncomeSources'] = _sources;
  api.responses['getCategories:income'] = [
    {'id': 10, 'name': 'Paycheck'}
  ];
  return api;
}

void main() {
  setUpAll(loadAppFonts);

  group('goal editor', () {
    testWidgets('a new goal: name, target, rule value and starting balance', (tester) async {
      _tall(tester);
      await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: GoalEditorScreen(api: _api())));
      await tester.pumpAndSettle();
      expect(await expectEveryFieldKeepsItsCaret(tester), greaterThanOrEqualTo(3));
    });

    testWidgets('the percentage of a rule, which is what the bug report was about', (tester) async {
      _tall(tester);
      await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: GoalEditorScreen(api: _api())));
      await tester.pumpAndSettle();
      await expectCaretSurvivesDeleting(tester, find.byKey(const ValueKey('rule-value-0')), label: 'rule percentage');
    });

    testWidgets('a rule in dollars, and rules tied to an income', (tester) async {
      _tall(tester);
      await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: GoalEditorScreen(api: _api())));
      await tester.pumpAndSettle();
      await tester.tap(find.text(r'$'));
      await tester.pumpAndSettle();
      await expectCaretSurvivesDeleting(tester, find.byKey(const ValueKey('rule-value-0')), label: 'rule dollars');
    });

    testWidgets('editing an existing goal with a target and two rules', (tester) async {
      _tall(tester);
      final bucket = {
        'id': 3,
        'name': 'House',
        'balance': 1200.0,
        'target_amount': 40000.0,
        'target_date': '2027-08-01',
        'status': 'active',
        'allocations': [
          {'account_name': 'Checking', 'percentage': 20, 'income_source_id': 7},
          {'account_name': 'Checking', 'percentage': 30, 'income_source_id': 8},
        ],
        'seeds': [],
      };
      await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: GoalEditorScreen(api: _api(), bucket: bucket)));
      await tester.pumpAndSettle();
      expect(await expectEveryFieldKeepsItsCaret(tester), greaterThanOrEqualTo(5));
    });
  });

  testWidgets('home planner: every field, including the taxes and fees', (tester) async {
    _tall(tester, height: 7000);
    await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: HomePlannerScreen(api: _api(), now: DateTime(2026, 10, 5))));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('advanced-toggle')));
    await tester.tap(find.byKey(const ValueKey('advanced-toggle')));
    await tester.pumpAndSettle();
    expect(await expectEveryFieldKeepsItsCaret(tester), greaterThanOrEqualTo(6));
  });

  testWidgets('update balances: the new total of each account', (tester) async {
    _tall(tester, height: 1600);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.darkTheme,
      home: UpdateBalancesScreen(accounts: List.of(_accounts), buckets: const [], incomeSources: List.of(_sources), api: _api()),
    ));
    await tester.pumpAndSettle();
    expect(await expectEveryFieldKeepsItsCaret(tester), 2);
  });

  testWidgets('new income source sheet: name and typical amount', (tester) async {
    _tall(tester, height: 1800);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.darkTheme,
      home: Scaffold(
        body: Builder(
          builder: (ctx) => TextButton(
            onPressed: () => showIncomeSourceSheet(ctx, accounts: _accounts, incomeCategories: const [], api: _api()),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(await expectEveryFieldKeepsItsCaret(tester), greaterThanOrEqualTo(2));
  });

  testWidgets('record spend dialog: the amount', (tester) async {
    _tall(tester, height: 1800);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.darkTheme,
      home: Scaffold(
        body: Builder(
          builder: (ctx) => TextButton(
            onPressed: () => showDialog(
              context: ctx,
              builder: (_) => RecordDebitDialog(
                bucket: const {
                  'name': 'House',
                  'balance': 1200.0,
                  'allocations': [
                    {'account_name': 'Checking', 'percentage': 20}
                  ],
                },
                onSave: (a, s) async {},
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(await expectEveryFieldKeepsItsCaret(tester), greaterThanOrEqualTo(1));
  });
}
