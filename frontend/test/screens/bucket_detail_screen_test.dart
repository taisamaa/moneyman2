import 'package:flutter/material.dart';
import 'package:frontend/widgets/donut_ring.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/bucket_detail_screen.dart';

import '../helpers/fake_api.dart';
import '../helpers/fonts.dart';

Map<String, dynamic> _bucket({String status = 'active', String pace = 'behind', double balance = 15000, double? needed = 1672, Map<String, dynamic>? extra}) => {
      'id': 3,
      'name': 'House down payment',
      'balance': balance,
      'status': status,
      'max_limit': 60000.0,
      'target_amount': 60000.0,
      'target_date': '2029-01-01',
      'started_on': '2026-01-01',
      'icon': 'home',
      'color': 'violet',
      'is_split_routing': false,
      'allocations': [
        {'account_name': 'Checking', 'percentage': 15, 'income_source_id': 1, 'income_source_name': 'Sam paycheck'},
        {'account_name': 'Checking', 'percentage': 12, 'income_source_id': 2, 'income_source_name': 'Priya paycheck'},
      ],
      'seeds': [],
      'pace': {
        'pace': pace,
        'progress_pct': balance / 600,
        'remaining': 60000 - balance,
        'expected_amount': 20000.0,
        'needed_per_month': needed,
        'months_left': 27.0,
        'avg_monthly': 1433.0,
        'projected_date': '2030-06-01',
        'sources_monthly': 1148.0,
        'sources_complete': true,
      },
      ...?extra,
    };

final _routing = {
  'streams': [
    {
      'name': 'Sam paycheck',
      'account_name': 'Checking',
      'rules': [
        {'bucket_id': 3, 'kind': '%', 'value': 15, 'monthly': 618.0, 'active': true},
        {'bucket_id': 8, 'kind': '%', 'value': 5, 'monthly': 200.0, 'active': true},
      ],
      'inherited_rules': [],
    },
    {
      'name': 'Priya paycheck',
      'account_name': 'Checking',
      'rules': [
        {'bucket_id': 3, 'kind': '%', 'value': 12, 'monthly': 530.0, 'active': true},
      ],
      'inherited_rules': [],
    },
  ],
};

final _history = [
  {'kind': 'deposit', 'amount': 618.0, 'balance_after': 15000.0, 'note': 'Sam paycheck', 'created_at': '2026-10-01T09:00:00'},
  {'kind': 'payment', 'amount': -120.0, 'balance_after': 14382.0, 'note': 'Checking', 'created_at': '2026-09-20T09:00:00'},
  {'kind': 'opening', 'amount': 10000.0, 'balance_after': 10000.0, 'note': null, 'created_at': '2026-01-02T09:00:00'},
];

FakeApi _api(List<Map<String, dynamic>> buckets) {
  final api = FakeApi();
  api.responses['getBuckets'] = buckets;
  api.responses['getBucketHistory'] = _history;
  api.responses['getRouting'] = _routing;
  return api;
}

