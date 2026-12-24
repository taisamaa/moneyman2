import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/skeleton.dart';
import 'package:frontend/core/error_text.dart';

/// Admin-only: the named Plaid credential sets ledgers link banks with. Two ledgers pointing at the same set
/// share Plaid keys; separate sets are separate keys. The default ledger uses the environment keys (docker
/// compose) unless it is given a set here. Secrets are never shown again after saving.
class AdminPlaidKeysScreen extends StatefulWidget {
  const AdminPlaidKeysScreen({super.key, this.api});

  /// For tests; the app uses the real client.
  final ApiService? api;

  @override
  State<AdminPlaidKeysScreen> createState() => _AdminPlaidKeysScreenState();
}

class _AdminPlaidKeysScreenState extends State<AdminPlaidKeysScreen> {
  late final ApiService _api = widget.api ?? ApiService();
  bool _loading = true;
  List<Map<String, dynamic>> _sets = [];
  Map<String, dynamic> _instance = const {'state': 'none'};
  final _passphrase = TextEditingController();
  bool _unlocking = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final s = await _api.adminListPlaidCredentials();
      final inst = await _api.adminPlaidInstance();
      if (mounted) {
        setState(() {
          _sets = s.cast<Map<String, dynamic>>();
          _instance = inst;
        });
      }
    } catch (e) {
      _toast('Could not load Plaid keys: ${errorText(e)}');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    _passphrase.dispose();
    super.dispose();
  }

  Future<void> _unlock() async {
    if (_passphrase.text.isEmpty || _unlocking) return;
    setState(() => _unlocking = true);
    try {
      final inst = await _api.adminUnlockPlaidInstance(_passphrase.text);
      _passphrase.clear();
      if (mounted) setState(() => _instance = inst);
      _toast('Plaid is unlocked until the server restarts.');
    } catch (e) {
      _toast(_describe(e));
    } finally {
      if (mounted) setState(() => _unlocking = false);
    }
  }

  /// The keys in docker compose: shown only when the server has a passphrase-locked secret (PLAID_SECRET_ENC).
  Widget _instanceCard() {
    final locked = _instance['state'] == 'locked';
    final color = locked ? AppTheme.amber : AppTheme.green;
    return Container(
      key: const ValueKey('plaid-instance-card'),
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.6)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(locked ? Icons.lock_outline_rounded : Icons.lock_open_rounded, size: 18, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(locked ? 'Server Plaid key is locked' : 'Server Plaid key is unlocked',
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
          ),
        ]),
        const SizedBox(height: 6),
        Text(
          locked
              ? 'Your docker compose holds the Plaid secret locked with a passphrase. Type it to let the default ledger link and sync '
                  'banks. It is kept in the server\'s memory only, so you will need to do this again after each restart.'
              : 'Banks in the default ledger can link and sync until the server restarts.',
          style: TextStyle(fontSize: 12, height: 1.4, color: AppTheme.textMuted),
        ),
        if (locked) ...[
          const SizedBox(height: 10),
          TextField(
            key: const ValueKey('plaid-passphrase'),
            controller: _passphrase,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            onSubmitted: (_) => _unlock(),
            decoration: const InputDecoration(labelText: 'Passphrase'),
          ),
          const SizedBox(height: 8),
          FilledButton(
            key: const ValueKey('plaid-unlock'),
            onPressed: _unlocking ? null : _unlock,
            child: Text(_unlocking ? 'Unlocking…' : 'Unlock'),
          ),
        ],
      ]),
    );
  }

  void _toast(String msg) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  String _describe(Object e) {
    final m = RegExp(r'"detail"\s*:\s*"([^"]+)"').firstMatch(e.toString());
    return m != null ? m.group(1)! : errorText(e);
  }

  /// Add (existing == null) or edit a set. On edit, a blank secret/client id keeps the stored value.
  Future<void> _edit([Map<String, dynamic>? existing]) async {
    final name = TextEditingController(text: existing?['name'] as String? ?? '');
    final clientId = TextEditingController();
    final secret = TextEditingController();
    String env = existing?['env'] as String? ?? 'sandbox';
    final isNew = existing == null;
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(isNew ? 'New Plaid key set' : 'Edit "${existing['name']}"'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              TextField(controller: name, decoration: const InputDecoration(labelText: 'Name', hintText: 'e.g. Household')),
              const SizedBox(height: 8),
              TextField(
                controller: clientId,
                autocorrect: false,
                decoration: InputDecoration(labelText: 'Client ID', helperText: isNew ? null : 'Leave blank to keep the current one'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: secret,
                obscureText: true,
                autocorrect: false,
                decoration: InputDecoration(labelText: 'Secret', helperText: isNew ? null : 'Leave blank to keep the current one'),
              ),
              const SizedBox(height: 12),
              SegmentedButton<String>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: 'sandbox', label: Text('Sandbox')),
                  ButtonSegment(value: 'production', label: Text('Production')),
                ],
                selected: {env},
                onSelectionChanged: (s) => setLocal(() => env = s.first),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                if (name.text.trim().isEmpty) return;
                if (isNew && (clientId.text.trim().isEmpty || secret.text.trim().isEmpty)) return;
                Navigator.pop(ctx, true);
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (saved != true) return;
    try {
      if (isNew) {
        await _api.adminCreatePlaidCredential(
          name: name.text.trim(), clientId: clientId.text.trim(), secret: secret.text.trim(), env: env);
      } else {
        await _api.adminUpdatePlaidCredential(
          existing['id'] as int,
          name: name.text.trim(),
          clientId: clientId.text.trim().isEmpty ? null : clientId.text.trim(),
          secret: secret.text.trim().isEmpty ? null : secret.text.trim(),
          env: env,
        );
      }
      await _load();
    } catch (e) {
      _toast('Could not save: ${_describe(e)}');
    }
  }

  Future<void> _delete(Map<String, dynamic> set) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete "${set['name']}"?'),
        content: const Text('Only possible when no ledger and no linked bank still uses these keys.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await _api.adminDeletePlaidCredential(set['id'] as int);
      await _load();
    } catch (e) {
      _toast(_describe(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Plaid keys'),
        actions: [IconButton(tooltip: 'New key set', icon: const Icon(Icons.add_rounded), onPressed: _edit)],
      ),
      body: SafeArea(
        child: _loading
            ? const SkeletonListGroup(count: 3, padding: EdgeInsets.fromLTRB(20, 8, 20, 24))
            : RefreshIndicator(
                onRefresh: _load,
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
                  children: [
                    Text(
                      'Each ledger links banks with one set of Plaid keys. Give ledgers the same set to share keys, or different '
                      'sets to keep them apart. The default ledger uses the keys in your docker compose environment unless you '
                      'give it a set here. Changing a ledger\'s keys only affects banks linked afterwards.',
                      style: TextStyle(fontSize: 12, height: 1.4, color: AppTheme.textMuted),
                    ),
                    const SizedBox(height: 16),
                    if (_instance['passphrase_locked'] == true) _instanceCard(),
                    if (_sets.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 32),
                        child: Center(child: Text('No key sets yet.', style: TextStyle(color: AppTheme.textFaint))),
                      ),
                    for (final s in _sets)
                      Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: AppTheme.surfaceHigh,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: AppTheme.fg.withValues(alpha: 0.08)),
                        ),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Row(children: [
                            const Icon(Icons.vpn_key_outlined, size: 18),
                            const SizedBox(width: 8),
                            Expanded(child: Text(s['name'] as String, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600))),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                color: (s['env'] == 'production' ? AppTheme.amber : AppTheme.text).withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(s['env'] as String,
                                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: s['env'] == 'production' ? AppTheme.amber : AppTheme.textMuted)),
                            ),
                          ]),
                          const SizedBox(height: 8),
                          Text(
                            [
                              if ((s['ledgers'] as List).isNotEmpty) 'Used by ${(s['ledgers'] as List).map((l) => l['name']).join(', ')}' else 'Not used by any ledger',
                              '${s['linked_banks']} linked bank${s['linked_banks'] == 1 ? '' : 's'}',
                            ].join(' · '),
                            style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                          ),
                          const SizedBox(height: 8),
                          Row(children: [
                            OutlinedButton(onPressed: () => _edit(s), child: const Text('Edit')),
                            const SizedBox(width: 8),
                            OutlinedButton(onPressed: () => _delete(s), child: const Text('Delete')),
                          ]),
                        ]),
                      ),
                  ],
                ),
              ),
      ),
    );
  }
}
