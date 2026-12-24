import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/goal/income_source_sheet.dart';
import 'package:frontend/widgets/goal/paycheck_details.dart';

import '../helpers/fake_api.dart';
import '../helpers/fonts.dart';

PaycheckForm _form({String gross = '', String tax = '', String pretax = ''}) {
  final f = PaycheckForm();
  f.gross.text = gross;
  f.tax.text = tax;
  f.pretax.text = pretax;
  return f;
}

void main() {
  setUpAll(loadAppFonts);

  group('PaycheckForm', () {
    test('what lands in the account is gross minus tax minus pre-tax savings', () {
      expect(_form(gross: '2500', tax: '500', pretax: '250').net, 1750);
      expect(_form(gross: '2500').net, 2500);
      expect(_form(gross: '1,000.50', tax: '100').net, 900.5);
    });

    test('blank is fine and sends nulls so an earlier breakdown is cleared', () {
      final f = _form();
      expect(f.isEmpty, isTrue);
      expect(f.problem, isNull);
      expect(f.net, isNull);
      expect(f.toJson(), {'gross_pay': null, 'tax_withheld': null, 'pretax_savings': null});
    });

    test('tax or pre-tax savings without a gross pay is refused in plain words', () {
      expect(_form(tax: '100').problem, 'Enter the gross pay before the tax or pre-tax savings.');
      expect(_form(pretax: '50').problem, 'Enter the gross pay before the tax or pre-tax savings.');
    });

    test('deductions that swallow the paycheck are refused', () {
      expect(_form(gross: '100', tax: '80', pretax: '30').problem, 'Tax and pre-tax savings add up to more than the gross pay.');
      expect(_form(gross: '100', tax: '100').problem, isNotNull); // nothing would land in the account
    });

    test('text that is not a number, or a negative, is refused', () {
      expect(_form(gross: 'abc').problem, 'Paycheck figures must be numbers, zero or more.');
      expect(_form(gross: '100', tax: '-5').problem, 'Paycheck figures must be numbers, zero or more.');
    });

    test('a sensible breakdown has no problem and sends its figures', () {
      final f = _form(gross: '2500', tax: '500', pretax: '250');
      expect(f.problem, isNull);
      expect(f.toJson(), {'gross_pay': 2500.0, 'tax_withheld': 500.0, 'pretax_savings': 250.0});
    });

    test('with no gross pay the other figures are never sent', () {
      expect(_form(tax: '10').toJson(), {'gross_pay': null, 'tax_withheld': null, 'pretax_savings': null});
    });

    test('starts from an existing source', () {
      final f = PaycheckForm(gross: 2500, tax: 500.5, pretax: null);
      expect([f.gross.text, f.tax.text, f.pretax.text], ['2500', '500.50', '']);
    });
  });

  group('editing an existing income source', () {
    Future<FakeApi> open(WidgetTester tester, Map<String, dynamic> source) async {
      final api = FakeApi();
      tester.view.physicalSize = const Size(390 * 3, 1800 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(body: Builder(builder: (ctx) => TextButton(onPressed: () => showPaycheckDetailsSheet(ctx, source: source, api: api), child: const Text('open')))),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return api;
    }

    testWidgets('shows what is saved and the net as you type', (tester) async {
      await open(tester, {'id': 4, 'name': 'Sam paycheck', 'gross_pay': 2500, 'tax_withheld': 500, 'pretax_savings': 250});
      expect(find.text('Paycheck details: Sam paycheck'), findsOneWidget);
      expect(find.text(r'Lands in your account: $1,750.00'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('paycheck-tax')), '600');
      await tester.pump();
      expect(find.text(r'Lands in your account: $1,650.00'), findsOneWidget);
    });

    testWidgets('saves the figures to that source', (tester) async {
      final api = await open(tester, {'id': 4, 'name': 'Sam paycheck'});
      await tester.enterText(find.byKey(const ValueKey('paycheck-gross')), '3000');
      await tester.enterText(find.byKey(const ValueKey('paycheck-tax')), '700');
      await tester.tap(find.byKey(const ValueKey('paycheck-save')));
      await tester.pumpAndSettle();
      expect(api.lastSourceUpdate, {'id': 4, 'gross_pay': 3000.0, 'tax_withheld': 700.0, 'pretax_savings': null});
    });

    testWidgets('clearing everything removes the breakdown', (tester) async {
      final api = await open(tester, {'id': 4, 'name': 'Sam paycheck', 'gross_pay': 2500, 'tax_withheld': 500});
      for (final k in ['paycheck-gross', 'paycheck-tax', 'paycheck-pretax']) {
        await tester.enterText(find.byKey(ValueKey(k)), '');
      }
      await tester.tap(find.byKey(const ValueKey('paycheck-save')));
      await tester.pumpAndSettle();
      expect(api.lastSourceUpdate, {'id': 4, 'gross_pay': null, 'tax_withheld': null, 'pretax_savings': null});
    });

    testWidgets('does not save figures that cannot be right, and says why', (tester) async {
      final api = await open(tester, {'id': 4, 'name': 'Sam paycheck'});
      await tester.enterText(find.byKey(const ValueKey('paycheck-gross')), '100');
      await tester.enterText(find.byKey(const ValueKey('paycheck-tax')), '120');
      await tester.pump();
      expect(find.byKey(const ValueKey('paycheck-problem')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('paycheck-save')));
      await tester.pumpAndSettle();
      expect(api.lastSourceUpdate, isNull);
      expect(find.byKey(const ValueKey('paycheck-error')), findsOneWidget);
    });
  });

  group('when adding an income source', () {
    final accounts = [{'id': 1, 'name': 'Checking', 'is_liability': false, 'plaid_account_id': null, 'is_investment': false}];
    final cats = [{'id': 10, 'name': 'Paycheck'}];

    Future<FakeApi> open(WidgetTester tester) async {
      final api = FakeApi();
      tester.view.physicalSize = const Size(390 * 3, 2400 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(body: Builder(builder: (ctx) => TextButton(onPressed: () => showIncomeSourceSheet(ctx, accounts: accounts, incomeCategories: cats, api: api), child: const Text('open')))),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return api;
    }

    testWidgets('the paycheck details are tucked away and optional: leaving them out sends nothing extra', (tester) async {
      final api = await open(tester);
      expect(find.byKey(const ValueKey('paycheck-gross')), findsNothing);
      await tester.enterText(find.byKey(const ValueKey('source-name')), 'Sam paycheck');
      await tester.tap(find.byKey(const ValueKey('source-save')));
      await tester.pumpAndSettle();
      expect(api.lastSourceCreate!.containsKey('gross_pay'), isFalse);
    });

    testWidgets('filled in, they are sent with the new source', (tester) async {
      final api = await open(tester);
      await tester.enterText(find.byKey(const ValueKey('source-name')), 'Sam paycheck');
      await tester.tap(find.byKey(const ValueKey('paycheck-expander')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('paycheck-gross')), '2500');
      await tester.enterText(find.byKey(const ValueKey('paycheck-tax')), '500');
      await tester.enterText(find.byKey(const ValueKey('paycheck-pretax')), '250');
      await tester.tap(find.byKey(const ValueKey('source-save')));
      await tester.pumpAndSettle();
      expect(api.lastSourceCreate!['gross_pay'], 2500.0);
      expect(api.lastSourceCreate!['tax_withheld'], 500.0);
      expect(api.lastSourceCreate!['pretax_savings'], 250.0);
    });

    testWidgets('impossible figures stop the save before anything is sent', (tester) async {
      final api = await open(tester);
      await tester.enterText(find.byKey(const ValueKey('source-name')), 'Sam paycheck');
      await tester.tap(find.byKey(const ValueKey('paycheck-expander')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('paycheck-tax')), '50');
      await tester.tap(find.byKey(const ValueKey('source-save')));
      await tester.pumpAndSettle();
      expect(api.lastSourceCreate, isNull);
      expect(find.text('Enter the gross pay before the tax or pre-tax savings.'), findsWidgets);
    });
  });
}
