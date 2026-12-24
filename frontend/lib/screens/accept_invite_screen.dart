import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/services/auth_token_storage.dart';
import 'package:frontend/widgets/app_lock.dart';
import 'package:frontend/widgets/skeleton.dart';

/// Redeems a one-time invite token (from a deep link/QR the admin generated,
/// or pasted manually) into a real account: the invitee picks their own
/// username/password, then is auto-logged in. Reached either via a
/// moneyman://invite deep link (see main.dart) or the "Have an invite link?"
/// entry point on LoginScreen.
class AcceptInviteScreen extends StatefulWidget {
  final String token;

  const AcceptInviteScreen({super.key, required this.token});

  @override
  State<AcceptInviteScreen> createState() => _AcceptInviteScreenState();
}

class _AcceptInviteScreenState extends State<AcceptInviteScreen> {
  final _formKey = GlobalKey<FormState>();
  final _usernameCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  bool _obscure = true;
  bool _busy = false;
  String? _error;

  bool _checkingStatus = true;
  bool _statusValid = false;
  String? _statusReason;

  @override
  void initState() {
    super.initState();
    _checkStatus();
  }

  @override
  void dispose() {
    _usernameCtrl.dispose();
    _passwordCtrl.dispose();
    super.dispose();
  }

  Future<void> _checkStatus() async {
    try {
      final result = await ApiService().getInviteStatus(widget.token);
      if (!mounted) return;
      setState(() {
        _statusValid = result['valid'] == true;
        _statusReason = result['reason'] as String?;
        _checkingStatus = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _statusValid = false;
          _statusReason = 'not_found';
          _checkingStatus = false;
        });
      }
    }
  }

  String _reasonText(String? reason) {
    switch (reason) {
      case 'expired':
        return 'This invite has expired. Ask your admin for a new one.';
      case 'revoked':
        return 'This invite was revoked by an admin.';
      case 'used':
        return 'This invite has already been used.';
      default:
        return 'This invite link isn\'t valid.';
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
      final result = await ApiService()
          .acceptInvite(widget.token, _usernameCtrl.text.trim(), _passwordCtrl.text);
      await AuthTokenStorage.saveTokens(
        result['access_token'] as String,
        result['refresh_token'] as String,
      );
      ApiService.isLoggedIn.value = true;
      AppLock.notifyLoggedIn();
      if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'Could not create your account. The username may already be taken.';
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
      appBar: AppBar(title: const Text('Join MoneyMan'), backgroundColor: Colors.transparent),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 28),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: _checkingStatus
                  ? const Padding(
                      padding: EdgeInsets.symmetric(vertical: 20),
                      child: SkeletonFormRows(count: 3),
                    )
                  : !_statusValid
                      ? Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.error_outline_rounded, color: AppTheme.red, size: 40),
                            const SizedBox(height: 12),
                            Text(
                              _reasonText(_statusReason),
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
                                'You\'ve been invited to join',
                                style: TextStyle(
                                    fontSize: 20, fontWeight: FontWeight.w600, color: AppTheme.text),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                'Pick a username and password for your own account.',
                                style: TextStyle(color: AppTheme.textFaint, fontSize: 14),
                              ),
                              const SizedBox(height: 24),
                              TextFormField(
                                controller: _usernameCtrl,
                                textInputAction: TextInputAction.next,
                                decoration: const InputDecoration(
                                  labelText: 'Username',
                                  prefixIcon: Icon(Icons.person_outline_rounded),
                                ),
                                validator: (v) =>
                                    (v == null || v.trim().isEmpty) ? 'Choose a username' : null,
                                enabled: !_busy,
                              ),
                              const SizedBox(height: 12),
                              TextFormField(
                                controller: _passwordCtrl,
                                obscureText: _obscure,
                                textInputAction: TextInputAction.done,
                                decoration: InputDecoration(
                                  labelText: 'Password',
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
                                    : const Text('Create account'),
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
