import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/card_payments_section.dart';

import 'helpers/fake_api.dart';

Future<void> _pump(WidgetTester tester, FakeApi api) async {
  await tester.pumpWidget(MaterialApp(
      theme: AppTheme.darkTheme, home: Scaffold(body: SingleChildScrollView(child: CardPaymentsSection(api: api, onChanged: () {})))));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('says what is owed, what arrived and what is missing', (tester) async {
    final api = FakeApi()
      ..responses['getCardPayments'] = <String, dynamic>{
        'window_days': 90,
        'not_arrived': [
          {'date': '2026-12-01', 'amount': 40, 'account_name': 'Everyday'}
        ],
        'cards': [
          <String, dynamic>{
            'account_id': 1,
            'name': 'Card',
            'owed': 250,
            'as_of': '2026-12-19',
            'unmatched': [],
            'paired': [
              {
                'card': {'date': '2026-12-03', 'amount': 80},
                'bank': {'id': 7, 'account_name': 'Everyday'},
                'counted_as_spending': true
              }
            ],
          }
        ],
      };
    await _pump(tester, api);
    expect(find.text('Reported by the bank on 2026-12-19'), findsOneWidget);
    expect(find.textContaining('not seen on any card'), findsOneWidget);
    expect(find.text('Hide it'), findsOneWidget);
  });

  testWidgets('keeps its figures on show while a reload is fetching new ones', (tester) async {
    final api = FakeApi()
      ..responses['getCardPayments'] = <String, dynamic>{
        'not_arrived': [],
        'cards': [
          <String, dynamic>{'account_id': 1, 'name': 'Card', 'owed': 250, 'as_of': null, 'unmatched': [], 'paired': []}
        ],
      };
    Widget at(int revision) => MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(body: CardPaymentsSection(api: api, revision: revision, onChanged: () {})));
    await tester.pumpWidget(at(1));
    await tester.pumpAndSettle();
    await tester.pumpWidget(at(2));
    expect(find.text('Card payments'), findsOneWidget); // before the new answer lands
    await tester.pumpAndSettle();
    expect(api.count('getCardPayments'), 2);
  });

  testWidgets('is absent without a card', (tester) async {
    await _pump(tester, FakeApi()..responses['getCardPayments'] = <String, dynamic>{'cards': [], 'not_arrived': []});
    expect(find.text('Card payments'), findsNothing);
  });
}
