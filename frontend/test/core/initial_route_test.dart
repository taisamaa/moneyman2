import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/main.dart' show initialRouteFor;
import 'package:frontend/services/backend_config.dart';

/// Regression for the "setup screen reappears after the first sign-in" bug: a fresh install froze `hasBackend = false` at
/// launch, so when the app's Navigator was rebuilt after login it started at /setup again. The route is now derived from
/// BackendConfig.chosen, which the setup screen flips once the user connects.
void main() {
  test('starts at setup until a backend is chosen, then at home', () {
    expect(initialRouteFor(backendChosen: false), '/setup');
    expect(initialRouteFor(backendChosen: true), '/home');
  });

  testWidgets('a Navigator rebuilt after the backend was chosen starts at home, not setup', (tester) async {
    BackendConfig.chosen.value = false;
    final started = <String>[];

    // Mirrors FinanceApp: the app listens to the flag and a (re)built Navigator reads initialRoute.
    Widget app() => ValueListenableBuilder<bool>(
          valueListenable: BackendConfig.chosen,
          builder: (context, chosen, _) => MaterialApp(
            initialRoute: initialRouteFor(backendChosen: chosen),
            routes: {
              '/setup': (_) => Builder(builder: (_) {
                    started.add('/setup');
                    return const SizedBox();
                  }),
              '/home': (_) => Builder(builder: (_) {
                    started.add('/home');
                    return const SizedBox();
                  }),
            },
          ),
        );

    await tester.pumpWidget(app());
    expect(started.last, '/setup'); // fresh install

    BackendConfig.chosen.value = true; // the user connected on the setup screen
    await tester.pumpWidget(const SizedBox()); // the Navigator is torn down (session ended / login shown)
    started.clear();
    await tester.pumpWidget(app()); // ...and rebuilt after the first sign-in
    expect(started.last, '/home');

    BackendConfig.chosen.value = false; // leave the flag as a test found it
  });
}
