import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/dashboard_overview.dart';

import '../helpers/fake_api.dart';
import '../helpers/fonts.dart';

Map<String, dynamic> _layout({bool isDefault = true, List<Map<String, dynamic>>? widgets}) => {
      'is_default': isDefault,
      'widgets': widgets ??
          [
            {'id': 'goals', 'size': 'full', 'hidden': false},
            {'id': 'runway', 'size': 'half', 'hidden': false},
            {'id': 'savings', 'size': 'half', 'hidden': false},
            {'id': 'budget', 'size': 'full', 'hidden': true},
            {'id': 'invest', 'size': 'full', 'hidden': true},
          ],
    };

FakeApi _api({Map<String, dynamic>? layout}) {
  final api = FakeApi();
  api.responses['getDashboardLayout'] = layout ?? _layout();
  api.responses['getDashboardOverview'] = {
    'cash_flow': {
      'months': [for (var m = 5; m <= 10; m++) {'month': '2026-${m.toString().padLeft(2, '0')}', 'income': 8000.0, 'expense': 5000.0}],
      'last_30': {'income': 8240.0, 'expense': 5120.0, 'net': 3120.0, 'savings_rate': 37.9},
      'avg_monthly_spend': 2240.0,
    },
    'runway': {'months': 4.2, 'bucket_name': 'Emergency fund', 'balance': 9400.0},
    'spending': [],
    'attention': {'uncategorized_count': 0, 'stale_accounts': [], 'plaid_problems': []},
  };
  api.responses['getBudgets'] = {
    'month': 'October',
    'total_spent': 1240.0,
    'total_budgeted': 5200.0,
    'budget_categories': [],
  };
  api.responses['getInvestments'] = [
    {'name': '401k', 'current_value': 74310.0, 'period_gain': 3000.0, 'period_start_value': 60000.0},
    {'name': 'Roth', 'current_value': 20000.0, 'period_gain': 1000.0, 'period_start_value': 18000.0},
  ];
  return api;
}

/// An API whose overview request waits until the test lets it through, to see the loading state.
class _SlowApi extends FakeApi {
  final FakeApi inner;
  final release = Completer<void>();
  _SlowApi(this.inner);
  @override
  Future<Map<String, dynamic>> getDashboardLayout() => inner.getDashboardLayout();
  @override
  Future<Map<String, dynamic>> getDashboardOverview() async {
    await release.future;
    return inner.getDashboardOverview();
  }
}

final _goal = {
  'id': 1,
  'name': 'House down payment',
  'status': 'active',
  'balance': 15000.0,
  'target_amount': 60000.0,
  'pace': {'pace': 'behind', 'progress_pct': 25.0, 'needed_per_month': 1672.0},
};

Widget _host(FakeApi api, {List<dynamic>? buckets, void Function(Map<String, dynamic>)? onOpenGoal, Future<void> Function()? onRefresh}) =>
    MaterialApp(
      theme: AppTheme.darkTheme,
      home: Scaffold(
        body: DashboardOverview(
          api: api,
          buckets: buckets ?? [_goal],
          netWorthHistory: const [],
          netWorthBreakdown: null,
          netWorthRange: '6M',
          onNetWorthRange: (_) {},
          onOpenGoal: onOpenGoal ?? (_) {},
          onRefresh: onRefresh,
          now: DateTime(2026, 10, 5),
        ),
      ),
    );

