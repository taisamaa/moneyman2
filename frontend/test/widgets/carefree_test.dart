import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/goals_screen.dart';
import 'package:frontend/widgets/carefree_card.dart';
import 'package:frontend/widgets/carefree_tag.dart';

import '../helpers/fake_api.dart';
import '../helpers/fonts.dart';

Map<String, dynamic> _fund({double balance = 212.5, double? next, bool negative = false}) => {
      'id': 1,
      'name': 'Carefree spending',
      'started_on': '2026-03-01',
      'monthly_amount': 300.0,
      'next_amount': next,
      'next_topup_on': '2026-12-01',
      'topped_up': 2400.0,
      'spent': 2400.0 - balance,
      'balance': balance,
      'negative': negative,
      'tagged_count': 3,
      'schedule': [
        {'from': '2026-03-01', 'until': next == null ? null : '2026-11-30', 'amount': 300.0, 'pending': false},
        if (next != null) {'from': '2026-12-01', 'until': null, 'amount': next, 'pending': true},
      ],
    };

Future<void> _pump(WidgetTester tester, Widget child) async {
  tester.view.physicalSize = const Size(390 * 3, 2400 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: Scaffold(body: child)));
  await tester.pumpAndSettle();
}

FakeApi _goalsApi({Map<String, dynamic>? fund}) {
  final api = FakeApi();
  api.responses['getBuckets'] = <dynamic>[];
  api.responses['getRouting'] = {'streams': [], 'issues': [], 'summary': {'base_monthly': 0.0, 'routed_monthly': 0.0, 'routed_pct': null}};
  api.responses['getAccounts'] = [];
  api.responses['getCategories:income'] = [];
  if (fund != null) api.responses['getCarefreeFunds'] = [fund];
  return api;
}

