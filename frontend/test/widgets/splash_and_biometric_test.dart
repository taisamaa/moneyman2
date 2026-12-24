import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/account_type.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/biometric_offer_screen.dart';
import 'package:frontend/widgets/splash_screen.dart';

import '../helpers/fonts.dart';

Future<void> _pump(WidgetTester tester, Widget child, {Size size = const Size(390, 844)}) async {
  tester.view.physicalSize = Size(size.width * 3, size.height * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: Scaffold(body: child)));
  await tester.pump();
}

void main() {
  setUpAll(loadAppFonts);

  group('splash screen', () {
    testWidgets('the logo is in the middle of the screen and the loading bar is centred across it, under the logo', (tester) async {
      await _pump(tester, const SplashScreen());
      final screen = Offset.zero & const Size(390, 844); // the whole screen, not just the splash's own box
      expect(tester.getRect(find.byKey(const ValueKey('splash-screen'))), screen);
      final logo = tester.getRect(find.byKey(const ValueKey('moneyman-tile')));
      final bar = tester.getRect(find.byKey(const ValueKey('splash-progress')));
      expect(logo.center.dx, closeTo(screen.center.dx, 0.5));
      expect(logo.center.dy, closeTo(screen.center.dy, 0.5));
      expect(logo.width, SplashScreen.logoSize);
      expect(bar.center.dx, closeTo(screen.center.dx, 0.5));
      expect(bar.top, greaterThan(logo.bottom));
    });

    testWidgets('the loading bar is moving (indeterminate) and the screen says it is loading to a screen reader', (tester) async {
      await _pump(tester, const SplashScreen());
      expect(tester.widget<LinearProgressIndicator>(find.byKey(const ValueKey('splash-progress'))).value, isNull);
      expect(find.bySemanticsLabel('MoneyMan is loading'), findsOneWidget);
    });

    testWidgets('it fits a small phone and a wide window', (tester) async {
      await _pump(tester, const SplashScreen(), size: const Size(320, 480));
      expect(tester.takeException(), isNull);
      await _pump(tester, const SplashScreen(), size: const Size(1200, 800));
      expect(tester.takeException(), isNull);
    });

    testWidgets('the very first screen (SplashApp) shows the splash in either theme', (tester) async {
      for (final mode in [ThemeMode.dark, ThemeMode.light]) {
        await tester.pumpWidget(SplashApp(mode: mode));
        await tester.pump();
        expect(find.byKey(const ValueKey('splash-screen')), findsOneWidget);
      }
    });
  });

  group('biometric offer', () {
    Future<List<String>> run(WidgetTester tester, {required bool authOk, required Future<void> Function() act}) async {
      final events = <String>[];
      await _pump(
        tester,
        BiometricOfferScreen(
          onDone: () => events.add('done'),
          authenticate: () async {
            events.add('authenticate');
            return authOk;
          },
          save: (v) async => events.add('save $v'),
        ),
      );
      await act();
      return events;
    }

    testWidgets('asks the question and offers Enable and Not now', (tester) async {
      await run(tester, authOk: true, act: () async {});
      expect(find.text('Unlock with your fingerprint or face?'), findsOneWidget);
      expect(find.text('Enable'), findsOneWidget);
      expect(find.text('Not now'), findsOneWidget);
    });

    testWidgets('Enable confirms once with the phone, turns it on and carries on', (tester) async {
      final events = await run(tester, authOk: true, act: () async {});
      await tester.tap(find.byKey(const ValueKey('biometric-enable')));
      await tester.pump();
      await tester.pump();
      expect(events, ['authenticate', 'save true', 'done']);
    });

    testWidgets('Enable that is not confirmed stays here with a plain message and changes nothing', (tester) async {
      final events = await run(tester, authOk: false, act: () async {});
      await tester.tap(find.byKey(const ValueKey('biometric-enable')));
      await tester.pump();
      await tester.pump();
      expect(events, ['authenticate']);
      expect(find.byKey(const ValueKey('biometric-error')), findsOneWidget);
      expect(find.text('Not now'), findsOneWidget);
    });

    testWidgets('Not now says it can be turned on later in settings, enables nothing and carries on', (tester) async {
      final events = await run(tester, authOk: true, act: () async {});
      await tester.tap(find.byKey(const ValueKey('biometric-not-now')));
      await tester.pump();
      expect(events, ['done']);
      expect(find.text('You can enable this later in settings.'), findsOneWidget);
    });
  });

  test('"Checking Acc" is shown as "Checking", everything else as it is', () {
    expect(accountTypeLabel('Checking Acc'), 'Checking');
    expect(accountTypeLabel('HYSA'), 'HYSA');
    expect(accountTypeLabel('Roth IRA'), 'Roth IRA');
    expect(accountTypeLabel(null), '');
  });
}
