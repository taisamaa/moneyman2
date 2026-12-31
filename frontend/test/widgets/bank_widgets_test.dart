import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/bank/account_pick_tile.dart';
import 'package:frontend/widgets/bank/bank_card.dart';
import 'package:frontend/widgets/bank/bank_repair_sheet.dart';
import 'package:frontend/widgets/bank/bank_status.dart';
import 'package:frontend/widgets/bank/bank_timeline_sheet.dart';
import 'package:frontend/core/bank_health.dart';

import '../helpers/fake_api.dart';
import '../helpers/fonts.dart';

final _now = DateTime.utc(2026, 10, 6, 12);
DateTime _clock() => _now;

Map<String, dynamic> _bank(Map<String, dynamic> extra) => {
      'id': 5,
      'institution_name': 'Chase',
      'status': 'active',
      'purpose': 'expenses',
      'health': 'healthy',
      'health_title': 'Connected',
      'health_what': 'Syncing normally.',
      'health_steps': <String>[],
      'action': 'none',
      ...extra,
    };

final _needsLogin = _bank({
  'status': 'error',
  'health': 'needs_login',
  'health_title': 'Your bank needs you to sign in again',
  'health_what': 'The bank has asked for fresh sign-in details.',
  'health_steps': ['Tap Fix now.', 'Sign in to your bank in the window that opens.', 'That is all: your accounts and history stay as they are.'],
  'action': 'repair',
  'attention': true,
  'error_code': 'ITEM_LOGIN_REQUIRED',
});
final _delayed = _bank({
  'status': 'error',
  'health': 'delayed',
  'health_title': 'Your bank is down for the moment',
  'health_what': 'Your bank, or Plaid, is not answering properly right now.',
  'health_steps': ['There is nothing to do.', 'MoneyMan keeps trying in the background and will catch up as soon as it works.'],
  'action': 'none',
  'auto_retry': true,
  'next_retry_at': '2026-10-06T12:20:00',
});
final _revoked = _bank({
  'status': 'error',
  'health': 'revoked',
  'health_title': 'This bank connection was removed',
  'health_what': 'Access to this bank was withdrawn.',
  'health_steps': ['Tap Connect again.'],
  'action': 'relink',
  'attention': true,
});
final _config = _bank({
  'status': 'error',
  'health': 'config',
  'health_title': 'The Plaid settings on this server need attention',
  'health_what': 'Plaid rejected this server\'s keys.',
  'health_steps': ['Ask the person who runs this server to check the Plaid keys.'],
  'action': 'admin',
  'attention': true,
});

Widget _host(Widget child) => MaterialApp(theme: AppTheme.darkTheme, home: Scaffold(body: SingleChildScrollView(child: child)));

