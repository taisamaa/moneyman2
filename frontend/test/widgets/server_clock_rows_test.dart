import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/server_clock_rows.dart';

import '../helpers/fonts.dart';

class _Api extends Fake implements ApiService {
  final Map<String, dynamic> clock;
  final bool fail;
  _Api(this.clock, {this.fail = false});
  @override
  Future<Map<String, dynamic>> getServerClock() async {
    if (fail) throw Exception('offline');
    return clock;
  }
}

Future<void> _show(WidgetTester tester, ApiService api, DateTime now) async {
  await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: Scaffold(body: Padding(padding: const EdgeInsets.all(16), child: ServerClockRows(api: api, now: () => now)))));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('shows the zone, and warns when the server is a day ahead of the phone', (tester) async {
    await _show(tester, _Api({'timezone': 'UTC', 'server_date': '2026-12-01'}), DateTime(2026, 11, 30, 17, 30));
    expect(find.text('Server time zone'), findsOneWidget);
    expect(find.text('UTC'), findsOneWidget);
    expect(find.textContaining("server's date is 2026-12-01 but your phone's is 2026-11-30"), findsOneWidget);
    expect(find.textContaining('set TZ'), findsOneWidget);
  });

  testWidgets('a matching zone and date say nothing', (tester) async {
    await _show(tester, _Api({'timezone': 'America/Los_Angeles', 'server_date': '2026-11-30'}), DateTime(2026, 11, 30, 17, 30));
    expect(find.text('America/Los_Angeles'), findsOneWidget);
    expect(find.byKey(const ValueKey('server-clock-warning')), findsNothing);
  });

  testWidgets('UTC on the same date still gets a gentle note when the phone is not on UTC', (tester) async {
    // DateTime.now() in a test is in the test machine's zone; a fixed local DateTime carries that machine's offset
    final local = DateTime(2026, 11, 30, 9);
    await _show(tester, _Api({'timezone': 'UTC', 'server_date': '2026-11-30'}), local);
    final expectNote = local.timeZoneOffset != Duration.zero;
    expect(find.byKey(const ValueKey('server-clock-warning')), expectNote ? findsOneWidget : findsNothing);
  });

  testWidgets('a server that cannot say (older, or offline) shows nothing', (tester) async {
    await _show(tester, _Api({}), DateTime(2026, 11, 30));
    expect(find.text('Server time zone'), findsNothing);
    await _show(tester, _Api({}, fail: true), DateTime(2026, 11, 30));
    expect(find.text('Server time zone'), findsNothing);
  });
}
