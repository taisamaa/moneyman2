import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/skeleton.dart';

/// Redeems a "forgot password" token (from the emailed link, see
/// forgot_password_screen.dart) into a new password for an EXISTING
/// account. Unlike AcceptInviteScreen this does not auto-login — the
/// backend revokes every existing session on reset, so the user signs in
/// fresh with their new password instead.
class ResetPasswordScreen extends StatefulWidget {
  final String token;

  const ResetPasswordScreen({super.key, required this.token});

  @override
  State<ResetPasswordScreen> createState() => _ResetPasswordScreenState();
}

class _ResetPasswordScreenState extends State<ResetPasswordScreen> {
  final _formKey = GlobalKey<FormState>();
  final _passwordCtrl = TextEditingController();
  bool _obscure = true;
  bool _busy = false;
  String? _error;

  bool _checkingStatus = true;
  bool _statusValid = false;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _checkStatus();
  }

  @override
  void dispose() {
    _passwordCtrl.dispose();
    super.dispose();
  }

  Future<void> _checkStatus() async {
    try {
      final valid = await ApiService().getResetPasswordStatus(widget.token);
      if (!mounted) return;
      setState(() {
        _statusValid = valid;
        _checkingStatus = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _statusValid = false;
          _checkingStatus = false;
        });
      }
    }
  }

  Future<void> _submit() async {
    if (_busy) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ApiService().resetPassword(widget.token, _passwordCtrl.text);
      if (mounted) setState(() => _done = true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'Could not reset your password. The link may have expired — request a new one.';
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.bg,
      appBar: AppBar(title: const Text('Reset password'), backgroundColor: Colors.transparent),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 28),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: _checkingStatus
                  ? const Padding(
                      padding: EdgeInsets.symmetric(vertical: 20),
                      child: SkeletonFormRows(count: 2),
                    )
                  : _done
                      ? Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.check_circle_outline_rounded, color: AppTheme.brandLight, size: 40),
                            const SizedBox(height: 12),
                            Text(
                              'Password reset',
                              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: AppTheme.text),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              'Your password has been changed. Sign in with your new password.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: AppTheme.textMuted, fontSize: 14, height: 1.5),
                            ),
                            const SizedBox(height: 20),
                            ElevatedButton(
                              onPressed: () => Navigator.of(context).popUntil((route) => route.isFirst),
                              child: const Text('Back to sign in'),
                            ),
                          ],
                        )
                      : !_statusValid
                          ? Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.error_outline_rounded, color: AppTheme.red, size: 40),
                                const SizedBox(height: 12),
                                Text(
                                  'This reset link isn\'t valid or has expired. Request a new one from '
                                  'the sign-in screen.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(color: AppTheme.textMuted, fontSize: 14),
                                ),
                              ],
                            )
                          : Form(
                              key: _formKey,
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Text(
                                    'Choose a new password',
                                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: AppTheme.text),
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    'This will sign you out everywhere else you\'re currently logged in.',
                                    style: TextStyle(color: AppTheme.textFaint, fontSize: 14),
                                  ),
                                  const SizedBox(height: 24),
                                  TextFormField(
                                    controller: _passwordCtrl,
                                    autofillHints: const [AutofillHints.newPassword],
                                    obscureText: _obscure,
                                    textInputAction: TextInputAction.done,
                                    decoration: InputDecoration(
                                      labelText: 'New password',
                                      prefixIcon: const Icon(Icons.lock_outline_rounded),
                                      suffixIcon: IconButton(
                                        icon: Icon(_obscure
                                            ? Icons.visibility_outlined
                                            : Icons.visibility_off_outlined),
                                        onPressed: () => setState(() => _obscure = !_obscure),
                                      ),
                                    ),
                                    validator: (v) => (v == null || v.length < 8)
                                        ? 'At least 8 characters'
                                        : null,
                                    enabled: !_busy,
                                    onFieldSubmitted: (_) => _submit(),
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
                                            child: CircularProgressIndicator(
                                                strokeWidth: 2, color: AppTheme.onBrand),
                                          )
                                        : const Text('Reset password'),
                                  ),
                                ],
                              ),
                            ),
            ),
          ),
        ),
      ),
    );
  }
}
