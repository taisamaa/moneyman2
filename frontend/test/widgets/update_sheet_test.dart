import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:frontend/core/app_version.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/services/app_updater.dart';
import 'package:frontend/widgets/update_sheet.dart';

import '../helpers/fake_api.dart';
import '../helpers/fonts.dart';

class _FakeUpdater extends AppUpdater {
  bool allowed = true, hashOk = true, autoOn = true;
  String verdict = 'ok';
  final events = <String>[];
  @override
  bool get supported => true;
  @override
  Future<String> downloadPath(String version) async => '/cache/updates/MoneyMan-$version.apk';
  @override
  Future<bool> canInstall() async => allowed;
  @override
  Future<void> openInstallSettings() async => events.add('settings');
  @override
  Future<String> checkApk(String path) async => verdict;
  @override
  Future<void> install(String path) async => events.add('install $path');
  @override
  Future<bool> matches(String path, String sha256Hex) async => hashOk;
  @override
  Future<void> delete(String path) async => events.add('delete $path');
  @override
  Future<bool> autoCheck() async => autoOn;
  @override
  Future<void> setAutoCheck(bool on) async {
    autoOn = on;
    events.add('auto $on');
  }
}

Map<String, dynamic> _info(String v, {String notes = 'A Carefree fund.'}) => {'available': true, 'version': v, 'notes': notes, 'sha256': 'abc', 'size': 76000000};

