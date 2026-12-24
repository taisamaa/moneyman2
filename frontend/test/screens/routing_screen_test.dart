import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/routing_screen.dart';

import '../helpers/fake_api.dart';
import '../helpers/fonts.dart';

Map<String, dynamic> _rule(int bucket, String name, num value, {String kind = '%', double? monthly, bool active = true}) =>
    {'allocation_id': bucket * 10, 'bucket_id': bucket, 'bucket_name': name, 'kind': kind, 'value': value, 'monthly': monthly, 'active': active};

Map<String, dynamic> _stream(String key, String name, {int? source, double? base = 4120, List<Map<String, dynamic>>? rules, List<Map<String, dynamic>>? inherited, double? left, String status = 'ok', double? pct, double? monthlyAmount}) {
  final r = rules ?? [];
  final routed = r.fold<double>(0, (s, e) => s + ((e['monthly'] as num?)?.toDouble() ?? 0));
  return {
    'key': key,
    'source_id': source,
    'name': name,
    'account_name': 'Checking',
    'income_category_name': 'Paycheck',
    'monthly_amount': monthlyAmount,
    'base_monthly': base,
    'base_known': base != null,
    'deposits_per_month': 2.0,
    'rules': r,
    'inherited_rules': inherited ?? [],
    'routed_monthly': routed,
    'left_monthly': left ?? (base == null ? null : base - routed),
    'routed_pct': pct ?? (base == null || base == 0 ? null : routed / base * 100),
    'status': base == null ? 'unknown' : status,
  };
}

final _issue = {
  'type': 'short',
  'bucket_id': 3,
  'title': 'House is \$226 a month short',
  'detail': 'Sources add \$1,448. It needs \$1,674 to finish by Jan 2029.',
  'gap': 226,
  'options': [
    {'kind': 'raise', 'title': 'Raise Sam paycheck from 15% to 21%', 'detail': 'Adds about \$247 a month.'},
    {'kind': 'raise', 'title': 'Raise Priya paycheck from 12% to 18%', 'detail': 'Adds about \$264 a month.'},
  ],
};

Map<String, dynamic> _routing({List<Map<String, dynamic>>? streams, List<Map<String, dynamic>>? issues}) {
  final s = streams ??
      [
        _stream('source:1', 'Sam paycheck', source: 1, rules: [_rule(1, 'Emergency', 10, monthly: 412), _rule(3, 'House', 15, monthly: 618)]),
        _stream('source:2', 'Priya paycheck', source: 2, base: 4400, rules: [_rule(3, 'House', 12, monthly: 528)]),
      ];
  final base = s.fold<double>(0, (a, e) => a + ((e['base_monthly'] as num?)?.toDouble() ?? 0));
  final routed = s.fold<double>(0, (a, e) => a + (e['routed_monthly'] as num).toDouble());
  return {
    'streams': s,
    'issues': issues ?? [_issue],
    'summary': {'base_monthly': base, 'routed_monthly': routed, 'routed_pct': base == 0 ? null : routed / base * 100},
  };
}

final _buckets = [
  {
    'id': 1,
    'name': 'Emergency',
    'status': 'active',
    'balance': 9400.0,
    'allocations': [
      {'account_name': 'Checking', 'percentage': 10, 'income_source_id': 1},
    ],
    'seeds': [],
  },
  {
    'id': 3,
    'name': 'House',
    'status': 'active',
    'balance': 15000.0,
    'icon': 'home',
    'allocations': [
      {'account_name': 'Checking', 'percentage': 15, 'income_source_id': 1},
      {'account_name': 'Checking', 'percentage': 12, 'income_source_id': 2},
    ],
    'seeds': [],
  },
  {'id': 4, 'name': 'Laptop', 'status': 'active', 'balance': 1020.0, 'allocations': [], 'seeds': []},
];

FakeApi _api({Map<String, dynamic>? routing}) {
  final api = FakeApi();
  api.responses['getRouting'] = routing ?? _routing();
  api.responses['getBuckets'] = _buckets;
  api.responses['getAccounts'] = [
    {'id': 1, 'name': 'Checking', 'balance': 5000.0, 'is_liability': false}
  ];
  api.responses['getCategories:income'] = [
    {'id': 10, 'name': 'Paycheck'}
  ];
  return api;
}

