import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/services/lock_service.dart';
import 'package:frontend/services/pin_lockout_mixin.dart';
import 'package:frontend/widgets/pin_pad.dart';

enum _Stage { current, create, confirm }

/// Change the app PIN. Industry-standard re-auth: the user must enter the
/// current PIN before setting a new one (entered twice to confirm).
class ChangePinScreen extends StatefulWidget {
  const ChangePinScreen({super.key});

  @override
  State<ChangePinScreen> createState() => _ChangePinScreenState();
}

class _ChangePinScreenState extends State<ChangePinScreen>
    with PinLockoutMixin {
  static const _pinLength = 4;

  @override
  int get maxAttempts => LockService.maxAttempts;
  @override
  Duration get cooldown => LockService.cooldown;

  _Stage _stage = _Stage.current;
  String _entry = '';
  String? _newPin;
  String? _error;

  void _press(String digit) {
    if (isLockedOut || _entry.length >= _pinLength) return;
    HapticFeedback.selectionClick();
    setState(() {
      _entry += digit;
      _error = null;
    });
    if (_entry.length == _pinLength) {
      Future.delayed(const Duration(milliseconds: 110), _advance);
    }
  }

  void _backspace() {
    if (_entry.isEmpty) return;
    HapticFeedback.selectionClick();
    setState(() => _entry = _entry.substring(0, _entry.length - 1));
  }

  Future<void> _advance() async {
    switch (_stage) {
      case _Stage.current:
        final ok = await LockService.verifyPin(_entry);
        if (!mounted) return;
        if (ok) {
          setState(() {
            _stage = _Stage.create;
            _entry = '';
          });
        } else {
          final lockOut = registerFailedAttempt();
          setState(() {
            _entry = '';
            _error = lockOut ? 'Too many attempts.' : 'Wrong current PIN.';
          });
        }
        break;
      case _Stage.create:
        setState(() {
          _newPin = _entry;
          _stage = _Stage.confirm;
          _entry = '';
        });
        break;
      case _Stage.confirm:
        if (_entry == _newPin) {
          await LockService.setPin(_entry);
          if (!mounted) return;
          Navigator.pop(context, true);
        } else {
          setState(() {
            _error = "PINs didn't match — re-enter the new PIN.";
            _newPin = null;
            _stage = _Stage.create;
            _entry = '';
          });
        }
        break;
    }
  }

  @override
  void dispose() {
    disposeLockout();
    super.dispose();
  }

  String get _title => switch (_stage) {
        _Stage.current => 'Enter current PIN',
        _Stage.create => 'Enter new PIN',
        _Stage.confirm => 'Confirm new PIN',
      };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Change PIN')),
      body: SafeArea(
        child: Column(
          children: [
            const Spacer(flex: 2),
            Text(
              _title,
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
