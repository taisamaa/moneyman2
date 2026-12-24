import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/goal_editor_screen.dart';

import '../helpers/fake_api.dart';
import '../helpers/fonts.dart';

final _accounts = [
  {'id': 1, 'name': 'Checking', 'type': 'Checking', 'balance': 5000.0, 'is_liability': false},
  {'id': 2, 'name': 'Savings', 'type': 'Savings', 'balance': 20000.0, 'is_liability': false},
  {'id': 3, 'name': 'Visa', 'type': 'Credit Card', 'balance': 300.0, 'is_liability': true},
];

FakeApi _api({List<dynamic>? buckets, List<dynamic>? sources, List<dynamic>? cats}) {
  final api = FakeApi();
  api.responses['getAccounts'] = _accounts;
  api.responses['getBuckets'] = buckets ?? [];
  api.responses['getIncomeSources'] = sources ?? [];
  api.responses['getCategories:income'] = cats ??
      [
        {'id': 10, 'name': 'Paycheck'},
        {'id': 11, 'name': 'Bonus'},
      ];
  return api;
}

Future<void> _open(WidgetTester tester, FakeApi api, {Map<String, dynamic>? bucket}) async {
  tester.view.physicalSize = const Size(390 * 3, 2200 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: GoalEditorScreen(api: api, bucket: bucket)));
  await tester.pumpAndSettle();
}

Future<void> _pick(WidgetTester tester, Key dropdown, String item) async {
  await tester.ensureVisible(find.byKey(dropdown));
  await tester.tap(find.byKey(dropdown));
  await tester.pumpAndSettle();
  await tester.tap(find.text(item).last);
  await tester.pumpAndSettle();
}

