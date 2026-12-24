import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/data_signal.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/accounts_sync_screen.dart';

import '../helpers/fake_api.dart';
import '../helpers/fonts.dart';

Map<String, dynamic> _acct(int id, String name, String type, {bool linked = false, bool syncing = true, String? bank, bool investment = false}) => {
      'id': id,
      'name': name,
      'type': type,
      'is_investment': investment,
      'is_liability': type.toLowerCase().contains('credit'),
      'is_plaid_synced': linked,
      'sync_enabled': syncing,
      'is_actively_synced': linked && syncing,
      'institution_name': linked ? (bank ?? 'Platypus Bank') : null,
      'last_synced_at': linked ? DateTime.now().toUtc().subtract(const Duration(hours: 2)).toIso8601String() : null,
      'sync_paused_at': linked && !syncing ? '2026-11-20' : null,
    };

FakeApi _api({List<Map<String, dynamic>>? accounts, bool configured = true}) {
  final api = FakeApi();
  api.responses['getAccounts'] = accounts ??
      [
        _acct(1, 'Chase Checking ••4821', 'checking', linked: true),
        _acct(2, 'Zelle & Cash', 'Checking Acc'),
        _acct(3, 'Amex Gold ••1007', 'credit card', linked: true),
        _acct(4, 'Apple Card', 'Credit Card'),
        _acct(5, 'Fidelity Brokerage', 'brokerage', linked: true, investment: true),
        _acct(6, "Sam's 401k", '401k', investment: true),
      ];
  api.responses['getMe'] = {'plaid_configured': configured};
  return api;
}

/// Waits for a sheet to open: the row behind it shows a progress spinner, which never "settles".
Future<void> _sheetOpens(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}

Future<void> _open(WidgetTester tester, FakeApi api) async {
  tester.view.physicalSize = const Size(390 * 3, 2600 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(const SizedBox());
  await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: AccountsSyncScreen(api: api)));
  await tester.pumpAndSettle();
}

Map<String, dynamic> _preview({int fresh = 2, List<Map<String, dynamic>>? matches}) => {
      'since': '2026-11-13',
      'incoming': [for (var i = 0; i < fresh + (matches?.length ?? 0); i++) {'id': 'b$i'}],
      'new_count': fresh,
      'matches': matches ?? [],
    };

Map<String, dynamic> _match(int typedId) => {
      'typed': {'id': typedId, 'description': 'Blue Bottle Coffee', 'amount': -14.5, 'date': '2026-11-28'},
      'bank': {'id': 'b9', 'description': 'Blue Bottle Coffee Co', 'amount': -14.5, 'date': '2026-11-29'},
    };

