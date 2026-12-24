import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/bank_health.dart';

final _now = DateTime.utc(2026, 10, 6, 12);

Map<String, dynamic> _item(Map<String, dynamic> extra) => {'id': 1, 'status': 'active', 'health': 'healthy', ...extra};

void main() {
  group('relativeTime', () {
    test('just now and in a moment', () {
      expect(relativeTime(_now.subtract(const Duration(seconds: 20)), _now), 'just now');
      expect(relativeTime(_now.add(const Duration(seconds: 20)), _now), 'in a moment');
    });
    test('minutes, hours and days, past and future, with singular forms', () {
      expect(relativeTime(_now.subtract(const Duration(minutes: 1)), _now), '1 minute ago');
      expect(relativeTime(_now.subtract(const Duration(minutes: 5)), _now), '5 minutes ago');
      expect(relativeTime(_now.add(const Duration(minutes: 20)), _now), 'in 20 minutes');
      expect(relativeTime(_now.add(const Duration(hours: 3)), _now), 'in 3 hours');
      expect(relativeTime(_now.subtract(const Duration(hours: 1)), _now), '1 hour ago');
      expect(relativeTime(_now.subtract(const Duration(days: 3)), _now), '3 days ago');
      expect(relativeTime(_now.add(const Duration(days: 9)), _now), 'in 9 days');
    });
    test('under an hour is read in minutes, from an hour in hours', () {
      expect(relativeTime(_now.add(const Duration(minutes: 59)), _now), 'in 59 minutes');
      expect(relativeTime(_now.add(const Duration(minutes: 80)), _now), 'in 1 hour');
      expect(relativeTime(_now.add(const Duration(hours: 2)), _now), 'in 2 hours');
    });
  });

  group('server times', () {
    test('a time without a zone is read as UTC, the way the server sends it', () {
      expect(parseServerTime('2026-10-06T12:00:00'), DateTime.utc(2026, 10, 6, 12));
      expect(parseServerTime('2026-10-06T12:00:00Z'), DateTime.utc(2026, 10, 6, 12));
      expect(parseServerTime('2026-10-06T12:00:00+00:00'), DateTime.utc(2026, 10, 6, 12));
    });
    test('nothing, empty or rubbish is null', () {
      expect(parseServerTime(null), isNull);
      expect(parseServerTime(''), isNull);
      expect(parseServerTime('not a time'), isNull);
    });
  });

  group('the line under a bank', () {
    test('healthy shows when it last synced; stale says how long it has been', () {
      final ok = BankStatus.fromItem(_item({'last_success_at': '2026-10-06T11:55:00'}));
      expect(ok.line(_now), 'Up to date · synced 5 minutes ago');
      final old = BankStatus.fromItem(_item({'last_success_at': '2026-10-02T12:00:00', 'stale': true}));
      expect(old.line(_now), 'No update for 4 days');
      expect(BankStatus.fromItem(_item({})).line(_now), 'Connected');
    });
    test('a delayed bank says the app is retrying and when', () {
      final s = BankStatus.fromItem(_item({'health': 'delayed', 'auto_retry': true, 'next_retry_at': '2026-10-06T12:20:00'}));
      expect(s.line(_now), 'Having trouble · trying again in 20 minutes');
      expect(s.needsMember, isFalse);
    });
    test('a retry time already in the past reads as now, not as a negative', () {
      final s = BankStatus.fromItem(_item({'health': 'delayed', 'next_retry_at': '2026-10-06T11:00:00'}));
      expect(s.line(_now), 'Having trouble · trying again in a moment');
    });
    test('each state that needs someone has plain wording and says who', () {
      final login = BankStatus.fromItem(_item({'health': 'needs_login', 'action': 'repair'}));
      expect((login.line(_now), login.needsMember, login.action), ('Needs you to sign in again', true, BankAction.repair));
      final gone = BankStatus.fromItem(_item({'health': 'revoked', 'action': 'relink'}));
      expect((gone.line(_now), gone.action), ('Connection removed · connect again', BankAction.relink));
      final cfg = BankStatus.fromItem(_item({'health': 'config', 'action': 'admin'}));
      expect((cfg.line(_now), cfg.action), ('Plaid settings need attention', BankAction.admin));
      final soon = BankStatus.fromItem(_item({'health': 'expiring', 'action': 'repair', 'consent_expires_at': '2026-10-15T12:00:00'}));
      expect(soon.line(_now), 'Access ends in 9 days');
    });
    test('a disconnected bank', () {
      expect(BankStatus.fromItem(_item({'status': 'disconnected', 'health': 'disconnected'})).line(_now), 'Disconnected · history kept');
    });
  });

  group('reading an item', () {
    test('the guidance fields come through', () {
      final s = BankStatus.fromItem(_item({
        'health': 'needs_login', 'health_title': 'Your bank needs you to sign in again', 'health_what': 'Because.', 'health_steps': ['Tap Fix now.', 'Sign in.'],
        'action': 'repair', 'attention': true, 'error_code': 'ITEM_LOGIN_REQUIRED', 'failure_count': 3,
      }));
      expect((s.title, s.what, s.attention, s.errorCode, s.failureCount), ('Your bank needs you to sign in again', 'Because.', true, 'ITEM_LOGIN_REQUIRED', 3));
      expect(s.steps, ['Tap Fix now.', 'Sign in.']);
    });
    test('an older server with no health fields still reads sensibly', () {
      final err = BankStatus.fromItem({'id': 1, 'status': 'error', 'last_error': 'Sync failed: boom'});
      expect((err.health, err.title), (BankHealth.delayed, 'Sync failed: boom'));
      expect(BankStatus.fromItem({'id': 1, 'status': 'disconnected'}).health, BankHealth.disconnected);
      expect(BankStatus.fromItem({'id': 1, 'status': 'active'}).isHealthy, isTrue);
    });
    test('an unknown health or action is treated as healthy and none, never a crash', () {
      expect(parseBankHealth('something new'), BankHealth.healthy);
      expect(parseBankAction('something new'), BankAction.none);
    });
  });
}
