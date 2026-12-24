import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/services/backend_config.dart';
import 'package:frontend/widgets/backend_connect_panel.dart';

void main() {
  group('BackendConfig.isInsecureOverInternet', () {
    test('plain http to a public host is flagged', () {
      expect(BackendConfig.isInsecureOverInternet('http://money.example.com'), isTrue);
      expect(BackendConfig.isInsecureOverInternet('money.example.com:2222'), isTrue); // no scheme -> http
      expect(BackendConfig.isInsecureOverInternet('http://8.8.8.8:2222'), isTrue);
      expect(BackendConfig.isInsecureOverInternet('http://172.32.0.1'), isTrue); // just outside 172.16/12
    });

    test('https and home-network addresses are not', () {
      expect(BackendConfig.isInsecureOverInternet('https://money.example.com'), isFalse);
      for (final ok in [
        'http://192.168.1.50:2222',
        'http://10.0.2.2:8000',
        'http://172.20.1.5',
        'http://localhost:8000',
        'http://127.0.0.1:8000',
        'http://nas.local:2222',
        'http://nas:2222',
        'http://100.101.102.103:2222', // Tailscale
        '',
      ]) {
        expect(BackendConfig.isInsecureOverInternet(ok), isFalse, reason: ok);
      }
    });
  });

  testWidgets('the connect panel warns while a plain-http internet address is typed', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.darkTheme,
      home: Scaffold(
        body: SingleChildScrollView(
          child: BackendConnectPanel(actionLabel: 'Connect', onConnected: (_) {}),
        ),
      ),
    ));
    expect(find.byKey(const Key('insecure-address-warning')), findsNothing);

    await tester.enterText(find.byType(TextField), 'http://money.example.com');
    await tester.pump();
    expect(find.byKey(const Key('insecure-address-warning')), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'https://money.example.com');
    await tester.pump();
    expect(find.byKey(const Key('insecure-address-warning')), findsNothing);

    await tester.enterText(find.byType(TextField), 'http://192.168.1.50:2222');
    await tester.pump();
    expect(find.byKey(const Key('insecure-address-warning')), findsNothing);
  });
}