void main() {
  setUpAll(loadAppFonts);

  group('which group an account belongs to', () {
    test('by what it is', () {
      expect(AccountsSyncScreen.groupOf(_acct(1, 'a', 'Checking Acc')), 'Checking');
      expect(AccountsSyncScreen.groupOf(_acct(1, 'a', 'HYSA')), 'Savings');
      expect(AccountsSyncScreen.groupOf(_acct(1, 'a', 'Savings')), 'Savings');
      expect(AccountsSyncScreen.groupOf(_acct(1, 'a', 'Credit Card')), 'Credit cards');
      expect(AccountsSyncScreen.groupOf(_acct(1, 'a', 'Roth IRA', investment: true)), 'Retirement');
      expect(AccountsSyncScreen.groupOf(_acct(1, 'a', '401k', investment: true)), 'Retirement');
      expect(AccountsSyncScreen.groupOf(_acct(1, 'a', 'Stocks', investment: true)), 'Investments');
      expect(AccountsSyncScreen.groupOf(_acct(1, 'a', 'Health Savings', investment: true)), 'Investments');
      expect(AccountsSyncScreen.groupOf(_acct(1, 'a', 'mystery')), 'Other');
    });
  });

  testWidgets('lists every account by type; a linked one has a switch with its state in words, an unlinked one says By hand', (tester) async {
    await _open(tester, _api());
    for (final g in ['Checking', 'Credit cards', 'Investments', 'Retirement']) {
      expect(find.text(g), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('sync-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('sync-3')), findsOneWidget);
    expect(find.byKey(const ValueKey('sync-5')), findsOneWidget);
    for (final id in [2, 4, 6]) {
      expect(find.byKey(ValueKey('sync-$id')), findsNothing, reason: 'nothing to sync for an unlinked account');
    }
    expect(find.text('Synced'), findsNWidgets(3));
    expect(find.text('By hand'), findsNWidgets(3));
    expect(find.text('Entered by hand'), findsNWidgets(3));
    expect(find.text('3 of 3 linked accounts syncing'), findsOneWidget);
    expect(find.textContaining('Last synced 2 hours ago'), findsNWidgets(3));
  });

  testWidgets('switching to By hand is instant, says what stays, updates the summary, and offers Undo', (tester) async {
    final api = _api()..responses['pauseAccountSync:1'] = {'id': 1, 'sync_enabled': false, 'is_actively_synced': false, 'sync_paused_at': '2026-11-29'};
    final before = DataSignal.transactions.value;
    await _open(tester, api);
    await tester.tap(find.byKey(const ValueKey('sync-1')));
    await tester.pumpAndSettle();
    expect(api.count('pauseAccountSync:1'), 1);
    expect(find.text('Chase Checking ••4821 is now by hand. Syncing stopped; your bank link and history stay.'), findsOneWidget);
    expect(find.text('Undo'), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const ValueKey('state-1'))).data, 'By hand');
    expect(find.text('2 of 3 linked accounts syncing'), findsOneWidget);
    expect(DataSignal.transactions.value, before + 1, reason: 'the Expenses tab behind reloads');
  });

  testWidgets('the Undo snackbar goes away on its own instead of covering the screen (found on a phone)', (tester) async {
    final api = _api()..responses['pauseAccountSync:1'] = {'id': 1, 'sync_enabled': false, 'is_actively_synced': false};
    await _open(tester, api);
    await tester.tap(find.byKey(const ValueKey('sync-1')));
    await tester.pumpAndSettle();
    expect(find.text('Undo'), findsOneWidget);
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();
    expect(find.text('Undo'), findsNothing);
  });

  testWidgets('Undo switches it back', (tester) async {
    final api = _api()
      ..responses['pauseAccountSync:1'] = {'id': 1, 'sync_enabled': false, 'is_actively_synced': false}
      ..responses['previewAccountResume:1'] = _preview(fresh: 0)
      ..responses['resumeAccountSync:1'] = {'id': 1, 'sync_enabled': true, 'is_actively_synced': true, 'sync_paused_at': null};
    await _open(tester, api);
    await tester.tap(find.byKey(const ValueKey('sync-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(api.count('resumeAccountSync:1'), 1);
    expect(tester.widget<Text>(find.byKey(const ValueKey('state-1'))).data, 'Synced');
  });

  testWidgets('switching back with nothing to decide just resumes, and says how many arrived', (tester) async {
    final api = _api(accounts: [_acct(1, 'Chase Checking', 'checking', linked: true, syncing: false)])
      ..responses['previewAccountResume:1'] = _preview(fresh: 3)
      ..responses['resumeAccountSync:1'] = {'id': 1, 'sync_enabled': true, 'is_actively_synced': true};
    await _open(tester, api);
    expect(find.text('0 of 1 linked account syncing'), findsOneWidget);
    expect(find.textContaining('By hand since 11/20'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('sync-1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('resume-title')), findsNothing);
    expect(api.count('resumeAccountSync:1'), 1);
    expect(find.text('Syncing resumed for Chase Checking. 3 new transactions added.'), findsOneWidget);
    expect(find.text('1 of 1 linked account syncing'), findsOneWidget);
  });

  testWidgets('typed lines that look like bank lines are reviewed once: Merge is the default, and the choices are sent', (tester) async {
    final api = _api(accounts: [_acct(1, 'Chase Checking', 'checking', linked: true, syncing: false)])
      ..responses['previewAccountResume:1'] = _preview(fresh: 2, matches: [_match(41), _match(42)])
      ..responses['resumeAccountSync:1'] = {'id': 1, 'sync_enabled': true, 'is_actively_synced': true};
    await _open(tester, api);
    await tester.tap(find.byKey(const ValueKey('sync-1')));
    await _sheetOpens(tester);
    expect(find.byKey(const ValueKey('resume-title')), findsOneWidget);
    expect(find.text('Resume syncing Chase Checking'), findsOneWidget);
    expect(find.textContaining('2 look like ones you already entered'), findsOneWidget);
    expect(find.textContaining('2 other transactions will be added as new'), findsOneWidget);
    expect(api.count('resumeAccountSync:1'), 0, reason: 'nothing happens until the member confirms');
    await tester.tap(find.descendant(of: find.byKey(const ValueKey('choice-42')), matching: find.text('Keep both')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const ValueKey('resume-confirm')));
    await tester.pumpAndSettle();
    expect(api.lastResumeDecisions, {41: 'merge', 42: 'keep'});
    expect(find.text('Syncing resumed for Chase Checking. 2 new transactions added, 1 merged.'), findsOneWidget);
  });

  testWidgets('one match reads in the singular, and "Keep it by hand" leaves the account paused without resuming', (tester) async {
    final api = _api(accounts: [_acct(1, 'Chase Checking', 'checking', linked: true, syncing: false)])
      ..responses['previewAccountResume:1'] = _preview(fresh: 0, matches: [_match(41)]);
    await _open(tester, api);
    await tester.tap(find.byKey(const ValueKey('sync-1')));
    await _sheetOpens(tester);
    expect(find.textContaining('1 looks like one you already entered'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('resume-cancel')));
    await tester.pumpAndSettle();
    expect(api.count('resumeAccountSync:1'), 0);
    expect(tester.widget<Text>(find.byKey(const ValueKey('state-1'))).data, 'By hand');
  });

  testWidgets('a bank that cannot be reached is said in plain words and the account stays by hand', (tester) async {
    final api = _api(accounts: [_acct(1, 'Chase Checking', 'checking', linked: true, syncing: false)])..failing.add('previewAccountResume:1');
    await _open(tester, api);
    await tester.tap(find.byKey(const ValueKey('sync-1')));
    await tester.pumpAndSettle();
    expect(find.textContaining('previewAccountResume:1 failed'), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const ValueKey('state-1'))).data, 'By hand');
    expect(api.count('resumeAccountSync:1'), 0);
  });

  testWidgets('with no account linked and no Plaid keys, everything is by hand and the card says bank linking is not set up', (tester) async {
    await _open(tester, _api(configured: false, accounts: [_acct(2, 'Zelle & Cash', 'Checking Acc'), _acct(4, 'Apple Card', 'Credit Card')]));
    expect(find.byKey(const ValueKey('not-set-up')), findsOneWidget);
    expect(find.text('Bank linking is not set up'), findsOneWidget);
    expect(find.byType(Switch), findsNothing);
  });

  testWidgets('a linked account keeps its switch even when the Plaid keys are gone (found on a phone): a member can always take over an account', (tester) async {
    final api = _api(configured: false)..responses['pauseAccountSync:1'] = {'id': 1, 'sync_enabled': false, 'is_actively_synced': false};
    await _open(tester, api);
    expect(find.text('Plaid keys are missing'), findsOneWidget);
    expect(find.byKey(const ValueKey('sync-1')), findsOneWidget);
    expect(find.text('3 of 3 linked accounts syncing'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('sync-1')));
    await tester.pumpAndSettle();
    expect(api.count('pauseAccountSync:1'), 1);
  });

  testWidgets('a failed load offers Try again', (tester) async {
    final api = _api()..failing.add('getAccounts');
    await _open(tester, api);
    expect(find.text('Could not load your accounts.'), findsOneWidget);
    api.failing.clear();
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('sync-1')), findsOneWidget);
  });
}