Future<void> _open(WidgetTester tester, FakeApi api) async {
  tester.view.physicalSize = const Size(390 * 3, 3000 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(const SizedBox());
  await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: RoutingScreen(api: api)));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Key key) async {
  await tester.ensureVisible(find.byKey(key));
  await tester.tap(find.byKey(key));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadAppFonts);

  group('the screen', () {
    testWidgets('shows how much income reaches goals, what needs fixing, and each income with its rules', (tester) async {
      await _open(tester, _api());
      expect(find.text('Income flow'), findsOneWidget);
      expect(find.text('Income reaching your goals'), findsOneWidget);
      expect(find.byKey(const ValueKey('routing-pct')), findsOneWidget);
      expect(find.text('Fixes · 1'), findsOneWidget);
      expect(find.text('House is \$226 a month short'), findsOneWidget);
      expect(find.text('Sam paycheck'), findsWidgets);
      expect(find.text('Priya paycheck'), findsWidgets);
      expect(find.text('about \$618 a month'), findsOneWidget);
      expect(find.text('15%'), findsOneWidget);
    });

    testWidgets('the summary legend counts a goal that only takes a share of every deposit (an inherited rule)', (tester) async {
      // Found on a device: such a goal (here Emergency, 10% of every deposit) was missing from the legend although its dollars were in the total.
      final sam = _stream('source:1', 'Sam paycheck', source: 1, base: 5200, rules: [_rule(3, 'House', 20, monthly: 1040)], inherited: [_rule(1, 'Emergency', 10, monthly: 520)]);
      final gig = _stream('source:2', 'Side gig', source: 2, base: 900, rules: [], inherited: [_rule(1, 'Emergency', 10, monthly: 90)]);
      await _open(tester, _api(routing: _routing(streams: [sam, gig], issues: [])));
      expect(find.textContaining('Emergency'), findsWidgets);
      expect(find.text('\$610'), findsOneWidget); // 520 + 90, in the legend
    });

    testWidgets('the Fix row says what Fix will do before you tap it', (tester) async {
      await _open(tester, _api());
      expect(find.text('Fix: raise Sam paycheck from 15% to 21%.'), findsOneWidget);
    });

    testWidgets('with nothing wrong it says every goal is covered', (tester) async {
      await _open(tester, _api(routing: _routing(issues: [])));
      expect(find.byKey(const ValueKey('routing-ok')), findsOneWidget);
      expect(find.byKey(const ValueKey('routing-fixes')), findsNothing);
    });

    testWidgets('with no incomes and no goals it explains how to start', (tester) async {
      await _open(tester, _api(routing: _routing(streams: [], issues: [])));
      expect(find.text('Nothing to route yet'), findsOneWidget);
      expect(find.byKey(const ValueKey('routing-add-source')), findsOneWidget);
    });

    testWidgets('How Routing works expands to explain it', (tester) async {
      await _open(tester, _api());
      await tester.tap(find.byKey(const ValueKey('routing-how')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Nothing moves at the bank'), findsOneWidget);
    });

    testWidgets('a failed load offers to try again', (tester) async {
      final api = _api()..failing.add('getRouting');
      await _open(tester, api);
      expect(find.text('Could not load the income flow.'), findsOneWidget);
      api.failing.clear();
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('Income reaching your goals'), findsOneWidget);
    });

    testWidgets('an income whose amount is unknown says so and offers to set one', (tester) async {
      final api = _api(routing: _routing(streams: [_stream('source:1', 'Side income', source: 1, base: null, rules: [_rule(4, 'Laptop', 20)])], issues: []));
      await _open(tester, api);
      expect(find.text('Amount unknown'), findsOneWidget);
      expect(find.text('amount unknown'), findsOneWidget);
      await _tap(tester, const ValueKey('typical-1'));
      await tester.enterText(find.byKey(const ValueKey('typical-amount')), '340');
      await tester.tap(find.byKey(const ValueKey('typical-save')));
      await tester.pumpAndSettle();
      expect(api.lastSourceUpdate, {'id': 1, 'monthly_amount': 340.0});
    });

    testWidgets('rules every deposit shares are listed under the income that inherits them', (tester) async {
      final api = _api(routing: _routing(streams: [
        _stream('source:1', 'Sam paycheck', source: 1, rules: [_rule(1, 'Emergency', 10, monthly: 412)], inherited: [_rule(4, 'Laptop', 5, monthly: 206)]),
      ], issues: []));
      await _open(tester, api);
      expect(find.textContaining('Also takes Laptop 5% from every deposit into Checking'), findsOneWidget);
    });

    testWidgets('an income that is over-committed or full is badged', (tester) async {
      final api = _api(routing: _routing(streams: [
        _stream('source:1', 'A', source: 1, rules: [_rule(1, 'X', 60, monthly: 3000)], status: 'over', pct: 120),
        _stream('source:2', 'B', source: 2, rules: [_rule(3, 'Y', 96, monthly: 3950)], status: 'full', pct: 96),
      ], issues: []));
      await _open(tester, api);
      expect(find.text('Over'), findsOneWidget);
      expect(find.text('Fully routed'), findsOneWidget);
    });
  });

  group('Fix', () {
    testWidgets('applies the top option straight away and offers Undo', (tester) async {
      final api = _api();
      await _open(tester, api);
      await _tap(tester, const ValueKey('fix-0'));
      expect(api.fixes, [
        {'bucket_id': 3, 'option': 0}
      ]);
      expect(find.text('House now gets what it needs'), findsOneWidget);
      expect(find.text('Undo'), findsOneWidget);
    });

    testWidgets('Undo sends the previous rules back', (tester) async {
      final api = _api();
      await _open(tester, api);
      await _tap(tester, const ValueKey('fix-0'));
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(api.lastUpdate!['id'], 3);
      expect(api.lastUpdate!['allocations'], [
        {'account_name': 'Checking', 'percentage': 10, 'income_source_id': 1}
      ]);
      expect(find.text('Undone'), findsOneWidget);
    });

    testWidgets('Other ways lists the alternatives and applies the one chosen', (tester) async {
      final api = _api();
      await _open(tester, api);
      await _tap(tester, const ValueKey('other-0'));
      expect(find.text('Raise Priya paycheck from 12% to 18%'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('option-1')));
      await tester.pumpAndSettle();
      expect(api.fixes, [
        {'bucket_id': 3, 'option': 1}
      ]);
    });

    testWidgets('Fix all applies a fix for each short goal and Undo reverts them all', (tester) async {
      final second = {..._issue, 'bucket_id': 4, 'title': 'Laptop is \$50 a month short'};
      final api = _api(routing: _routing(issues: [_issue, second]));
      await _open(tester, api);
      expect(find.text('Fix all 2 goals'), findsOneWidget);
      await _tap(tester, const ValueKey('fix-all'));
      expect(api.fixes.map((f) => f['bucket_id']), [3, 4]);
      expect(find.text('Applied 2 fixes'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(api.count('updateBucket'), 2);
    });

    testWidgets('a goal with no room left shows why there is no Fix button', (tester) async {
      final api = _api(routing: _routing(issues: [{..._issue, 'options': []}]));
      await _open(tester, api);
      expect(find.byKey(const ValueKey('fix-0')), findsNothing);
      expect(find.textContaining('No income has room left'), findsOneWidget);
      expect(find.byKey(const ValueKey('open-0')), findsOneWidget);
    });

    testWidgets('a fix the server refuses is reported', (tester) async {
      final api = _api()..failing.add('applyRoutingFix');
      await _open(tester, api);
      await _tap(tester, const ValueKey('fix-0'));
      expect(find.textContaining('Could not apply that fix'), findsOneWidget);
    });
  });

  group('changing a rule here', () {
    testWidgets('plus raises a percentage by one and saves the goal\'s rules', (tester) async {
      final api = _api();
      await _open(tester, api);
      await _tap(tester, const ValueKey('step-more-source:1-3'));
      expect(api.lastUpdate!['id'], 3);
      expect(api.lastUpdate!['allocations'], [
        {'account_name': 'Checking', 'percentage': 16, 'income_source_id': 1},
        {'account_name': 'Checking', 'percentage': 12, 'income_source_id': 2},
      ]);
    });

    testWidgets('minus lowers it by one', (tester) async {
      final api = _api();
      await _open(tester, api);
      await _tap(tester, const ValueKey('step-less-source:2-3'));
      expect((api.lastUpdate!['allocations'] as List)[1]['percentage'], 11);
    });

    testWidgets('a rule cannot be stepped below the smallest amount', (tester) async {
      final api = _api(routing: _routing(streams: [_stream('source:1', 'Sam', source: 1, rules: [_rule(1, 'Emergency', 1, monthly: 41)])], issues: []));
      await _open(tester, api);
      await _tap(tester, const ValueKey('step-less-source:1-1'));
      expect(api.count('updateBucket'), 0);
      expect(find.text('To remove a rule, edit the goal.'), findsOneWidget);
    });

    testWidgets('plus is refused when the income is already fully routed', (tester) async {
      final api = _api(routing: _routing(streams: [_stream('source:1', 'Sam', source: 1, base: 1000, left: 5, rules: [_rule(1, 'Emergency', 10, monthly: 995)])], issues: []));
      await _open(tester, api);
      await _tap(tester, const ValueKey('step-more-source:1-1'));
      expect(api.count('updateBucket'), 0);
      expect(find.text('All of this income is already routed.'), findsOneWidget);
    });

    testWidgets('a dollar rule steps by ten', (tester) async {
      final api = _api(routing: _routing(streams: [_stream('source:1', 'Sam', source: 1, rules: [_rule(2, 'Travel', 150, kind: r'$', monthly: 300)])], issues: []));
      api.responses['getBuckets'] = [
        ..._buckets,
        {'id': 2, 'name': 'Travel', 'status': 'active', 'balance': 1850.0, 'allocations': [{'account_name': 'Checking', 'fixed_amount': 150.0, 'income_source_id': 1}], 'seeds': []},
      ];
      await _open(tester, api);
      await _tap(tester, const ValueKey('step-more-source:1-2'));
      expect(api.lastUpdate!['allocations'], [
        {'account_name': 'Checking', 'fixed_amount': 160.0, 'income_source_id': 1}
      ]);
    });

    testWidgets('a server refusal (for example over 100%) is shown', (tester) async {
      final api = _api()..failing.add('updateBucket');
      await _open(tester, api);
      await _tap(tester, const ValueKey('step-more-source:1-3'));
      expect(find.textContaining('Could not change that'), findsOneWidget);
    });
  });

  group('adding a goal to an income', () {
    testWidgets('offers goals not already using it and adds a 5% rule', (tester) async {
      final api = _api();
      await _open(tester, api);
      await _tap(tester, const ValueKey('add-to-source:2'));
      expect(find.byKey(const ValueKey('add-goal-1')), findsOneWidget); // Emergency does not use Priya's income yet
      expect(find.byKey(const ValueKey('add-goal-3')), findsNothing); // House already does
      await tester.tap(find.byKey(const ValueKey('add-goal-1')));
      await tester.pumpAndSettle();
      expect(api.lastUpdate!['id'], 1);
      expect((api.lastUpdate!['allocations'] as List).last, {'account_name': 'Checking', 'percentage': 5, 'income_source_id': 2});
    });

    testWidgets('says so when every goal already uses the income', (tester) async {
      final api = _api(routing: _routing(streams: [
        _stream('source:1', 'Sam', source: 1, rules: [_rule(1, 'Emergency', 10, monthly: 1), _rule(3, 'House', 15, monthly: 1), _rule(4, 'Laptop', 5, monthly: 1)]),
      ], issues: []));
      await _open(tester, api);
      await _tap(tester, const ValueKey('add-to-source:1'));
      expect(find.text('Every active goal already uses this income.'), findsOneWidget);
    });

    testWidgets('refuses when the income has no room for another 5%', (tester) async {
      final api = _api();
      api.responses['getBuckets'] = [
        {'id': 1, 'name': 'Emergency', 'status': 'active', 'balance': 0.0, 'allocations': [{'account_name': 'Checking', 'percentage': 98, 'income_source_id': 2}], 'seeds': []},
        {'id': 4, 'name': 'Laptop', 'status': 'active', 'balance': 0.0, 'allocations': [], 'seeds': []},
      ];
      await _open(tester, api);
      await _tap(tester, const ValueKey('add-to-source:2'));
      await tester.tap(find.byKey(const ValueKey('add-goal-4')));
      await tester.pumpAndSettle();
      expect(find.text('This income has no room left. Lower another rule first.'), findsOneWidget);
      expect(api.count('updateBucket'), 0);
    });
  });

  group('Flow and new incomes', () {
    testWidgets('the Flow tab draws the diagram', (tester) async {
      await _open(tester, _api());
      expect(find.byKey(const ValueKey('flow-diagram')), findsNothing);
      await tester.tap(find.text('Flow'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('flow-diagram')), findsOneWidget);
      expect(find.textContaining('Ribbon width is dollars a month'), findsOneWidget);
      await tester.tap(find.text('By income'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('flow-diagram')), findsNothing);
    });

    testWidgets('when no dollar amount is known there is nothing to draw', (tester) async {
      final api = _api(routing: _routing(streams: [_stream('source:1', 'Sam', source: 1, base: null, rules: [_rule(1, 'E', 10)])], issues: []));
      await _open(tester, api);
      await tester.tap(find.text('Flow'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Nothing to draw yet'), findsOneWidget);
    });

    testWidgets('Add an income source creates it and reloads', (tester) async {
      final api = _api();
      await _open(tester, api);
      await _tap(tester, const ValueKey('routing-add-source'));
      await tester.enterText(find.byKey(const ValueKey('source-name')), 'Bonus');
      await tester.tap(find.byKey(const ValueKey('source-save')));
      await tester.pumpAndSettle();
      expect(api.lastSourceCreate!['name'], 'Bonus');
      expect(api.count('getRouting'), 2);
    });
  });
}
