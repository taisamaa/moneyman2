import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';

/// Second step of login when the account has MFA enabled. Accepts either a
/// 6-digit TOTP code or a recovery code (the backend accepts both in the same
/// field). Pops with the token map on success, or null if the user backs out.
class MfaChallengeScreen extends StatefulWidget {
  final String challengeToken;
  const MfaChallengeScreen({super.key, required this.challengeToken});

  @override
  State<MfaChallengeScreen> createState() => _MfaChallengeScreenState();
}

class _MfaChallengeScreenState extends State<MfaChallengeScreen> {
  final _codeCtrl = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _codeCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final code = _codeCtrl.text.trim();
    if (code.isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final tokens = await ApiService().verifyMfaChallenge(widget.challengeToken, code);
      if (mounted) Navigator.pop(context, tokens);
    } catch (e) {
      if (mounted) {
        setState(() => _error = 'That code didn\'t work. Try again.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.bg,
      appBar: AppBar(title: const Text('Two-factor authentication')),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  width: 60,
                  height: 60,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: AppTheme.brand.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Icon(Icons.security_rounded, color: AppTheme.brandLight, size: 28),
                ),
                const SizedBox(height: 20),
                Text(
                  'Enter your code',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.text,
                    letterSpacing: -0.4,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'From your authenticator app, or a recovery code.',
                  style: TextStyle(color: AppTheme.textFaint, fontSize: 14),
                ),
                const SizedBox(height: 24),
                TextField(
                  controller: _codeCtrl,
                  autofocus: true,
                  textAlign: TextAlign.center,
                  keyboardType: TextInputType.text,
                  style: TextStyle(
                    fontSize: 20,
                    letterSpacing: 4,
                    color: AppTheme.text,
                    fontWeight: FontWeight.w500,
                  ),
                  decoration: const InputDecoration(hintText: '000000'),
                  enabled: !_busy,
                  onSubmitted: (_) => _submit(),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(_error!, style: TextStyle(color: AppTheme.red, fontSize: 14)),
                ],
                const SizedBox(height: 20),
                ElevatedButton(
                  onPressed: _busy ? null : _submit,
                  child: _busy
                      ? SizedBox(
                          height: 20,
                          width: 20,
                          child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.onBrand),
                        )
                      : const Text('Verify'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
