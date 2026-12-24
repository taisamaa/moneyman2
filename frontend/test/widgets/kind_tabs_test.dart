import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/kind_tabs.dart';

const _tabs = [
  KindTabSpec(value: 'expense', label: 'Spending', accent: Colors.white),
  KindTabSpec(value: 'income', label: 'Income', accent: Colors.green),
  KindTabSpec(value: 'credit', label: 'Credits', accent: Colors.cyan),
  KindTabSpec(value: 'hysa', label: 'HYSA', accent: Colors.purple),
  KindTabSpec(value: 'uncategorized', label: 'Uncategorized', accent: Colors.amber, badge: 3),
];

// Rendered under the app theme at a small phone width: an overflow or a theme-forced width would fail these tests.
Widget _host(Widget child, {double width = 320}) => MaterialApp(
      theme: AppTheme.darkTheme,
      home: Scaffold(body: Center(child: SizedBox(width: width, child: child))),
    );

void main() {
  testWidgets('shows every view as a scrollable tab, with a count badge, without overflowing a narrow phone', (tester) async {
    await tester.pumpWidget(_host(KindTabs(kind: 'expense', tabs: _tabs, onChanged: (_) {})));
    for (final label in ['Spending', 'Income', 'Credits', 'HYSA', 'Uncategorized']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.text('3'), findsOneWidget); // the Uncategorized badge
    expect(find.byType(Badge), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping a tab reports its value', (tester) async {
    String? picked;
    await tester.pumpWidget(_host(KindTabs(kind: 'expense', tabs: _tabs, onChanged: (v) => picked = v), width: 411));
    await tester.tap(find.text('Income'));
    await tester.pumpAndSettle();
    expect(picked, 'income');
  });

  testWidgets('a tab off the edge can be reached by scrolling', (tester) async {
    String? picked;
    await tester.pumpWidget(_host(KindTabs(kind: 'expense', tabs: _tabs, onChanged: (v) => picked = v)));
    await tester.ensureVisible(find.text('Uncategorized'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Uncategorized'));
    await tester.pumpAndSettle();
    expect(picked, 'uncategorized');
  });

  testWidgets('follows the screen when the view is changed from outside', (tester) async {
    var kind = 'expense';
    late StateSetter set;
    await tester.pumpWidget(_host(StatefulBuilder(builder: (context, setState) {
      set = setState;
      return KindTabs(kind: kind, tabs: _tabs, onChanged: (_) {});
    })));
    set(() => kind = 'hysa');
    await tester.pumpAndSettle();
    expect(tester.widget<TabBar>(find.byType(TabBar)).controller!.index, 3);
  });

  testWidgets('no badge when there is nothing to decide', (tester) async {
    final none = [for (final t in _tabs) KindTabSpec(value: t.value, label: t.label, accent: t.accent)];
    await tester.pumpWidget(_host(KindTabs(kind: 'expense', tabs: none, onChanged: (_) {})));
    expect(find.byType(Badge), findsNothing);
  });

  testWidgets('SubSegments shows both sides with their totals and reports the choice', (tester) async {
    bool? right;
    await tester.pumpWidget(_host(SubSegments(
      leftLabel: 'To sort',
      leftValue: '3 lines',
      rightLabel: 'Hidden payments',
      rightValue: '2 lines',
      rightSelected: false,
      onChanged: (v) => right = v,
    )));
    expect(find.text('To sort'), findsOneWidget);
    expect(find.text('3 lines'), findsOneWidget);
    expect(find.text('Hidden payments'), findsOneWidget);
    await tester.tap(find.text('Hidden payments'));
    await tester.pumpAndSettle();
    expect(right, isTrue);
    expect(tester.takeException(), isNull);
  });
}
