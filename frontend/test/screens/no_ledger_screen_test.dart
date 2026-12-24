import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/no_ledger_screen.dart';
import 'package:frontend/services/ledger_controller.dart';

void main() {
  final controller = LedgerController.instance;

  setUp(() {
    controller.fetchLedgers = () async => {'ledgers': <Map<String, dynamic>>[], 'pending_requests': [], 'active_ledger_id': null};
    controller.sendActivate = (_) async {};
    controller.ledgers = [];
    controller.pendingRequests = [];
    controller.loaded = true;
  });

  Widget screen({List<Map<String, dynamic>> joinable = const [], Future<void> Function(int)? send}) {
    controller.fetchRequestable = () async => joinable;
    controller.sendJoinRequest = send ?? (_) async {};
    // The app theme makes buttons full-width; render under it so a button in a Row can't silently break.
    return MaterialApp(theme: AppTheme.darkTheme, home: NoLedgerScreen(controller: controller));
  }

  testWidgets('explains the situation and offers a way forward, never any financial data', (tester) async {
    await tester.pumpWidget(screen());
    await tester.pump();

    expect(find.text("You're not part of any ledger"), findsOneWidget);
    expect(find.textContaining('Your admin needs to add you'), findsOneWidget);
    expect(find.text('Check again'), findsOneWidget);
    expect(find.byTooltip('Log out'), findsOneWidget);
    expect(find.text('There are no ledgers to join yet.'), findsOneWidget);
  });

  testWidgets('lists ledger names to ask to join and sends the request for the one tapped', (tester) async {
    int? requested;
    await tester.pumpWidget(screen(
      joinable: [
        {'id': 1, 'name': 'Default'},
        {'id': 2, 'name': 'Parents'},
      ],
      send: (id) async => requested = id,
    ));
    await tester.pump();

    expect(find.text('Default'), findsOneWidget);
    expect(find.text('Parents'), findsOneWidget);
    expect(find.text('Ask to join'), findsNWidgets(2));

    await tester.tap(find.text('Ask to join').last);
    await tester.pump();
    expect(requested, 2);
  });

  testWidgets('a ledger with a pending request shows that instead of the button', (tester) async {
    controller.pendingRequests = [
      {'id': 9, 'ledger_id': 1, 'ledger_name': 'Default', 'status': 'pending'},
    ];
    await tester.pumpWidget(screen(joinable: [
      {'id': 1, 'name': 'Default'},
      {'id': 2, 'name': 'Parents'},
    ]));
    await tester.pump();

    expect(find.text('Request pending'), findsOneWidget);
    expect(find.text('Ask to join'), findsOneWidget); // only the other ledger can still be asked
  });
}
