import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/data_refresh.dart';
import 'package:frontend/core/shell_nav.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/navigation_shell.dart';

import '../helpers/fonts.dart';

const _labels = ['Dashboard', 'Invest', 'Expenses', 'MoneyMap', 'Goals'];

Widget _shell() => MaterialApp(
      theme: AppTheme.darkTheme,
      home: NavigationShell(screens: [for (final l in _labels) Center(child: Text('screen:$l'))]),
    );

Future<void> _size(WidgetTester tester, double width) async {
  tester.view.physicalSize = Size(width * 3, 900 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
}

void main() {
  setUpAll(loadAppFonts);
  setUp(() {
    ShellNav.request.value = null;
    ShellNav.moneyMapSection.value = 'overview';
  });

  group('the tabs', () {
    testWidgets('a phone has five tabs in order, MoneyMap right after Expenses', (tester) async {
      await _size(tester, 390);
      await tester.pumpWidget(_shell());
      final bar = tester.widget<NavigationBar>(find.byType(NavigationBar));
      expect(bar.destinations.length, 5);
      final labels = [for (final d in bar.destinations) (d as NavigationDestination).label];
      expect(labels, _labels);
      expect(labels.indexOf('MoneyMap'), labels.indexOf('Expenses') + 1);
    });

    testWidgets('a wide screen has the same five in its side rail', (tester) async {
      await _size(tester, 1000);
      await tester.pumpWidget(_shell());
      final rail = tester.widget<NavigationRail>(find.byType(NavigationRail));
      expect(rail.destinations.map((d) => (d.label as Text).data), _labels);
    });

    testWidgets('opens on the Dashboard and tapping MoneyMap shows the MoneyMap tab', (tester) async {
      await _size(tester, 390);
      await tester.pumpWidget(_shell());
      expect(find.text('screen:Dashboard'), findsOneWidget);
      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('MoneyMap')));
      await tester.pumpAndSettle();
      expect(find.text('screen:MoneyMap'), findsOneWidget);
      expect(find.text('screen:Dashboard'), findsNothing);
    });

    testWidgets('Goals (Buckets and Routing as one tab, v0.13.0) is the last tab', (tester) async {
      await _size(tester, 390);
      await tester.pumpWidget(_shell());
      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Goals')));
      await tester.pumpAndSettle();
      expect(find.text('screen:Goals'), findsOneWidget);
    });
  });

  group('asking for a tab from another screen (ShellNav)', () {
    testWidgets('lands on the tab and on the requested MoneyMap section', (tester) async {
      await _size(tester, 390);
      await tester.pumpWidget(_shell());
      ShellNav.open(ShellTab.moneyMap, moneyMapSection: 'budgets');
      await tester.pumpAndSettle();
      expect(find.text('screen:MoneyMap'), findsOneWidget);
      expect(ShellNav.moneyMapSection.value, 'budgets');
      expect(ShellNav.request.value, isNull); // consumed, so asking again notifies again
    });

    testWidgets('closes a screen that was pushed on top before switching', (tester) async {
      await _size(tester, 390);
      await tester.pumpWidget(_shell());
      final nav = tester.state<NavigatorState>(find.byType(Navigator));
      nav.push(MaterialPageRoute(builder: (_) => const Scaffold(body: Center(child: Text('pushed screen')))));
      await tester.pumpAndSettle();
      expect(find.text('pushed screen'), findsOneWidget);
      ShellNav.open(ShellTab.moneyMap);
      await tester.pumpAndSettle();
      expect(find.text('pushed screen'), findsNothing);
      expect(find.text('screen:MoneyMap'), findsOneWidget);
    });

    testWidgets('asking for the same tab twice works twice', (tester) async {
      await _size(tester, 390);
      await tester.pumpWidget(_shell());
      ShellNav.open(ShellTab.expenses);
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Invest')));
      await tester.pumpAndSettle();
      ShellNav.open(ShellTab.expenses);
      await tester.pumpAndSettle();
      expect(find.text('screen:Expenses'), findsOneWidget);
    });

    test('the tab order matches the bar', () {
      expect(ShellTab.values.map((t) => t.name), ['dashboard', 'invest', 'expenses', 'moneyMap', 'goals']);
    });

    testWidgets('stops listening when the shell goes away', (tester) async {
      await _size(tester, 390);
      await tester.pumpWidget(_shell());
      await tester.pumpWidget(const SizedBox());
      ShellNav.open(ShellTab.moneyMap); // must not throw for a disposed shell
      await tester.pump();
      expect(tester.takeException(), isNull);
      ShellNav.request.value = null;
    });
  });

  group('server data changed behind the tabs (DataRefresh)', () {
    testWidgets('the visible tab is rebuilt so it reloads, and stays on the same tab', (tester) async {
      await _size(tester, 390);
      var builds = 0;
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.darkTheme,
        home: NavigationShell(screens: [
          _Counting(onInit: () => builds++),
          for (final l in _labels.skip(1)) Center(child: Text('screen:$l')),
        ]),
      ));
      expect(builds, 1);
      DataRefresh.bump();
      await tester.pumpAndSettle();
      expect(builds, 2);

      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Goals')));
      await tester.pumpAndSettle();
      DataRefresh.bump();
      await tester.pumpAndSettle();
      expect(find.text('screen:Goals'), findsOneWidget); // still on Goals
    });
  });
}

class _Counting extends StatefulWidget {
  final VoidCallback onInit;
  const _Counting({required this.onInit});
  @override
  State<_Counting> createState() => _CountingState();
}

class _CountingState extends State<_Counting> {
  @override
  void initState() {
    super.initState();
    widget.onInit();
  }

  @override
  Widget build(BuildContext context) => const Center(child: Text('screen:Dashboard'));
}
