import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/app_updater.dart';

/// The server only carries the production APK, so only the production app may offer to install it.
void main() {
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('the dev app never offers the production APK as its own update', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(AppUpdater(flavor: 'dev').supported, isFalse);
  });

  test('the production app, and a build without a flavor, can update on Android only', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(AppUpdater(flavor: 'prod').supported, isTrue);
    expect(AppUpdater(flavor: null).supported, isTrue);
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    expect(AppUpdater(flavor: 'prod').supported, isFalse);
  });
}
