import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/app_version.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/version_rows.dart';

import '../helpers/fonts.dart';

class _Api extends Fake implements ApiService {
  final String? version;
  final bool fail;
  _Api(this.version, {this.fail = false});
  @override
  Future<String?> getServerAppVersion() async {
    if (fail) throw Exception('offline');
    return version;
  }
}

Future<void> _show(WidgetTester tester, ApiService api) async {
  await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: Scaffold(body: Padding(padding: const EdgeInsets.all(16), child: VersionRows(api: api)))));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('shows the app version and the server version', (tester) async {
    await _show(tester, _Api(kAppVersion));
    expect(find.text('App version'), findsOneWidget);
    expect(find.text(kAppVersion), findsNWidgets(2));
    expect(find.text('Server version'), findsOneWidget);
    expect(find.byKey(const ValueKey('version-mismatch')), findsNothing);
  });

  testWidgets('says so when the server is on a different release', (tester) async {
    await _show(tester, _Api('0.10.3'));
    expect(find.text('0.10.3'), findsOneWidget);
    expect(find.byKey(const ValueKey('version-mismatch')), findsOneWidget);
  });

  testWidgets('an older server that does not report a version is shown as such, without a warning', (tester) async {
    await _show(tester, _Api(null));
    expect(find.text('Not reported'), findsOneWidget);
    expect(find.byKey(const ValueKey('version-mismatch')), findsNothing);
  });

  testWidgets('an unreachable server does not break Settings', (tester) async {
    await _show(tester, _Api(null, fail: true));
    expect(find.text('Not reported'), findsOneWidget);
    expect(find.text(kAppVersion), findsOneWidget);
  });

  testWidgets('while it loads the server version shows an ellipsis', (tester) async {
    await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: Scaffold(body: VersionRows(api: _Api('0.11.0')))));
    expect(find.text('…'), findsOneWidget);
    await tester.pumpAndSettle();
  });
}
