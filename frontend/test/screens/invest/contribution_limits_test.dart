import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/screens/invest/contribution_limits_section.dart';

import '../../helpers/fake_api.dart';

class _Api extends FakeApi {
  Map<String, dynamic> data = {};
  final List<Object?> saved = [];

  @override
  Future<Map<String, dynamic>> getContributionLimits({int? year}) async => data;
  @override
  Future<void> setContribution({required int accountId, required int year, double? contributed}) async => saved.add((accountId, year, contributed));
  @override
  Future<void> showContributionLimit({required int accountId, required int year}) async => saved.add(('show', accountId));
}

Map<String, dynamic> _data({List<Map<String, dynamic>> cards = const [], List<Map<String, dynamic>> idle = const []}) =>
    {'year': 2026, 'years': [2026, 2027], 'age_band': 'under50', 'hsa_family': false, 'cards': cards, 'idle': idle, 'figures': <Map<String, dynamic>>[]};

Map<String, dynamic> _card(String group, {num? contributed, num limit = 24500}) => {
      'group': group,
      'limit': limit,
      'contributed': contributed,
      'left': contributed == null ? null : limit - contributed,
      'incomplete': contributed == null,
      'accounts': [
        {'account_id': 7, 'name': 'Work plan', 'type': '401k', 'contributed': contributed, 'source': contributed == null ? 'unknown' : 'bank'}
      ],
    };

Future<void> _pump(WidgetTester t, _Api api) async {
  await t.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: ContributionLimitsSection(api: api)))));
  await t.pumpAndSettle();
}

void main() {
  testWidgets('scrolling away and back keeps the section as it was', (t) async {
    final api = _Api()..data = _data(cards: [_card('workplace', contributed: 9600)]);
    final scroll = ScrollController();
    await t.pumpWidget(MaterialApp(
        home: Scaffold(body: ListView(controller: scroll, children: [ContributionLimitsSection(api: api), const SizedBox(height: 3000)]))));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('limits-figures')));
    await t.pumpAndSettle();
    scroll.jumpTo(2500);
    await t.pumpAndSettle();
    scroll.jumpTo(0);
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('limits-age')), findsOneWidget);
  });

  testWidgets('nothing is drawn when no account has a limit', (t) async {
    await _pump(t, _Api()..data = _data());
    expect(find.text('Room left to contribute'), findsNothing);
  });

  testWidgets('a card shows the room left and only the groups sent', (t) async {
    await _pump(t, _Api()..data = _data(cards: [_card('workplace', contributed: 9600)]));
    expect(find.byKey(const ValueKey('limit-workplace')), findsOneWidget);
    expect(find.byKey(const ValueKey('limit-ira')), findsNothing);
    expect(find.textContaining('14,900'), findsOneWidget);
  });

  testWidgets('going over a limit says by how much, not that nothing is left', (t) async {
    await _pump(t, _Api()..data = _data(cards: [_card('workplace', contributed: 30000)]));
    expect(find.textContaining('Over by'), findsOneWidget);
    expect(find.textContaining('5,500'), findsOneWidget);
    expect(t.widget<Text>(find.byKey(const ValueKey('limit-left-workplace'))).data, startsWith('Over by'));
  });

  testWidgets('an amount the bank does not report is unknown, not zero', (t) async {
    await _pump(t, _Api()..data = _data(cards: [_card('workplace')]));
    expect(find.text('Amount unknown'), findsOneWidget);
  });

  testWidgets('typing a paystub figure saves it for that account and year', (t) async {
    final api = _Api()..data = _data(cards: [_card('workplace', contributed: 9600)]);
    await _pump(t, api);
    await t.tap(find.byKey(const ValueKey('limit-edit-7')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('limit-amount')), '11,000');
    await t.tap(find.byKey(const ValueKey('limit-save')));
    await t.pumpAndSettle();
    expect(api.saved, [(7, 2026, 11000.0)]);
  });

  testWidgets('an idle account offers its limit instead of a card', (t) async {
    final api = _Api()..data = _data(idle: [{'account_id': 9, 'name': 'Old job', 'type': '401k'}]);
    await _pump(t, api);
    await t.tap(find.text('Show limit'));
    await t.pumpAndSettle();
    expect(api.saved, [('show', 9)]);
  });
}
