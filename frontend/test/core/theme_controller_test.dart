import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final c = ThemeController.instance;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    c.resetForTest();
  });

  test('the default is System', () async {
    await c.load();
    expect(c.mode, ThemeMode.system);
  });

  test('a saved choice comes back on the next launch', () async {
    await c.set(ThemeMode.light);
    c.resetForTest();
    expect(c.mode, ThemeMode.system);
    await c.load();
    expect(c.mode, ThemeMode.light);
    await c.set(ThemeMode.dark);
    c.resetForTest();
    await c.load();
    expect(c.mode, ThemeMode.dark);
  });

  test('an unknown stored value falls back to System', () async {
    SharedPreferences.setMockInitialValues({'theme_mode': 'purple'});
    await c.load();
    expect(c.mode, ThemeMode.system);
    expect(ThemeController.parse(null), ThemeMode.system);
  });

  test('choosing tells listeners once, and choosing the same again does nothing', () async {
    var n = 0;
    void listener() => n++;
    c.addListener(listener);
    addTearDown(() => c.removeListener(listener));
    await c.set(ThemeMode.light);
    await c.set(ThemeMode.light);
    expect(n, 1);
    await c.set(ThemeMode.system);
    expect(n, 2);
  });
}
