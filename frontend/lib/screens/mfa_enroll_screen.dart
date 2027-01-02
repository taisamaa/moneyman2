import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/skeleton.dart';

/// Enroll in two-factor authentication (TOTP). Reachable from Settings while
/// already logged in (enrollment requires a valid access token). Shows a QR
/// code + manual secret to add to an authenticator app, the one-time recovery
/// codes, then a confirm step that actually turns MFA on.
class MfaEnrollScreen extends StatefulWidget {
  const MfaEnrollScreen({super.key});

  @override
  State<MfaEnrollScreen> createState() => _MfaEnrollScreenState();
}

class _MfaEnrollScreenState extends State<MfaEnrollScreen> {
  bool _loading = true;
  String? _error;
  String? _provisioningUri;
  String? _secret;
  List<String> _recoveryCodes = [];

  final _codeCtrl = TextEditingController();
  bool _confirming = false;
  String? _confirmError;

  @override
  void initState() {
    super.initState();
    _enroll();
  }

  @override
  void dispose() {
    _codeCtrl.dispose();
    super.dispose();
  }

  Future<void> _enroll() async {
    try {
      final result = await ApiService().enrollMfa();
      final uri = result['provisioning_uri'] as String;
      final parsed = Uri.tryParse(uri);
      if (mounted) {
        setState(() {
          _provisioningUri = uri;
          _secret = parsed?.queryParameters['secret'];
          _recoveryCodes = (result['recovery_codes'] as List).cast<String>();
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'Could not start enrollment. Try again.';
          _loading = false;
        });
      }
    }
  }

  Future<void> _confirm() async {
    final code = _codeCtrl.text.trim();
    if (code.isEmpty || _confirming) return;
    setState(() {
      _confirming = true;
      _confirmError = null;
    });
    try {
      await ApiService().confirmMfa(code);
      if (mounted) {
        Navigator.pop(context, true);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Two-factor authentication enabled.')),
        );
      }
    } catch (e) {
      if (mounted) setState(() => _confirmError = 'That code didn\'t work. Try again.');
    } finally {
      if (mounted) setState(() => _confirming = false);
    }
  }

  void _copySecret() {
    if (_secret == null) return;
    Clipboard.setData(ClipboardData(text: _secret!));
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Secret copied.')));
  }

  void _copyRecoveryCodes() {
    Clipboard.setData(ClipboardData(text: _recoveryCodes.join('\n')));
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Recovery codes copied.')));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Set up two-factor authentication')),
      body: SafeArea(
        child: _loading
            ? Shimmer(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: const [
                      Center(child: SkeletonBox(width: 220, height: 220, radius: 16)),
                      SizedBox(height: 24),
                      SkeletonBox(height: 14, radius: 4),
                      SizedBox(height: 8),
                      SkeletonBox(height: 14, radius: 4, width: 180),
                    ],
                  ),
                ),
              )
            : _error != null
                ? Center(
                    child: Text(_error!, style: TextStyle(color: AppTheme.red)))
                : SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          '1. Scan this QR code',
                          style: TextStyle(
                              color: AppTheme.text, fontSize: 16, fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Using Google Authenticator, Authy, or any TOTP app.',
                          style: TextStyle(color: AppTheme.textMuted, fontSize: 12),
                        ),
                        const SizedBox(height: 16),
                        Center(
                          child: Container(
                            padding: const EdgeInsets.all(16),
                            decoration: BoxDecoration(
                              color: AppTheme.text,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: QrImageView(
                              data: _provisioningUri ?? '',
                              size: 200,
                              backgroundColor: Colors.white,
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'Or enter this code manually:',
                          style: TextStyle(color: AppTheme.textMuted, fontSize: 12),
                        ),
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: AppTheme.surfaceHigh,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: AppTheme.fg.withValues(alpha: 0.08)),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: SelectableText(
                                  _secret ?? '',
                                  style: TextStyle(
                                      color: AppTheme.text,
                                      fontFamily: 'monospace',
                                      fontSize: 14),
                                ),
                              ),
                              IconButton(
                                icon: const Icon(Icons.copy_rounded, size: 18),
                                onPressed: _copySecret,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 28),
                        Text(
                          '2. Save your recovery codes',
                          style: TextStyle(
                              color: AppTheme.text, fontSize: 16, fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: AppTheme.tinted(AppTheme.amber),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: AppTheme.amber.withValues(alpha: 0.3)),
                          ),
                          child: Text(
                            'These are shown once. Store them somewhere safe — each can '
                            'be used to sign in if you lose access to your authenticator.',
                            style: TextStyle(color: AppTheme.amber, fontSize: 12, height: 1.4),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(12),
                          constraints: const BoxConstraints(maxHeight: 180),
                          decoration: BoxDecoration(
                            color: AppTheme.surfaceHigh,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: AppTheme.fg.withValues(alpha: 0.08)),
                          ),
                          child: Scrollbar(
                            child: SingleChildScrollView(
                              child: SelectableText(
                                _recoveryCodes.join('\n'),
                                style: TextStyle(
                                    color: AppTheme.text,
                                    fontFamily: 'monospace',
                                    fontSize: 14,
                                    height: 1.8),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          onPressed: _copyRecoveryCodes,
                          icon: const Icon(Icons.copy_rounded, size: 18),
                          label: const Text('Copy all codes'),
                        ),
                        const SizedBox(height: 28),
                        Text(
                          '3. Confirm',
                          style: TextStyle(
                              color: AppTheme.text, fontSize: 16, fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Enter a code from your authenticator app to turn on 2FA.',
                          style: TextStyle(color: AppTheme.textMuted, fontSize: 12),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _codeCtrl,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                              fontSize: 20, letterSpacing: 4, color: AppTheme.text),
                          decoration: const InputDecoration(hintText: '000000'),
                          enabled: !_confirming,
                          onSubmitted: (_) => _confirm(),
                        ),
                        if (_confirmError != null) ...[
                          const SizedBox(height: 8),
                          Text(_confirmError!,
                              style: TextStyle(color: AppTheme.red, fontSize: 14)),
                        ],
                        const SizedBox(height: 16),
                        ElevatedButton(
                          onPressed: _confirming ? null : _confirm,
                          child: _confirming
                              ? SizedBox(
                                  height: 20,
                                  width: 20,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2, color: AppTheme.onBrand),
                                )
                              : const Text('Confirm & enable'),
                        ),
                      ],
                    ),
                  ),
      ),
    );
  }
}
