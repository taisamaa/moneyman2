import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/update_balances_screen.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: AppTheme.darkTheme,
    home: child,
  );
}

void main() {
  group('UpdateBalancesScreen', () {
    testWidgets('renders one row per account, pre-filled with the current balance',
        (tester) async {
      await tester.pumpWidget(_wrap(UpdateBalancesScreen(
        accounts: const [
          {'id': 1, 'name': 'Checking', 'balance': 1000.0},
          {'id': 2, 'name': 'Savings', 'balance': 5000.0},
        ],
        buckets: const [],
      )));

      expect(find.text('Checking'), findsOneWidget);
      expect(find.text('Savings'), findsOneWidget);
      expect(find.text('Now \$1,000.00'), findsOneWidget);
      expect(find.text('Now \$5,000.00'), findsOneWidget);
      expect(find.text('No changes'), findsOneWidget);
    });

    testWidgets('typing a higher total shows a routes-into-buckets delta note',
        (tester) async {
      await tester.pumpWidget(_wrap(UpdateBalancesScreen(
        accounts: const [
          {'id': 1, 'name': 'Checking', 'balance': 1000.0},
        ],
        buckets: const [],
      )));

      await tester.enterText(find.byType(TextField), '1200.00');
      await tester.pump();

      expect(find.textContaining('routes into linked buckets'), findsOneWidget);
      expect(find.text('Save 1 change'), findsOneWidget);
    });

    testWidgets('a decrease with no linked bucket is blocked and flagged, not saveable',
        (tester) async {
      await tester.pumpWidget(_wrap(UpdateBalancesScreen(
        accounts: const [
          {'id': 1, 'name': 'Checking', 'balance': 1000.0},
        ],
        buckets: const [], // no bucket linked to "Checking"
      )));

      await tester.enterText(find.byType(TextField), '800.00');
      await tester.pump();

      expect(find.textContaining('Edit on the account screen'), findsOneWidget);
      // The row is blocked, so it doesn't count toward the save total.
      expect(find.text('No changes'), findsOneWidget);
      expect(
        find.text('Some decreases have no linked goal and will be skipped.'),
        findsOneWidget,
      );
    });

    testWidgets('a decrease with a linked bucket offers a bucket picker and is saveable',
        (tester) async {
      await tester.pumpWidget(_wrap(UpdateBalancesScreen(
        accounts: const [
          {'id': 1, 'name': 'Checking', 'balance': 1000.0},
        ],
        buckets: const [
          {
            'id': 10,
            'name': 'Rent',
            'allocations': [
              {'account_name': 'Checking', 'percentage': 100},
            ],
          },
        ],
      )));

      await tester.enterText(find.byType(TextField), '800.00');
      await tester.pump();

      expect(find.byType(DropdownButtonFormField<int>), findsOneWidget);
      expect(find.text('Save 1 change'), findsOneWidget);
      expect(
        find.text('Some decreases have no linked goal and will be skipped.'),
        findsNothing,
      );
    });

    testWidgets('a negligible edit (rounding noise) does not count as a change',
        (tester) async {
      await tester.pumpWidget(_wrap(UpdateBalancesScreen(
        accounts: const [
          {'id': 1, 'name': 'Checking', 'balance': 1000.0},
        ],
        buckets: const [],
      )));

      // Same value, just re-typed — delta is 0, must not count as a change.
      await tester.enterText(find.byType(TextField), '1000.00');
      await tester.pump();

      expect(find.text('No changes'), findsOneWidget);
    });
  });
}
