import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/services/lock_service.dart';
import 'package:frontend/services/pin_lockout_mixin.dart';
import 'package:frontend/widgets/pin_pad.dart';

/// Full-screen lock. In [setupMode] it creates + confirms a new 4-digit PIN;
/// otherwise it verifies the PIN, with biometric unlock offered on mobile.
class LockScreen extends StatefulWidget {
  final bool setupMode;
  final VoidCallback onUnlocked;

  const LockScreen({
    super.key,
    required this.setupMode,
    required this.onUnlocked,
  });

  @override
  State<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<LockScreen> with PinLockoutMixin {
  static const _pinLength = 4;

  @override
  int get maxAttempts => LockService.maxAttempts;
  @override
  Duration get cooldown => LockService.cooldown;

  String _entry = '';
  String? _firstEntry; // setup: first PIN awaiting confirmation
  String? _error;
  bool _busy = false;

  bool _biometricOffered = false; // show fingerprint key + auto-prompt

  bool get _confirming => widget.setupMode && _firstEntry != null;

  @override
  void initState() {
    super.initState();
    _maybeBiometric();
  }

  Future<void> _maybeBiometric() async {
    if (widget.setupMode) return;
    final available = await LockService.biometricAvailable();
    final enabled = await LockService.isBiometricEnabled();
    if (!mounted) return;
    setState(() => _biometricOffered = available && enabled);
    if (_biometricOffered) _runBiometric();
  }

  Future<void> _runBiometric() async {
    if (_busy || isLockedOut) return;
    setState(() => _busy = true);
    final ok = await LockService.authenticateBiometric();
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) widget.onUnlocked();
  }

  void _press(String digit) {
    if (_busy || isLockedOut || _entry.length >= _pinLength) return;
    HapticFeedback.selectionClick();
    setState(() {
      _entry += digit;
      _error = null;
    });
    if (_entry.length == _pinLength) {
      Future.delayed(const Duration(milliseconds: 110), _submit);
    }
  }

  void _backspace() {
    if (_entry.isEmpty || _busy) return;
    HapticFeedback.selectionClick();
    setState(() => _entry = _entry.substring(0, _entry.length - 1));
  }

  Future<void> _submit() async {
    if (widget.setupMode) {
      if (_firstEntry == null) {
        setState(() {
          _firstEntry = _entry;
          _entry = '';
        });
      } else if (_firstEntry == _entry) {
        // Save the PIN and proceed. (Biometric unlock is enrolled from
        // Settings → Security, not here: this screen lives in the AppLock
        // overlay, which has no Navigator, so showing a dialog here would
        // throw and hang the setup flow.)
        try {
          await LockService.setPin(_entry);
        } catch (_) {
          if (mounted) {
            setState(() {
              _error = 'Could not save PIN. Please try again.';
              _firstEntry = null;
              _entry = '';
            });
          }
          return;
        }
        if (mounted) widget.onUnlocked();
      } else {
        setState(() {
          _error = "PINs didn't match — start over.";
          _firstEntry = null;
          _entry = '';
        });
      }
      return;
    }

    final ok = await LockService.verifyPin(_entry);
    if (!mounted) return;
    if (ok) {
      widget.onUnlocked();
      return;
    }
    final lockOut = registerFailedAttempt();
    setState(() {
      _entry = '';
      _error = lockOut ? 'Too many attempts.' : 'Wrong PIN — try again.';
    });
  }

  @override
  void dispose() {
    disposeLockout();
    super.dispose();
  }

  String get _title {
    if (widget.setupMode) {
      return _confirming ? 'Confirm your PIN' : 'Create a PIN';
    }
    return 'Enter PIN';
  }

  String get _subtitle {
    if (widget.setupMode) {
      return _confirming
          ? 'Re-enter your 4-digit PIN to confirm.'
          : 'Set a 4-digit PIN to lock the app.';
    }
    return 'Unlock MoneyMan';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.bg,
      body: SafeArea(
        child: Column(
          children: [
            const Spacer(flex: 2),
            Container(
              width: 60,
              height: 60,
              decoration: BoxDecoration(
                color: AppTheme.brand.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Icon(Icons.lock_rounded, color: AppTheme.brandLight, size: 28),
            ),
            const SizedBox(height: 20),
            Text(
              _title,
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w600,
                color: AppTheme.text,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              _subtitle,
              style: TextStyle(color: AppTheme.textFaint, fontSize: 14),
            ),
            const SizedBox(height: 28),
            PinDots(filled: _entry.length),
            const SizedBox(height: 16),
            SizedBox(
              height: 20,
              child: Text(
                isLockedOut
                    ? 'Try again in ${remainingLockoutSeconds}s'
                    : (_error ?? ''),
                style: TextStyle(color: AppTheme.red, fontSize: 14),
              ),
            ),
            const Spacer(flex: 2),
            PinKeypad(
              onDigit: _press,
              onBackspace: _backspace,
              showBackspace: _entry.isNotEmpty,
              showBiometric: _biometricOffered,
              onBiometric: _runBiometric,
            ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }
}
