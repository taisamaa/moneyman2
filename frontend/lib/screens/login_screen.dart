import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:frontend/widgets/moneyman_logo.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/accept_invite_screen.dart';
import 'package:frontend/screens/change_password_screen.dart';
import 'package:frontend/screens/forgot_password_screen.dart';
import 'package:frontend/screens/mfa_challenge_screen.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/services/auth_token_storage.dart';

/// Pulls an invite token out of either a bare token or a full
/// `moneyman://invite?token=...` link a user might paste in.
String? extractInviteToken(String input) {
  final trimmed = input.trim();
  if (trimmed.isEmpty) return null;
  final uri = Uri.tryParse(trimmed);
  final fromQuery = uri?.queryParameters['token'];
  if (fromQuery != null && fromQuery.isNotEmpty) return fromQuery;
  // The link the app shares is the web page: <server>/invite/<token>.
  final path = uri?.pathSegments.where((s) => s.isNotEmpty).toList() ?? const <String>[];
  if (path.length >= 2 && path[path.length - 2] == 'invite') return path.last;
  // Not a URL (or no token param) — treat the whole input as a bare token.
  return uri != null && uri.hasScheme ? null : trimmed;
}

/// Maps a failed [ApiService.login] call to a message that tells the user
/// what actually went wrong, rather than always implying a typo'd password —
/// a 500 (e.g. the backend failing to write its own database) or a dropped
/// connection are not credential problems and shouldn't read like one.
String _describeLoginError(Object e) {
  if (e is DioException) {
    final status = e.response?.statusCode;
    if (status == 401) {
      return 'Incorrect username or password.';
    }
    if (status != null && status >= 500) {
      return 'The server hit an error while signing you in. Please try again '
          'in a moment, or contact whoever runs your backend if it keeps '
          'happening.';
    }
    if (status != null) {
      return 'Could not sign in. Check your username and password.';
    }
    return 'Could not reach the backend. Check your connection and backend '
        'address in Settings.';
  }
  return 'Could not sign in. Check your username and password.';
}

/// Backend login (username + password). Shown before the local PIN lock
/// whenever there's no valid stored session. There is no self-registration —
/// accounts are created only by an admin (see admin_user_management_screen).
class LoginScreen extends StatefulWidget {
  /// Called once tokens have been saved to secure storage after a successful
  /// login (including a completed MFA challenge).
  final VoidCallback onLoggedIn;

  const LoginScreen({super.key, required this.onLoggedIn});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _usernameCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  bool _busy = false;
  String? _error;
  bool _obscure = true;

