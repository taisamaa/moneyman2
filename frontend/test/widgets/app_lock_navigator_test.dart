import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/screens/login_screen.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/app_lock.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The sign-in screen has its own Navigator beside the app's. It must not use MaterialApp's HeroController: on the web, signing in
/// mounts the app's Navigator before the sign-in one is torn down, and the teardown then detaches the shared controller, so every later
/// push threw "Null check operator used on a null value" and no screen or menu opened until the page was reloaded.
void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });
  tearDown(() => ApiService.isLoggedIn.value = true);

  testWidgets("the sign-in Navigator does not share the app's HeroController", (tester) async {
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navigatorKey,
      builder: (context, child) => AppLock(child: child ?? const SizedBox.shrink()),
      home: const Scaffold(body: Text('the app')),
    ));
    await tester.pumpAndSettle();
    ApiService.isLoggedIn.value = false; // signed out: only the sign-in Navigator is mounted now
    await tester.pumpAndSettle();

    final signIn = tester.element(find.ancestor(of: find.byType(LoginScreen), matching: find.byType(Navigator)).first);
    expect(HeroControllerScope.maybeOf(signIn), isNull);
    expect(tester.takeException(), isNull);
  });
}