Future<void> _open(WidgetTester tester, FakeApi api, {List<dynamic>? buckets, void Function(Map<String, dynamic>)? onOpenGoal}) async {
  tester.view.physicalSize = const Size(390 * 3, 1400 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(_host(api, buckets: buckets, onOpenGoal: onOpenGoal));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadAppFonts);

  group('viewing', () {
    testWidgets('shows the visible widgets in the saved order and none of the hidden ones', (tester) async {
      final api = _api();
      await _open(tester, api);
      expect(find.text('Goals'), findsOneWidget);
      expect(find.text('Runway'), findsOneWidget);
      expect(find.text('Savings rate'), findsOneWidget);
      expect(find.textContaining('Budget'), findsNothing);
      expect(find.text('Investments'), findsNothing);
      expect(tester.getTopLeft(find.text('Goals')).dy, lessThan(tester.getTopLeft(find.text('Runway')).dy));
    });

    testWidgets('says it is the MoneyMan default layout until the member customizes it', (tester) async {
      await _open(tester, _api());
      expect(find.text('MoneyMan default layout'), findsOneWidget);
    });

    testWidgets('says it is the member\'s own layout once customized', (tester) async {
      await _open(tester, _api(layout: _layout(isDefault: false)));
      expect(find.text('Your custom layout · only you see it'), findsOneWidget);
    });

    testWidgets('two half-size widgets sit side by side', (tester) async {
      await _open(tester, _api());
      final runway = tester.getTopLeft(find.text('Runway'));
      final savings = tester.getTopLeft(find.text('Savings rate'));
      expect(runway.dy, closeTo(savings.dy, 1));
      expect(savings.dx, greaterThan(runway.dx + 100));
    });

    testWidgets('a lone half-size widget takes half the width, not all of it', (tester) async {
      final layout = _layout(widgets: [
        {'id': 'runway', 'size': 'half', 'hidden': false},
        {'id': 'goals', 'size': 'full', 'hidden': false},
      ]);
      await _open(tester, _api(layout: layout));
      final card = tester.getSize(find.ancestor(of: find.text('Runway'), matching: find.byType(Container)).first);
      expect(card.width, lessThan(200));
    });

    testWidgets('loads only the data the visible widgets need, once, and shares one request', (tester) async {
      final api = _api();
      await _open(tester, api);
      expect(api.count('getDashboardOverview'), 1); // runway and savings share it
      expect(api.count('getBudgets'), 0); // hidden
      expect(api.count('getInvestments'), 0); // hidden
    });

    testWidgets('the numbers from the server appear in the cards', (tester) async {
      await _open(tester, _api());
      expect(find.textContaining('4.2'), findsOneWidget);
      expect(find.text('38%'), findsOneWidget);
      expect(find.text('House down payment'), findsOneWidget);
    });

    testWidgets('tapping a goal opens it', (tester) async {
      Map<String, dynamic>? opened;
      await _open(tester, _api(), onOpenGoal: (g) => opened = g);
      await tester.tap(find.text('House down payment'));
      expect(opened?['id'], 1);
    });

    testWidgets('when the layout cannot be loaded the default is used, the member is told, and the page still works', (tester) async {
      final api = _api()..failing.add('getDashboardLayout');
      await _open(tester, api);
      expect(find.text('Could not load your layout. Showing the default.'), findsOneWidget);
      expect(find.text('Runway'), findsOneWidget);
      expect(find.text('Net worth trend'), findsNothing); // no history, so the chart section stays quiet, but nothing crashed
      expect(tester.takeException(), isNull);
    });

    testWidgets('a widget whose data fails shows a message while the others still load', (tester) async {
      final api = _api()..failing.add('getDashboardOverview');
      await _open(tester, api);
      expect(find.textContaining('Could not load this right now'), findsNWidgets(2)); // runway and savings
      expect(find.text('House down payment'), findsOneWidget);
    });

    testWidgets('while data is loading a card shows its title and a progress bar', (tester) async {
      final api = _SlowApi(_api());
      await tester.pumpWidget(_host(api));
      await tester.pump();
      await tester.pump(); // the layout has answered; the overview request is still in flight
      expect(find.text('Emergency runway'), findsOneWidget); // the card's title while it loads
      expect(find.byType(LinearProgressIndicator), findsWidgets);
      api.release.complete();
      await tester.pumpAndSettle();
      expect(find.textContaining('4.2'), findsOneWidget);
    });
  });

  group('customizing', () {
    testWidgets('Customize shows each visible widget with a handle, and the hidden ones to add', (tester) async {
      await _open(tester, _api());
      await tester.tap(find.byKey(const ValueKey('overview-customize')));
      await tester.pumpAndSettle();
      expect(find.text('Customizing your dashboard'), findsOneWidget);
      expect(find.byKey(const ValueKey('grip-goals')), findsOneWidget);
      expect(find.byKey(const ValueKey('grip-runway')), findsOneWidget);
      expect(find.byKey(const ValueKey('add-budget')), findsOneWidget);
      expect(find.byKey(const ValueKey('add-invest')), findsOneWidget);
      expect(find.byKey(const ValueKey('size-runway')), findsOneWidget);
      expect(find.byKey(const ValueKey('size-goals')), findsNothing); // goals only comes in one size
    });

    testWidgets('hiding a widget moves it to the add list; Done saves the layout and returns to the view', (tester) async {
      final api = _api();
      await _open(tester, api);
      await tester.tap(find.byKey(const ValueKey('overview-customize')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('hide-savings')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('grip-savings')), findsNothing);
      expect(find.byKey(const ValueKey('add-savings')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('overview-done')));
      await tester.pumpAndSettle();
      expect(api.count('saveDashboardLayout'), 1);
      final saved = (api.savedLayout!['widgets'] as List).cast<Map<String, dynamic>>();
      expect(saved.firstWhere((w) => w['id'] == 'savings')['hidden'], true);
      expect(saved.firstWhere((w) => w['id'] == 'goals')['hidden'], false);
      expect(find.text('Your custom layout · only you see it'), findsOneWidget);
      expect(find.text('Savings rate'), findsNothing);
      expect(find.text('Layout saved'), findsOneWidget);
    });

    testWidgets('adding a hidden widget shows it, and loads its data', (tester) async {
      final api = _api();
      await _open(tester, api);
      await tester.tap(find.byKey(const ValueKey('overview-customize')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('add-invest')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('grip-invest')), findsOneWidget);
      expect(api.count('getInvestments'), 1);
      await tester.tap(find.byKey(const ValueKey('overview-done')));
      await tester.pumpAndSettle();
      expect(find.text('Investments'), findsOneWidget);
      expect(find.text('\$94,310'), findsOneWidget); // 74,310 + 20,000
    });

    testWidgets('resizing flips a widget between half and wide', (tester) async {
      final api = _api();
      await _open(tester, api);
      await tester.tap(find.byKey(const ValueKey('overview-customize')));
      await tester.pumpAndSettle();
      expect(find.text('Half'), findsNWidgets(2));
      await tester.tap(find.byKey(const ValueKey('size-runway')));
      await tester.pumpAndSettle();
      expect(find.text('Wide'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('overview-done')));
      await tester.pumpAndSettle();
      final saved = (api.savedLayout!['widgets'] as List).cast<Map<String, dynamic>>();
      expect(saved.firstWhere((w) => w['id'] == 'runway')['size'], 'full');
    });

    testWidgets('dragging a handle reorders the widgets', (tester) async {
      final api = _api();
      await _open(tester, api);
      await tester.tap(find.byKey(const ValueKey('overview-customize')));
      await tester.pumpAndSettle();
      final grip = find.byKey(const ValueKey('grip-savings'));
      final dy = tester.getCenter(find.byKey(const ValueKey('grip-goals'))).dy - tester.getCenter(grip).dy - 20;
      await tester.timedDrag(grip, Offset(0, dy), const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('overview-done')));
      await tester.pumpAndSettle();
      final order = (api.savedLayout!['widgets'] as List).cast<Map<String, dynamic>>().where((w) => w['hidden'] == false).map((w) => w['id']).toList();
      expect(order.indexOf('savings'), lessThan(order.indexOf('goals')));
    });

    testWidgets('Cancel throws the changes away without saving', (tester) async {
      final api = _api();
      await _open(tester, api);
      await tester.tap(find.byKey(const ValueKey('overview-customize')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('hide-goals')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(api.count('saveDashboardLayout'), 0);
      expect(find.text('Goals'), findsOneWidget);
    });

    testWidgets('a failed save keeps the member in customize mode and says so', (tester) async {
      final api = _api()..failing.add('saveDashboardLayout');
      await _open(tester, api);
      await tester.tap(find.byKey(const ValueKey('overview-customize')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('hide-goals')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('overview-done')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Could not save the layout'), findsOneWidget);
      expect(find.text('Customizing your dashboard'), findsOneWidget);
    });

    testWidgets('reset asks first, then returns to the default', (tester) async {
      final api = _api(layout: _layout(isDefault: false));
      api.responses['resetDashboardLayout'] = _layout();
      await _open(tester, api);
      await tester.tap(find.byKey(const ValueKey('overview-customize')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('overview-reset')));
      await tester.tap(find.byKey(const ValueKey('overview-reset')));
      await tester.pumpAndSettle();
      expect(find.text('Reset to the MoneyMan default?'), findsOneWidget);
      expect(api.count('resetDashboardLayout'), 0);
      await tester.tap(find.text('Reset layout'));
      await tester.pumpAndSettle();
      expect(api.count('resetDashboardLayout'), 1);
      expect(find.text('MoneyMan default layout'), findsOneWidget);
    });

    testWidgets('cancelling the reset prompt changes nothing', (tester) async {
      final api = _api();
      await _open(tester, api);
      await tester.tap(find.byKey(const ValueKey('overview-customize')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('overview-reset')));
      await tester.tap(find.byKey(const ValueKey('overview-reset')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel').last);
      await tester.pumpAndSettle();
      expect(api.count('resetDashboardLayout'), 0);
    });

    testWidgets('with every widget hidden the view says how to bring them back', (tester) async {
      final layout = _layout(widgets: [
        {'id': 'goals', 'size': 'full', 'hidden': true},
        {'id': 'runway', 'size': 'half', 'hidden': true},
      ]);
      await _open(tester, _api(layout: layout));
      expect(find.textContaining('Every widget is hidden'), findsOneWidget);
    });
  });
}