Future<void> _open(WidgetTester tester, FakeApi api, {int id = 3}) async {
  tester.view.physicalSize = const Size(390 * 3, 2600 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(const SizedBox()); // a fresh screen each time, not the previous one with its state
  await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: BucketDetailScreen(bucketId: id, api: api, now: DateTime(2026, 10, 5))));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadAppFonts);

  group('a retirement goal', () {
    testWidgets('lists the accounts it adds up, and offers no spending', (tester) async {
      final b = _bucket(extra: {
        'kind': 'retirement', 'allocations': [], 'max_limit': null, 'target_amount': null, 'target_date': null,
        'linked_accounts': [
          {'account_name': 'Work 401k', 'counted_amount': null, 'balance': 50000.0, 'counted': 50000.0},
          {'account_name': 'Mixed', 'counted_amount': 2500.0, 'balance': 9000.0, 'counted': 2500.0},
        ],
      });
      await _open(tester, _api([b]));
      expect(find.byKey(const ValueKey('linked-accounts')), findsOneWidget);
      expect(find.text('Work 401k'), findsOneWidget);
      expect(find.text('Counting \$2,500.00 of \$9,000.00'), findsOneWidget);
      expect(find.byKey(const ValueKey('goal-spend')), findsNothing);
      expect(find.byKey(const ValueKey('goal-edit')), findsOneWidget);
      expect(find.textContaining('Funding sources'), findsNothing);
    });
  });

  group('showing a goal', () {
    testWidgets('balance, target, progress and status', (tester) async {
      await _open(tester, _api([_bucket()]));
      expect(find.text('House down payment'), findsOneWidget);
      expect(find.byKey(const ValueKey('goal-balance-text')), findsOneWidget);
      expect(find.text('\$15,000'), findsOneWidget);
      expect(find.text('of \$60,000 target'), findsOneWidget);
      expect(find.text('Behind'), findsOneWidget);
      expect(find.text('Pace today \$20,000'), findsOneWidget);
      // v0.13.0: progress is MoneyMan's donut, with the share saved in the middle and a tick where the goal should be today
      final ring = tester.widget<DonutRing>(find.byKey(const ValueKey('goal-detail-ring')));
      expect(ring.marker, closeTo(20000 / 60000, 1e-9));
      expect(find.text('25%'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    });

    testWidgets('a behind goal says how far behind and what it needs', (tester) async {
      await _open(tester, _api([_bucket()]));
      expect(find.textContaining('\$5,000 behind pace'), findsOneWidget);
      expect(find.textContaining('about \$1,672 a month to finish by Jan 2029'), findsOneWidget);
    });

    testWidgets('the four figures: to go, needed, saving and projected', (tester) async {
      await _open(tester, _api([_bucket()]));
      expect(find.text('\$45,000'), findsOneWidget);
      expect(find.text('\$1,672'), findsOneWidget);
      expect(find.text('27 months left'), findsOneWidget);
      expect(find.text('\$1,433'), findsOneWidget);
      expect(find.text('Jun 2030'), findsOneWidget);
    });

    testWidgets('an ahead goal says so, and an on-track one reads as on pace', (tester) async {
      await _open(tester, _api([_bucket(pace: 'ahead', balance: 24000)]));
      expect(find.textContaining('\$4,000 ahead of pace'), findsOneWidget);
      expect(find.textContaining('At this rate you finish Jun 2030'), findsOneWidget);
    });

    testWidgets('on schedule but projected past the target date says both, not just "on pace"', (tester) async {
      // Found on a device: a brand-new goal is on schedule today, yet its saving rate so far would finish a year late.
      await _open(tester, _api([_bucket(pace: 'on_track')]));
      expect(find.textContaining('On schedule so far'), findsOneWidget);
      expect(find.textContaining('you would finish Jun 2030, after Jan 2029'), findsOneWidget);
      expect(find.textContaining('About \$1,672 a month gets you there on time'), findsOneWidget);
      expect(find.textContaining('On pace for'), findsNothing);
    });

    testWidgets('on schedule and projected before the target date reads as on pace', (tester) async {
      final b = _bucket(pace: 'on_track');
      (b['pace'] as Map<String, dynamic>)['projected_date'] = '2028-11-01';
      await _open(tester, _api([b]));
      expect(find.textContaining('On pace for Jan 2029. Keep \$1,672 a month going.'), findsOneWidget);
    });

    testWidgets('a goal with no target explains how to add one and shows no figures', (tester) async {
      final plain = {..._bucket(), 'target_amount': null, 'target_date': null, 'pace': {'pace': 'no_target', 'avg_monthly': 0, 'sources_monthly': 0, 'sources_complete': true}};
      await _open(tester, _api([plain]));
      expect(find.textContaining('No target yet'), findsOneWidget);
      expect(find.text('Needed / mo'.toUpperCase()), findsNothing);
    });

    testWidgets('a past-due goal is flagged', (tester) async {
      await _open(tester, _api([_bucket(pace: 'past_due')]));
      expect(find.textContaining('target date has passed'), findsOneWidget);
    });

    testWidgets('a goal that no longer exists says so', (tester) async {
      await _open(tester, _api([_bucket()]), id: 999);
      expect(find.text('This goal no longer exists.'), findsOneWidget);
    });
  });

  group('funding sources', () {
    testWidgets('lists each rule with its income, share and what it adds per month', (tester) async {
      await _open(tester, _api([_bucket()]));
      expect(find.text('Funding sources · 2'), findsOneWidget);
      expect(find.text('Sam paycheck'), findsNWidgets(2)); // here and in the activity list
      expect(find.text('15%'), findsOneWidget);
      expect(find.text('≈ \$618/mo'), findsOneWidget);
      expect(find.text('Priya paycheck'), findsOneWidget);
      expect(find.text('≈ \$530/mo'), findsOneWidget);
      expect(find.text('\$1,148 a month'), findsOneWidget);
    });

    testWidgets('says whether the sources cover what the goal needs', (tester) async {
      await _open(tester, _api([_bucket()]));
      expect(find.textContaining('Short by \$524 a month'), findsOneWidget);
      await _open(tester, _api([_bucket(needed: 900)]));
      expect(find.textContaining('Covers the \$900 a month you need, with \$248 to spare'), findsOneWidget);
    });

    testWidgets('a percentage whose income amount is unknown says how to find out', (tester) async {
      final api = _api([_bucket()]);
      api.responses['getRouting'] = {
        'streams': [
          {'name': 'Sam paycheck', 'account_name': 'Checking', 'rules': [{'bucket_id': 3, 'kind': '%', 'value': 15, 'monthly': null, 'active': true}], 'inherited_rules': []},
        ]
      };
      await _open(tester, api);
      expect(find.text('amount unknown'), findsOneWidget);
      expect(find.textContaining('Record a deposit'), findsOneWidget);
    });

    testWidgets('if Routing cannot be loaded the rules are still listed', (tester) async {
      final api = _api([_bucket()])..failing.add('getRouting');
      await _open(tester, api);
      expect(find.text('Sam paycheck'), findsNWidgets(2));
      expect(find.text('15%'), findsOneWidget);
    });
  });

  group('activity', () {
    testWidgets('lists recent changes with signed amounts', (tester) async {
      await _open(tester, _api([_bucket()]));
      expect(find.text('Sam paycheck'), findsWidgets);
      expect(find.text('+\$618'), findsOneWidget);
      expect(find.text('Spend recorded'), findsOneWidget);
      expect(find.text('−\$120'), findsOneWidget);
      expect(find.text('Balance before history began'), findsOneWidget);
    });

    testWidgets('with no history it says so', (tester) async {
      final api = _api([_bucket()]);
      api.responses['getBucketHistory'] = <dynamic>[];
      await _open(tester, api);
      expect(find.textContaining('No activity yet'), findsOneWidget);
    });
  });

  group('actions', () {
    testWidgets('a goal that reached its target offers to complete it, which resends its rules with the new status', (tester) async {
      final api = _api([_bucket(pace: 'complete', balance: 60000)]);
      await _open(tester, api);
      expect(find.text('You reached your target. Nice work.'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('goal-complete')));
      await tester.pumpAndSettle();
      expect(api.lastUpdate!['id'], 3);
      expect(api.lastUpdate!['goal'], {'status': 'completed'});
      expect(api.lastUpdate!['allocations'], [
        {'account_name': 'Checking', 'percentage': 15, 'income_source_id': 1},
        {'account_name': 'Checking', 'percentage': 12, 'income_source_id': 2},
      ]);
    });

    testWidgets('the menu can archive, and a non-active goal can be moved back', (tester) async {
      final api = _api([_bucket()]);
      await _open(tester, api);
      await tester.tap(find.byKey(const ValueKey('goal-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Archive'));
      await tester.pumpAndSettle();
      expect(api.lastUpdate!['goal'], {'status': 'archived'});

      final api2 = _api([_bucket(status: 'archived')]);
      await _open(tester, api2);
      expect(find.text('Archived'), findsOneWidget);
      await tester.tap(find.text('Move back to active'));
      await tester.pumpAndSettle();
      expect(api2.lastUpdate!['goal'], {'status': 'active'});
    });

    testWidgets('recording a spend asks for an amount and calls the API', (tester) async {
      final api = _api([_bucket(extra: {'allocations': [{'account_name': 'Checking', 'percentage': 15}]})]);
      await _open(tester, api);
      await tester.tap(find.byKey(const ValueKey('goal-spend')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '120');
      await tester.tap(find.text('Record'));
      await tester.pumpAndSettle();
      expect(api.lastPayment, {'id': 3, 'amount': 120.0, 'account': 'Checking'});
      expect(find.text('Spend recorded.'), findsOneWidget);
    });

    testWidgets('delete asks first, then removes the goal and leaves the screen', (tester) async {
      final api = _api([_bucket()]);
      await _open(tester, api);
      await tester.tap(find.byKey(const ValueKey('goal-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(find.text('Delete House down payment?'), findsOneWidget);
      expect(api.deleted, isEmpty);
      await tester.tap(find.text('Delete').last);
      await tester.pumpAndSettle();
      expect(api.deleted, ['3']);
    });

    testWidgets('cancelling the delete prompt keeps the goal', (tester) async {
      final api = _api([_bucket()]);
      await _open(tester, api);
      await tester.tap(find.byKey(const ValueKey('goal-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(api.deleted, isEmpty);
      expect(find.text('House down payment'), findsWidgets);
    });

    testWidgets('a failed status change is reported', (tester) async {
      final api = _api([_bucket(pace: 'complete', balance: 60000)])..failing.add('updateBucket');
      await _open(tester, api);
      await tester.tap(find.byKey(const ValueKey('goal-complete')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Could not update'), findsOneWidget);
    });
  });
}