Future<void> _open(WidgetTester tester, FakeApi api, _FakeUpdater updater) async {
  tester.view.physicalSize = const Size(390 * 3, 1800 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: Scaffold(body: UpdateSheet(api: api, updater: updater))));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadAppFonts);

  group('the daily automatic check', () {
    final updater = AppUpdater();
    final noon = DateTime(2026, 11, 30, 12);

    test('is due the first time, then not again for 24 hours, then due again', () async {
      SharedPreferences.setMockInitialValues({});
      expect(await updater.dueForAutoCheck(now: noon), isTrue);
      expect(await updater.dueForAutoCheck(now: noon.add(const Duration(hours: 23))), isFalse);
      expect(await updater.dueForAutoCheck(now: noon.add(const Duration(hours: 25))), isTrue);
    });

    test('never fires when switched off, and switching it back on works', () async {
      SharedPreferences.setMockInitialValues({});
      await updater.setAutoCheck(false);
      expect(await updater.autoCheck(), isFalse);
      expect(await updater.dueForAutoCheck(now: noon), isFalse);
      await updater.setAutoCheck(true);
      expect(await updater.dueForAutoCheck(now: noon), isTrue);
    });
  });

  test('versions compare by number, not by text', () {
    expect(compareVersions('0.13.1', '0.13.0'), 1);
    expect(compareVersions('0.13.0', '0.13.1'), -1);
    expect(compareVersions('0.13.0', '0.13.0'), 0);
    expect(compareVersions('0.13.10', '0.13.9'), 1);
    expect(compareVersions('1.0', '0.99.99'), 1);
    expect(compareVersions('0.13.1-dev', '0.13.1'), 0);
    expect(compareVersions('0.14.0+15', '0.13.9'), 1);
  });

  testWidgets('a newer version is offered with its notes and what stays', (tester) async {
    final api = FakeApi()..responses['getAppUpdate'] = _info('99.0.0');
    await _open(tester, api, _FakeUpdater());
    expect(find.text('MoneyMan 99.0.0 is available'), findsOneWidget);
    expect(find.text('A Carefree fund.'), findsOneWidget);
    expect(find.textContaining('You stay signed in and your PIN is kept'), findsOneWidget);
    expect(find.text('Download and install'), findsOneWidget);
  });

  testWidgets('the same or an older version says the app is up to date', (tester) async {
    final api = FakeApi()..responses['getAppUpdate'] = _info(kAppVersion);
    await _open(tester, api, _FakeUpdater());
    expect(find.byKey(const ValueKey('up-to-date')), findsOneWidget);
    expect(find.text('Download and install'), findsNothing);
  });

  testWidgets('a server with nothing staged is up to date, not an error', (tester) async {
    final api = FakeApi()..responses['getAppUpdate'] = {'available': false};
    await _open(tester, api, _FakeUpdater());
    expect(find.byKey(const ValueKey('up-to-date')), findsOneWidget);
  });

  testWidgets('an unreachable server says so in plain words and can retry', (tester) async {
    final api = FakeApi()..failing.add('getAppUpdate');
    await _open(tester, api, _FakeUpdater());
    expect(find.textContaining('Could not reach your server'), findsOneWidget);
    api.failing.clear();
    api.responses['getAppUpdate'] = _info('99.0.0');
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.text('MoneyMan 99.0.0 is available'), findsOneWidget);
  });

  testWidgets('installing downloads, checks the file, then hands it to Android', (tester) async {
    final api = FakeApi()..responses['getAppUpdate'] = _info('99.0.0');
    final updater = _FakeUpdater();
    await _open(tester, api, updater);
    await tester.tap(find.byKey(const ValueKey('update-install')));
    await tester.pumpAndSettle();
    expect(api.downloadedTo, '/cache/updates/MoneyMan-99.0.0.apk');
    expect(updater.events, ['install /cache/updates/MoneyMan-99.0.0.apk']);
    expect(find.byKey(const ValueKey('handed-over')), findsOneWidget);
    expect(find.textContaining('you will still be signed in'), findsOneWidget);
  });

  testWidgets('a download that does not match its hash is deleted and never installed', (tester) async {
    final api = FakeApi()..responses['getAppUpdate'] = _info('99.0.0');
    final updater = _FakeUpdater()..hashOk = false;
    await _open(tester, api, updater);
    await tester.tap(find.byKey(const ValueKey('update-install')));
    await tester.pumpAndSettle();
    expect(updater.events, ['delete /cache/updates/MoneyMan-99.0.0.apk']);
    expect(find.textContaining('The download was damaged'), findsOneWidget);
  });

  for (final c in [
    ('other_signature', 'signed with a different key'),
    ('other_package', 'different MoneyMan install'),
    ('unreadable', 'could not be read as an app'),
  ]) {
    testWidgets('an update Android would refuse (${c.$1}) is deleted, explained and never handed over', (tester) async {
      final api = FakeApi()..responses['getAppUpdate'] = _info('99.0.0');
      final updater = _FakeUpdater()..verdict = c.$1;
      await _open(tester, api, updater);
      await tester.tap(find.byKey(const ValueKey('update-install')));
      await tester.pumpAndSettle();
      expect(updater.events, ['delete /cache/updates/MoneyMan-99.0.0.apk']);
      expect(find.textContaining(c.$2), findsOneWidget);
      expect(find.byKey(const ValueKey('handed-over')), findsNothing);
    });
  }

  testWidgets('without Android\'s permission it asks first and does not download', (tester) async {
    final api = FakeApi()..responses['getAppUpdate'] = _info('99.0.0');
    final updater = _FakeUpdater()..allowed = false;
    await _open(tester, api, updater);
    await tester.tap(find.byKey(const ValueKey('update-install')));
    await tester.pumpAndSettle();
    expect(find.text('Allow MoneyMan to install updates'), findsOneWidget);
    expect(api.count('downloadAppUpdate'), 0);
    await tester.tap(find.byKey(const ValueKey('update-permission')));
    expect(updater.events, ['settings']);
  });

  testWidgets('a failed download says so and offers another try', (tester) async {
    final api = FakeApi()..responses['getAppUpdate'] = _info('99.0.0')..downloadFails = true;
    await _open(tester, api, _FakeUpdater());
    await tester.tap(find.byKey(const ValueKey('update-install')));
    await tester.pumpAndSettle();
    expect(find.textContaining('could not be downloaded'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
  });

  testWidgets('automatic checking can be switched off', (tester) async {
    final api = FakeApi()..responses['getAppUpdate'] = {'available': false};
    final updater = _FakeUpdater();
    await _open(tester, api, updater);
    await tester.tap(find.byKey(const ValueKey('update-auto')));
    await tester.pump();
    expect(updater.events, ['auto false']);
  });
}
