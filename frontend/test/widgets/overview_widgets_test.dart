import 'package:flutter/material.dart';
import 'package:frontend/widgets/donut_ring.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/overview/overview_widgets.dart';

import '../helpers/fonts.dart';

Widget _host(Widget child, {double width = 360}) => MaterialApp(
      theme: AppTheme.darkTheme,
      home: Scaffold(body: SingleChildScrollView(child: Center(child: SizedBox(width: width, child: child)))),
    );

Map<String, dynamic> goal(String name, String pace,
        {double balance = 1000, double target = 5000, double? needed, String status = 'active', double? expected, String? color}) =>
    {
      'id': name.hashCode,
      'name': name,
      'status': status,
      'balance': balance,
      'target_amount': target,
      'color': color,
      'pace': {
        'pace': pace,
        'progress_pct': balance / target * 100,
        'needed_per_month': needed,
        'expected_amount': expected,
      },
    };

void main() {
  setUpAll(loadAppFonts);
  final now = DateTime(2026, 10, 5);

  group('goalsForOverview', () {
    test('behind and past due come first, then on track, ahead, and goals with no date', () {
      final out = goalsForOverview([
        goal('Ahead', 'ahead'),
        goal('NoDate', 'no_date'),
        goal('Behind', 'behind'),
        goal('OnTrack', 'on_track'),
        goal('Late', 'past_due'),
      ], limit: 10);
      expect(out.map((g) => g['name']), ['Late', 'Behind', 'OnTrack', 'Ahead', 'NoDate']);
    });

    test('leaves out archived and completed goals and goals with no target', () {
      final out = goalsForOverview([
        goal('Archived', 'on_track', status: 'archived'),
        goal('Done', 'complete', status: 'completed'),
        goal('Live', 'behind'),
        {'name': 'Plain', 'status': 'active', 'balance': 5, 'pace': {'pace': 'no_target'}},
      ]);
      expect(out.map((g) => g['name']), ['Live']);
    });

    test('shows at most three by default', () {
      expect(goalsForOverview([for (var i = 0; i < 6; i++) goal('G$i', 'behind')]).length, 3);
    });
  });

  group('GoalsCard', () {
    testWidgets('shows each goal with its status, amounts and monthly need', (tester) async {
      await tester.pumpWidget(_host(GoalsCard(
        buckets: [goal('House', 'behind', balance: 15000, target: 60000, needed: 1672, expected: 20000)],
        onOpen: (_) {},
      )));
      expect(find.text('House'), findsOneWidget);
      expect(find.text('Behind'), findsOneWidget);
      expect(find.text('\$15,000 of \$60,000'), findsOneWidget);
      expect(find.text('\$1,672/mo needed'), findsOneWidget);
      // v0.13.0: MoneyMan's donut (the share saved in the middle), not a bar
      final ring = tester.widget<DonutRing>(find.byType(DonutRing));
      expect(ring.marker, closeTo(20000 / 60000, 1e-9));
      expect(find.text('25%'), findsOneWidget);
    });

    testWidgets('a goal with no date has no pace marker', (tester) async {
      await tester.pumpWidget(_host(GoalsCard(buckets: [goal('Laptop', 'no_date')], onOpen: (_) {})));
      expect(tester.widget<DonutRing>(find.byType(DonutRing)).marker, isNull);
    });

    testWidgets('tapping a goal opens it', (tester) async {
      Map<String, dynamic>? opened;
      await tester.pumpWidget(_host(GoalsCard(buckets: [goal('House', 'behind')], onOpen: (g) => opened = g)));
      await tester.tap(find.text('House'));
      expect(opened?['name'], 'House');
    });

    testWidgets('with no goals it says how to get one', (tester) async {
      await tester.pumpWidget(_host(GoalsCard(buckets: const [], onOpen: (_) {})));
      expect(find.textContaining('target amount and date'), findsOneWidget);
    });

    testWidgets('the See all link calls back', (tester) async {
      var tapped = false;
      await tester.pumpWidget(_host(GoalsCard(buckets: [goal('A', 'behind')], onOpen: (_) {}, onSeeAll: () => tapped = true)));
      await tester.tap(find.text('All goals ›'));
      expect(tapped, isTrue);
    });
  });

  group('upcoming', () {
    final expense = [
      {'merchant': 'Netflix', 'average_amount': 15.49, 'next_expected': '2026-10-07'},
      {'merchant': 'Car insurance', 'average_amount': 148.0, 'next_expected': '2026-10-12'},
      {'merchant': 'Gym', 'average_amount': 39.0, 'next_expected': '2026-10-30'}, // too far
      {'merchant': 'Old', 'average_amount': 9.0, 'next_expected': '2026-10-01'}, // already past
      {'merchant': 'Broken', 'average_amount': 9.0, 'next_expected': 'soon'},
    ];
    final income = [
      {'merchant': 'Paycheck', 'average_amount': 2060.0, 'next_expected': '2026-10-15'},
    ];

    test('keeps what is due in the next two weeks, soonest first, bills negative and income positive', () {
      final items = upcomingItems(expense, income, now: now);
      expect(items.map((i) => i.name), ['Netflix', 'Car insurance', 'Paycheck']);
      expect(items.map((i) => i.amount), [-15.49, -148.0, 2060.0]);
    });

    testWidgets('totals the bills due in the next 7 days and lists the rows', (tester) async {
      await tester.pumpWidget(_host(UpcomingCard(items: upcomingItems(expense, income, now: now), now: now)));
      expect(find.text('Next 7 days: −\$163 in bills'), findsOneWidget); // 15.49 + 148 (Oct 12 is day 7)
      expect(find.text('Netflix'), findsOneWidget);
      expect(find.text('+\$2,060.00'), findsOneWidget);
      expect(find.text('−\$15.49'), findsOneWidget);
    });

    testWidgets('empty state', (tester) async {
      await tester.pumpWidget(_host(UpcomingCard(items: const [], now: now)));
      expect(find.textContaining('repeat'), findsOneWidget);
    });
  });

  group('BudgetCard', () {
    Map<String, dynamic> row(String name, double spent, double? limit, String? status) =>
        {'name': name, 'spent': spent, 'monthly_limit': limit, 'pct': limit == null ? null : spent / limit * 100, 'status': status};

    testWidgets('a category over its limit is a plain "Over" once the overall budget is blown too', (tester) async {
      await tester.pumpWidget(_host(BudgetCard(
        now: now,
        budgets: {
          'month': 'October',
          'total_spent': 5400.0,
          'total_budgeted': 5200.0,
          'budget_categories': [row('Doordash', 96, 80, 'over'), row('Groceries', 412, 800, 'ok')],
        },
      )));
      expect(find.text('Over'), findsOneWidget);
      expect(find.text('Over, covered'), findsNothing);
      expect(find.textContaining('Over budget by'), findsOneWidget);
      expect(find.textContaining('a little fast'), findsNothing);
    });

    testWidgets('shows spent of budgeted, the month position, a pace note and the closest categories first', (tester) async {
      await tester.pumpWidget(_host(BudgetCard(
        now: now,
        budgets: {
          'month': 'October',
          'total_spent': 1240.0,
          'total_budgeted': 5200.0,
          'budget_categories': [
            row('Groceries', 412, 800, 'ok'),
            row('Doordash', 96, 80, 'over'),
            row('Shopping', 220, 250, 'warning'),
            row('No limit', 50, null, null),
          ],
        },
      )));
      expect(find.text('Budget · October'), findsOneWidget);
      expect(find.textContaining('\$1,240'), findsOneWidget);
      expect(find.textContaining('of \$5,200'), findsOneWidget);
      expect(find.text('Day 5 of 31'), findsOneWidget);
      expect(find.textContaining('Spending a little fast'), findsOneWidget);
      // $1,240 of $5,200 is within the overall budget, so Doordash being over its own $80 is covered by the rest, not an overspend
      expect(find.text('Over, covered'), findsOneWidget);
      expect(find.text('Over'), findsNothing);
      expect(find.text('Close'), findsOneWidget);
      expect(find.text('No limit'), findsNothing); // a category without a limit is not a budget row
      final order = ['Doordash', 'Shopping', 'Groceries'].map((n) => tester.getTopLeft(find.text(n)).dy).toList();
      expect(order, [...order]..sort());
    });

    testWidgets('says under pace and on pace in the right situations', (tester) async {
      await tester.pumpWidget(_host(BudgetCard(now: now, budgets: {'month': 'October', 'total_spent': 100.0, 'total_budgeted': 5200.0, 'budget_categories': []})));
      expect(find.textContaining('Under pace'), findsOneWidget);
      await tester.pumpWidget(_host(BudgetCard(now: now, budgets: {'month': 'October', 'total_spent': 840.0, 'total_budgeted': 5200.0, 'budget_categories': []})));
      expect(find.textContaining('About where you should be'), findsOneWidget);
    });

    testWidgets('with nothing budgeted it says how to start', (tester) async {
      await tester.pumpWidget(_host(BudgetCard(now: now, budgets: {'month': 'October', 'total_spent': 0.0, 'total_budgeted': 0.0, 'budget_categories': []})));
      expect(find.textContaining('monthly limit'), findsOneWidget);
    });
  });

  group('CashFlowCard', () {
    final flow = {
      'last_30': {'income': 8240.0, 'expense': 5120.0, 'net': 3120.0, 'savings_rate': 37.9},
      'months': [
        for (var m = 5; m <= 10; m++) {'month': '2026-${m.toString().padLeft(2, '0')}', 'income': 8000.0, 'expense': 5000.0 + m * 10},
      ],
    };

    testWidgets('shows income, spending and what is left', (tester) async {
      await tester.pumpWidget(_host(CashFlowCard(cashFlow: flow)));
      expect(find.text('+\$8,240'), findsOneWidget);
      expect(find.text('−\$5,120'), findsOneWidget);
      expect(find.text('\$3,120'), findsOneWidget);
      expect(find.text('Oct'), findsOneWidget);
    });

    testWidgets('a negative month is shown in red', (tester) async {
      await tester.pumpWidget(_host(CashFlowCard(cashFlow: {
        'last_30': {'income': 100.0, 'expense': 300.0},
        'months': flow['months'],
      })));
      final text = tester.widget<Text>(find.text('−\$200'));
      expect(text.style?.color, AppTheme.red);
    });

    testWidgets('with no activity it explains itself', (tester) async {
      await tester.pumpWidget(_host(CashFlowCard(cashFlow: {
        'last_30': {'income': 0.0, 'expense': 0.0},
        'months': [{'month': '2026-10', 'income': 0.0, 'expense': 0.0}],
      })));
      expect(find.textContaining('once transactions'), findsOneWidget);
    });
  });

  group('runway and savings rate', () {
    testWidgets('runway shows months and where it comes from', (tester) async {
      await tester.pumpWidget(_host(const RunwayCard(runway: {'months': 4.2, 'bucket_name': 'Emergency fund', 'balance': 9400.0})));
      expect(find.textContaining('4.2'), findsOneWidget);
      expect(find.textContaining('Emergency fund'), findsOneWidget);
    });

    testWidgets('without an emergency fund it says how to get one', (tester) async {
      await tester.pumpWidget(_host(const RunwayCard(runway: null)));
      expect(find.textContaining('Emergency fund'), findsOneWidget);
    });

    testWidgets('savings rate is rounded to a whole percent', (tester) async {
      await tester.pumpWidget(_host(const SavingsRateCard(lastThirty: {'savings_rate': 37.9})));
      expect(find.text('38%'), findsOneWidget);
    });

    testWidgets('without income there is no rate', (tester) async {
      await tester.pumpWidget(_host(const SavingsRateCard(lastThirty: {'savings_rate': null})));
      expect(find.textContaining('income'), findsOneWidget);
    });

    testWidgets('half-width cards do not overflow on a narrow phone', (tester) async {
      for (final w in [const RunwayCard(runway: {'months': 12.8, 'bucket_name': 'Emergency fund with a very long name indeed'}),
        const SavingsRateCard(lastThirty: {'savings_rate': 100.0}),
        TripsCard(trip: {'name': 'A trip to somewhere very far away', 'start_date': '2026-10-12', 'end_date': '2026-10-19', 'total_spend': 12345.0},
            linkedBucket: {'name': 'Travel', 'balance': 123456.0}, now: now, half: true)]) {
        await tester.pumpWidget(_host(w, width: 160));
        expect(tester.takeException(), isNull);
      }
    });
  });

  group('SpendingCard', () {
    testWidgets('shows each category with its change against the month before', (tester) async {
      await tester.pumpWidget(_host(const SpendingCard(rows: [
        {'category_name': 'Groceries', 'amount': 1420.0, 'delta_pct': 8.0, 'color': '#10B981'},
        {'category_name': 'Eating Out', 'amount': 960.0, 'delta_pct': -12.0, 'color': null},
        {'category_name': 'New thing', 'amount': 80.0, 'delta_pct': null, 'color': '#zzzzzz'},
      ])));
      expect(find.text('▲ 8%'), findsOneWidget);
      expect(find.text('▼ 12%'), findsOneWidget);
      expect(find.text('\$1,420'), findsOneWidget);
      expect(find.textContaining('▲ null'), findsNothing);
    });

    testWidgets('empty state', (tester) async {
      await tester.pumpWidget(_host(const SpendingCard(rows: [])));
      expect(find.textContaining('once you have expenses'), findsOneWidget);
    });
  });

  group('RecentCard', () {
    testWidgets('shows description, category and card, with signed amounts, at most five', (tester) async {
      final txs = [
        for (var i = 0; i < 7; i++)
          {'description': 'Shop $i', 'category_name': 'Groceries', 'account_name': 'Sapphire', 'amount': -10.0 - i},
        {'description': 'Payroll', 'category_name': 'Paycheck', 'account_name': 'Checking', 'amount': 2060.0},
      ];
      await tester.pumpWidget(_host(RecentCard(transactions: txs)));
      expect(find.text('Shop 0'), findsOneWidget);
      expect(find.text('Shop 4'), findsOneWidget);
      expect(find.text('Shop 5'), findsNothing);
      expect(find.text('Groceries · Sapphire'), findsNWidgets(5));
      expect(find.text('−\$10.00'), findsOneWidget);
    });

    testWidgets('income is shown with a plus sign', (tester) async {
      await tester.pumpWidget(_host(RecentCard(transactions: [{'description': 'Payroll', 'amount': 2060.0}])));
      expect(find.text('+\$2,060.00'), findsOneWidget);
    });
  });

  group('InvestCard', () {
    testWidgets('totals value and the change this year across accounts, largest first', (tester) async {
      await tester.pumpWidget(_host(const InvestCard(accounts: [
        {'name': 'Roth', 'current_value': 20000.0, 'period_gain': 1000.0, 'period_start_value': 18000.0},
        {'name': '401k', 'current_value': 74310.0, 'period_gain': 4000.0, 'period_start_value': 66000.0},
      ])));
      expect(find.text('\$94,310'), findsOneWidget);
      expect(find.text('Across 2 accounts'), findsOneWidget);
      expect(find.text('+\$5,000'), findsOneWidget);
      expect(find.text('This year · 6.0%'), findsOneWidget);
      expect(tester.getTopLeft(find.text('401k')).dy, lessThan(tester.getTopLeft(find.text('Roth')).dy));
    });

    testWidgets('a loss is shown in red', (tester) async {
      await tester.pumpWidget(_host(const InvestCard(accounts: [
        {'name': 'A', 'current_value': 900.0, 'period_gain': -100.0, 'period_start_value': 1000.0},
      ])));
      expect(tester.widget<Text>(find.text('−\$100')).style?.color, AppTheme.red);
    });
  });

  group('trips', () {
    final trips = [
      {'name': 'Old', 'start_date': '2026-03-01', 'end_date': '2026-03-09', 'total_spend': 1.0},
      {'name': 'Lisbon', 'start_date': '2026-10-12', 'end_date': '2026-10-19', 'total_spend': 640.0},
      {'name': 'Later', 'start_date': '2027-02-01', 'end_date': '2027-02-09', 'total_spend': 0.0},
    ];

    test('the soonest trip that has not ended is shown', () {
      expect(tripToShow(trips, now)!['name'], 'Lisbon');
    });

    test('with only past trips the most recent is shown; with none, nothing', () {
      expect(tripToShow([trips.first], now)!['name'], 'Old');
      expect(tripToShow(const [], now), isNull);
    });

    testWidgets('full card shows the countdown, spend and what is left in the linked bucket', (tester) async {
      await tester.pumpWidget(_host(TripsCard(trip: trips[1], linkedBucket: {'name': 'Travel', 'balance': 1850.0}, now: now)));
      expect(find.text('Lisbon'), findsOneWidget);
      expect(find.text('Leaves in 7 days'), findsOneWidget);
      expect(find.text('Trip linked'), findsOneWidget);
      expect(find.text('\$640 spent'), findsOneWidget);
      expect(find.text('\$1,850 left in Travel'), findsOneWidget);
    });

    testWidgets('half card leads with what is left to spend', (tester) async {
      await tester.pumpWidget(_host(TripsCard(trip: trips[1], linkedBucket: {'name': 'Travel', 'balance': 1850.0}, now: now, half: true), width: 170));
      expect(find.text('Travel left'), findsOneWidget);
      expect(find.text('\$1,850'), findsOneWidget);
    });

    testWidgets('without a trip it says how to start one', (tester) async {
      await tester.pumpWidget(_host(TripsCard(trip: null, linkedBucket: null, now: now)));
      expect(find.textContaining('Create a trip'), findsOneWidget);
    });
  });

  group('AttentionCard', () {
    testWidgets('lists what needs attention and each action calls back', (tester) async {
      final calls = <String>[];
      await tester.pumpWidget(_host(AttentionCard(
        attention: const {
          'uncategorized_count': 7,
          'stale_accounts': [{'name': '401k', 'days': 34}],
          'plaid_problems': [{'name': 'Chase'}],
        },
        onReview: () => calls.add('review'),
        onUpdateBalances: () => calls.add('update'),
        onFixBank: (p) => calls.add('fix:${p['name']}'),
      )));
      expect(find.text('7 transactions need a decision'), findsOneWidget);
      expect(find.text('401k balance is 34 days old'), findsOneWidget);
      expect(find.text('Chase needs you to sign in again'), findsOneWidget);
      await tester.tap(find.text('Review'));
      await tester.tap(find.text('Update'));
      await tester.tap(find.text('Fix'));
      expect(calls, ['review', 'update', 'fix:Chase']);
    });

    testWidgets('a bank shows its own plain title and the button for what to do, and calls back with the entry', (tester) async {
      final tapped = <Map<String, dynamic>>[];
      await tester.pumpWidget(_host(AttentionCard(
        attention: const {
          'uncategorized_count': 0,
          'stale_accounts': [],
          'plaid_problems': [
            {'item_id': 1, 'name': 'Chase', 'health': 'needs_login', 'title': 'Your bank needs you to sign in again', 'action': 'repair'},
            {'item_id': 2, 'name': 'Ally', 'health': 'revoked', 'title': 'This bank connection was removed', 'action': 'relink'},
            {'item_id': 3, 'name': 'Fidelity', 'health': 'expiring', 'title': 'Your bank access is about to expire', 'action': 'repair'},
          ],
        },
        onFixBank: tapped.add,
      )));
      expect(find.text('Chase needs you to sign in again'), findsOneWidget);
      expect(find.text('Syncing is paused until you sign in'), findsOneWidget);
      expect(find.text('Ally connection was removed'), findsOneWidget);
      expect(find.text('Connect it again; your history is kept'), findsOneWidget);
      expect(find.text('Confirm access before it ends'), findsOneWidget);
      expect(find.text('Fidelity access is about to expire'), findsOneWidget);
      await tester.tap(find.text('Connect'));
      expect(tapped.single['item_id'], 2);
      await tester.tap(find.text('Fix').first);
      expect(tapped.last['item_id'], 1);
    });

    testWidgets('one transaction is singular', (tester) async {
      await tester.pumpWidget(_host(const AttentionCard(attention: {'uncategorized_count': 1})));
      expect(find.text('1 transaction needs a decision'), findsOneWidget);
    });

    testWidgets('all clear', (tester) async {
      await tester.pumpWidget(_host(const AttentionCard(attention: {'uncategorized_count': 0, 'stale_accounts': [], 'plaid_problems': []})));
      expect(find.text('Nothing needs your attention.'), findsOneWidget);
    });
  });
}