Future<bool?> _openSheet(
  WidgetTester tester,
  Map<String, dynamic> item, {
  FakeApi? api,
  Future<Map<String, dynamic>?> Function(int)? runRepair,
  VoidCallback? onConnectAgain,
}) async {
  tester.view.physicalSize = const Size(390 * 3, 1500 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  bool? result;
  var done = false;
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.darkTheme,
    home: Scaffold(
      body: Builder(
        builder: (ctx) => TextButton(
          onPressed: () async {
            result = await showBankRepairSheet(ctx,
                item: item, runRepair: runRepair ?? (_) async => null, onConnectAgain: onConnectAgain, api: api ?? FakeApi(), clock: _clock);
            done = true;
          },
          child: const Text('open'),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  addTearDown(() => done);
  return result;
}

void main() {
  setUpAll(loadAppFonts);

  group('status chip', () {
    testWidgets('each state has its own word, colour and icon', (tester) async {
      for (final h in BankHealth.values) {
        await tester.pumpWidget(_host(BankStatusChip(health: h)));
        expect(find.text(bankHealthLabel(h)), findsOneWidget, reason: '$h');
        expect(find.byIcon(bankHealthIcon(h)), findsOneWidget, reason: '$h');
      }
      final colors = {for (final h in BankHealth.values) h: bankHealthColor(h)};
      expect(colors[BankHealth.healthy], isNot(colors[BankHealth.revoked]));
      expect(colors[BankHealth.delayed], isNot(colors[BankHealth.needsLogin]));      // a retry reads calmer than a request to the member
    });
  });

  group('bank card', () {
    Widget card(Map<String, dynamic> item, {List<String>? calls, bool busy = false, VoidCallback? rescan, VoidCallback? recheck}) => _host(BankCard(
          item: item,
          busy: busy,
          now: _now,
          onOpen: () => calls?.add('open'),
          onSync: () => calls?.add('sync'),
          onFix: () => calls?.add('fix'),
          onConnectAgain: () => calls?.add('again'),
          onEnableInvestments: () => calls?.add('investments'),
          onDisconnect: () => calls?.add('disconnect'),
          onRescan: rescan,
          onRecheck: recheck,
        ));

    testWidgets('a healthy bank says when it last synced and has no repair button', (tester) async {
      await tester.pumpWidget(card(_bank({'last_success_at': '2026-10-06T11:55:00'})));
      expect(find.text('Chase'), findsOneWidget);
      expect(find.text('Connected'), findsOneWidget);                                // the chip
      expect(find.text('Up to date · synced 5 minutes ago'), findsOneWidget);
      expect(find.byKey(const ValueKey('bank-card-fix-5')), findsNothing);
    });

    testWidgets('a bank needing a sign-in has a clear Fix now button that calls back, not raw error text', (tester) async {
      final calls = <String>[];
      await tester.pumpWidget(card(_needsLogin, calls: calls));
      expect(find.text('Sign in'), findsOneWidget);
      expect(find.text('Needs you to sign in again'), findsOneWidget);
      expect(find.textContaining('ITEM_LOGIN'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('bank-card-fix-5')));
      expect(calls, ['fix']);
    });

    testWidgets('a delayed bank shows the retry time calmly with no button asking anything of the member', (tester) async {
      await tester.pumpWidget(card(_delayed));
      expect(find.text('Having trouble · trying again in 20 minutes'), findsOneWidget);
      expect(find.byKey(const ValueKey('bank-card-fix-5')), findsNothing);
    });

    testWidgets('a removed connection offers to connect again', (tester) async {
      final calls = <String>[];
      await tester.pumpWidget(card(_revoked, calls: calls));
      expect(find.text('Connect again'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('bank-card-fix-5')));
      expect(calls, ['again']);
      expect(find.byKey(const ValueKey('bank-menu-5')), findsNothing);                // nothing to sync or disconnect on a dead link
    });

    testWidgets('a setup problem on the server is not something the member can fix with a button', (tester) async {
      await tester.pumpWidget(card(_config));
      expect(find.text('Plaid settings need attention'), findsOneWidget);
      expect(find.byKey(const ValueKey('bank-card-fix-5')), findsNothing);
    });

    testWidgets('the overflow menu has Sync now, Disconnect and, for expense banks, re-categorize', (tester) async {
      final calls = <String>[];
      await tester.pumpWidget(card(_bank({}), calls: calls, rescan: () => calls.add('rescan')));
      await tester.tap(find.byKey(const ValueKey('bank-menu-5')));
      await tester.pumpAndSettle();
      expect(find.text('Re-categorize with Plaid categories'), findsOneWidget);
      await tester.tap(find.text('Sync now'));
      await tester.pumpAndSettle();
      expect(calls, ['sync']);
    });

    testWidgets('an expense bank can be asked to re-check from the menu; an investments bank has no such item', (tester) async {
      final calls = <String>[];
      await tester.pumpWidget(card(_bank({}), calls: calls, recheck: () => calls.add('recheck')));
      await tester.tap(find.byKey(const ValueKey('bank-menu-5')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ask bank to re-check'));
      await tester.pumpAndSettle();
      expect(calls, ['recheck']);

      await tester.pumpWidget(card(_bank({}), calls: calls));
      await tester.tap(find.byKey(const ValueKey('bank-menu-5')));
      await tester.pumpAndSettle();
      expect(find.text('Ask bank to re-check'), findsNothing);
    });

    testWidgets('tapping the card opens it, and a busy bank shows a spinner instead of the menu', (tester) async {
      final calls = <String>[];
      await tester.pumpWidget(card(_bank({}), calls: calls));
      await tester.tap(find.byKey(const ValueKey('bank-card-5')));
      expect(calls, ['open']);
      await tester.pumpWidget(card(_bank({}), busy: true));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byKey(const ValueKey('bank-menu-5')), findsNothing);
    });

    testWidgets('a bank whose investments need consent offers to enable them', (tester) async {
      final calls = <String>[];
      await tester.pumpWidget(card(_bank({'investments_status': 'needs_consent'}), calls: calls));
      await tester.tap(find.text('Enable investments'));
      expect(calls, ['investments']);
    });

    testWidgets('fits a 360 px wide phone with a long bank name and a fix button', (tester) async {
      tester.view.physicalSize = const Size(360 * 3, 800 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(card({..._needsLogin, 'institution_name': 'First National Bank of a Very Long Name & Trust Company'}));
      expect(tester.takeException(), isNull);
    });
  });

  group('repair sheet', () {
    testWidgets('explains the problem in plain words, numbers the steps and offers Fix now', (tester) async {
      await _openSheet(tester, _needsLogin);
      expect(find.text('Your bank needs you to sign in again'), findsOneWidget);
      expect(find.text('The bank has asked for fresh sign-in details.'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      expect(find.text('3'), findsOneWidget);
      expect(find.text('Tap Fix now.'), findsOneWidget);
      expect(find.text('Your accounts and past transactions stay exactly as they are.'), findsOneWidget);
      expect(find.byKey(const ValueKey('bank-fix')), findsOneWidget);
      expect(find.textContaining('ITEM_LOGIN'), findsNothing);
      expect(find.byKey(const ValueKey('repair-line')), findsNothing);                // it would only repeat the title
    });

    testWidgets('Fix now runs the repair for that bank and, when it works, says it is connected again', (tester) async {
      final asked = <int>[];
      await _openSheet(tester, _needsLogin, runRepair: (id) async {
        asked.add(id);
        return _bank({'last_success_at': '2026-10-06T12:00:00'});
      });
      await tester.tap(find.byKey(const ValueKey('bank-fix')));
      await tester.pumpAndSettle();
      expect(asked, [5]);
      expect(find.text('Connected again'), findsOneWidget);
      expect(find.byKey(const ValueKey('bank-done')), findsOneWidget);
      expect(find.byKey(const ValueKey('bank-fix')), findsNothing);
    });

    testWidgets('backing out of Link leaves the sheet as it was, with no scary message', (tester) async {
      await _openSheet(tester, _needsLogin, runRepair: (_) async => null);
      await tester.tap(find.byKey(const ValueKey('bank-fix')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('repair-note')), findsNothing);
      expect(find.byKey(const ValueKey('bank-fix')), findsOneWidget);
    });

    testWidgets('if it is still not fixed after signing in, says so and keeps the steps', (tester) async {
      await _openSheet(tester, _needsLogin, runRepair: (_) async => _needsLogin);
      await tester.tap(find.byKey(const ValueKey('bank-fix')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('repair-note')), findsOneWidget);
      expect(find.text('Tap Fix now.'), findsOneWidget);
    });

    testWidgets('a failure to even open Link is reported without crashing', (tester) async {
      await _openSheet(tester, _needsLogin, runRepair: (_) async => throw Exception('no network'));
      await tester.tap(find.byKey(const ValueKey('bank-fix')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Could not start the sign-in: no network'), findsOneWidget);
    });

    testWidgets('"I already fixed it" checks again with the server', (tester) async {
      final api = FakeApi()..responses['checkPlaidItem'] = _bank({'last_success_at': '2026-10-06T12:00:00'});
      await _openSheet(tester, _needsLogin, api: api);
      await tester.tap(find.text('I already fixed it, check again'));
      await tester.pumpAndSettle();
      expect(api.count('checkPlaidItem'), 1);
      expect(find.text('Connected again'), findsOneWidget);
    });

    testWidgets('a delayed bank is reassuring: nothing to do, the next try time, and a Try again button', (tester) async {
      await _openSheet(tester, _delayed);
      expect(find.text('Your bank is down for the moment'), findsOneWidget);
      expect(find.text('There is nothing to do.'), findsOneWidget);
      expect(find.text('1'), findsNothing);                                          // reassurance is bulleted, not numbered like steps
      expect(find.text('Having trouble · trying again in 20 minutes'), findsOneWidget);
      expect(find.byKey(const ValueKey('bank-fix')), findsNothing);
      expect(find.text('Your accounts and past transactions stay exactly as they are.'), findsNothing);
    });

    testWidgets('Try again now that still fails keeps the sheet and says the app keeps trying', (tester) async {
      final api = FakeApi()..responses['checkPlaidItem'] = _delayed;
      await _openSheet(tester, _delayed, api: api);
      await tester.tap(find.byKey(const ValueKey('bank-retry')));
      await tester.pumpAndSettle();
      expect(find.textContaining('keeps trying in the background'), findsWidgets);
      expect(find.byKey(const ValueKey('repair-note')), findsOneWidget);
    });

    testWidgets('Try again now when MoneyMan itself cannot be reached says so instead of failing', (tester) async {
      final api = FakeApi()..throwing['checkPlaidItem'] = DioException(requestOptions: RequestOptions(path: '/x'), type: DioExceptionType.connectionError);
      await _openSheet(tester, _delayed, api: api);
      await tester.tap(find.byKey(const ValueKey('bank-retry')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Could not reach MoneyMan'), findsOneWidget);
    });

    testWidgets('when Plaid cannot start, the member reads the server\'s plain message, not Dio internals', (tester) async {
      final req = RequestOptions(path: '/x');
      final err = DioException(
          requestOptions: req,
          type: DioExceptionType.badResponse,
          response: Response(requestOptions: req, statusCode: 400, data: {'detail': 'Plaid could not start the sign-in. Try again in a few minutes.'}));
      await _openSheet(tester, _needsLogin, runRepair: (_) async => throw err);
      await tester.tap(find.byKey(const ValueKey('bank-fix')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Plaid could not start the sign-in. Try again in a few minutes.'), findsOneWidget);
      expect(find.textContaining('DioException'), findsNothing);
      expect(find.textContaining('validateStatus'), findsNothing);
    });

    testWidgets('a removed connection offers Connect again, which closes the sheet and starts it', (tester) async {
      var started = 0;
      await _openSheet(tester, _revoked, onConnectAgain: () => started++);
      expect(find.byKey(const ValueKey('bank-relink')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('bank-relink')));
      await tester.pumpAndSettle();
      expect(started, 1);
      expect(find.byKey(const ValueKey('repair-title')), findsNothing);
    });

    testWidgets('a server configuration problem tells the member to ask the admin, with a Try again', (tester) async {
      await _openSheet(tester, _config);
      expect(find.textContaining('Ask the person who runs this server'), findsOneWidget);
      expect(find.byKey(const ValueKey('bank-retry')), findsOneWidget);
      expect(find.byKey(const ValueKey('bank-fix')), findsNothing);
    });

    testWidgets('Remind me later just closes it', (tester) async {
      await _openSheet(tester, _needsLogin);
      await tester.tap(find.byKey(const ValueKey('bank-later')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('repair-title')), findsNothing);
    });

    testWidgets('fits a 360 px phone with a long explanation without overflowing', (tester) async {
      tester.view.physicalSize = const Size(360 * 3, 700 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(
          body: BankRepairSheet(item: {..._needsLogin, 'institution_name': 'First National Bank of a Very Long Name & Trust'}, runRepair: (_) async => null, api: FakeApi(), clock: _clock),
        ),
      ));
      expect(tester.takeException(), isNull);
    });
  });

  group('timeline', () {
    Future<void> open(WidgetTester tester, FakeApi api) async {
      tester.view.physicalSize = const Size(390 * 3, 1500 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const SizedBox()); // a fresh sheet each time, not the previous one with its state
      await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: Scaffold(body: BankTimelineSheet(itemId: 5, bankName: 'Chase', api: api, clock: _clock))));
      await tester.pumpAndSettle();
    }

    testWidgets('lists what happened newest first in plain words, with the bank\'s own wording small', (tester) async {
      final api = FakeApi()
        ..responses['getPlaidItemEvents'] = [
          {'id': 3, 'kind': 'recovered', 'created_at': '2026-10-06T11:00:00', 'title': null},
          {'id': 2, 'kind': 'repaired', 'created_at': '2026-10-06T09:00:00', 'title': 'Your bank needs you to sign in again'},
          {'id': 1, 'kind': 'failed', 'created_at': '2026-10-05T12:00:00', 'title': 'Your bank needs you to sign in again', 'message': 'ITEM_LOGIN_REQUIRED: the login details changed'},
        ];
      await open(tester, api);
      expect(find.text('Chase: what happened'), findsOneWidget);
      expect(find.text('Connected again'), findsOneWidget);
      expect(find.text('You signed in again'), findsOneWidget);
      expect(find.text('Your bank needs you to sign in again'), findsOneWidget);
      expect(find.text('1 hour ago'), findsOneWidget);
      expect(find.text('3 hours ago'), findsOneWidget);
      expect(find.text('24 hours ago'), findsOneWidget);
      expect(find.textContaining('ITEM_LOGIN_REQUIRED'), findsOneWidget);             // present, but only as small detail under the failure
    });

    testWidgets('says plainly when nothing has gone wrong, and when it cannot load', (tester) async {
      await open(tester, FakeApi()..responses['getPlaidItemEvents'] = []);
      expect(find.text('Nothing has gone wrong with this bank.'), findsOneWidget);
      await open(tester, FakeApi()..failing.add('getPlaidItemEvents'));
      expect(find.text('Could not load the history right now.'), findsOneWidget);
    });
  });

  group('account picker tile', () {
    Map<String, dynamic> acct({Map<String, dynamic>? candidate}) =>
        {'plaid_account_id': 'a1', 'name': 'Plaid Checking', 'subtype': 'checking', 'mask': '1111', 'adopt_candidate': candidate};

    testWidgets('an ordinary new account is just a checkbox', (tester) async {
      await tester.pumpWidget(_host(AccountPickTile(account: acct(), selected: true, adopting: false, onSelected: (_) {}, onAdoptChanged: (_) {})));
      expect(find.text('Plaid Checking'), findsOneWidget);
      expect(find.text('checking · ••1111'), findsOneWidget);
      expect(find.byKey(const ValueKey('adopt-a1')), findsNothing);
    });

    testWidgets('an account matching an old one offers to take it over, saying history is kept, and the switch changes the wording', (tester) async {
      var adopting = true;
      final changes = <bool>[];
      await tester.pumpWidget(StatefulBuilder(
        builder: (ctx, set) => _host(AccountPickTile(
          account: acct(candidate: {'account_id': 9, 'name': 'Plaid Checking ••1111', 'balance': 100.0}),
          selected: true,
          adopting: adopting,
          onSelected: (_) {},
          onAdoptChanged: (v) {
            changes.add(v);
            set(() => adopting = v);
          },
        )),
      ));
      expect(find.textContaining('Takes over your existing "Plaid Checking ••1111"'), findsOneWidget);
      expect(find.textContaining('nothing is imported twice'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('adopt-a1')));
      await tester.pump();
      expect(changes, [false]);
      expect(find.textContaining('Will be added as a new account'), findsOneWidget);
    });

    testWidgets('the takeover choice is hidden while the account is not selected', (tester) async {
      await tester.pumpWidget(_host(AccountPickTile(
        account: acct(candidate: {'account_id': 9, 'name': 'X', 'balance': 1.0}), selected: false, adopting: true, onSelected: (_) {}, onAdoptChanged: (_) {})));
      expect(find.byKey(const ValueKey('adopt-a1')), findsNothing);
    });

    testWidgets('an account this bank already added says so, and what adding it again would do', (tester) async {
      var selected = false;
      await tester.pumpWidget(StatefulBuilder(
        builder: (ctx, set) => _host(AccountPickTile(
          account: {...acct(), 'duplicate_of': {'account_id': 3, 'name': 'House money'}},
          selected: selected,
          adopting: false,
          onSelected: (v) => set(() => selected = v),
          onAdoptChanged: (_) {},
        )),
      ));
      expect(find.text('Already added as "House money".'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('pick-a1')));
      await tester.pump();
      expect(find.textContaining('counts its money twice'), findsOneWidget);
    });
  });
}
