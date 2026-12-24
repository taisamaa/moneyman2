/// How a bank connection is doing, as the server describes it (`services/plaid_health_service.describe`), and the words the app uses for it.
/// Pure Dart so the wording is tested without a screen.
enum BankHealth { healthy, delayed, needsLogin, expiring, revoked, config, disconnected }

BankHealth parseBankHealth(String? raw) => switch (raw) {
      'delayed' => BankHealth.delayed,
      'needs_login' => BankHealth.needsLogin,
      'expiring' => BankHealth.expiring,
      'revoked' => BankHealth.revoked,
      'config' => BankHealth.config,
      'disconnected' => BankHealth.disconnected,
      _ => BankHealth.healthy,
    };

/// What the server says the app should offer: nothing, "Try again now", Plaid Link update mode, connecting the bank again, or the admin.
enum BankAction { none, retry, repair, relink, admin }

BankAction parseBankAction(String? raw) => switch (raw) {
      'retry' => BankAction.retry,
      'repair' => BankAction.repair,
      'relink' => BankAction.relink,
      'admin' => BankAction.admin,
      _ => BankAction.none,
    };

/// A time from the server: UTC, sent without a zone marker.
DateTime? parseServerTime(Object? raw) {
  if (raw is! String || raw.isEmpty) return null;
  final hasZone = raw.endsWith('Z') || RegExp(r'[+-]\d\d:?\d\d$').hasMatch(raw);
  return DateTime.tryParse(hasZone ? raw : '${raw}Z');
}

/// "just now", "5 minutes ago", "in 20 minutes", "3 days ago". [now] is passed in so it is exact in tests.
String relativeTime(DateTime when, DateTime now) {
  final diff = when.difference(now);
  final future = diff.isNegative == false && diff.inSeconds > 0;
  final secs = diff.inSeconds.abs();
  if (secs < 45) return future ? 'in a moment' : 'just now';
  String unit(int n, String one) => '$n ${n == 1 ? one : '${one}s'}';
  final String span;
  if (secs < 3570) {
    span = unit((secs / 60).round().clamp(1, 59), 'minute');
  } else if (secs < 36 * 3600) {
    span = unit((secs / 3600).round(), 'hour');
  } else {
    span = unit((secs / 86400).round(), 'day');
  }
  return future ? 'in $span' : '$span ago';
}

class BankStatus {
  final BankHealth health;
  final String title;
  final String what;
  final List<String> steps;
  final BankAction action;
  final bool autoRetry;
  final bool attention;
  final bool stale;
  final String? errorCode;
  final int failureCount;
  final DateTime? nextRetryAt;
  final DateTime? lastSuccessAt;
  final DateTime? consentExpiresAt;

  const BankStatus({
    required this.health,
    required this.title,
    required this.what,
    required this.steps,
    required this.action,
    required this.autoRetry,
    required this.attention,
    required this.stale,
    required this.errorCode,
    required this.failureCount,
    required this.nextRetryAt,
    required this.lastSuccessAt,
    required this.consentExpiresAt,
  });

  /// From a bank link as the API returns it. Tolerates an older server that sends none of the health fields: the bank then reads as
  /// healthy unless its old `status` says otherwise.
  factory BankStatus.fromItem(Map<String, dynamic> item) {
    var health = parseBankHealth(item['health'] as String?);
    final status = item['status'] as String? ?? 'active';
    if (item['health'] == null) {
      if (status == 'disconnected') health = BankHealth.disconnected;
      if (status == 'error') health = BankHealth.delayed;
    }
    return BankStatus(
      health: health,
      title: item['health_title'] as String? ?? (health == BankHealth.healthy ? 'Connected' : (item['last_error'] as String? ?? 'Sync problem')),
      what: item['health_what'] as String? ?? '',
      steps: List<String>.from((item['health_steps'] as List<dynamic>?) ?? const []),
      action: parseBankAction(item['action'] as String?),
      autoRetry: item['auto_retry'] == true,
      attention: item['attention'] == true,
      stale: item['stale'] == true,
      errorCode: item['error_code'] as String?,
      failureCount: (item['failure_count'] as num?)?.toInt() ?? 0,
      nextRetryAt: parseServerTime(item['next_retry_at']),
      lastSuccessAt: parseServerTime(item['last_success_at']),
      consentExpiresAt: parseServerTime(item['consent_expires_at']),
    );
  }

  bool get isHealthy => health == BankHealth.healthy;
  bool get needsMember => action == BankAction.repair || action == BankAction.relink || action == BankAction.admin;

  /// The one line under a bank's name.
  String line(DateTime now) {
    switch (health) {
      case BankHealth.healthy:
        if (stale && lastSuccessAt != null) return 'No update for ${relativeTime(lastSuccessAt!, now).replaceAll(' ago', '')}';
        return lastSuccessAt != null ? 'Up to date · synced ${relativeTime(lastSuccessAt!, now)}' : 'Connected';
      case BankHealth.delayed:
        final next = nextRetryAt;
        if (next == null) return 'Having trouble · trying again soon';
        return next.isAfter(now) ? 'Having trouble · trying again ${relativeTime(next, now)}' : 'Having trouble · trying again in a moment';
      case BankHealth.needsLogin:
        return 'Needs you to sign in again';
      case BankHealth.expiring:
        final end = consentExpiresAt;
        return end == null ? 'Access is about to end' : 'Access ends ${relativeTime(end, now)}';
      case BankHealth.revoked:
        return 'Connection removed · connect again';
      case BankHealth.config:
        return 'Plaid settings need attention';
      case BankHealth.disconnected:
        return 'Disconnected · history kept';
    }
  }
}
