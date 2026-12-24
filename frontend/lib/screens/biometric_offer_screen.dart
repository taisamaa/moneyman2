import 'package:flutter/material.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/services/lock_service.dart';

/// Asked once, right after a new PIN is created: use the fingerprint or face instead of typing it? "Enable" asks the phone to confirm once
/// and turns it on; "Not now" says it can be turned on later in Settings. Lives in the app-lock overlay, which has no Navigator, so it
/// shows no dialogs; [onDone] carries on into the app.
class BiometricOfferScreen extends StatefulWidget {
  final VoidCallback onDone;
  /// For tests: replaces the phone's own fingerprint/face check and the setting it saves.
  final Future<bool> Function()? authenticate;
  final Future<void> Function(bool enabled)? save;
  const BiometricOfferScreen({super.key, required this.onDone, this.authenticate, this.save});

  static const notNowMessage = 'You can enable this later in settings.';

  @override
  State<BiometricOfferScreen> createState() => _BiometricOfferScreenState();
}

class _BiometricOfferScreenState extends State<BiometricOfferScreen> {
  bool _busy = false;
  String? _error;

  Future<void> _enable() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final ok = await (widget.authenticate ?? LockService.authenticateBiometric)();
    if (!mounted) return;
    if (!ok) {
      setState(() {
        _busy = false;
        _error = "Your fingerprint or face wasn't confirmed. Try again, or choose Not now.";
      });
      return;
    }
    await (widget.save ?? LockService.setBiometricEnabled)(true);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Biometric unlock is on. You can turn it off in settings.')));
    widget.onDone();
  }

  void _notNow() {
    if (_busy) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text(BiometricOfferScreen.notNowMessage)));
    widget.onDone();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: const ValueKey('biometric-offer'),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(28),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 78,
                      height: 78,
                      decoration: BoxDecoration(color: AppTheme.brand.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(16)),
                      child: Icon(Icons.fingerprint_rounded, size: 42, color: AppTheme.brandLight),
                    ),
                  ),
                  const SizedBox(height: 24),
                  const Text('Unlock with your fingerprint or face?', textAlign: TextAlign.center, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 8),
                  Text(
                    'Skip typing your PIN each time you open MoneyMan. Your PIN still works whenever you want it.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 14, height: 1.5, color: AppTheme.textMuted),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 16),
                    Text(_error!, key: const ValueKey('biometric-error'), textAlign: TextAlign.center, style: TextStyle(fontSize: 14, color: AppTheme.red)),
                  ],
                  const SizedBox(height: 28),
                  FilledButton(
                    key: const ValueKey('biometric-enable'),
                    onPressed: _busy ? null : _enable,
                    child: _busy ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.onBrand)) : const Text('Enable'),
                  ),
                  const SizedBox(height: 8),
                  TextButton(key: const ValueKey('biometric-not-now'), onPressed: _busy ? null : _notNow, child: const Text('Not now')),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
