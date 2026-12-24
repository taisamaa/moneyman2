import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/widgets/ledger_picker.dart';

void main() {
  final two = [
    {'id': 1, 'name': 'Default'},
    {'id': 2, 'name': 'Parents'},
  ];

  Widget host(List<Map<String, dynamic>> ledgers, Set<int> selected, ValueChanged<Set<int>> onChanged) =>
      MaterialApp(home: Scaffold(body: LedgerPicker(ledgers: ledgers, selected: selected, onChanged: onChanged)));

  testWidgets('is hidden when there is only one ledger — nothing to choose', (tester) async {
    await tester.pumpWidget(host([two.first], {}, (_) {}));
    expect(find.byType(FilterChip), findsNothing);
    expect(find.text('Ledgers'), findsNothing);
  });

  testWidgets('offers one chip per ledger and reports selections', (tester) async {
    Set<int> picked = {};
    await tester.pumpWidget(host(two, picked, (v) => picked = v));
    expect(find.byType(FilterChip), findsNWidgets(2));
    expect(find.textContaining('default ledger'), findsOneWidget); // the "leave empty" hint

    await tester.tap(find.text('Parents'));
    expect(picked, {2});
  });

  testWidgets('tapping a selected chip deselects it', (tester) async {
    Set<int> picked = {1, 2};
    await tester.pumpWidget(host(two, picked, (v) => picked = v));
    await tester.tap(find.text('Default'));
    expect(picked, {2});
  });
}
