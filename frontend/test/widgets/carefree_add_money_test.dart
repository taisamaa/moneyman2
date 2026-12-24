import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/goals_screen.dart';
import 'package:frontend/widgets/carefree_add_money.dart';

import '../helpers/fake_api.dart';
import '../helpers/fonts.dart';

Map<String, dynamic> _fund({double extra = 0}) => {
      'id': 1,
      'name': 'Fun',
      'started_on': '2026-12-01',
      'monthly_amount': 200.0,
      'next_amount': null,
      'next_topup_on': '2027-01-01',
      'topped_up': 200.0,
      'extra_added': extra,
      'spent': 0.0,
      'balance': 200.0 + extra,
      'negative': false,
      'tagged_count': 0,
      'schedule': [
        {'from': '2026-12-01', 'until': null, 'amount': 200.0, 'pending': false},
      ],
    };

Map<String, dynamic> _stream(int id, String name, double deposits, double available, {String kind = 'source'}) =>
    {'kind': kind, 'id': id, 'name': name, 'month': '2026-12-01', 'deposits': deposits, 'set_aside': deposits - available, 'available': available};

FakeApi _api({List<dynamic>? streams, List<dynamic>? added}) {
  final api = FakeApi();
  api.responses['getCarefreeStreams'] = streams ?? [_stream(1, 'Paycheck', 4000, 4000), _stream(2, 'Bonus', 300, 300, kind: 'category')];
  api.responses['getCarefreeAdditions'] = added ?? <dynamic>[];
  return api;
}

