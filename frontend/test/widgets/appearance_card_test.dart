import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/core/theme_controller.dart';
import 'package:frontend/widgets/appearance_card.dart';
import 'package:frontend/widgets/theme_bridge.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fonts.dart';

Future<void> _show(WidgetTester tester) async {
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.lightTheme,
    darkTheme: AppTheme.darkTheme,
    themeMode: ThemeMode.dark,
    home: const Scaffold(body: SingleChildScrollView(child: AppearanceCard())),
  ));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadAppFonts);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ThemeController.instance.resetForTest();
  });
  tearDown(() => AppTheme.brightness = Brightness.dark);

  testWidgets('offers System, Light and Dark, with System chosen by default and said in words', (tester) async {
    await _show(tester);
    expect(find.text('System'), findsOneWidget);
    expect(find.text('Light'), findsOneWidget);
    expect(find.text('Dark'), findsOneWidget);
    expect(find.textContaining('Matches your phone'), findsOneWidget);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);   // only the chosen tile has the check mark
  });

  testWidgets('System names what the phone is set to right now', (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await _show(tester);
    expect(find.textContaining('(light now)'), findsOneWidget);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    await tester.pumpAndSettle();
    expect(find.textContaining('(dark now)'), findsOneWidget);
  });

  testWidgets('tapping a tile chooses it, says what it means, and the controller remembers', (tester) async {
    await _show(tester);
    await tester.tap(find.byKey(const ValueKey('theme-light')));
    await tester.pumpAndSettle();
    expect(ThemeController.instance.mode, ThemeMode.light);
    expect(find.text('Always light, whatever your phone is set to.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('theme-dark')));
    await tester.pumpAndSettle();
    expect(find.text('Always dark, whatever your phone is set to.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('theme-system')));
    await tester.pumpAndSettle();
    expect(ThemeController.instance.mode, ThemeMode.system);
    final saved = (await SharedPreferences.getInstance()).getString('theme_mode');
    expect(saved, 'system');
  });

  testWidgets('each tile is described for a screen reader and the chosen one says it is selected', (tester) async {
    final handle = tester.ensureSemantics();
    await _show(tester);
    final system = tester.getSemantics(find.byKey(const ValueKey('theme-system')));
    final light = tester.getSemantics(find.byKey(const ValueKey('theme-light')));
    expect(system.label, contains('System theme'));
    expect(system.flagsCollection.isSelected, ui.Tristate.isTrue);
    expect(system.flagsCollection.isButton, isTrue);
    expect(light.label, contains('Light theme'));
    expect(light.flagsCollection.isSelected, isNot(ui.Tristate.isTrue));
    handle.dispose();
  });

  testWidgets('switching theme repaints a screen that reads a colour role directly, without losing its state', (tester) async {
    // A screen that never calls Theme.of: it reads AppTheme.surfaceHigh, as most of the app does.
    final counter = ValueNotifier<int>(0);
    await tester.pumpWidget(ListenableBuilder(
      listenable: ThemeController.instance,
      builder: (context, _) => MaterialApp(
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: ThemeController.instance.mode,
        builder: (context, child) => ThemeBridge(child: child!),
        home: Scaffold(
          body: StatefulBuilder(builder: (context, set) {
            return GestureDetector(
              onTap: () => set(() => counter.value++),
              child: Container(key: const ValueKey('probe'), width: 50, height: 50, color: AppTheme.surfaceHigh, child: Text('${counter.value}')),
            );
          }),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    Color probe() => (tester.widget<Container>(find.byKey(const ValueKey('probe'))).color)!;

    await ThemeController.instance.set(ThemeMode.dark);
    await tester.pumpAndSettle();
    expect(probe(), AppPalette.dark.surfaceHigh);

    await tester.tap(find.byKey(const ValueKey('probe')));    // state the member created
    await tester.pump();
    expect(find.text('1'), findsOneWidget);

    await ThemeController.instance.set(ThemeMode.light);
    await tester.pumpAndSettle();
    expect(probe(), AppPalette.light.surfaceHigh);             // repainted for the new theme
    expect(find.text('1'), findsOneWidget);                    // and nothing was reset
  });
}