Future<void> _save(WidgetTester tester) async {
  await tester.ensureVisible(find.byKey(const ValueKey('goal-save')));
  await tester.tap(find.byKey(const ValueKey('goal-save')));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadAppFonts);

  group('creating a bucket', () {
    testWidgets('starts with one rule on the first account, never a card or loan', (tester) async {
      await _open(tester, _api());
      expect(find.text('New goal'), findsOneWidget);
      expect(find.byKey(const ValueKey('rule-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('rule-1')), findsNothing);
      expect(find.text('Checking'), findsWidgets);
      await tester.tap(find.byKey(const ValueKey('rule-account-0')));
      await tester.pumpAndSettle();
      expect(find.text('Visa'), findsNothing);
      expect(find.text('Savings'), findsWidgets);
    });

    testWidgets('a plain bucket sends only a name and its rule', (tester) async {
      final api = _api();
      await _open(tester, api);
      await tester.enterText(find.byKey(const ValueKey('goal-name')), 'Vacation');
      await _save(tester);
      expect(api.lastCreate, {
        'name': 'Vacation',
        'is_split_routing': false,
        'global_weight': 0,
        'allocations': [
          {'account_name': 'Checking', 'percentage': 10},
        ],
      });
    });

    testWidgets('a name is required', (tester) async {
      final api = _api();
      await _open(tester, api);
      await _save(tester);
      expect(find.text('Name is required'), findsOneWidget);
      expect(api.count('createBucket'), 0);
    });

    testWidgets('a goal sends its target, date, icon and colour, and stops routing at the target by default', (tester) async {
      final api = _api();
      await _open(tester, api);
      await tester.enterText(find.byKey(const ValueKey('goal-name')), 'House');
      await tester.enterText(find.byKey(const ValueKey('goal-target')), '60000');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('icon-home')));
      await tester.tap(find.byKey(const ValueKey('color-violet')));
      await tester.pump();
      await _save(tester);
      final c = api.lastCreate!;
      expect(c['target_amount'], 60000.0);
      expect(c['max_limit'], 60000.0);
      expect(c['icon'], 'home');
      expect(c['color'], 'violet');
      expect(c.containsKey('target_date'), isFalse);
    });

    testWidgets('turning off stop-at-target sends no limit', (tester) async {
      final api = _api();
      await _open(tester, api);
      await tester.enterText(find.byKey(const ValueKey('goal-name')), 'Open ended');
      await tester.enterText(find.byKey(const ValueKey('goal-target')), '5000');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('goal-stop')));
      await tester.pump();
      await _save(tester);
      expect(api.lastCreate!['target_amount'], 5000.0);
      expect(api.lastCreate!.containsKey('max_limit'), isFalse);
    });

    testWidgets('the stop-at-target switch only appears once there is a target', (tester) async {
      await _open(tester, _api());
      expect(find.byKey(const ValueKey('goal-stop')), findsNothing);
      await tester.enterText(find.byKey(const ValueKey('goal-target')), '100');
      await tester.pump();
      expect(find.byKey(const ValueKey('goal-stop')), findsOneWidget);
    });

    testWidgets('a target of zero or text is refused', (tester) async {
      final api = _api();
      await _open(tester, api);
      await tester.enterText(find.byKey(const ValueKey('goal-name')), 'X');
      await tester.enterText(find.byKey(const ValueKey('goal-target')), '0');
      await _save(tester);
      expect(find.text('Enter an amount above zero'), findsOneWidget);
      expect(api.count('createBucket'), 0);
    });

    testWidgets('a dollar rule sends fixed_amount instead of a percentage', (tester) async {
      final api = _api();
      await _open(tester, api);
      await tester.enterText(find.byKey(const ValueKey('goal-name')), 'Fixed');
      await tester.tap(find.descendant(of: find.byKey(const ValueKey('rule-kind-0')), matching: find.text(r'$')));
      await tester.pump();
      await tester.enterText(find.byKey(const ValueKey('rule-value-0')), '150');
      await _save(tester);
      expect(api.lastCreate!['allocations'], [
        {'account_name': 'Checking', 'fixed_amount': 150.0},
      ]);
    });

    testWidgets('an invalid percentage blocks saving with a reason', (tester) async {
      final api = _api();
      await _open(tester, api);
      await tester.enterText(find.byKey(const ValueKey('goal-name')), 'Bad');
      await tester.enterText(find.byKey(const ValueKey('rule-value-0')), '150');
      await _save(tester);
      expect(find.text('A percentage cannot be more than 100.'), findsWidgets);
      expect(api.count('createBucket'), 0);
    });

    testWidgets('a second rule on another account makes it a split bucket', (tester) async {
      final api = _api();
      await _open(tester, api);
      await tester.enterText(find.byKey(const ValueKey('goal-name')), 'Both');
      await tester.ensureVisible(find.byKey(const ValueKey('goal-add-rule')));
      await tester.tap(find.byKey(const ValueKey('goal-add-rule')));
      await tester.pumpAndSettle();
      await _pick(tester, const ValueKey('rule-account-1'), 'Savings');
      await _save(tester);
      expect(api.lastCreate!['is_split_routing'], true);
      expect((api.lastCreate!['allocations'] as List).map((a) => a['account_name']), ['Checking', 'Savings']);
    });

    testWidgets('a rule can be removed once there are two', (tester) async {
      await _open(tester, _api());
      expect(find.byKey(const ValueKey('rule-remove-0')), findsNothing);
      await tester.ensureVisible(find.byKey(const ValueKey('goal-add-rule')));
      await tester.tap(find.byKey(const ValueKey('goal-add-rule')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('rule-remove-1')));
      await tester.tap(find.byKey(const ValueKey('rule-remove-1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('rule-1')), findsNothing);
    });

    testWidgets('a server refusal is shown in plain words and the screen stays open', (tester) async {
      final api = _api()..failing.add('createBucket');
      await _open(tester, api);
      await tester.enterText(find.byKey(const ValueKey('goal-name')), 'Will fail');
      await _save(tester);
      expect(find.textContaining('Could not save'), findsOneWidget);
      expect(find.text('New goal'), findsOneWidget);
    });
  });

  group('the 100% cap', () {
    testWidgets('shows how much is left on the account after other goals', (tester) async {
      final api = _api(buckets: [
        {'id': 7, 'name': 'Other', 'allocations': [{'account_name': 'Checking', 'percentage': 70}], 'seeds': []},
      ]);
      await _open(tester, api);
      expect(find.text('Up to 30% available for this income.'), findsOneWidget);
    });

    testWidgets('over the cap shows a warning and blocks saving', (tester) async {
      final api = _api(buckets: [
        {'id': 7, 'name': 'Other', 'allocations': [{'account_name': 'Checking', 'percentage': 95}], 'seeds': []},
      ]);
      await _open(tester, api);
      await tester.enterText(find.byKey(const ValueKey('goal-name')), 'Too much');
      await tester.enterText(find.byKey(const ValueKey('rule-value-0')), '10');
      await tester.pump();
      expect(find.text('Only 5% is available for this income.'), findsOneWidget);
      await _save(tester);
      expect(find.text('Rules on Checking add up to more than 100%.'), findsOneWidget);
      expect(api.count('createBucket'), 0);
    });

    testWidgets('a rule for one income can use all of it even if another income is nearly full', (tester) async {
      final api = _api(
        buckets: [
          {'id': 7, 'name': 'Other', 'allocations': [{'account_name': 'Checking', 'percentage': 95, 'income_source_id': 1}], 'seeds': []},
        ],
        sources: [
          {'id': 1, 'name': 'Sam paycheck', 'account_name': 'Checking'},
          {'id': 2, 'name': 'Priya paycheck', 'account_name': 'Checking'},
        ],
      );
      await _open(tester, api);
      await tester.enterText(find.byKey(const ValueKey('goal-name')), 'House');
      await _pick(tester, const ValueKey('rule-income-0-null'), 'Priya paycheck · Checking');
      await tester.enterText(find.byKey(const ValueKey('rule-value-0')), '90');
      await tester.pump();
      expect(find.text('Up to 100% available for this income.'), findsOneWidget);
      await _save(tester);
      expect(api.lastCreate!['allocations'], [
        {'account_name': 'Checking', 'percentage': 90, 'income_source_id': 2},
      ]);
    });
  });

  group('income sources', () {
    testWidgets('choosing an income sets the account and shows where it arrives', (tester) async {
      final api = _api(sources: [
        {'id': 5, 'name': 'Savings interest', 'account_name': 'Savings'},
      ]);
      await _open(tester, api);
      await _pick(tester, const ValueKey('rule-income-0-null'), 'Savings interest · Savings');
      expect(find.text('Arrives in Savings'), findsOneWidget);
      expect(find.byKey(const ValueKey('rule-account-0')), findsNothing);
    });

    testWidgets('adding an income source from the screen selects it for the last rule', (tester) async {
      final api = _api();
      await _open(tester, api);
      await tester.ensureVisible(find.byKey(const ValueKey('goal-add-source')));
      await tester.tap(find.byKey(const ValueKey('goal-add-source')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('source-name')), 'Sam paycheck');
      await tester.tap(find.byKey(const ValueKey('source-save')));
      await tester.pumpAndSettle();
      expect(api.lastSourceCreate!['name'], 'Sam paycheck');
      expect(api.lastSourceCreate!['income_category_id'], 10); // Paycheck is offered first
      expect(find.text('Arrives in Checking'), findsOneWidget);
    });
  });

  group('starting balance', () {
    testWidgets('earmarks money already in the account, using the account balance in one tap', (tester) async {
      final api = _api();
      await _open(tester, api);
      await tester.enterText(find.byKey(const ValueKey('goal-name')), 'Seeded');
      await tester.ensureVisible(find.byKey(const ValueKey('seed-use-Checking')));
      await tester.tap(find.byKey(const ValueKey('seed-use-Checking')));
      await tester.pump();
      expect(find.text('Use account balance (\$5,000.00)'), findsOneWidget);
      await _save(tester);
      expect(api.lastCreate!['seeds'], [
        {'account_name': 'Checking', 'amount': 5000.0},
      ]);
    });

    testWidgets('only what other goals have not already earmarked is available', (tester) async {
      final api = _api(buckets: [
        {'id': 7, 'name': 'Other', 'allocations': [], 'seeds': [{'account_name': 'Checking', 'amount': 3000.0}]},
      ]);
      await _open(tester, api);
      expect(find.text('Use available balance (\$2,000.00)'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('goal-name')), 'Too big');
      await tester.enterText(find.byKey(const ValueKey('seed-Checking')), '2500');
      await _save(tester);
      expect(find.textContaining('is more than is available (\$2,000.00)'), findsOneWidget);
      expect(api.count('createBucket'), 0);
    });
  });

  group('editing', () {
    final bucket = {
      'id': 3,
      'name': 'House',
      'balance': 15000.0,
      'max_limit': 60000.0,
      'target_amount': 60000.0,
      'target_date': '2029-01-01',
      'icon': 'home',
      'color': 'violet',
      'allocations': [
        {'account_name': 'Checking', 'percentage': 15, 'income_source_id': 1},
      ],
      'seeds': [],
    };

    testWidgets('is filled in from the goal', (tester) async {
      await _open(tester, _api(sources: [{'id': 1, 'name': 'Sam paycheck', 'account_name': 'Checking'}]), bucket: bucket);
      expect(find.text('Edit House'), findsOneWidget);
      expect(find.text('House'), findsWidgets);
      expect(tester.widget<TextFormField>(find.byKey(const ValueKey('goal-target'))).controller!.text, '60000');
      expect(tester.widget<TextFormField>(find.byKey(const ValueKey('goal-balance'))).controller!.text, '15000.00');
      expect(tester.widget<TextField>(find.byKey(const ValueKey('rule-value-0'))).controller!.text, '15');
      expect(find.text('Jan 2029'), findsOneWidget);
      expect(tester.widget<SwitchListTile>(find.byKey(const ValueKey('goal-stop'))).value, isTrue);
      expect(find.byKey(const ValueKey('seed-use-Checking')), findsNothing); // starting balances are for new goals
    });

    testWidgets('saving sends the rules, the goal fields and the cap, and no name when it did not change', (tester) async {
      final api = _api(sources: [{'id': 1, 'name': 'Sam paycheck', 'account_name': 'Checking'}]);
      await _open(tester, api, bucket: bucket);
      await tester.enterText(find.byKey(const ValueKey('rule-value-0')), '20');
      await _save(tester);
      final u = api.lastUpdate!;
      expect(u['id'], 3);
      expect(u['name'], isNull);
      expect(u['balance'], 15000.0);
      expect(u['includeMaxLimit'], isTrue);
      expect(u['maxLimit'], 60000.0);
      expect(u['allocations'], [
        {'account_name': 'Checking', 'percentage': 20, 'income_source_id': 1},
      ]);
      expect(u['goal'], {'target_amount': 60000.0, 'target_date': '2029-01-01', 'icon': 'home', 'color': 'violet'});
    });

    testWidgets('a renamed goal sends the new name', (tester) async {
      final api = _api(sources: [{'id': 1, 'name': 'Sam paycheck', 'account_name': 'Checking'}]);
      await _open(tester, api, bucket: bucket);
      await tester.enterText(find.byKey(const ValueKey('goal-name')), 'First home');
      await _save(tester);
      expect(api.lastUpdate!['name'], 'First home');
    });

    testWidgets('clearing the target and date sends nulls so the server clears them', (tester) async {
      final api = _api(sources: [{'id': 1, 'name': 'Sam paycheck', 'account_name': 'Checking'}]);
      await _open(tester, api, bucket: bucket);
      await tester.enterText(find.byKey(const ValueKey('goal-target')), '');
      await tester.tap(find.byTooltip('Clear the date'));
      await tester.pump();
      await _save(tester);
      expect(api.lastUpdate!['goal'], {'target_amount': null, 'target_date': null, 'icon': 'home', 'color': 'violet'});
      expect(api.lastUpdate!['maxLimit'], isNull);
    });

    testWidgets('an old bucket with only a max limit still lets you edit or clear it', (tester) async {
      final api = _api();
      final legacy = {...bucket, 'target_amount': null, 'target_date': null, 'max_limit': 800.0, 'allocations': [{'account_name': 'Checking', 'percentage': 15}]};
      await _open(tester, api, bucket: legacy);
      expect(find.byKey(const ValueKey('goal-legacy-max')), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('goal-legacy-max')), '');
      await _save(tester);
      expect(api.lastUpdate!['maxLimit'], isNull);
      expect(api.lastUpdate!['includeMaxLimit'], isTrue);
    });

    testWidgets('a failed update keeps the screen open', (tester) async {
      final api = _api(sources: [{'id': 1, 'name': 'Sam paycheck', 'account_name': 'Checking'}])..failing.add('updateBucket');
      await _open(tester, api, bucket: bucket);
      await _save(tester);
      expect(find.textContaining('Could not save'), findsOneWidget);
      expect(find.text('Edit House'), findsOneWidget);
    });
  });

  group('retirement goal', () {
    testWidgets('links accounts, can count only part of one, and sends no rules or seeds', (tester) async {
      final api = _api();
      await _open(tester, api);
      await tester.enterText(find.byKey(const ValueKey('goal-name')), 'Retirement');
      await tester.tap(find.byKey(const ValueKey('goal-retirement')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('rule-0')), findsNothing);
      expect(find.byKey(const ValueKey('link-Visa')), findsNothing); // never a card or loan
      await tester.tap(find.byKey(const ValueKey('link-Checking')));
      await tester.tap(find.byKey(const ValueKey('link-Savings')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('counted-Savings')), '8000');
      await _save(tester);
      expect(api.lastCreate, {
        'name': 'Retirement',
        'kind': 'retirement',
        'is_split_routing': false,
        'global_weight': 0,
        'linked_accounts': [
          {'account_name': 'Checking', 'counted_amount': null},
          {'account_name': 'Savings', 'counted_amount': 8000.0},
        ],
      });
    });

    testWidgets('needs at least one account', (tester) async {
      final api = _api();
      await _open(tester, api);
      await tester.enterText(find.byKey(const ValueKey('goal-name')), 'Retirement');
      await tester.tap(find.byKey(const ValueKey('goal-retirement')));
      await tester.pumpAndSettle();
      await _save(tester);
      expect(api.lastCreate, isNull);
      expect(find.textContaining('Choose at least one account'), findsOneWidget);
    });

    testWidgets('editing one shows its accounts ticked, has no kind switch or balance box, and saves the links', (tester) async {
      final api = _api();
      final bucket = {
        'id': 7, 'name': 'Retirement', 'kind': 'retirement', 'balance': 28000.0, 'allocations': [],
        'linked_accounts': [
          {'account_name': 'Savings', 'counted_amount': 8000.0, 'balance': 20000.0, 'counted': 8000.0},
        ],
      };
      await _open(tester, api, bucket: bucket);
      expect(find.byKey(const ValueKey('goal-retirement')), findsNothing);
      expect(find.byKey(const ValueKey('goal-balance')), findsNothing);
      expect(tester.widget<CheckboxListTile>(find.byKey(const ValueKey('link-Savings'))).value, isTrue);
      expect((tester.widget<TextField>(find.byKey(const ValueKey('counted-Savings'))).controller!.text), '8000');
      await _save(tester);
      expect(api.lastUpdate!['allocations'], isEmpty);
      expect(api.lastUpdate!['linkedAccounts'], [
        {'account_name': 'Savings', 'counted_amount': 8000.0},
      ]);
    });
  });
}
