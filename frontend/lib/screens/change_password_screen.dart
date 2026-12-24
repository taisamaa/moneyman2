import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';

/// Maps a failed [ApiService.changePassword] call to a message that names
/// what actually went wrong, rather than always implying a typo'd current
/// password — the backend only ever 401s for that specific reason, but a
/// dropped connection or a 500 shouldn't read like a wrong-password message.
String _describeChangePasswordError(Object e) {
  if (e is DioException) {
    final status = e.response?.statusCode;
    if (status == 401) return 'Current password is incorrect.';
    if (status == 422) {
      // The server's own reason ("too common", "same as your username"...). Its field-validation errors are a list; ignore those.
      final detail = e.response?.data is Map ? (e.response!.data as Map)['detail'] : null;
      if (detail is String && detail.isNotEmpty) return detail;
    }
    if (status == 429) return 'Too many wrong attempts. Wait a few minutes and try again.';
    if (status != null && status >= 500) {
      return 'The server hit an error while updating your password. Please try again.';
    }
    return 'Could not update your password. Please try again.';
  }
  return 'Could not update your password. Please try again.';
}

/// Change the account's own password (self-service, any user — admin or
/// not). Reused for two entry points:
/// - Normal: pushed from Settings → Security, with a back arrow and a Cancel
///   affordance, popping `true` on success so Settings can show a confirmation.
/// - [forced]: pushed from `LoginScreen` right after a login response carries
///   `must_change_password: true` (set by the backend after an admin creates
///   an account directly or resets an existing one's password). The backend
///   still requires the current — temporary — password, so this is the same
///   form and the same `POST /api/auth/password` call; only the chrome
///   differs: no way to back out, and copy explaining why the step exists.
class ChangePasswordScreen extends StatefulWidget {
  final bool forced;

  const ChangePasswordScreen({super.key, this.forced = false});

  @override
  State<ChangePasswordScreen> createState() => _ChangePasswordScreenState();
}

class _ChangePasswordScreenState extends State<ChangePasswordScreen> {
  final _formKey = GlobalKey<FormState>();
  final _currentCtrl = TextEditingController();
  final _newCtrl = TextEditingController();
  final _confirmCtrl = TextEditingController();
  bool _obscureCurrent = true;
  bool _obscureNew = true;
  bool _obscureConfirm = true;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _currentCtrl.dispose();
    _newCtrl.dispose();
    _confirmCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ApiService().changePassword(_currentCtrl.text, _newCtrl.text);
      if (!mounted) return;
      Navigator.pop(context, true);
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Password updated.')));
    } catch (e) {
      if (mounted) setState(() => _error = _describeChangePasswordError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final body = SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Form(
              key: _formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.forced) ...[
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppTheme.tinted(AppTheme.amber),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: AppTheme.amber.withValues(alpha: 0.3)),
                      ),
                      child: Text(
                        'You signed in with a temporary password. Choose your own '
                        'before continuing — this step can\'t be skipped.',
                        style: TextStyle(color: AppTheme.amber, fontSize: 12, height: 1.4),
                      ),
                    ),
                    const SizedBox(height: 20),
                  ],
                  TextFormField(
                    controller: _currentCtrl,
                    autofillHints: const [AutofillHints.password],
                    obscureText: _obscureCurrent,
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(
                      labelText: widget.forced ? 'Temporary password' : 'Current password',
                      prefixIcon: const Icon(Icons.lock_outline_rounded),
                      suffixIcon: IconButton(
                        icon: Icon(_obscureCurrent
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined),
                        onPressed: () => setState(() => _obscureCurrent = !_obscureCurrent),
                      ),
                    ),
                    validator: (v) =>
                        (v == null || v.isEmpty) ? 'Enter your current password' : null,
                    enabled: !_busy,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _newCtrl,
                    autofillHints: const [AutofillHints.newPassword],
                    obscureText: _obscureNew,
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(
                      labelText: 'New password',
                      prefixIcon: const Icon(Icons.lock_reset_rounded),
                      suffixIcon: IconButton(
                        icon: Icon(_obscureNew
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined),
                        onPressed: () => setState(() => _obscureNew = !_obscureNew),
                      ),
                    ),
                    validator: (v) => (v == null || v.length < 8)
                        ? 'New password must be at least 8 characters'
                        : null,
                    enabled: !_busy,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _confirmCtrl,
                    autofillHints: const [AutofillHints.newPassword],
                    obscureText: _obscureConfirm,
                    textInputAction: TextInputAction.done,
                    decoration: InputDecoration(
                      labelText: 'Confirm new password',
                      prefixIcon: const Icon(Icons.lock_reset_rounded),
                      suffixIcon: IconButton(
                        icon: Icon(_obscureConfirm
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined),
                        onPressed: () => setState(() => _obscureConfirm = !_obscureConfirm),
                      ),
                    ),
                    validator: (v) =>
                        v != _newCtrl.text ? 'New password and confirmation don\'t match' : null,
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
                            child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.onBrand),
                          )
                        : const Text('Update password'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    final scaffold = Scaffold(
      appBar: AppBar(
        title: const Text('Change password'),
        automaticallyImplyLeading: !widget.forced,
      ),
      body: body,
    );

    // Forced (temp-password) entry can't be dismissed — no back arrow above,
    // and this blocks the system back gesture/button too.
    return widget.forced ? PopScope(canPop: false, child: scaffold) : scaffold;
  }
}
