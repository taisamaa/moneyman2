import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/app_version.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/nav_drawer.dart';

import '../helpers/fonts.dart';

Future<void> _openDrawer(WidgetTester tester) async {
  tester.view.physicalSize = const Size(390 * 3, 900 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  final key = GlobalKey<ScaffoldState>();
  await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: Scaffold(key: key, drawer: const AppNavDrawer(), body: const SizedBox())));
  key.currentState!.openDrawer();
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('budgeting no longer lives in the drawer: it is the MoneyMap tab', (tester) async {
    await _openDrawer(tester);
    expect(find.text('Money'), findsOneWidget);
    expect(find.text('Budget'), findsNothing);
    expect(find.text('Budget snapshot'), findsNothing);
    expect(find.text('Budgets'), findsNothing);
    expect(find.text('Budget categories'), findsNothing);
  });

  testWidgets('Recurring, Trips and the Home planner are listed under Money', (tester) async {
    await _openDrawer(tester);
    expect(find.text('Recurring & spread'), findsOneWidget);
    expect(find.text('Trips'), findsOneWidget);
    expect(find.text('Home planner'), findsOneWidget);
    final money = tester.getTopLeft(find.text('Money')).dy;
    expect(tester.getTopLeft(find.text('Recurring & spread')).dy, greaterThan(money));
    expect(tester.getTopLeft(find.text('Home planner')).dy, greaterThan(tester.getTopLeft(find.text('Recurring & spread')).dy));
  });

  testWidgets('the footer shows the app release, not the API contract version', (tester) async {
    await _openDrawer(tester);
    expect(find.text('MoneyMan v$kAppVersion'), findsOneWidget);
  });

  testWidgets('the rest of the menu is still there', (tester) async {
    await _openDrawer(tester);
    expect(find.text('Import statement'), findsOneWidget);
    expect(find.text('Export transactions'), findsOneWidget);
    expect(find.text('Category rules'), findsOneWidget);
    expect(find.text('Settings'), findsOneWidget);
  });
}
