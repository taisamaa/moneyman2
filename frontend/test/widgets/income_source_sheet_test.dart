import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/goal/income_source_sheet.dart';

import '../helpers/fake_api.dart';
import '../helpers/fonts.dart';

final _accounts = [
  {'id': 1, 'name': 'Checking', 'is_liability': false, 'plaid_account_id': null, 'is_investment': false},
  {'id': 2, 'name': 'Visa', 'is_liability': true},
  {'id': 3, 'name': 'Synced checking', 'is_liability': false, 'plaid_account_id': 'abc'},
  {'id': 4, 'name': 'Brokerage', 'is_liability': false, 'is_investment': true},
  {'id': 5, 'name': 'Savings', 'is_liability': false},
];
final _cats = [
  {'id': 11, 'name': 'Bonus'},
  {'id': 10, 'name': 'Paycheck'},
];

Future<Map<String, dynamic>?> _show(WidgetTester tester, FakeApi api, {List<dynamic>? accounts}) async {
  tester.view.physicalSize = const Size(390 * 3, 1800 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  Map<String, dynamic>? result;
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.darkTheme,
    home: Scaffold(
      body: Builder(
        builder: (ctx) => TextButton(
          onPressed: () async => result = await showIncomeSourceSheet(ctx, accounts: accounts ?? _accounts, incomeCategories: _cats, api: api),
          child: const Text('open'),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return result;
}

void main() {
  setUpAll(loadAppFonts);

  // Reported from the app: adding an income source always said "Could not save: check your connection and try again", whatever
  // the server had actually said (a name already in use, a value it could not read, a server error).
  group('what the member is told when saving fails', () {
    DioException err(DioExceptionType type, {Object? data, int? status}) {
      final req = RequestOptions(path: '/income-sources');
      return DioException(requestOptions: req, type: type, response: data == null ? null : Response(requestOptions: req, data: data, statusCode: status));
    }

    Future<void> saveWith(WidgetTester tester, Object error) async {
      final api = FakeApi()..throwing['createIncomeSource'] = error;
      await _show(tester, api);
      await tester.enterText(find.byKey(const ValueKey('source-name')), 'Sam paycheck');
      await tester.tap(find.byKey(const ValueKey('source-save')));
      await tester.pumpAndSettle();
    }

    testWidgets('the server\'s own reason is shown (a name already used)', (tester) async {
      await saveWith(tester, err(DioExceptionType.badResponse, data: {'detail': 'An income called "Sam paycheck" already exists.'}, status: 400));
      expect(find.textContaining('Could not save: An income called "Sam paycheck" already exists.'), findsOneWidget);
      expect(find.textContaining('check your connection'), findsNothing);
    });

    testWidgets('a value the server could not read (a validation list) is shown too', (tester) async {
      await saveWith(tester, err(DioExceptionType.badResponse, data: {'detail': [{'msg': 'String should have at most 60 characters'}]}, status: 422));
      expect(find.textContaining('String should have at most 60 characters'), findsOneWidget);
    });

    testWidgets('a server error says the server had a problem, not that the connection is bad', (tester) async {
      await saveWith(tester, err(DioExceptionType.badResponse, data: 'Internal Server Error', status: 500));
      expect(find.textContaining('server ran into a problem (error 500)'), findsOneWidget);
      expect(find.textContaining('check your connection'), findsNothing);
    });

    testWidgets('only a genuine connection failure says to check the connection', (tester) async {
      await saveWith(tester, err(DioExceptionType.connectionError));
      expect(find.textContaining('Could not reach MoneyMan. Check your connection'), findsOneWidget);
    });
  });

  testWidgets('offers only accounts a deposit can be recorded into by hand', (tester) async {
    await _show(tester, FakeApi());
    await tester.tap(find.byKey(const ValueKey('source-account')));
    await tester.pumpAndSettle();
    expect(find.text('Checking'), findsWidgets);
    expect(find.text('Savings'), findsWidgets);
    expect(find.text('Visa'), findsNothing);
    expect(find.text('Synced checking'), findsNothing);
    expect(find.text('Brokerage'), findsNothing);
  });

  testWidgets('Paycheck is chosen by default', (tester) async {
    final api = FakeApi();
    await _show(tester, api);
    await tester.enterText(find.byKey(const ValueKey('source-name')), 'Sam paycheck');
    await tester.tap(find.byKey(const ValueKey('source-save')));
    await tester.pumpAndSettle();
    expect(api.lastSourceCreate, {'name': 'Sam paycheck', 'account_id': 1, 'income_category_id': 10});
  });

  testWidgets('a typical monthly amount is sent when given', (tester) async {
    final api = FakeApi();
    await _show(tester, api);
    await tester.enterText(find.byKey(const ValueKey('source-name')), 'Etsy');
    await tester.enterText(find.byKey(const ValueKey('source-monthly')), '340');
    await tester.tap(find.byKey(const ValueKey('source-save')));
    await tester.pumpAndSettle();
    expect(api.lastSourceCreate!['monthly_amount'], 340.0);
  });

  testWidgets('a name is required', (tester) async {
    final api = FakeApi();
    await _show(tester, api);
    await tester.tap(find.byKey(const ValueKey('source-save')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Give this income a name'), findsOneWidget);
    expect(api.count('createIncomeSource'), 0);
  });

  testWidgets('a monthly amount that is not a number is refused', (tester) async {
    final api = FakeApi();
    await _show(tester, api);
    await tester.enterText(find.byKey(const ValueKey('source-name')), 'X');
    await tester.enterText(find.byKey(const ValueKey('source-monthly')), 'lots');
    await tester.tap(find.byKey(const ValueKey('source-save')));
    await tester.pumpAndSettle();
    expect(find.textContaining('must be a number'), findsOneWidget);
    expect(api.count('createIncomeSource'), 0);
  });

  testWidgets('with no usable account it says what to do and cannot be saved', (tester) async {
    await _show(tester, FakeApi(), accounts: [_accounts[1]]);
    expect(find.textContaining('Add a cash account'), findsOneWidget);
    final save = tester.widget<FilledButton>(find.byKey(const ValueKey('source-save')));
    expect(save.onPressed, isNull);
  });

  testWidgets('a server refusal is shown and the sheet stays open', (tester) async {
    final api = FakeApi()..failing.add('createIncomeSource');
    await _show(tester, api);
    await tester.enterText(find.byKey(const ValueKey('source-name')), 'Dup');
    await tester.tap(find.byKey(const ValueKey('source-save')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('source-error')), findsOneWidget);
    expect(find.text('New income source'), findsOneWidget);
  });

  testWidgets('Cancel closes without creating anything', (tester) async {
    final api = FakeApi();
    await _show(tester, api);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('New income source'), findsNothing);
    expect(api.count('createIncomeSource'), 0);
  });
}
