import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:frontend/screens/no_ledger_screen.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/services/ledger_controller.dart';
import 'package:frontend/widgets/ledger_gate.dart';

/// Counts how many times it is built from scratch — a re-keyed subtree is a brand-new State.
class _Probe extends StatefulWidget {
  const _Probe();
  static int created = 0;
  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe> {
  @override
  void initState() {
    super.initState();
    _Probe.created++;
  }

  @override
  Widget build(BuildContext context) => Text('app for ledger ${ApiService.activeLedgerId}');
}

void main() {
  final c = LedgerController.instance;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    c.fetchLedgers = () async => {'ledgers': c.ledgers, 'pending_requests': [], 'active_ledger_id': c.activeId};
    c.sendActivate = (_) async {};
    c.fetchRequestable = () async => [];
    c.sendJoinRequest = (_) async {};
    _Probe.created = 0;
    c.ledgers = [
      {'id': 1, 'name': 'Default', 'is_default': true},
      {'id': 2, 'name': 'Parents', 'is_default': false},
    ];
    c.pendingRequests = [];
    c.activeId = 1;
    c.loaded = true;
    c.error = null;
    ApiService.activeLedgerId = 1;
  });

  testWidgets('a user in no ledger gets the "not part of any ledger" screen instead of the app', (tester) async {
    c.ledgers = [];
    await tester.pumpWidget(const MaterialApp(home: LedgerGate(child: _Probe())));
    await tester.pump();
    expect(find.byType(NoLedgerScreen), findsOneWidget);
    expect(find.byType(_Probe), findsNothing);
  });

  testWidgets('a user with a ledger sees the app', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: LedgerGate(child: _Probe())));
    expect(find.text('app for ledger 1'), findsOneWidget);
    expect(find.byType(NoLedgerScreen), findsNothing);
  });

  testWidgets('switching ledgers rebuilds the whole app under the new ledger (nothing stale survives)', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: LedgerGate(child: _Probe())));
    expect(_Probe.created, 1);

    await c.switchTo(2);
    await tester.pump();

    expect(_Probe.created, 2); // a fresh State, not a rebuild of the old one
    expect(find.text('app for ledger 2'), findsOneWidget);
    expect(ApiService.activeLedgerId, 2);
  });

  testWidgets('switching to the ledger that is already active does nothing', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: LedgerGate(child: _Probe())));
    await c.switchTo(1);
    await tester.pump();
    expect(_Probe.created, 1);
  });

  testWidgets('the choice is remembered for next launch', (tester) async {
    await c.switchTo(2);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getInt('active_ledger_id'), 2);
  });

  testWidgets('reset (on logout) forgets the ledgers and the choice', (tester) async {
    await c.switchTo(2);
    await c.reset();
    expect(c.ledgers, isEmpty);
    expect(c.activeId, isNull);
    expect(c.loaded, isFalse);
    expect(ApiService.activeLedgerId, isNull);
    expect((await SharedPreferences.getInstance()).getInt('active_ledger_id'), isNull);
  });

  testWidgets('the session ending (even by an expired token) clears it too', (tester) async {
    expect(c.loaded, isTrue);
    ApiService.isLoggedIn.value = false;
    await tester.pump();
    expect(c.loaded, isFalse);
    expect(c.ledgers, isEmpty);
    ApiService.isLoggedIn.value = true; // restore for other tests
  });
}
