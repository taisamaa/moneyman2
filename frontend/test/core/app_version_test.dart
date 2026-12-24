import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/app_version.dart';

/// The release version lives in three places: this app, pubspec.yaml, and the backend (APP_VERSION in backend/main.py). A release that
/// bumps one and forgets another would show mismatched versions in Settings, so they are checked against each other here.
void main() {
  test('pubspec.yaml carries the same release as the app constant', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final match = RegExp(r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)\s*$', multiLine: true).firstMatch(pubspec);
    expect(match, isNotNull, reason: 'pubspec.yaml needs a version like 0.11.0+11');
    expect(match!.group(1), kAppVersion);
  });

  test('the build number is above the old 1.0.0+1 builds so an installed app can be updated in place', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final build = int.parse(RegExp(r'^version:\s*[0-9.]+\+([0-9]+)', multiLine: true).firstMatch(pubspec)!.group(1)!);
    expect(build, greaterThan(1));
  });

  test('the backend reports the same release', () {
    final main = File('../backend/main.py');
    if (!main.existsSync()) return; // a checkout without the backend next to it
    final match = RegExp(r'^APP_VERSION\s*=\s*"([^"]+)"', multiLine: true).firstMatch(main.readAsStringSync());
    expect(match, isNotNull);
    expect(match!.group(1), kAppVersion);
  });

  test('is a plain major.minor.patch number', () {
    expect(RegExp(r'^\d+\.\d+\.\d+$').hasMatch(kAppVersion), isTrue);
  });
}
