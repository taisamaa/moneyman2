import 'dart:async';

import 'package:flutter/widgets.dart';

/// Shared PIN-attempt/lockout state machine used by any screen that gates on
/// a 4-digit PIN entry (lock screen, re-auth verification, change-PIN flow).
///
/// Mix this into a `State<T>` and provide [maxAttempts] / [cooldown] (screens
/// typically just forward `LockService.maxAttempts` / `LockService.cooldown`).
/// The mixin owns the attempt counter, the lockout timestamp and the
/// per-second UI ticker; screens keep their own copy/messages and call
/// [registerFailedAttempt] on a wrong PIN and [disposeLockout] from their
/// `dispose()`.
mixin PinLockoutMixin<T extends StatefulWidget> on State<T> {
  /// Wrong-PIN attempts allowed before a cooldown kicks in.
  int get maxAttempts;

  /// How long a lockout lasts once triggered.
  Duration get cooldown;

  int _attempts = 0;
  DateTime? _lockoutUntil;
  Timer? _lockoutTicker;

  /// Number of consecutive failed attempts since the last success or lockout.
  int get attempts => _attempts;

  /// Whether entry is currently blocked by an active cooldown.
  bool get isLockedOut =>
      _lockoutUntil != null && DateTime.now().isBefore(_lockoutUntil!);

  /// Seconds left to display (e.g. "Try again in Ns"). 0 when not locked out.
  int get remainingLockoutSeconds {
    final until = _lockoutUntil;
    if (until == null) return 0;
    final remaining = until.difference(DateTime.now()).inSeconds + 1;
    return remaining > 0 ? remaining : 0;
  }

  /// Records a wrong-PIN attempt. Starts a cooldown (and resets the attempt
  /// counter) once [maxAttempts] is reached. Returns true iff this call
  /// triggered the lockout, so callers can pick the right error copy.
  bool registerFailedAttempt() {
    _attempts++;
    if (_attempts >= maxAttempts) {
      _attempts = 0;
      _lockoutUntil = DateTime.now().add(cooldown);
      _startLockoutTicker();
      return true;
    }
    return false;
  }

  /// Clears attempt count and any active lockout (e.g. after a success).
  void resetLockout() {
    _attempts = 0;
    _lockoutUntil = null;
    _lockoutTicker?.cancel();
    _lockoutTicker = null;
  }

  void _startLockoutTicker() {
    _lockoutTicker?.cancel();
    _lockoutTicker = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      setState(() {});
      if (!isLockedOut) t.cancel();
    });
  }

  /// Must be called from the mixing-in State's `dispose()`.
  @mustCallSuper
  void disposeLockout() {
    _lockoutTicker?.cancel();
  }
}
