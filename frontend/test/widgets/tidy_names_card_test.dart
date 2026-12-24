import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/data_signal.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/tidy_names_card.dart';

import '../helpers/fake_api.dart';
import '../helpers/fonts.dart';

Map<String, dynamic> _preview(int count) => {
      'count': count,
      'examples': [
        {'from': 'SQ *BLUE BOTTLE COFFEE 8005551234', 'to': 'Blue Bottle Coffee', 'count': 3},
        {'from': 'WHOLEFDS MKT #10289', 'to': 'Whole Foods', 'count': 2},
      ],
    };

Future<void> _show(WidgetTester tester, FakeApi api, {VoidCallback? onChanged}) async {
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.darkTheme,
    home: Scaffold(body: SingleChildScrollView(child: TidyNamesCard(api: api, onChanged: onChanged))),
  ));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('shows how many names would change, with before/after examples, and writes nothing yet', (tester) async {
    final api = FakeApi()..responses['previewTidyNames'] = _preview(5);
    await _show(tester, api);
    expect(find.text('Tidy up 5 transactions'), findsOneWidget);
    expect(find.textContaining('SQ *BLUE BOTTLE COFFEE 8005551234'), findsOneWidget);
    expect(find.textContaining('Blue Bottle Coffee', findRichText: true), findsOneWidget);
    expect(api.count('tidyNames'), 0);
  });

  testWidgets('says so when there is nothing to tidy, and offers no button', (tester) async {
    final api = FakeApi()..responses['previewTidyNames'] = {'count': 0, 'examples': []};
    await _show(tester, api);
    expect(find.text('Your existing transactions already have readable names.'), findsOneWidget);
    expect(find.byKey(const ValueKey('tidy-names-button')), findsNothing);
  });

  testWidgets('cancelling the confirmation changes nothing', (tester) async {
    final api = FakeApi()..responses['previewTidyNames'] = _preview(5);
    await _show(tester, api);
    await tester.tap(find.byKey(const ValueKey('tidy-names-button')));
    await tester.pumpAndSettle();
    expect(find.text('Tidy up 5 transactions?'), findsOneWidget);
    expect(find.textContaining('The bank\'s wording stays on each one'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(api.count('tidyNames'), 0);
  });

  testWidgets('confirming renames, reports how many, refreshes the screen behind and re-checks', (tester) async {
    final api = FakeApi()
      ..responses['previewTidyNames'] = _preview(5)
      ..responses['tidyNames'] = 5;
    var changed = 0;
    await _show(tester, api, onChanged: () => changed++);
    await tester.tap(find.byKey(const ValueKey('tidy-names-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('tidy-names-confirm')));
    await tester.pumpAndSettle();
    expect(api.count('tidyNames'), 1);
    expect(changed, 1);
    expect(find.text('Tidied 5 transactions.'), findsOneWidget);
    expect(api.count('previewTidyNames'), 2);
  });

  testWidgets('tells the rest of the app that transactions changed, so the Expenses tab reloads (found on a phone)', (tester) async {
    final api = FakeApi()
      ..responses['previewTidyNames'] = _preview(2)
      ..responses['tidyNames'] = 2;
    final before = DataSignal.transactions.value;
    await _show(tester, api);
    await tester.tap(find.byKey(const ValueKey('tidy-names-button')));
    await tester.pumpAndSettle();
    expect(DataSignal.transactions.value, before, reason: 'nothing changed before the member confirms');
    await tester.tap(find.byKey(const ValueKey('tidy-names-confirm')));
    await tester.pumpAndSettle();
    expect(DataSignal.transactions.value, before + 1);
  });

  testWidgets('a failed rename does not tell the app anything changed', (tester) async {
    final api = FakeApi()
      ..responses['previewTidyNames'] = _preview(2)
      ..failing.add('tidyNames');
    final before = DataSignal.transactions.value;
    await _show(tester, api);
    await tester.tap(find.byKey(const ValueKey('tidy-names-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('tidy-names-confirm')));
    await tester.pumpAndSettle();
    expect(DataSignal.transactions.value, before);
  });

  testWidgets('a failed rename says nothing was changed and does not refresh', (tester) async {
    final api = FakeApi()
      ..responses['previewTidyNames'] = _preview(1)
      ..failing.add('tidyNames');
    var changed = 0;
    await _show(tester, api, onChanged: () => changed++);
    await tester.tap(find.byKey(const ValueKey('tidy-names-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('tidy-names-confirm')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not tidy the names: tidyNames failed Nothing was changed.'), findsOneWidget);
    expect(changed, 0);
  });

  testWidgets('a failed check offers a retry instead of a blank card', (tester) async {
    final api = FakeApi()..failing.add('previewTidyNames');
    await _show(tester, api);
    expect(find.text('Could not check your existing names.'), findsOneWidget);
    api.failing.clear();
    api.responses['previewTidyNames'] = _preview(2);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Tidy up 2 transactions'), findsOneWidget);
  });

  testWidgets('one transaction reads as singular', (tester) async {
    final api = FakeApi()..responses['previewTidyNames'] = _preview(1);
    await _show(tester, api);
    expect(find.text('Tidy up 1 transaction'), findsOneWidget);
  });
}