  @override
  void dispose() {
    _usernameCtrl.dispose();
    _passwordCtrl.dispose();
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
      final result = await ApiService().login(
        _usernameCtrl.text.trim(),
        _passwordCtrl.text,
      );
      bool mustChangePassword;
      if (result['mfa_required'] == true) {
        if (!mounted) return;
        final tokens = await Navigator.push<Map<String, dynamic>>(
          context,
          MaterialPageRoute(
            builder: (_) => MfaChallengeScreen(
              challengeToken: result['challenge_token'] as String,
            ),
          ),
        );
        if (tokens == null) {
          // User backed out of the MFA screen.
          if (mounted) setState(() => _busy = false);
          return;
        }
        await AuthTokenStorage.saveTokens(
          tokens['access_token'] as String,
          tokens['refresh_token'] as String,
        );
        mustChangePassword = tokens['must_change_password'] == true;
      } else {
        await AuthTokenStorage.saveTokens(
          result['access_token'] as String,
          result['refresh_token'] as String,
        );
        mustChangePassword = result['must_change_password'] == true;
      }
      ApiService.isLoggedIn.value = true;
      // Set by the backend after an admin creates an account directly or
      // resets an existing one's password — both leave the account on a
      // one-time temp password. This screen can't be skipped or backed out
      // of (ChangePasswordScreen(forced: true)); onLoggedIn only fires once
      // it pops, so the rest of the app never sees a session still on a
      // temp/shared password.
      if (mustChangePassword) {
        if (!mounted) return;
        await Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const ChangePasswordScreen(forced: true)),
        );
      }
      widget.onLoggedIn();
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = _describeLoginError(e);
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openInviteEntry() async {
    final ctrl = TextEditingController();
    final input = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Have an invite link?'),
        content: TextField(
          controller: ctrl,
          decoration: const InputDecoration(
            labelText: 'Paste the invite link or code',
          ),
          autofocus: true,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(context, ctrl.text),
            child: const Text('Continue'),
          ),
        ],
      ),
    );
    final token = input == null ? null : extractInviteToken(input);
    if (!mounted) return;
    if (token == null) {
      if (input != null && input.trim().isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("That doesn't look like an invite link or code.")));
      }
      return;
    }
    Navigator.push(context, MaterialPageRoute(builder: (_) => AcceptInviteScreen(token: token)));
  }

  /// The form, on its own (the whole screen on a phone and in a narrow window).
  Widget _buildForm(BuildContext context, {bool mark = true}) {
    return SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 28),
            // Caps the form's width so it doesn't stretch edge-to-edge on a
            // wide viewport (the web app, in a desktop browser) — a no-op
            // on mobile, where the screen is already narrower than this.
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Form(
                key: _formKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (mark) ...[
                      const Align(alignment: Alignment.centerLeft, child: MoneyManTile(size: 60)),
                      const SizedBox(height: 20),
                    ],
                    Text(
                      'Sign in',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.text,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Sign in with the account your admin created for you.',
                      style: TextStyle(color: AppTheme.textFaint, fontSize: 14),
                    ),
                    const SizedBox(height: 28),
                    TextFormField(
                      controller: _usernameCtrl,
                      autofillHints: const [AutofillHints.username],
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(
                        labelText: 'Username',
                        prefixIcon: Icon(Icons.person_outline_rounded),
                      ),
                      validator: (v) => (v == null || v.trim().isEmpty)
                          ? 'Enter your username'
                          : null,
                      enabled: !_busy,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _passwordCtrl,
                      autofillHints: const [AutofillHints.password],
                      obscureText: _obscure,
                      textInputAction: TextInputAction.done,
                      decoration: InputDecoration(
                        labelText: 'Password',
                        prefixIcon: const Icon(Icons.lock_outline_rounded),
                        suffixIcon: IconButton(
                          icon: Icon(
                            _obscure
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                          ),
                          onPressed: () => setState(() => _obscure = !_obscure),
                        ),
                      ),
                      validator: (v) => (v == null || v.isEmpty)
                          ? 'Enter your password'
                          : null,
                      enabled: !_busy,
                      onFieldSubmitted: (_) => _submit(),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        _error!,
                        style: TextStyle(
                          color: AppTheme.red,
                          fontSize: 14,
                        ),
                      ),
                    ],
                    const SizedBox(height: 20),
                    ElevatedButton(
                      onPressed: _busy ? null : _submit,
                      child: _busy
                          ? SizedBox(
                              height: 20,
                              width: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: AppTheme.onBrand,
                              ),
                            )
                          : const Text('Sign in'),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      alignment: WrapAlignment.center,
                      children: [
                        TextButton(
                          onPressed: _busy ? null : _openInviteEntry,
                          child: const Text('Have an invite link?'),
                        ),
                        TextButton(
                          onPressed: _busy
                              ? null
                              : () => Navigator.push(
                                  context, MaterialPageRoute(builder: (_) => const ForgotPasswordScreen())),
                          child: const Text('Forgot password?'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.bg,
      // A wide window (the web app on a desktop) gets a brand panel beside the form; a phone or a narrow window gets the form alone.
      body: LayoutBuilder(
        builder: (context, box) {
          // The panel does not scroll, so a short window (a landscape phone, or a keyboard open) gets the form alone, which does.
          if (box.maxWidth < 900 || box.maxHeight < 480) return _buildForm(context);
          return Row(children: [
            const Expanded(flex: 5, child: _BrandPanel()),
            Expanded(flex: 4, child: _buildForm(context, mark: false)),
          ]);
        },
      ),
    );
  }
}

/// The left half of the sign-in screen on a wide window: the mark, and what the app is, in the words the README uses.
class _BrandPanel extends StatelessWidget {
  const _BrandPanel();

  @override
  Widget build(BuildContext context) {
    final dark = AppTheme.isDark;
    final ink = dark ? AppTheme.text : AppPalette.light.onBrand;
    return Container(
      color: dark ? AppTheme.surface : AppPalette.light.brand,
      padding: const EdgeInsets.fromLTRB(64, 56, 64, 64),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          MoneyManLockup(height: 40, textColor: ink),
          const Spacer(),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 540),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Your money, on a server you run',
                  style: TextStyle(fontSize: 36, height: 1.15, fontWeight: FontWeight.w600, letterSpacing: -0.8, color: ink),
                ),
                const SizedBox(height: 16),
                Text(
                  'Accounts, spending, budgets, goals and investments in one place. Your data is stored on your own server.',
                  style: TextStyle(fontSize: 16, height: 1.5, color: ink.withValues(alpha: 0.78)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