Future<void> _open(WidgetTester tester, FakeApi api) async {
  tester.view.physicalSize = const Size(390 * 3, 2400 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.darkTheme,
    home: Scaffold(body: CarefreeAddMoneySheet(api: api, fund: _fund())),
  ));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('lists the income streams with what each has left, and adds dollars from one', (tester) async {
    final api = _api();
    await _open(tester, api);
    expect(find.textContaining(r'Paycheck · $4,000.00 left of $4,000.00'), findsOneWidget);
    expect(find.textContaining(r'Bonus · $300.00 left of $300.00'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('add-money-stream-category:2')));
    await tester.enterText(find.byKey(const ValueKey('add-money-value')), '300');
    await tester.enterText(find.byKey(const ValueKey('add-money-note')), 'Annual bonus');
    await tester.pump();
    expect(find.byKey(const ValueKey('add-money-effect')), findsOneWidget);
    expect(find.textContaining(r'$0.00 would be left in Bonus'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('add-money-save')));
    await tester.pumpAndSettle();
    expect(api.addMoneySent, {'fundId': 1, 'streamKind': 'category', 'streamId': 2, 'amount': 300.0, 'percent': null, 'note': 'Annual bonus', 'month': '2026-12'});
  });

  testWidgets('a percentage shows the dollars it comes to and sends the percent', (tester) async {
    final api = _api();
    await _open(tester, api);
    await tester.tap(find.text('Percent (%)'));
    await tester.pump();
    await tester.enterText(find.byKey(const ValueKey('add-money-value')), '10');
    await tester.pump();
    expect(find.textContaining(r'$400.00 of Paycheck'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('add-money-save')));
    await tester.pumpAndSettle();
    expect(api.addMoneySent!['percent'], 10.0);
    expect(api.addMoneySent!['amount'], isNull);
  });

  testWidgets('more than the stream has left is refused on the spot and nothing is sent', (tester) async {
    final api = _api(streams: [_stream(2, 'Bonus', 300, 100)]);
    await _open(tester, api);
    await tester.enterText(find.byKey(const ValueKey('add-money-value')), '150');
    await tester.pump();
    expect(find.byKey(const ValueKey('add-money-problem')), findsOneWidget);
    expect(find.textContaining(r'Bonus has $100.00 left this month'), findsOneWidget);
    final save = tester.widget<FilledButton>(find.byKey(const ValueKey('add-money-save')));
    expect(save.onPressed, isNull);
    expect(api.addMoneySent, isNull);
  });

  testWidgets('a stream with no deposits says so', (tester) async {
    await _open(tester, _api(streams: [_stream(3, 'Side gig', 0, 0)]));
    expect(find.textContaining('Side gig · no deposits this month'), findsOneWidget);
  });

  testWidgets('no streams at all explains where to make one', (tester) async {
    await _open(tester, _api(streams: []));
    expect(find.byKey(const ValueKey('add-money-no-streams')), findsOneWidget);
  });

  testWidgets('what was added before is listed and can be removed', (tester) async {
    final api = _api(added: [
      {'id': 7, 'fund_id': 1, 'source_name': 'Bonus', 'month': '2026-12-01', 'amount': 300.0, 'percent': null, 'note': 'Annual bonus'},
    ]);
    await _open(tester, api);
    expect(find.text(r'+$300.00'), findsOneWidget);
    expect(find.text('Dec 2026 · Annual bonus'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('add-money-remove-7')));
    await tester.pumpAndSettle();
    expect(api.removedAdditions, [7]);
  });

  testWidgets('the arrows step back to an earlier month, list its streams, and the money is taken from that month\'s income', (tester) async {
    final api = _api();
    api.responses['getCarefreeStreams:2026-11'] = [
      {'kind': 'category', 'id': 2, 'name': 'Bonus', 'month': '2026-11-01', 'deposits': 1000.0, 'set_aside': 0.0, 'available': 1000.0},
      {'kind': 'source', 'id': 1, 'name': 'Paycheck', 'month': '2026-11-01', 'deposits': 0.0, 'set_aside': 0.0, 'available': 0.0},
    ];
    await _open(tester, api);
    expect(find.text('December 2026'), findsOneWidget);
    expect(tester.widget<IconButton>(find.byKey(const ValueKey('add-money-month-next'))).onPressed, isNull); // never past this month
    await tester.tap(find.byKey(const ValueKey('add-money-month-prev')));
    await tester.pumpAndSettle();
    expect(api.streamMonthsAsked, [null, '2026-11']);
    expect(find.text('November 2026'), findsOneWidget);
    expect(find.textContaining(r'Bonus · $1,000.00 left of $1,000.00'), findsOneWidget);
    expect(find.textContaining('Paycheck · no deposits in November'), findsOneWidget);      // every stream is listed, with or without deposits
    await tester.tap(find.byKey(const ValueKey('add-money-stream-category:2')));
    await tester.enterText(find.byKey(const ValueKey('add-money-value')), '400');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('add-money-save')));
    await tester.pumpAndSettle();
    expect(api.addMoneySent!['month'], '2026-11');
    expect(api.addMoneySent!['amount'], 400.0);
    // and forward again
    await tester.tap(find.byKey(const ValueKey('add-money-month-next')));
    await tester.pumpAndSettle();
    expect(find.text('December 2026'), findsOneWidget);
  });

  testWidgets('a stream with no deposits in the chosen earlier month cannot be added from, and says so', (tester) async {
    final api = _api();
    api.responses['getCarefreeStreams:2026-11'] = [
      {'kind': 'source', 'id': 1, 'name': 'Paycheck', 'month': '2026-11-01', 'deposits': 0.0, 'set_aside': 0.0, 'available': 0.0},
    ];
    await _open(tester, api);
    await tester.tap(find.byKey(const ValueKey('add-money-month-prev')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('add-money-value')), '50');
    await tester.pump();
    expect(find.textContaining('Paycheck has no deposits in November'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byKey(const ValueKey('add-money-save'))).onPressed, isNull);
  });

  testWidgets('an addition taken from an earlier month\'s income says so in the history', (tester) async {
    final api = _api(added: [
      {'id': 8, 'fund_id': 1, 'source_name': 'Bonus', 'month': '2026-12-01', 'income_month': '2026-10-01', 'amount': 300.0, 'percent': null, 'note': null},
    ]);
    await _open(tester, api);
    expect(find.text('Dec 2026 · from Oct 2026 income'), findsOneWidget);
  });

  testWidgets('the Goals card has a separate Add money button and the card still opens the fund sheet', (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 2400 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final api = _api();
    api.responses['getBuckets'] = <dynamic>[];
    api.responses['getRouting'] = {'streams': [], 'issues': [], 'summary': {'base_monthly': 0.0, 'routed_monthly': 0.0, 'routed_pct': null}};
    api.responses['getAccounts'] = [];
    api.responses['getCategories:income'] = [];
    api.responses['getCarefreeFunds'] = [_fund(extra: 300)];
    await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: Scaffold(body: GoalsScreen(api: api))));
    await tester.pumpAndSettle();
    expect(find.text(r'$500.00'), findsWidgets); // the balance includes the extra
    expect(find.textContaining('of it from your income'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('carefree-add-money-1')));
    await tester.tap(find.byKey(const ValueKey('carefree-add-money-1')));
    await tester.pumpAndSettle();
    expect(find.text('Add money to Fun'), findsOneWidget);
  });
}
