import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/services/lock_service.dart';
import 'package:frontend/services/pin_lockout_mixin.dart';
import 'package:frontend/widgets/pin_pad.dart';

/// Reusable "confirm your PIN" gate. Pops `true` on the correct PIN, or `null`
/// if the user backs out. Used to re-authenticate before changing a security
/// setting (e.g. enabling/disabling biometric unlock).
class VerifyPinScreen extends StatefulWidget {
  final String prompt;
  const VerifyPinScreen({super.key, required this.prompt});

  @override
  State<VerifyPinScreen> createState() => _VerifyPinScreenState();
}

class _VerifyPinScreenState extends State<VerifyPinScreen>
    with PinLockoutMixin {
  static const _pinLength = 4;

  @override
  int get maxAttempts => LockService.maxAttempts;
  @override
  Duration get cooldown => LockService.cooldown;

  String _entry = '';
  String? _error;

  void _press(String digit) {
    if (isLockedOut || _entry.length >= _pinLength) return;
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
    if (_entry.isEmpty) return;
    HapticFeedback.selectionClick();
    setState(() => _entry = _entry.substring(0, _entry.length - 1));
  }

  Future<void> _submit() async {
    final ok = await LockService.verifyPin(_entry);
    if (!mounted) return;
    if (ok) {
      Navigator.pop(context, true);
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Confirm PIN')),
      body: SafeArea(
        child: Column(
          children: [
            const Spacer(flex: 2),
            Text(
              widget.prompt,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w600,
                color: AppTheme.text,
              ),
            ),
            const SizedBox(height: 24),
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
            ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }
}
