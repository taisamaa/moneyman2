import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/money.dart';
import 'package:frontend/core/mortgage_math.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/home_planner_screen.dart';

import '../helpers/fake_api.dart';
import '../helpers/fonts.dart';

const _avg = {'30': 6.38, '20': 6.12, '15': 5.65};

FakeApi _api({bool rates = true}) {
  final api = FakeApi();
  api.responses['getHomeRates'] = rates
      ? {'rates': _avg, 'as_of': '2026-10-01', 'source': 'Freddie Mac', 'estimated': ['20'], 'stale': false}
      : {'rates': null, 'as_of': null, 'source': 'Freddie Mac', 'estimated': [], 'stale': true};
  api.responses['getHomePrefill'] = {
    'income_source': 'Paycheck deposits',
    'monthly_take_home': 8250.0,
    'estimated_annual_gross': 132000.0,
    'liabilities_total': 1500.0,
    'goals': [
      {'id': 3, 'name': 'House down payment', 'balance': 15000.0, 'target_amount': 60000.0},
      {'id': 1, 'name': 'Emergency fund', 'balance': 9400.0, 'target_amount': 15000.0},
    ],
    'suggested_goal_id': 3,
  };
  api.responses['getBuckets'] = [
    {
      'id': 3,
      'name': 'House down payment',
      'balance': 15000.0,
      'target_amount': 60000.0,
      'allocations': [
        {'account_name': 'Checking', 'percentage': 15, 'income_source_id': 1},
      ],
      'pace': {'sources_monthly': 1446.0},
    },
    {'id': 1, 'name': 'Emergency fund', 'balance': 9400.0, 'allocations': [], 'pace': {'sources_monthly': 897.0}},
  ];
  return api;
}

final _now = DateTime(2026, 10, 5);

Future<void> _open(WidgetTester tester, FakeApi api) async {
  tester.view.physicalSize = const Size(390 * 3, 7000 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(const SizedBox());
  await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: HomePlannerScreen(api: api, now: _now)));
  await tester.pumpAndSettle();
}

Future<void> _type(WidgetTester tester, String key, String text) async {
  await tester.ensureVisible(find.byKey(ValueKey(key)));
  await tester.enterText(find.byKey(ValueKey(key)), text);
  await tester.pump();
}

Future<void> _tap(WidgetTester tester, String key) async {
  await tester.ensureVisible(find.byKey(ValueKey(key)));
  await tester.tap(find.byKey(ValueKey(key)));
  await tester.pumpAndSettle();
}

String _field(WidgetTester tester, String key) => tester.widget<TextField>(find.byKey(ValueKey(key))).controller!.text;

/// What the planner should show for a price at the default settings and the weekly average rate.
HomeResult _expected(double price, {double rate = 6.38, double down = 10, double income = 0, double debts = 0, LoanType loan = LoanType.conventional, bool first = false}) =>
    calcHome(HomeInputs(price: price, downPct: down, ratePct: rate, income: income, monthlyDebts: debts, loan: loan, firstTime: first));

