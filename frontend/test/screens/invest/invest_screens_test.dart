import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/invest/money_flow_screen.dart';
import 'package:frontend/screens/invest/retirement_view.dart';
import 'package:frontend/screens/invest/savings_view.dart';
import 'package:frontend/screens/invest/sort_accounts_screen.dart';
import 'package:frontend/screens/invest_hub_screen.dart';

import '../../helpers/fake_api.dart';
import '../../helpers/fonts.dart';

Map<String, dynamic> _item(String key, String name, num value, String group, {String? ticker, String? kind, String source = 'default', Map<String, dynamic>? suggestion, int account = 1}) =>
    {'key': key, 'account_id': account, 'account_name': 'Fidelity', 'ticker': ticker, 'holding_id': null, 'name': name, 'value': value, 'group': group, 'kind': kind, 'source': source, 'suggestion': suggestion};

Map<String, dynamic> _savings({int toDecide = 0, List<Map<String, dynamic>> hidden = const [], String rule = 'ask'}) {
  final cash = [_item('a:5', 'Fidelity HYSA', 61300, 'cash', kind: 'Money market fund')];
  final invest = [
    _item('h:1', 'Invesco NASDAQ 100', 62410, 'invest', ticker: 'QQQM', kind: 'Stocks & funds'),
    _item('h:2', 'Treasury ETF', 5000, 'invest', ticker: 'SGOV', kind: 'T-bills', suggestion: {'group': 'cash', 'kind': 'T-bills', 'reason': 'This looks like a cash or money market holding.'}),
  ];
  return {
    'total': 128710, 'cash': {'total': 61300, 'items': cash}, 'invest': {'total': 67410, 'items': invest}, 'hidden_count': hidden.length, 'hidden': hidden,
    'to_decide': toDecide, 'rule': rule, 'moved': {'year': 2026, 'amount': 24950, 'count': 6}, 'earned': {'year': 2026, 'amount': 21850},
  };
}

Future<void> _open(WidgetTester tester, Widget w) async {
  tester.view.physicalSize = const Size(390 * 3, 2600 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(const SizedBox()); // a fresh State each time a test opens a screen more than once
  await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: Scaffold(body: w)));
  await tester.pumpAndSettle();
}

String _text(WidgetTester t, String key) => t.widget<Text>(find.byKey(ValueKey(key))).data!;

