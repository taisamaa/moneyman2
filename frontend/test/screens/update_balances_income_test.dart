import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/update_balances_screen.dart';

import '../helpers/fake_api.dart';
import '../helpers/fonts.dart';

const _accounts = [
  {'id': 1, 'name': 'Checking', 'balance': 1000.0},
  {'id': 2, 'name': 'Savings', 'balance': 5000.0},
];
const _buckets = [
  {'id': 10, 'name': 'House', 'allocations': [{'account_name': 'Checking', 'percentage': 10}]},
  {'id': 11, 'name': 'Rainy', 'allocations': [{'account_name': 'Savings', 'percentage': 10}]},
];
const _sources = [
  {'id': 7, 'name': 'Sam paycheck', 'account_id': 1},
  {'id': 8, 'name': 'Priya paycheck', 'account_id': 1},
];

Future<FakeApi> _open(WidgetTester tester, {List<Map<String, dynamic>> sources = const []}) async {
  tester.view.physicalSize = const Size(390 * 3, 1600 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  final api = FakeApi();
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.darkTheme,
    home: UpdateBalancesScreen(accounts: List.of(_accounts), buckets: List.of(_buckets), incomeSources: sources, api: api),
  ));
  await tester.pumpAndSettle();
  return api;
}

Future<void> _enter(WidgetTester tester, int row, String text) async {
  await tester.enterText(find.byType(TextField).at(row), text);
  await tester.pump();
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('an increase into an account with income sources asks which income it was', (tester) async {
    await _open(tester, sources: _sources);
    await _enter(tester, 0, '3000.00');
    expect(find.text('Which income was this?'), findsOneWidget);
    expect(find.text('Sam paycheck'), findsOneWidget);
    expect(find.text('Priya paycheck'), findsOneWidget);
    expect(find.text('Another income'), findsOneWidget);
  });

  testWidgets('it cannot be saved until an income is chosen', (tester) async {
    await _open(tester, sources: _sources);
    expect(find.text('No changes'), findsOneWidget); // nothing typed yet
    await _enter(tester, 0, '3000.00');
    // Found on a device: the button said "No changes" here, while a change was waiting on the income choice.
    expect(find.text('No changes'), findsNothing);
    expect(find.text('Choose an option above'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('income-8')));
    await tester.pump();
    expect(find.text('Save 1 change'), findsOneWidget);
  });

  testWidgets('the chosen income is sent with the deposit', (tester) async {
    final api = await _open(tester, sources: _sources);
    await _enter(tester, 0, '3000.00');
    await tester.tap(find.byKey(const ValueKey('income-8')));
    await tester.pump();
    await tester.tap(find.text('Save 1 change'));
    await tester.pumpAndSettle();
    expect(api.deposits, [
      {'account_id': 1, 'amount': 2000.0, 'income_source_id': 8}
    ]);
  });

  testWidgets('"Another income" sends no income id, so only rules for every deposit apply', (tester) async {
    final api = await _open(tester, sources: _sources);
    await _enter(tester, 0, '1500.00');
    await tester.tap(find.byKey(const ValueKey('income-other')));
    await tester.pump();
    await tester.tap(find.text('Save 1 change'));
    await tester.pumpAndSettle();
    expect(api.deposits.single['income_source_id'], isNull);
    expect(api.deposits.single['amount'], 500.0);
  });

  testWidgets('an account with no income sources is unchanged: no question, saves straight away', (tester) async {
    final api = await _open(tester);
    await _enter(tester, 1, '5600.00');
    expect(find.text('Which income was this?'), findsNothing);
    await tester.tap(find.text('Save 1 change'));
    await tester.pumpAndSettle();
    expect(api.deposits.single, {'account_id': 2, 'amount': 600.0, 'income_source_id': null});
  });

  testWidgets('sources of another account are not offered', (tester) async {
    await _open(tester, sources: _sources);
    await _enter(tester, 1, '5600.00');
    expect(find.text('Which income was this?'), findsNothing); // the sources belong to Checking
  });

  testWidgets('a decrease does not ask about income', (tester) async {
    await _open(tester, sources: _sources);
    await _enter(tester, 0, '800.00');
    expect(find.text('Which income was this?'), findsNothing);
  });

  testWidgets('two accounts can each have their own choice', (tester) async {
    final api = await _open(tester, sources: [
      ..._sources,
      {'id': 9, 'name': 'Interest', 'account_id': 2},
    ]);
    await _enter(tester, 0, '1500.00');
    await _enter(tester, 1, '5100.00');
    await tester.tap(find.byKey(const ValueKey('income-7')));
    await tester.tap(find.byKey(const ValueKey('income-9')));
    await tester.pump();
    await tester.tap(find.text('Save 2 changes'));
    await tester.pumpAndSettle();
    expect(api.deposits.map((d) => d['income_source_id']), [7, 9]);
  });
}
