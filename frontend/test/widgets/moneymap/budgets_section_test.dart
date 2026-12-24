import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/moneymap/budgets_section.dart';

import '../../helpers/fake_api.dart';
import '../../helpers/fonts.dart';
import 'money_map_fixtures.dart';

DateTime _clock() => DateTime(2026, 11, 22);

Future<FakeApi> _open(WidgetTester tester, {FakeApi? api, VoidCallback? onChanged, double width = 390}) async {
  final a = api ?? (FakeApi()..responses['getBudgets'] = budgetsResponse());
  tester.view.physicalSize = Size(width * 3, 2600 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: Scaffold(body: BudgetsSection(api: a, clock: _clock, onChanged: onChanged))));
  await tester.pumpAndSettle();
  return a;
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('shows the overall budget as the sum of the categories and where a new amount applies from', (tester) async {
    await _open(tester);
    expect((tester.widget(find.byKey(const ValueKey('overall-total'))) as Text).data, r'$2,350.00'); // 1650 + 700, Fun has none
    expect(find.textContaining('The sum of your budget categories'), findsOneWidget);
    expect(find.text('A new amount applies from November 2026 onward. Earlier months keep what they had.'), findsOneWidget);
  });

  testWidgets('groups categories into Fixed bills and Flexible spending, with what each one covers', (tester) async {
    await _open(tester);
    expect(find.text('Fixed bills'), findsOneWidget);
    expect(find.text('Flexible spending'), findsOneWidget);
    expect(find.byKey(const ValueKey('budget-row-1')), findsOneWidget);
    expect(find.text('Rent'), findsOneWidget);
    expect(find.text('Groceries'), findsOneWidget);
    expect(find.text('Eating Out'), findsOneWidget);
    // an untyped category is listed with the flexible ones and says it has no type
    expect(find.text('No type'), findsOneWidget);
  });

  testWidgets('changing an amount saves it from this month onward and reports the change', (tester) async {
    var changed = 0;
    final api = await _open(tester, onChanged: () => changed++);
    await tester.enterText(find.byKey(const ValueKey('amount-2')), '800');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(api.amountSaves, [
      {'id': 2, 'entries': [{'month': '2026-11', 'amount': 800.0, 'scope': 'onwards'}]},
    ]);
    expect(changed, 1);
    expect(find.text(r'Food: $800.00 a month from November 2026.'), findsOneWidget);
  });

  testWidgets('clearing an amount sets the budget to not set', (tester) async {
    final api = await _open(tester);
    await tester.enterText(find.byKey(const ValueKey('amount-1')), '');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(api.amountSaves.single['entries'], [{'month': '2026-11', 'amount': null, 'scope': 'onwards'}]);
  });

  testWidgets('an unchanged amount is not saved again', (tester) async {
    final api = await _open(tester);
    await tester.enterText(find.byKey(const ValueKey('amount-1')), '1650');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(api.amountSaves, isEmpty);
  });

  testWidgets('a save that fails tells the member and keeps the screen', (tester) async {
    final api = FakeApi()
      ..responses['getBudgets'] = budgetsResponse()
      ..failing.add('setBudgetAmounts');
    await _open(tester, api: api);
    await tester.enterText(find.byKey(const ValueKey('amount-2')), '900');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('overall-budget')), findsOneWidget);
    expect(find.byType(SnackBar), findsOneWidget);
  });

  testWidgets('the type menu changes a category to fixed, flexible or no type', (tester) async {
    final api = await _open(tester);
    await tester.tap(find.byKey(const ValueKey('type-3')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fixed bill'));
    await tester.pumpAndSettle();
    expect(api.budgetCategoryUpdates.single, {'id': 3, 'categoryIds': null, 'expenseType': 'fixed', 'clearExpenseType': false, 'effectiveMonth': '2026-11'});
    await tester.tap(find.byKey(const ValueKey('type-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('No type').last);
    await tester.pumpAndSettle();
    expect(api.budgetCategoryUpdates.last['clearExpenseType'], isTrue);
  });

  group('Not in any budget', () {
    testWidgets('lists every category that is in no budget, with an Add to budget action, so one that only has spending in another period is still reachable', (tester) async {
      await _open(tester);
      expect(find.text('Not in any budget'), findsOneWidget);
      expect(find.byKey(const ValueKey('unassigned-20')), findsOneWidget);
      expect(find.text(r'$140.00 this month'), findsOneWidget);
      expect(find.byKey(const ValueKey('unassigned-21')), findsOneWidget); // Gifts: nothing spent this month, still listed
      expect(find.text('No spending this month'), findsOneWidget);
      expect(find.byKey(const ValueKey('add-21')), findsOneWidget);
    });

    testWidgets('adding a category to a budget keeps the ones it already covers', (tester) async {
      final api = await _open(tester);
      await tester.tap(find.byKey(const ValueKey('add-20')));
      await tester.pumpAndSettle();
      expect(find.text('Add Health to which budget?'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('pick-2')));
      await tester.pumpAndSettle();
      expect(api.budgetCategoryUpdates.single['id'], 2);
      expect(api.budgetCategoryUpdates.single['categoryIds'], [12, 13, 20]); // Groceries, Eating Out, then Health
      expect(api.budgetCategoryUpdates.single['effectiveMonth'], '2026-11');
    });

    testWidgets('the section is absent when everything is in a budget', (tester) async {
      final api = FakeApi()..responses['getBudgets'] = budgetsResponse(withUnassigned: false);
      await _open(tester, api: api);
      expect(find.text('Not in any budget'), findsNothing);
    });
  });

  testWidgets('with no budget categories it explains what one is', (tester) async {
    final api = FakeApi()..responses['getBudgets'] = budgetsResponse(none: true, withUnassigned: false);
    await _open(tester, api: api);
    expect(find.byKey(const ValueKey('budgets-empty')), findsOneWidget);
    expect((tester.widget(find.byKey(const ValueKey('overall-total'))) as Text).data, r'$0.00');
    expect(find.byKey(const ValueKey('new-budget-category')), findsOneWidget);
  });

  testWidgets('a failed load shows the problem with a retry', (tester) async {
    final api = FakeApi()..failing.add('getBudgets');
    await _open(tester, api: api);
    expect(find.text('Could not load budgets.'), findsOneWidget);
    expect(find.textContaining('Pull down'), findsNothing);
    api.failing.clear();
    api.responses['getBudgets'] = budgetsResponse();
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('overall-budget')), findsOneWidget);
  });

  testWidgets('keeps the buttons that open the existing category and month-by-month screens', (tester) async {
    await _open(tester);
    expect(find.byKey(const ValueKey('new-budget-category')), findsOneWidget);
    expect(find.byKey(const ValueKey('manage-budget-categories')), findsOneWidget);
    expect(find.byKey(const ValueKey('monthly-table')), findsOneWidget);
  });

  testWidgets('pulling down refreshes even when there are only a few budgets', (tester) async {
    final api = await _open(tester, api: FakeApi()..responses['getBudgets'] = budgetsResponse(none: true, withUnassigned: false));
    expect(api.count('getBudgets'), 1);
    // the same refresh a pull-down starts
    unawaited(tester.state<RefreshIndicatorState>(find.byType(RefreshIndicator)).show());
    await tester.pumpAndSettle();
    expect(api.count('getBudgets'), 2);
  });

  testWidgets('a refresh that fails keeps the amounts and says it could not refresh', (tester) async {
    final api = await _open(tester);
    api.failing.add('getBudgets');
    // the same refresh a pull-down starts
    unawaited(tester.state<RefreshIndicatorState>(find.byType(RefreshIndicator)).show());
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('overall-budget')), findsOneWidget);
    expect(find.textContaining('Could not refresh'), findsOneWidget);
  });

  testWidgets('fits a 360 px phone', (tester) async {
    await _open(tester, width: 360);
    expect(tester.takeException(), isNull);
  });
}
