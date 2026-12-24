import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/admin_plaid_keys_screen.dart';

import '../helpers/fake_api.dart';
import '../helpers/fonts.dart';

FakeApi _api(String state, {bool locked = true}) {
  final api = FakeApi();
  api.responses['adminListPlaidCredentials'] = <dynamic>[];
  api.responses['adminPlaidInstance'] = {'state': state, 'env': 'sandbox', 'passphrase_locked': locked};
  return api;
}

Future<void> _pump(WidgetTester tester, FakeApi api) async {
  tester.view.physicalSize = const Size(390 * 3, 900 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: AdminPlaidKeysScreen(api: api)));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('a locked server key shows the unlock card; the right passphrase unlocks it', (tester) async {
    final api = _api('locked');
    api.responses['adminUnlockPlaidInstance'] = {'state': 'ready', 'env': 'sandbox', 'passphrase_locked': true};
    await _pump(tester, api);
    expect(find.text('Server Plaid key is locked'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('plaid-passphrase')), 'correct horse battery');
    await tester.tap(find.byKey(const ValueKey('plaid-unlock')));
    await tester.pumpAndSettle();
    expect(api.count('adminUnlockPlaidInstance'), 1);
    expect(find.text('Server Plaid key is unlocked'), findsOneWidget);
    expect(find.byKey(const ValueKey('plaid-passphrase')), findsNothing);
  });

  testWidgets('a wrong passphrase says so and the card stays locked', (tester) async {
    final api = _api('locked');
    api.throwing['adminUnlockPlaidInstance'] = DioException(
      requestOptions: RequestOptions(path: '/admin/plaid-instance/unlock'),
      response: Response(requestOptions: RequestOptions(path: ''), statusCode: 400, data: {'detail': 'That passphrase did not unlock the saved key.'}),
    );
    await _pump(tester, api);
    await tester.enterText(find.byKey(const ValueKey('plaid-passphrase')), 'wrong-wrong');
    await tester.tap(find.byKey(const ValueKey('plaid-unlock')));
    await tester.pumpAndSettle();
    expect(find.text('Server Plaid key is locked'), findsOneWidget);
    expect(find.textContaining('did not unlock'), findsOneWidget);
  });

  testWidgets('no card at all when the server key is not passphrase-locked', (tester) async {
    await _pump(tester, _api('ready', locked: false));
    expect(find.byKey(const ValueKey('plaid-instance-card')), findsNothing);
  });
}