void main() {
  setUpAll(loadAppFonts);

  group('Savings', () {
    testWidgets('shows the total, both groups with their items, the moved amount and what was earned', (tester) async {
      await _open(tester, SavingsView(api: FakeApi()..responses['getSavings'] = _savings()));
      expect(_text(tester, 'savings-total'), r'$128,710.00');
      expect(_text(tester, 'hero-cash'), r'$61,300.00');
      expect(_text(tester, 'hero-invest'), r'$67,410.00');
      expect(find.byKey(const ValueKey('item-a:5')), findsOneWidget);
      expect(find.byKey(const ValueKey('item-h:1')), findsOneWidget);
      expect(find.textContaining('Money market fund'), findsOneWidget);
      expect(_text(tester, 'moved-amount'), r'$24,950.00');
      expect(find.text('6 transfers'), findsOneWidget);
      expect(_text(tester, 'earned-amount'), r'+$21,850.00');
    });

    testWidgets('a banner says when holdings look like cash and nothing otherwise', (tester) async {
      await _open(tester, SavingsView(api: FakeApi()..responses['getSavings'] = _savings(toDecide: 1)));
      expect(find.byKey(const ValueKey('decide-banner')), findsOneWidget);
      await _open(tester, SavingsView(api: FakeApi()..responses['getSavings'] = _savings()));
      expect(find.byKey(const ValueKey('decide-banner')), findsNothing);
    });

    testWidgets('empty and failed loads say what to do', (tester) async {
      await _open(tester, SavingsView(api: FakeApi()..responses['getSavings'] = {'total': 0, 'cash': {'total': 0, 'items': []}, 'invest': {'total': 0, 'items': []}, 'moved': {}, 'earned': {}}));
      expect(find.byKey(const ValueKey('savings-empty')), findsOneWidget);
      await _open(tester, SavingsView(api: FakeApi()..failing.add('getSavings')));
      expect(find.byKey(const ValueKey('savings-error')), findsOneWidget);
    });

    testWidgets('Sort accounts opens and the money flow card opens', (tester) async {
      final api = FakeApi()
        ..responses['getSavings'] = _savings()
        ..responses['getMoneyFlow'] = {'moved': {'year': 2026, 'amount': 0}, 'transfers': [], 'suggestions': [], 'between_banks': [], 'unmatched_deposits': [], 'invested': 0, 'still_cash': 0};
      await _open(tester, SavingsView(api: api));
      await tester.tap(find.byKey(const ValueKey('sort-accounts')));
      await tester.pumpAndSettle();
      expect(find.text('Choose where each account or holding belongs. Tag a whole account, or one holding inside it: the holding wins.'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('flow-card')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('flow-empty')), findsOneWidget);
    });
  });

  group('Sort accounts', () {
    testWidgets('tagging an item saves its group and keeps the kind for cash', (tester) async {
      final api = FakeApi()..responses['getSavings'] = _savings();
      await _open(tester, SortAccountsScreen(api: api));
      await tester.tap(find.byKey(const ValueKey('tag-hidden-h:1')));
      await tester.pumpAndSettle();
      expect(api.investCalls.single, {'tag': 1, 'ticker': 'QQQM', 'group': 'hidden', 'kind': null});
      await tester.tap(find.byKey(const ValueKey('tag-cash-h:1')));
      await tester.pumpAndSettle();
      expect(api.investCalls.last['group'], 'cash');
    });

    testWidgets('a cash item offers kind chips and choosing one saves it', (tester) async {
      final api = FakeApi()..responses['getSavings'] = _savings();
      await _open(tester, SortAccountsScreen(api: api));
      await tester.tap(find.byKey(const ValueKey('kind-T-bills-a:5')));
      await tester.pumpAndSettle();
      expect(api.investCalls.single, {'tag': 1, 'ticker': null, 'group': 'cash', 'kind': 'T-bills'});
    });

    testWidgets('a suggestion can be accepted in one tap', (tester) async {
      final api = FakeApi()..responses['getSavings'] = _savings();
      await _open(tester, SortAccountsScreen(api: api));
      await tester.tap(find.byKey(const ValueKey('accept-h:2')));
      await tester.pumpAndSettle();
      expect(api.investCalls.single, {'tag': 1, 'ticker': 'SGOV', 'group': 'cash', 'kind': 'T-bills'});
    });

    testWidgets('a hidden item is listed so it can be shown again, and Reset clears a tag', (tester) async {
      final api = FakeApi()..responses['getSavings'] = _savings(hidden: [_item('h:9', 'Old fund', 10, 'hidden', ticker: 'OLD', source: 'tag')]);
      await _open(tester, SortAccountsScreen(api: api));
      expect(find.byKey(const ValueKey('sort-h:9')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('tag-clear-h:9')));
      await tester.pumpAndSettle();
      expect(api.investCalls.single['group'], isNull);
    });

    testWidgets('the rule for new holdings saves', (tester) async {
      final api = FakeApi()..responses['getSavings'] = _savings();
      await _open(tester, SortAccountsScreen(api: api));
      await tester.tap(find.byKey(const ValueKey('rule-cash')));
      await tester.pumpAndSettle();
      expect(api.investCalls.single, {'rule': 'cash'});
    });

    testWidgets('a failed save says so', (tester) async {
      final api = FakeApi()..responses['getSavings'] = _savings()..failing.add('setInvestTag');
      await _open(tester, SortAccountsScreen(api: api));
      await tester.tap(find.byKey(const ValueKey('tag-hidden-h:1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('sort-action-error')), findsOneWidget);
    });
  });

  group('Money flow', () {
    Map<String, dynamic> flow() => {
          'moved': {'year': 2026, 'amount': 5000, 'count': 1}, 'invested': 3000, 'still_cash': 2000,
          'transfers': [
            {'link_id': 3, 'date': '2026-11-02', 'amount': 5000, 'from_account': 'Chase Checking', 'to_account': 'Fidelity', 'bought': [{'ticker': 'NVDA', 'date': '2026-11-05', 'amount': 3000}], 'left': 2000}
          ],
          'suggestions': [
            {'deposit': {'inv_txn_id': 11, 'amount': 700, 'date': '2026-12-01', 'account_name': 'Fidelity'}, 'txn': {'id': 21, 'date': '2026-11-29', 'account_name': 'Chase Checking', 'description': 'WIRE 99'}, 'days': 2}
          ],
          'between_banks': [
            {'out': {'id': 31, 'amount': -300, 'date': '2026-11-10', 'account_name': 'Checking'}, 'in': {'id': 32, 'amount': 300, 'date': '2026-11-11', 'account_name': 'Ally'}, 'days': 1}
          ],
          'unmatched_deposits': [
            {'inv_txn_id': 12, 'amount': 1234, 'date': '2026-10-01', 'account_name': 'Fidelity'}
          ],
        };

    testWidgets('shows moved, invested and still cash, what each move bought, and what is left', (tester) async {
      await _open(tester, MoneyFlowScreen(api: FakeApi()..responses['getMoneyFlow'] = flow()));
      expect(_text(tester, 'flow-moved'), r'$5,000.00');
      expect(_text(tester, 'flow-invested'), r'$3,000.00');
      expect(_text(tester, 'flow-cash'), r'$2,000.00');
      expect(find.textContaining('Bought NVDA \$3,000.00'), findsOneWidget);
      expect(_text(tester, 'left-3'), r'$2,000.00 still cash');
      expect(find.byKey(const ValueKey('unmatched-12')), findsOneWidget);
    });

    testWidgets('confirming a suggestion sends both ids; rejecting sends the pair', (tester) async {
      final api = FakeApi()..responses['getMoneyFlow'] = flow();
      await _open(tester, MoneyFlowScreen(api: api));
      await tester.tap(find.byKey(const ValueKey('confirm-11')));
      await tester.pumpAndSettle();
      expect(api.investCalls.single, {'confirm': 21, 'deposit': 11});
      await tester.tap(find.byKey(const ValueKey('reject-11')));
      await tester.pumpAndSettle();
      expect(api.investCalls.last, {'reject': 21, 'in': null, 'deposit': 11});
    });

    testWidgets('bank to bank pairs confirm and reject; a move can be unlinked', (tester) async {
      final api = FakeApi()..responses['getMoneyFlow'] = flow();
      await _open(tester, MoneyFlowScreen(api: api));
      await tester.tap(find.byKey(const ValueKey('bank-confirm-31')));
      await tester.pumpAndSettle();
      expect(api.investCalls.last, {'confirmBank': 31, 'in': 32});
      await tester.tap(find.byKey(const ValueKey('bank-reject-31')));
      await tester.pumpAndSettle();
      expect(api.investCalls.last, {'reject': 31, 'in': 32, 'deposit': null});
      await tester.tap(find.byKey(const ValueKey('unlink-3')));
      await tester.pumpAndSettle();
      expect(api.investCalls.last, {'unlink': 3});
    });

    testWidgets('nothing confirmed says what will happen; a failed action says so', (tester) async {
      final api = FakeApi()..responses['getMoneyFlow'] = {...flow(), 'transfers': [], 'between_banks': [], 'unmatched_deposits': []}..failing.add('confirmBrokerageTransfer');
      await _open(tester, MoneyFlowScreen(api: api));
      expect(find.byKey(const ValueKey('flow-empty')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('confirm-11')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('flow-action-error')), findsOneWidget);
    });
  });

  group('Retirement', () {
    Map<String, dynamic> ret({bool needs = false, String period = 'y2026'}) => {
          'period': period, 'years': [2026, 2025], 'total_balance': 124241, 'incomplete': needs ? 1 : 0,
          'totals': {'started': 100000, 'put_in': 7500, 'converted': 0, 'growth': 16741, 'growth_pct': 15.6},
          'accounts': [
            if (!needs)
              {'account_id': 4, 'name': '401k', 'type': '401k', 'balance': 108185, 'started': 80000, 'put_in': 7500, 'converted': 0, 'growth': 20685, 'growth_pct': 23.6, 'data_from': '2025-10-01', 'partial': false, 'needs': [], 'typed': {'start_balance': 80000}}
            else
              {'account_id': 5, 'name': 'Roth IRA', 'type': 'Roth IRA', 'balance': 16056, 'started': null, 'put_in': 0, 'converted': 0, 'growth': null, 'growth_pct': null, 'data_from': '2026-04-13', 'partial': true, 'needs': ['start_balance'], 'typed': {}},
          ],
        };

    testWidgets('shows the balance, what was put in and the growth with its percentage', (tester) async {
      await _open(tester, RetirementView(api: FakeApi()..responses['getRetirement'] = ret()));
      expect(_text(tester, 'ret-balance'), r'$124,241.00');
      expect(_text(tester, 'ret-growth'), r'+$16,741.00 (15.6%)');
      expect(_text(tester, 'ret-putin-4'), r'$7,500.00');
      expect(_text(tester, 'ret-from-4'), 'Plaid data from 2025-10-01');
      expect(find.byKey(const ValueKey('ret-partial-4')), findsNothing);
    });

    testWidgets('with no account complete, the totals are unknown rather than zero', (tester) async {
      await _open(tester, RetirementView(api: FakeApi()..responses['getRetirement'] = ret(needs: true)));
      expect(_text(tester, 'ret-put'), '—');
      expect(_text(tester, 'ret-growth'), '—');
    });

    testWidgets('an account with no start balance asks for it instead of showing a made-up number, and the sheet saves what is typed', (tester) async {
      final api = FakeApi()..responses['getRetirement'] = ret(needs: true);
      await _open(tester, RetirementView(api: api));
      expect(find.byKey(const ValueKey('ret-needs-5')), findsOneWidget);
      expect(find.byKey(const ValueKey('ret-partial-5')), findsOneWidget);
      expect(find.byKey(const ValueKey('ret-incomplete')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('ret-type-5')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('anchor-start')), '12,500.50');
      await tester.enterText(find.byKey(const ValueKey('anchor-put')), '7000');
      await tester.tap(find.byKey(const ValueKey('anchor-save')));
      await tester.pumpAndSettle();
      expect(api.investCalls.single, {'anchor': 5, 'year': 2026, 'start': 12500.5, 'contributions': 7000.0, 'clear': <String>[]});
    });

    testWidgets('a past year also asks for the closing balance and saves it as next year\'s starting balance', (tester) async {
      final api = FakeApi()
        ..responses['getRetirement'] = ret(needs: true)
        ..responses['getRetirement:y2025'] = {...ret(needs: true, period: 'y2025')};
      await _open(tester, RetirementView(api: api));
      await tester.tap(find.byKey(const ValueKey('period-y2025')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ret-type-5')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('anchor-end')), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('anchor-start')), '10000');
      await tester.enterText(find.byKey(const ValueKey('anchor-end')), '15000');
      await tester.tap(find.byKey(const ValueKey('anchor-save')));
      await tester.pumpAndSettle();
      expect(api.investCalls.map((c) => [c['year'], c['start']]).toList(), [[2025, 10000.0], [2026, 15000.0]]);
    });

    testWidgets('switching the period asks the server for it', (tester) async {
      final api = FakeApi()..responses['getRetirement'] = ret();
      await _open(tester, RetirementView(api: api));
      await tester.tap(find.byKey(const ValueKey('period-l')));
      await tester.pumpAndSettle();
      expect(api.calls, contains('getRetirement:l'));
    });

    testWidgets('empty and failed loads say what to do', (tester) async {
      await _open(tester, RetirementView(api: FakeApi()..responses['getRetirement'] = {'period': 'y2026', 'years': [2026], 'total_balance': 0, 'incomplete': 0, 'totals': {}, 'accounts': []}));
      expect(find.byKey(const ValueKey('ret-empty')), findsOneWidget);
      await _open(tester, RetirementView(api: FakeApi()..failing.add('getRetirement')));
      expect(find.byKey(const ValueKey('ret-error')), findsOneWidget);
    });
  });

  testWidgets('the hub opens on Savings and switches to Retirement', (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 2600 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final api = FakeApi()
      ..responses['getInvestSections'] = {'savings': true, 'retirement': true}
      ..responses['getSavings'] = _savings()
      ..responses['getRetirement'] = {'period': 'y2026', 'years': [2026], 'total_balance': 1, 'incomplete': 0, 'totals': {}, 'accounts': []};
    await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: InvestHubScreen(api: api)));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('view-savings')), findsOneWidget);
    await tester.tap(find.text('Retirement'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('view-retirement')), findsOneWidget);
  });

  testWidgets('the hub offers only the sections the ledger has', (tester) async {
    final api = FakeApi()
      ..responses['getInvestSections'] = {'savings': false, 'retirement': true}
      ..responses['getRetirement'] = {'period': 'y2026', 'years': [2026], 'total_balance': 1, 'incomplete': 0, 'totals': {}, 'accounts': []};
    await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: InvestHubScreen(api: api)));
    await tester.pumpAndSettle();
    expect(find.text('Savings'), findsNothing);
    expect(find.byKey(const ValueKey('view-retirement')), findsOneWidget);
    expect(find.text('All accounts'), findsOneWidget);
  });
}
