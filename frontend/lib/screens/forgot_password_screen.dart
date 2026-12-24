import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';

/// "Forgot password?" — entered email address, submitted, then a single
/// generic confirmation screen regardless of whether that address is
/// actually registered (the backend's own /auth/forgot-password never
/// reveals this either — standard anti-enumeration practice, see
/// services/password_reset_service.py).
class ForgotPasswordScreen extends StatefulWidget {
  const ForgotPasswordScreen({super.key});

  @override
  State<ForgotPasswordScreen> createState() => _ForgotPasswordScreenState();
}

class _ForgotPasswordScreenState extends State<ForgotPasswordScreen> {
  final _formKey = GlobalKey<FormState>();
  final _emailCtrl = TextEditingController();
  bool _busy = false;
  bool _submitted = false;

  @override
  void dispose() {
    _emailCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() => _busy = true);
    try {
      await ApiService().forgotPassword(_emailCtrl.text.trim());
    } catch (_) {
      // Deliberately swallowed — this screen always shows the same
      // confirmation regardless of outcome, same reasoning as the
      // backend's always-200 response.
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _submitted = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.bg,
      appBar: AppBar(title: const Text('Forgot password'), backgroundColor: Colors.transparent),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 28),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: _submitted
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.mark_email_read_outlined, color: AppTheme.brandLight, size: 40),
                        const SizedBox(height: 16),
                        Text(
                          'Check your email',
                          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: AppTheme.text),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'If ${_emailCtrl.text.trim()} is registered, a reset link is on its way. '
                          'It expires in 2 hours.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: AppTheme.textMuted, fontSize: 14, height: 1.5),
                        ),
                        const SizedBox(height: 20),
                        TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: const Text('Back to sign in'),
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
                            'Forgot your password?',
                            style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: AppTheme.text),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Enter your account email and we\'ll send you a link to set a new password '
                            '— if your admin hasn\'t set up email on this instance, ask them to reset it '
                            'for you instead.',
                            style: TextStyle(color: AppTheme.textFaint, fontSize: 14, height: 1.5),
                          ),
                          const SizedBox(height: 24),
                          TextFormField(
                            controller: _emailCtrl,
                            autofillHints: const [AutofillHints.email],
                            keyboardType: TextInputType.emailAddress,
                            textInputAction: TextInputAction.done,
                            decoration: const InputDecoration(
                              labelText: 'Email',
                              prefixIcon: Icon(Icons.email_outlined),
                            ),
                            validator: (v) =>
                                (v == null || !v.contains('@')) ? 'Enter a valid email' : null,
                            enabled: !_busy,
                            onFieldSubmitted: (_) => _submit(),
                          ),
                          const SizedBox(height: 20),
                          ElevatedButton(
                            onPressed: _busy ? null : _submit,
                            child: _busy
                                ? SizedBox(
                                    height: 20, width: 20,
                                    child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.onBrand),
                                  )
                                : const Text('Send reset link'),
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