void main() {
  setUpAll(loadAppFonts);

  group('the card', () {
    testWidgets('shows the balance, what arrives next and the totals', (tester) async {
      await _pump(tester, CarefreeCard(fund: _fund(), onTap: () {}));
      expect(find.text('\$212.50'), findsOneWidget);
      expect(find.text('+\$300 / mo'), findsOneWidget);
      expect(find.text('to spend freely. \$300 more on Dec 1.'), findsOneWidget);
      expect(find.text('\$2,400.00'), findsOneWidget);
      expect(find.text('−\$2,187.50'), findsOneWidget);
    });

    testWidgets('below zero it turns orange and says how far over and when money arrives', (tester) async {
      await _pump(tester, CarefreeCard(fund: _fund(balance: -38.2, negative: true), onTap: () {}));
      expect(find.text('−\$38.20'), findsOneWidget);
      expect(find.text('Over by \$38.20. \$300 arrives on Dec 1.'), findsOneWidget);
      final balance = tester.widget<Text>(find.byKey(const ValueKey('carefree-balance')));
      expect(balance.style!.color, AppTheme.amber);
      expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
    });

    testWidgets('a pending new amount is what arrives next', (tester) async {
      await _pump(tester, CarefreeCard(fund: _fund(next: 400), onTap: () {}));
      expect(find.text('to spend freely. \$400 more on Dec 1.'), findsOneWidget);
    });
  });

  group('the sheet', () {
    testWidgets('creating sends the name, amount and start and says what will happen', (tester) async {
      final api = FakeApi();
      await _pump(tester, Builder(builder: (c) => TextButton(onPressed: () => CarefreeSheet.show(c, api: api), child: const Text('open'))));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('carefree-amount')), '300');
      await tester.pump();
      expect(find.text('\$300 is added now and on the 1st of every month.'), findsOneWidget);
      await tester.tap(find.text('Next month'));
      await tester.pump();
      expect(find.text('\$300 starts on the 1st of next month.'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('carefree-save')));
      await tester.pumpAndSettle();
      expect(api.carefreeSent, {'monthlyAmount': 300.0, 'name': 'Carefree spending', 'start': 'next_month'});
    });

    testWidgets('changing the amount says it starts next month and keeps the past; saving sends only the amount', (tester) async {
      final api = FakeApi();
      await _pump(tester, Builder(builder: (c) => TextButton(onPressed: () => CarefreeSheet.show(c, api: api, fund: _fund()), child: const Text('open'))));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('carefree-effect')), findsNothing); // nothing changed yet
      await tester.enterText(find.byKey(const ValueKey('carefree-amount')), '400');
      await tester.pump();
      expect(find.text('\$400 starts on Dec 1. The months already added keep their amount.'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('carefree-save')));
      await tester.pumpAndSettle();
      expect(api.carefreeSent, {'id': 1, 'monthlyAmount': 400.0, 'name': null});
    });

    testWidgets('a waiting change is shown in the schedule', (tester) async {
      await _pump(tester, CarefreeSheet(api: FakeApi(), fund: _fund(next: 400)));
      expect(find.text('\$400 (pending)'), findsOneWidget);
      expect(find.text('From Dec 1'), findsOneWidget);
    });

    testWidgets('deleting asks first, and says transactions stay', (tester) async {
      final api = FakeApi();
      await _pump(tester, CarefreeSheet(api: api, fund: _fund()));
      await tester.tap(find.byKey(const ValueKey('carefree-delete')));
      await tester.pump();
      expect(find.textContaining('Your transactions stay'), findsOneWidget);
      expect(api.deletedCarefree, isEmpty);
      await tester.tap(find.byKey(const ValueKey('carefree-delete-confirm')));
      await tester.pump();
      expect(api.deletedCarefree, [1]);
    });
  });

  group('several funds', () {
    Map<String, dynamic> second({double balance = 120, bool negative = false}) => {
          ..._fund(balance: balance, negative: negative),
          'id': 2,
          'name': 'Eating out',
          'monthly_amount': 150.0,
        };

    testWidgets('each fund has its own card, and the add button says "another"', (tester) async {
      final api = _goalsApi(fund: _fund());
      api.responses['getCarefreeFunds'] = [_fund(), second()];
      await _pump(tester, GoalsScreen(api: api));
      expect(find.byKey(const ValueKey('carefree-card-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('carefree-card-2')), findsOneWidget);
      expect(find.text('Eating out'), findsOneWidget);
      expect(find.text('Add another Carefree fund'), findsOneWidget);
    });

    testWidgets('only the fund that is over gets a warning banner, naming it', (tester) async {
      final api = _goalsApi();
      api.responses['getCarefreeFunds'] = [_fund(), second(balance: -12.5, negative: true)];
      await _pump(tester, GoalsScreen(api: api));
      expect(find.byKey(const ValueKey('carefree-banner-1')), findsNothing);
      expect(find.byKey(const ValueKey('carefree-banner-2')), findsOneWidget);
      expect(find.text('Eating out is over by \$12.50'), findsOneWidget);
    });

    testWidgets('adding another starts with a blank name, refuses a name already used, and creates with the typed one', (tester) async {
      final api = _goalsApi();
      api.responses['getCarefreeFunds'] = [_fund()];
      await _pump(tester, GoalsScreen(api: api));
      await tester.tap(find.text('Add another Carefree fund'));
      await tester.pumpAndSettle();
      expect(find.text('Add another Carefree fund'), findsWidgets);
      expect((tester.widget(find.byKey(const ValueKey('carefree-name'))) as TextField).controller!.text, '');
      await tester.enterText(find.byKey(const ValueKey('carefree-amount')), '150');
      await tester.tap(find.byKey(const ValueKey('carefree-save')));
      await tester.pump();
      expect(find.textContaining('Give this fund a name'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('carefree-name')), 'carefree SPENDING');
      await tester.tap(find.byKey(const ValueKey('carefree-save')));
      await tester.pump();
      expect(find.textContaining('already have a Carefree fund called'), findsOneWidget);
      expect(api.count('createCarefree'), 0);
      await tester.enterText(find.byKey(const ValueKey('carefree-name')), 'Eating out');
      await tester.tap(find.byKey(const ValueKey('carefree-save')));
      await tester.pumpAndSettle();
      expect(api.carefreeSent, {'monthlyAmount': 150.0, 'name': 'Eating out', 'start': 'this_month'});
    });

    testWidgets("the server's own message is shown when it refuses (a limit on how many you may have)", (tester) async {
      final api = _goalsApi();
      api.throwing['createCarefree'] = DioException(
        requestOptions: RequestOptions(path: '/carefree/funds'),
        response: Response(requestOptions: RequestOptions(path: '/carefree/funds'), statusCode: 409, data: {'detail': 'You can have 1 Carefree fund here. Delete one to make another.'}),
      );
      api.responses['getCarefreeFunds'] = [_fund()];
      await _pump(tester, GoalsScreen(api: api));
      await tester.tap(find.text('Add another Carefree fund'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('carefree-name')), 'Second');
      await tester.enterText(find.byKey(const ValueKey('carefree-amount')), '5');
      await tester.tap(find.byKey(const ValueKey('carefree-save')));
      await tester.pumpAndSettle();
      expect(find.text('You can have 1 Carefree fund here. Delete one to make another.'), findsOneWidget);
    });

    testWidgets('opening a fund edits that fund, not the first one', (tester) async {
      final api = _goalsApi();
      api.responses['getCarefreeFunds'] = [_fund(), second()];
      await _pump(tester, GoalsScreen(api: api));
      await tester.tap(find.byKey(const ValueKey('carefree-card-2')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('carefree-amount')), '200');
      await tester.tap(find.byKey(const ValueKey('carefree-save')));
      await tester.pumpAndSettle();
      expect(api.carefreeSent, {'id': 2, 'monthlyAmount': 200.0, 'name': null});
    });
  });

  group('the fund picker', () {
    Future<int?> pick(WidgetTester tester, List<dynamic> funds, {int? selected, String? tap}) async {
      int? chosen = selected;
      await _pump(tester, StatefulBuilder(builder: (c, set) => CarefreeTagPicker(funds: funds, selectedId: chosen, onChanged: (id) => set(() => chosen = id))));
      if (tap != null) await tester.tap(find.byKey(ValueKey(tap)));
      await tester.pump();
      return chosen;
    }

    testWidgets('lists None and every fund, and picks one', (tester) async {
      final funds = [_fund(), {..._fund(), 'id': 2, 'name': 'Eating out'}];
      await pick(tester, funds);
      expect(find.text('None'), findsOneWidget);
      expect(find.text('Carefree spending'), findsOneWidget);
      expect(find.text('Eating out'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('carefree-chip-2')));
      await tester.pump();
      // the chosen chip is the highlighted one
      final deco = tester.widget<Container>(find.descendant(of: find.byKey(const ValueKey('carefree-chip-2')), matching: find.byType(Container)).first).decoration as BoxDecoration;
      expect(deco.border!.top.color, AppTheme.brand);
    });

    testWidgets('None clears the choice', (tester) async {
      final chosen = await pick(tester, [_fund()], selected: 1, tap: 'carefree-chip-none');
      expect(chosen, isNull);
    });

    testWidgets('shows nothing when there are no funds', (tester) async {
      await pick(tester, []);
      expect(find.text('None'), findsNothing);
    });
  });

  group('on the Goals tab', () {
    testWidgets('no fund: no card, and a way to add one', (tester) async {
      final api = _goalsApi();
      api.responses['getBuckets'] = [
        {
          'id': 1,
          'name': 'House',
          'status': 'active',
          'balance': 10.0,
          'is_split_routing': false,
          'icon': 'shield',
          'allocations': [
            {'account_name': 'Checking', 'percentage': 10, 'income_source_name': 'Sam paycheck'},
          ],
          'pace': <String, dynamic>{},
        }
      ];
      await _pump(tester, GoalsScreen(api: api));
      expect(find.byKey(const ValueKey('carefree-card-1')), findsNothing);
      expect(find.text('Add a Carefree fund'), findsOneWidget);
    });

    testWidgets('a member with no goals can still make a Carefree fund (it does not depend on goals)', (tester) async {
      await _pump(tester, GoalsScreen(api: _goalsApi()));
      expect(find.text('No goals yet'), findsOneWidget);
      expect(find.text('Add a Carefree fund'), findsOneWidget);
      await tester.tap(find.text('Add a Carefree fund'));
      await tester.pumpAndSettle();
      expect(find.text('Create a Carefree fund'), findsOneWidget);
    });

    testWidgets('with a fund the card shows, even with no goals', (tester) async {
      await _pump(tester, GoalsScreen(api: _goalsApi(fund: _fund())));
      expect(find.byKey(const ValueKey('carefree-card-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('carefree-banner-1')), findsNothing);
    });

    testWidgets('below zero the screen warns at the top as well as on the card', (tester) async {
      await _pump(tester, GoalsScreen(api: _goalsApi(fund: _fund(balance: -38.2, negative: true))));
      expect(find.byKey(const ValueKey('carefree-banner-1')), findsOneWidget);
      expect(find.text('Carefree spending is over by \$38.20'), findsOneWidget);
    });

    testWidgets('goals still show when the fund cannot be read', (tester) async {
      final api = _goalsApi();
      api.failing.add('getCarefreeFunds');
      api.responses['getBuckets'] = [
        {
          'id': 1,
          'name': 'House',
          'status': 'active',
          'balance': 10.0,
          'is_split_routing': false,
          'icon': 'shield',
          'allocations': [
            {'account_name': 'Checking', 'percentage': 10, 'income_source_name': 'Sam paycheck'},
          ],
          'pace': <String, dynamic>{},
        }
      ];
      await _pump(tester, GoalsScreen(api: api));
      expect(find.text('House'), findsOneWidget);
    });
  });
}