void main() {
  setUpAll(loadAppFonts);

  group('starting empty', () {
    testWidgets('nothing is filled in and nothing is calculated', (tester) async {
      await _open(tester, _api());
      expect(find.text('Home planner'), findsOneWidget);
      expect(find.text('Enter a home price below to see your payment.'), findsOneWidget);
      expect(find.text('Nothing to calculate yet'), findsOneWidget);
      expect(_field(tester, 'price-field'), '');
      expect(_field(tester, 'income-field'), '');
      expect(_field(tester, 'debts-field'), '');
      expect(find.text('Cash you need'), findsNothing);
    });

    testWidgets('entering a price shows the payment, computed by the same maths', (tester) async {
      await _open(tester, _api());
      await _type(tester, 'price-field', '320000');
      final expected = _expected(320000);
      expect(find.textContaining(usd(expected.housing)), findsWidgets);
      expect(find.text('30-year fixed · 6.38% · ${usd(expected.loan)} loan'), findsOneWidget);
      expect(find.text('Can you afford it?'), findsOneWidget);
      expect(find.text('Cash you need'), findsOneWidget);
      expect(find.text('Over the life of the loan'), findsOneWidget);
      expect(find.text('What if'), findsOneWidget);
    });

    testWidgets('without income it asks for income instead of judging the payment', (tester) async {
      await _open(tester, _api());
      await _type(tester, 'price-field', '320000');
      expect(find.textContaining('Add your income before tax below'), findsOneWidget);
      await _type(tester, 'income-field', '132000');
      expect(find.text('Comfortable fit'), findsOneWidget);
      expect(find.byKey(const ValueKey('meter-front')), findsOneWidget);
    });

    testWidgets('a low income shows the payment as a stretch or over the limit', (tester) async {
      await _open(tester, _api());
      await _type(tester, 'price-field', '320000');
      await _type(tester, 'income-field', '60000');
      expect(find.text('Over the usual limit'), findsOneWidget);
    });

    testWidgets(r'the price slider moves the price in $5,000 steps and the field follows', (tester) async {
      await _open(tester, _api());
      await tester.drag(find.byKey(const ValueKey('price-slider')), const Offset(120, 0));
      await tester.pumpAndSettle();
      final p = double.parse(_field(tester, 'price-field'));
      expect(p % 5000, 0);
      expect(p, greaterThan(100000));
    });
  });

  group('the interest rate', () {
    testWidgets('starts at the weekly average and says where it came from', (tester) async {
      await _open(tester, _api());
      expect(_field(tester, 'rate-field'), '6.38');
      expect(find.text('Weekly average'), findsOneWidget);
      expect(find.textContaining('6.38% is the 30-year fixed average from the Freddie Mac survey, week of Oct 1'), findsOneWidget);
      expect(find.byKey(const ValueKey('use-average')), findsNothing);
    });

    testWidgets('typing a different rate marks it as yours and offers the way back', (tester) async {
      await _open(tester, _api());
      await _type(tester, 'rate-field', '6.75');
      expect(find.text('Your rate'), findsOneWidget);
      expect(find.textContaining('The weekly average is 6.38%'), findsOneWidget);
      await _tap(tester, 'use-average');
      expect(_field(tester, 'rate-field'), '6.38');
      expect(find.text('Weekly average'), findsOneWidget);
      expect(find.text('Back to the weekly average'), findsOneWidget);
    });

    testWidgets('the steppers move the rate by an eighth of a percent', (tester) async {
      await _open(tester, _api());
      await _tap(tester, 'rate-more');
      expect(_field(tester, 'rate-field'), '6.505');
      expect(find.text('Your rate'), findsOneWidget);
      await _tap(tester, 'rate-less');
      await _tap(tester, 'rate-less');
      expect(_field(tester, 'rate-field'), '6.255');
    });

    testWidgets('changing the term follows the average until the rate was changed by hand', (tester) async {
      await _open(tester, _api());
      await tester.tap(find.text('15 years'));
      await tester.pumpAndSettle();
      expect(_field(tester, 'rate-field'), '5.65');
      await _type(tester, 'rate-field', '5.9');
      await tester.tap(find.text('30 years'));
      await tester.pumpAndSettle();
      expect(_field(tester, 'rate-field'), '5.9'); // a rate you typed is left alone
    });

    testWidgets('the 20-year average is described as an estimate', (tester) async {
      await _open(tester, _api());
      await tester.tap(find.text('20 years'));
      await tester.pumpAndSettle();
      expect(_field(tester, 'rate-field'), '6.12');
      expect(find.textContaining('estimate between the 30- and 15-year'), findsOneWidget);
    });

    testWidgets('typing the same number as the average counts as the average', (tester) async {
      await _open(tester, _api());
      await _type(tester, 'rate-field', '7');
      expect(find.text('Your rate'), findsOneWidget);
      await _type(tester, 'rate-field', '6.38');
      expect(find.text('Weekly average'), findsOneWidget);
    });

    testWidgets('if the average cannot be loaded it says so and waits for a rate; nothing is invented', (tester) async {
      await _open(tester, _api(rates: false));
      expect(_field(tester, 'rate-field'), '');
      expect(find.textContaining('could not be loaded'), findsOneWidget);
      await _type(tester, 'price-field', '320000');
      expect(find.text('Enter an interest rate below to see your payment.'), findsOneWidget);
      await _type(tester, 'rate-field', '7');
      expect(find.textContaining(usd(_expected(320000, rate: 7).housing)), findsWidgets);
    });

    testWidgets('a server error while loading the average is handled the same way', (tester) async {
      final api = _api()..failing.add('getHomeRates');
      await _open(tester, api);
      expect(find.textContaining('could not be loaded'), findsOneWidget);
    });
  });

  group('loan type and down payment', () {
    testWidgets('FHA raises the minimum down payment to 3.5% and VA lowers it to 0', (tester) async {
      await _open(tester, _api());
      await tester.tap(find.text('FHA'));
      await tester.pumpAndSettle();
      expect(find.text('FHA loans add an upfront premium and a monthly premium.'), findsOneWidget);
      await tester.tap(find.text('VA'));
      await tester.pumpAndSettle();
      expect(find.text('VA loans have a one-time funding fee and no monthly insurance.'), findsOneWidget);
    });

    testWidgets('under 20% down warns about PMI; the slider note changes at 20%', (tester) async {
      await _open(tester, _api());
      expect(find.text('Under 20% down adds mortgage insurance (PMI).'), findsOneWidget);
      await tester.drag(find.byKey(const ValueKey('down-slider')), const Offset(400, 0));
      await tester.pumpAndSettle();
      expect(find.text('20% or more: no PMI.'), findsOneWidget);
    });

    testWidgets('first-time buyer shows the programs card and allows 3% down', (tester) async {
      await _open(tester, _api());
      await _type(tester, 'price-field', '300000');
      expect(find.text('First-time buyer options'), findsNothing);
      await _tap(tester, 'first-time');
      expect(find.text('First-time buyer options'), findsOneWidget);
      expect(find.textContaining('3.5% down'), findsOneWidget);
    });

    testWidgets('choosing FHA changes the payment by the FHA maths', (tester) async {
      await _open(tester, _api());
      await _type(tester, 'price-field', '300000');
      await tester.tap(find.text('FHA'));
      await tester.pumpAndSettle();
      expect(find.textContaining(usd(_expected(300000, loan: LoanType.fha).housing)), findsWidgets);
      expect(find.textContaining('FHA premium'), findsWidgets);
    });
  });

  group('prefill', () {
    testWidgets('fills income and the savings from the house goal, and says the income is an estimate', (tester) async {
      final api = _api();
      await _open(tester, api);
      await _tap(tester, 'prefill');
      expect(_field(tester, 'income-field'), '132000');
      expect(find.text('Filled from your ledger'), findsOneWidget);
      expect(find.textContaining('estimated from your Paycheck deposits'), findsWidgets);
      expect(_field(tester, 'debts-field'), ''); // MoneyMan does not know monthly payments, so it does not guess
    });

    testWidgets('the cash card then shows the goal, what is saved and how long it takes', (tester) async {
      await _open(tester, _api());
      await _tap(tester, 'prefill');
      await _type(tester, 'price-field', '320000');
      expect(find.text('House down payment'), findsOneWidget);
      expect(find.text('\$15,000 saved'), findsOneWidget);
      final need = _expected(320000, income: 132000).cashNeeded;
      final gap = need - 15000;
      final months = (gap / 1446).ceil();
      expect(find.textContaining('You still need ${usd(gap)}'), findsOneWidget);
      expect(find.textContaining('in about $months months'), findsOneWidget);
    });

    testWidgets('Set my goal target updates the goal with a rounded-up figure', (tester) async {
      final api = _api();
      await _open(tester, api);
      await _tap(tester, 'prefill');
      await _type(tester, 'price-field', '320000');
      final target = (_expected(320000, income: 132000).cashNeeded / 1000).ceil() * 1000.0;
      expect(find.text('Set my goal target to ${usd(target)}'), findsOneWidget);
      await _tap(tester, 'set-goal');
      expect(api.lastUpdate!['id'], 3);
      expect(api.lastUpdate!['goal'], {'target_amount': target});
      expect(api.lastUpdate!['allocations'], [
        {'account_name': 'Checking', 'percentage': 15, 'income_source_id': 1}
      ]);
      expect(find.text('Goal target is ${usd(target)}'), findsOneWidget);
    });

    testWidgets('with several goals you can choose which one the home is saved in', (tester) async {
      await _open(tester, _api());
      await _tap(tester, 'prefill');
      expect(find.byKey(const ValueKey('goal-pick')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('goal-pick')));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Emergency fund').last);
      await tester.pumpAndSettle();
      await _type(tester, 'price-field', '200000');
      expect(find.text('\$9,400 saved'), findsOneWidget);
    });

    testWidgets('Clear removes what was filled in', (tester) async {
      await _open(tester, _api());
      await _tap(tester, 'prefill');
      await _tap(tester, 'prefill');
      expect(_field(tester, 'income-field'), '');
      expect(find.text('Start from your ledger'), findsOneWidget);
    });

    testWidgets('a ledger with no paychecks says so and leaves income for the member', (tester) async {
      final api = _api();
      api.responses['getHomePrefill'] = {'income_source': null, 'monthly_take_home': null, 'estimated_annual_gross': null, 'liabilities_total': 0.0, 'goals': [], 'suggested_goal_id': null};
      await _open(tester, api);
      await _tap(tester, 'prefill');
      expect(find.textContaining('Nothing to fill in from your paychecks yet'), findsOneWidget);
      expect(_field(tester, 'income-field'), '');
    });

    testWidgets('a failure reading the ledger is reported', (tester) async {
      final api = _api()..failing.add('getHomePrefill');
      await _open(tester, api);
      await _tap(tester, 'prefill');
      expect(find.textContaining('Could not read your ledger'), findsOneWidget);
    });
  });

  group('results', () {
    testWidgets('what-if tiles apply the change', (tester) async {
      await _open(tester, _api());
      await _type(tester, 'price-field', '320000');
      await _tap(tester, 'whatif-0'); // rate -0.5%
      expect(_field(tester, 'rate-field'), '5.88');
      expect(find.text('Your rate'), findsOneWidget);
      await _tap(tester, 'whatif-1'); // price -$10k
      expect(_field(tester, 'price-field'), '310000');
    });

    testWidgets('paying extra shows interest saved and a sooner payoff', (tester) async {
      await _open(tester, _api());
      await _type(tester, 'price-field', '320000');
      await tester.ensureVisible(find.byKey(const ValueKey('extra-seg')));
      await tester.tap(find.text('+\$200'));
      await tester.pumpAndSettle();
      expect(find.textContaining('saves'), findsOneWidget);
      expect(find.textContaining('sooner'), findsOneWidget);
    });

    testWidgets('the schedule sheet lists the loan year by year', (tester) async {
      await _open(tester, _api());
      await _type(tester, 'price-field', '320000');
      await _tap(tester, 'schedule-button');
      expect(find.text('Year by year'), findsOneWidget);
      expect(find.text('1'), findsWidgets);
    });

    testWidgets('advanced fees are hidden until asked for, and change the payment', (tester) async {
      await _open(tester, _api());
      await _type(tester, 'price-field', '320000');
      expect(find.byKey(const ValueKey('tax-field')), findsNothing);
      await _tap(tester, 'advanced-toggle');
      expect(find.byKey(const ValueKey('tax-field')), findsOneWidget);
      await _type(tester, 'hoa-field', '250');
      final withHoa = calcHome(const HomeInputs(price: 320000, ratePct: 6.38, hoaPerMonth: 250));
      expect(find.textContaining(usd(withHoa.housing)), findsWidgets);
    });

    testWidgets('PMI is shown under 20% down and a note says when it ends', (tester) async {
      await _open(tester, _api());
      await _type(tester, 'price-field', '320000');
      expect(find.textContaining('PMI drops off around'), findsOneWidget);
    });
  });

  group('What can I afford', () {
    testWidgets('asks for income first', (tester) async {
      await _open(tester, _api());
      await tester.tap(find.text('What can I afford'));
      await tester.pumpAndSettle();
      expect(find.text('Add your income first'), findsOneWidget);
    });

    testWidgets('shows three price levels that match the maths, once prefilled', (tester) async {
      await _open(tester, _api());
      await tester.tap(find.text('What can I afford'));
      await tester.pumpAndSettle();
      await _tap(tester, 'prefill');
      await _type(tester, 'afford-debts', '620');
      expect(find.text('You could afford'), findsOneWidget);
      final levels = affordLevels(const HomeInputs(ratePct: 6.38, income: 132000, monthlyDebts: 620), 15000);
      for (final l in levels) {
        expect(find.textContaining(l.name), findsWidgets);
        expect(find.text(usd((l.price / 1000).round() * 1000.0)), findsOneWidget);
      }
    });

    testWidgets('Plan this carries the price over to Plan a purchase', (tester) async {
      await _open(tester, _api());
      await tester.tap(find.text('What can I afford'));
      await tester.pumpAndSettle();
      await _type(tester, 'afford-income', '132000');
      await _type(tester, 'afford-down', '48000');
      await _tap(tester, 'plan-Standard');
      expect(_field(tester, 'price-field'), isNot(''));
      expect(find.text('Price copied to Plan a purchase.'), findsOneWidget);
      expect(find.text('Nothing to calculate yet'), findsNothing);
    });

    testWidgets('debts that leave no room are explained', (tester) async {
      await _open(tester, _api());
      await tester.tap(find.text('What can I afford'));
      await tester.pumpAndSettle();
      await _type(tester, 'afford-income', '60000');
      await _type(tester, 'afford-debts', '9000');
      expect(find.textContaining('your debts leave no room'), findsWidgets);
    });
  });

  group('Scenarios', () {
    testWidgets('starts with an explanation', (tester) async {
      await _open(tester, _api());
      await tester.tap(find.text('Scenarios'));
      await tester.pumpAndSettle();
      expect(find.text('No scenarios yet'), findsOneWidget);
    });

    testWidgets('saving needs a price', (tester) async {
      await _open(tester, _api());
      await tester.tap(find.text('Scenarios'));
      await tester.pumpAndSettle();
      await _tap(tester, 'save-scenario');
      expect(find.text('Enter a home price first.'), findsOneWidget);
    });

    testWidgets('saves the current inputs under a name, then lists and compares them', (tester) async {
      final api = _api();
      await _open(tester, api);
      await _type(tester, 'price-field', '320000');
      await tester.tap(find.text('Scenarios'));
      await tester.pumpAndSettle();
      await _tap(tester, 'save-scenario');
      await tester.enterText(find.byKey(const ValueKey('scenario-name')), 'Starter home');
      await tester.tap(find.byKey(const ValueKey('scenario-save')));
      await tester.pumpAndSettle();
      expect(api.createdScenarios.single['name'], 'Starter home');
      expect((api.createdScenarios.single['data'] as Map)['price'], 320000);
      expect(find.text('Saved scenarios · 1'), findsOneWidget);
      expect(find.byKey(const ValueKey('compare-table')), findsOneWidget);
      expect(find.text(usd(_expected(320000).housing)), findsOneWidget);
    });

    testWidgets('opening a scenario loads it into the planner; removing deletes it', (tester) async {
      final api = _api();
      api.responses['getHomeScenarios'] = [
        {'id': 7, 'name': 'Bigger', 'data': const HomeInputs(price: 400000, downPct: 10, ratePct: 6.5, income: 150000).toJson()},
      ];
      await _open(tester, api);
      await tester.tap(find.text('Scenarios'));
      await tester.pumpAndSettle();
      await _tap(tester, 'open-scenario-7');
      expect(_field(tester, 'price-field'), '400000');
      expect(_field(tester, 'income-field'), '150000');
      expect(_field(tester, 'rate-field'), '6.5');
      await tester.tap(find.text('Scenarios'));
      await tester.pumpAndSettle();
      await _tap(tester, 'remove-scenario-7');
      expect(api.deletedScenarios, [7]);
      expect(find.text('No scenarios yet'), findsOneWidget);
    });

    testWidgets('a save the server refuses is reported', (tester) async {
      final api = _api()..failing.add('createHomeScenario');
      await _open(tester, api);
      await _type(tester, 'price-field', '320000');
      await tester.tap(find.text('Scenarios'));
      await tester.pumpAndSettle();
      await _tap(tester, 'save-scenario');
      await tester.tap(find.byKey(const ValueKey('scenario-save')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Could not save that'), findsOneWidget);
    });
  });

  testWidgets('the fine print says these are estimates', (tester) async {
    await _open(tester, _api());
    expect(find.textContaining('Estimates only, not a loan offer'), findsOneWidget);
  });

  testWidgets('nothing overflows on a narrow phone with a result showing', (tester) async {
    tester.view.physicalSize = const Size(320 * 3, 7000 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: HomePlannerScreen(api: _api(), now: _now)));
    await tester.pumpAndSettle();
    await _type(tester, 'price-field', '1250000');
    await _type(tester, 'income-field', '95000');
    await _tap(tester, 'first-time');
    expect(tester.takeException(), isNull);
  });
}
