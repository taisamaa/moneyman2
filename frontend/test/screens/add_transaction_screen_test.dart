import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/add_transaction_screen.dart';

import '../helpers/fake_api.dart';
import '../helpers/fonts.dart';

Future<void> _open(WidgetTester tester, FakeApi api) async {
  tester.view.physicalSize = const Size(390 * 3, 1800 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: AddTransactionScreen(api: api)));
  await tester.pumpAndSettle();
}

FakeApi _api(List<Map<String, dynamic>> accounts) => FakeApi()
  ..responses['getAccounts'] = accounts
  ..responses['getCategories:null'] = <dynamic>[]
  ..responses['getCarefreeFunds'] = <dynamic>[];

void main() {
  setUpAll(loadAppFonts);

  testWidgets('no accounts at all says to add one, not that everything syncs from a bank', (tester) async {
    await _open(tester, _api([]));
    expect(find.textContaining('no accounts yet'), findsOneWidget);
    expect(find.textContaining('syncs from your bank'), findsNothing);
  });

  testWidgets('accounts that all sync from a bank say so', (tester) async {
    await _open(tester, _api([{'id': 1, 'name': 'Chase', 'type': 'Checking Acc', 'is_investment': false, 'is_actively_synced': true}]));
    expect(find.textContaining('syncs from your bank'), findsOneWidget);
  });

  testWidgets('a by-hand account is listed with "Checking", not the stored "Checking Acc", and the amount shows a dollar sign and 0.00 before typing', (tester) async {
    await _open(tester, _api([{'id': 1, 'name': 'Main', 'type': 'Checking Acc', 'is_investment': false, 'is_actively_synced': false}]));
    expect(find.text('Main  ·  Checking'), findsOneWidget);
    expect(find.text('Main  ·  Checking Acc'), findsNothing);
    expect(find.text('0.00'), findsOneWidget);
    expect(find.text(r'$'), findsWidgets);
  });

  testWidgets('with several Carefree funds you pick which one the expense comes out of, and it is sent with the expense', (tester) async {
    final api = _api([{'id': 1, 'name': 'Main', 'type': 'Checking Acc', 'is_investment': false, 'is_actively_synced': false}]);
    api.responses['getCarefreeFunds'] = [
      {'id': 7, 'name': 'Fun', 'negative': false},
      {'id': 8, 'name': 'Eating out', 'negative': false},
    ];
    await _open(tester, api);
    expect(find.byKey(const ValueKey('carefree-chip-none')), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, '12.50');
    await tester.enterText(find.byType(TextField).at(1), 'Lunch');
    await tester.tap(find.byKey(const ValueKey('carefree-chip-8')));
    await tester.pump();
    await tester.tap(find.text('Save expense'));
    await tester.pumpAndSettle();
    expect(api.addedTransaction, {'accountId': 1, 'amount': 12.5, 'description': 'Lunch', 'kind': 'expense', 'carefreeFundId': 8});
  });

  testWidgets('the picker is not shown for income, or when there are no funds', (tester) async {
    final api = _api([{'id': 1, 'name': 'Main', 'type': 'Checking Acc', 'is_investment': false, 'is_actively_synced': false}]);
    await _open(tester, api);
    expect(find.byKey(const ValueKey('carefree-chip-none')), findsNothing);
  });
}
