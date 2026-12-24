import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/ledger_picker.dart';
import 'package:frontend/widgets/skeleton.dart';
import 'package:frontend/core/error_text.dart';

/// Admin-only: list users, create new ones (the only way accounts get made —
/// there's no self-registration) into chosen ledgers, hand the single admin role to someone else,
/// and reset passwords.
class AdminUserManagementScreen extends StatefulWidget {
  const AdminUserManagementScreen({super.key});

  @override
  State<AdminUserManagementScreen> createState() => _AdminUserManagementScreenState();
}

class _AdminUserManagementScreenState extends State<AdminUserManagementScreen> {
  final _api = ApiService();
  bool _loading = true;
  List<Map<String, dynamic>> _users = [];
  List<Map<String, dynamic>> _invites = [];
  List<Map<String, dynamic>> _ledgers = [];
  final Set<int> _busyIds = {};
  /// The signed-in admin's own id: their row has no Deactivate (the server refuses to let you lock yourself out).
  int? _myId;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final users = await _api.adminListUsers();
      final invites = await _api.adminListInvites();
      final ledgers = await _api.adminListLedgers();
      int? myId;
      try {
        myId = (await _api.getMe())['id'] as int?;
      } catch (_) {} // without it the row simply keeps its button, and the server still says no
      if (mounted) {
        setState(() {
          _myId = myId;
          _ledgers = ledgers.cast<Map<String, dynamic>>();
          _users = users.cast<Map<String, dynamic>>();
          _invites = invites
              .cast<Map<String, dynamic>>()
              .where((i) => i['status'] == 'pending')
              .toList();
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not load users: ${errorText(e)}')),
        );
      }
    }
  }

  Future<void> _inviteUser() async {
    final ledgerIds = <int>{};
    final emailCtrl = TextEditingController();
    final proceed = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Invite a user'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Generates a one-time link (and QR code) so someone can create '
                'their own account. Valid for 72 hours, or until revoked.',
                style: TextStyle(color: AppTheme.textMuted, fontSize: 12),
              ),
              const SizedBox(height: 8),
              LedgerPicker(
                ledgers: _ledgers,
                selected: ledgerIds,
                onChanged: (v) => setDialogState(() {
                  ledgerIds
                    ..clear()
                    ..addAll(v);
                }),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: emailCtrl,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(
                  labelText: 'Email (optional)',
                  hintText: 'Email the link instead of sharing it manually',
                  isDense: true,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Generate invite'),
            ),
          ],
        ),
      ),
    );
    if (proceed != true) return;

    try {
      final email = emailCtrl.text.trim();
      final result = await _api.adminCreateInvite(
        ledgerIds: ledgerIds.toList(),
        email: email.isEmpty ? null : email,
      );
      await _load();
      if (mounted) await _showInvite(result);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not create invite: ${errorText(e)}')),
        );
      }
    }
  }

  Future<void> _showInvite(Map<String, dynamic> invite) {
    final deepLink = invite['deep_link'] as String;
    final emailed = invite['emailed'] == true;
    return showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Invite ready'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (emailed) ...[
                Row(
                  children: [
                    Icon(Icons.mark_email_read_outlined, color: AppTheme.green, size: 18),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Emailed to the address you entered.',
                        style: TextStyle(color: AppTheme.green, fontWeight: FontWeight.w500, fontSize: 14),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
              ],
              Text(
                'Scan this with the phone that will create the account — it '
                'opens a page that redirects into the app (install the app '
                'first if it isn\'t already there).',
                style: TextStyle(color: AppTheme.textMuted, fontSize: 12),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: AppTheme.text,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Center(
                  child: QrImageView(data: deepLink, size: 200, backgroundColor: Colors.white),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                'Or share this link directly:',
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
                        deepLink,
                        style: TextStyle(
                            color: AppTheme.text, fontFamily: 'monospace', fontSize: 12),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.copy_rounded, size: 18),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: deepLink));
                        ScaffoldMessenger.of(context)
                            .showSnackBar(const SnackBar(content: Text('Copied.')));
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
        ],
      ),
    );
  }

  Future<void> _revokeInvite(Map<String, dynamic> invite) async {
    final id = invite['id'] as int;
    try {
      await _api.adminRevokeInvite(id);
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not revoke invite: ${errorText(e)}')),
        );
      }
    }
  }

  Future<void> _showTempPassword(String username, String tempPassword) {
    return showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        title: Text('Temporary password for $username'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'This is shown once and cannot be retrieved again. Share it with '
              'the user securely.',
              style: TextStyle(color: AppTheme.textMuted, fontSize: 12),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              width: double.infinity,
              decoration: BoxDecoration(
                color: AppTheme.surfaceHigh,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppTheme.fg.withValues(alpha: 0.08)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: SelectableText(
                      tempPassword,
                      style: TextStyle(
                          color: AppTheme.text, fontFamily: 'monospace', fontSize: 16),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.copy_rounded, size: 18),
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: tempPassword));
                      ScaffoldMessenger.of(context)
                          .showSnackBar(const SnackBar(content: Text('Copied.')));
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
        ],
      ),
    );
  }

  Future<void> _createUser() async {
    final usernameCtrl = TextEditingController();
    final emailCtrl = TextEditingController();
    final passwordCtrl = TextEditingController();
    final ledgerIds = <int>{};
    bool generatePassword = true;

    final created = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Create user'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: usernameCtrl,
                  decoration: const InputDecoration(labelText: 'Username'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: emailCtrl,
                  decoration: const InputDecoration(labelText: 'Email (optional)'),
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('Auto-generate password',
                      style: TextStyle(color: AppTheme.text, fontSize: 14)),
                  value: generatePassword,
                  onChanged: (v) => setDialogState(() => generatePassword = v),
                ),
                if (!generatePassword) ...[
                  const SizedBox(height: 4),
                  TextField(
                    controller: passwordCtrl,
                    obscureText: true,
                    decoration: const InputDecoration(labelText: 'Password'),
                  ),
                ],
                const SizedBox(height: 8),
                LedgerPicker(
                  ledgers: _ledgers,
                  selected: ledgerIds,
                  onChanged: (v) => setDialogState(() {
                    ledgerIds
                      ..clear()
                      ..addAll(v);
                  }),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                if (usernameCtrl.text.trim().isEmpty) return;
                Navigator.pop(context, true);
              },
              child: const Text('Create'),
            ),
          ],
        ),
      ),
    );

    if (created != true) return;

    try {
      final result = await _api.adminCreateUser(
        username: usernameCtrl.text.trim(),
        email: emailCtrl.text.trim().isEmpty ? null : emailCtrl.text.trim(),
        password: generatePassword || passwordCtrl.text.isEmpty ? null : passwordCtrl.text,
        ledgerIds: ledgerIds.toList(),
      );
      await _load();
      if (mounted) {
        final user = result['user'] as Map<String, dynamic>;
        await _showTempPassword(user['username'] as String, result['temp_password'] as String);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not create user: ${errorText(e)}')),
        );
      }
    }
  }

  /// There is exactly one admin per instance — "making someone admin" hands the role over and the
  /// current admin becomes a regular user, so this asks first and then leaves the admin screens.
  Future<void> _transferAdmin(Map<String, dynamic> user) async {
    final id = user['id'] as int;
    final name = user['username'] as String;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Make $name the admin?'),
        content: Text(
          'There is only one admin. $name will be able to manage users, ledgers and the instance, and you will '
          'become a regular user — you can\'t undo this yourself.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Transfer admin')),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _busyIds.add(id));
    try {
      await _api.adminTransferAdmin(id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$name is now the admin.')));
      Navigator.of(context).popUntil((r) => r.isFirst); // this screen is admin-only: leave it
    } catch (e) {
      if (mounted) {
        setState(() => _busyIds.remove(id));
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not transfer: ${errorText(e)}')));
      }
    }
  }

  Future<void> _setActive(Map<String, dynamic> user, bool active) async {
    final id = user['id'] as int;
    setState(() => _busyIds.add(id));
    try {
      await _api.adminUpdateUser(id, isActive: active);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(active ? 'User reactivated.' : 'User deactivated.')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not update: ${errorText(e)}')),
        );
      }
    } finally {
      if (mounted) setState(() => _busyIds.remove(id));
    }
  }

  Future<void> _resetPassword(Map<String, dynamic> user) async {
    final id = user['id'] as int;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Reset password?'),
        content: Text(
            'Generates a new temporary password for ${user['username']}. Their current password stops working immediately.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Reset')),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() => _busyIds.add(id));
    try {
      final result = await _api.adminUpdateUser(id, resetPassword: true);
      if (mounted && result['temp_password'] != null) {
        await _showTempPassword(user['username'] as String, result['temp_password'] as String);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not reset password: ${errorText(e)}')),
        );
      }
    } finally {
      if (mounted) setState(() => _busyIds.remove(id));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Users'),
        actions: [
          IconButton(
            icon: const Icon(Icons.qr_code_2_rounded),
            tooltip: 'Invite user',
            onPressed: _inviteUser,
          ),
          IconButton(
            icon: const Icon(Icons.person_add_alt_1_rounded),
            tooltip: 'Create user',
            onPressed: _createUser,
          ),
        ],
      ),
      body: SafeArea(
        child: _loading
            ? const SkeletonListGroup(
                count: 5,
                padding: EdgeInsets.fromLTRB(20, 8, 20, 24),
              )
            : RefreshIndicator(
                onRefresh: _load,
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                  children: [
                    if (_invites.isNotEmpty) ...[
                      Padding(
                        padding: EdgeInsets.only(bottom: 8),
                        child: Text('Pending invites',
                            style: TextStyle(
                                color: AppTheme.textFaint,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                )),
                      ),
                      for (final invite in _invites) ...[
                        _inviteCard(invite),
                        const SizedBox(height: 8),
                      ],
                      const SizedBox(height: 12),
                      Padding(
                        padding: EdgeInsets.only(bottom: 8),
                        child: Text('Users',
                            style: TextStyle(
                                color: AppTheme.textFaint,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                )),
                      ),
                    ],
                    for (int i = 0; i < _users.length; i++) ...[
                      Builder(builder: (context) {
                    final user = _users[i];
                    final id = user['id'] as int;
                    final busy = _busyIds.contains(id);
                    final isActive = user['is_active'] != false;
                    return Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppTheme.surfaceHigh,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.08)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                user['is_admin'] == true
                                    ? Icons.admin_panel_settings_rounded
                                    : Icons.person_rounded,
                                color: user['is_admin'] == true ? AppTheme.brandLight : AppTheme.textMuted,
                                size: 20,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Text(
                                          user['username'] as String? ?? '',
                                          style: TextStyle(
                                              color: AppTheme.text,
                                              fontSize: 14,
                                              fontWeight: FontWeight.w500),
                                        ),
                                        const SizedBox(width: 8),
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                          decoration: BoxDecoration(
                                            color: (isActive ? AppTheme.green : AppTheme.red)
                                                .withValues(alpha: 0.15),
                                            borderRadius: BorderRadius.circular(8),
                                          ),
                                          child: Text(
                                            isActive ? 'Active' : 'Deactivated',
                                            style: TextStyle(
                                              color: isActive ? AppTheme.green : AppTheme.red,
                                              fontSize: 11,
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    if ((user['email'] as String?)?.isNotEmpty == true)
                                      Text(user['email'] as String,
                                          style: TextStyle(
                                              color: AppTheme.textMuted, fontSize: 12)),
                                  ],
                                ),
                              ),
                              if (busy)
                                const SizedBox(
                                  height: 16,
                                  width: 16,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              if (user['is_admin'] != true && isActive)
                                OutlinedButton.icon(
                                  onPressed: busy ? null : () => _transferAdmin(user),
                                  icon: const Icon(Icons.shield_outlined, size: 16),
                                  label: const Text('Make admin'),
                                ),
                              OutlinedButton.icon(
                                onPressed: busy ? null : () => _resetPassword(user),
                                icon: const Icon(Icons.key_rounded, size: 16),
                                label: const Text('Reset password'),
                              ),
                              if (isActive && id == _myId)
                                const SizedBox.shrink()
                              else if (isActive)
                                OutlinedButton.icon(
                                  onPressed: busy ? null : () => _setActive(user, false),
                                  icon: const Icon(Icons.block_rounded, size: 16),
                                  label: const Text('Deactivate'),
                                )
                              else
                                OutlinedButton.icon(
                                  onPressed: busy ? null : () => _setActive(user, true),
                                  icon: const Icon(Icons.check_circle_outline_rounded, size: 16),
                                  label: const Text('Reactivate'),
                                ),
                            ],
                          ),
                        ],
                      ),
                    );
                      }),
                      const SizedBox(height: 8),
                    ],
                  ],
                ),
              ),
      ),
    );
  }

  /// "User invite" — plus the ledgers it adds them to, when it names any.
  String _inviteTitle(Map<String, dynamic> invite) {
    final ids = ((invite['ledger_ids'] as List?) ?? const []).cast<int>();
    if (ids.isEmpty) return 'User invite';
    final names = _ledgers.where((l) => ids.contains(l['id'])).map((l) => l['name']).join(', ');
    return names.isEmpty ? 'User invite' : 'User invite · $names';
  }

  Widget _inviteCard(Map<String, dynamic> invite) {
    final expiresAt = DateTime.tryParse(invite['expires_at'] as String? ?? '');
    final expiryText = expiresAt == null
        ? ''
        : 'Expires ${expiresAt.toLocal().toString().split('.').first}';
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.surfaceHigh,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.brand.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          Icon(Icons.qr_code_2_rounded, color: AppTheme.brandLight, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _inviteTitle(invite),
                  style: TextStyle(
                      color: AppTheme.text, fontSize: 14, fontWeight: FontWeight.w500),
                ),
                if (expiryText.isNotEmpty)
                  Text(expiryText, style: TextStyle(color: AppTheme.textMuted, fontSize: 12)),
              ],
            ),
          ),
          OutlinedButton.icon(
            onPressed: () => _revokeInvite(invite),
            icon: const Icon(Icons.close_rounded, size: 16),
            label: const Text('Revoke'),
          ),
        ],
      ),
    );
  }
}
