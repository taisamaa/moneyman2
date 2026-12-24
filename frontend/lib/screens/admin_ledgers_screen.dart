import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/admin_plaid_keys_screen.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/services/ledger_controller.dart';
import 'package:frontend/widgets/skeleton.dart';
import 'package:frontend/core/error_text.dart';

/// Admin-only: create, rename and delete ledgers, decide who is in each, answer join requests, and pick the
/// Plaid keys each ledger links banks with. The admin manages LEDGERS here — not what's inside them: being
/// the admin gives no view of a ledger's accounts or spending unless the admin is also one of its members.
class AdminLedgersScreen extends StatefulWidget {
  const AdminLedgersScreen({super.key});

  @override
  State<AdminLedgersScreen> createState() => _AdminLedgersScreenState();
}

class _AdminLedgersScreenState extends State<AdminLedgersScreen> {
  final _api = ApiService();
  bool _loading = true;
  List<Map<String, dynamic>> _ledgers = [];
  List<Map<String, dynamic>> _users = [];
  List<Map<String, dynamic>> _requests = [];
  List<Map<String, dynamic>> _credentials = [];
  final Set<int> _busy = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final results = await Future.wait([
        _api.adminListLedgers(),
        _api.adminListUsers(),
        _api.adminListJoinRequests(),
        _api.adminListPlaidCredentials(),
      ]);
      if (!mounted) return;
      setState(() {
        _ledgers = results[0].cast<Map<String, dynamic>>();
        _users = results[1].cast<Map<String, dynamic>>();
        _requests = results[2].cast<Map<String, dynamic>>();
        _credentials = results[3].cast<Map<String, dynamic>>();
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      _toast('Could not load ledgers: ${errorText(e)}');
    }
  }

  void _toast(String msg) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));

  /// Run an admin action, then reload — and refresh the admin's own ledger list in case it touched them.
  Future<void> _act(Future<void> Function() action, {int? ledgerId, String failure = 'Could not save'}) async {
    if (ledgerId != null) setState(() => _busy.add(ledgerId));
    try {
      await action();
      await LedgerController.instance.refresh();
      await _load();
    } catch (e) {
      if (mounted) _toast('$failure: ${_describe(e)}');
    } finally {
      if (mounted && ledgerId != null) setState(() => _busy.remove(ledgerId));
    }
  }

  String _describe(Object e) {
    final m = RegExp(r'"detail"\s*:\s*"([^"]+)"').firstMatch(e.toString());
    return m != null ? m.group(1)! : errorText(e);
  }

  Future<String?> _askName(String title, {String initial = '', String action = 'Save'}) {
    final ctrl = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Ledger name'),
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: Text(action)),
        ],
      ),
    );
  }

  Future<void> _create() async {
    final name = await _askName('New ledger', action: 'Create');
    if (name == null || name.isEmpty) return;
    await _act(() => _api.adminCreateLedger(name), failure: 'Could not create');
  }

  Future<void> _rename(Map<String, dynamic> ledger) async {
    final name = await _askName('Rename ledger', initial: ledger['name'] as String);
    if (name == null || name.isEmpty || name == ledger['name']) return;
    await _act(() => _api.adminRenameLedger(ledger['id'] as int, name), ledgerId: ledger['id'] as int, failure: 'Could not rename');
  }

  Future<void> _delete(Map<String, dynamic> ledger) async {
    final ctrl = TextEditingController();
    final name = ledger['name'] as String;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text('Delete "$name"?'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text(
              'This permanently deletes the ledger and EVERYTHING in it — its accounts, transactions, budgets, '
              'categories, buckets, trips and linked banks. It can\'t be undone.',
              style: TextStyle(fontSize: 14),
            ),
            const SizedBox(height: 12),
            Text('Type the ledger\'s name to confirm:', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
            const SizedBox(height: 8),
            TextField(controller: ctrl, autofocus: true, onChanged: (_) => setLocal(() {})),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppTheme.red),
              onPressed: ctrl.text.trim() == name ? () => Navigator.pop(ctx, true) : null,
              child: const Text('Delete everything'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return;
    await _act(() => _api.adminDeleteLedger(ledger['id'] as int, name), ledgerId: ledger['id'] as int, failure: 'Could not delete');
  }

  Future<void> _addMember(Map<String, dynamic> ledger) async {
    final memberIds = (ledger['members'] as List).map((m) => m['user_id']).toSet();
    final candidates = _users.where((u) => u['is_active'] != false && !memberIds.contains(u['id'])).toList();
    if (candidates.isEmpty) {
      _toast('Everyone is already in this ledger.');
      return;
    }
    final picked = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: AppTheme.surface,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
            child: Text('Add to ${ledger['name']}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          ),
          for (final u in candidates)
            ListTile(
              leading: const Icon(Icons.person_outline_rounded),
              title: Text(u['username'] as String),
              onTap: () => Navigator.pop(ctx, u['id'] as int),
            ),
        ]),
      ),
    );
    if (picked == null) return;
    await _act(() => _api.adminAddLedgerMember(ledger['id'] as int, picked), ledgerId: ledger['id'] as int, failure: 'Could not add');
  }

  Future<void> _removeMember(Map<String, dynamic> ledger, Map<String, dynamic> member) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Remove ${member['username']}?'),
        content: Text('${member['username']} will lose access to "${ledger['name']}". Anything they added stays in the ledger.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok != true) return;
    await _act(() => _api.adminRemoveLedgerMember(ledger['id'] as int, member['user_id'] as int),
        ledgerId: ledger['id'] as int, failure: 'Could not remove');
  }

  Future<void> _pickPlaid(Map<String, dynamic> ledger) async {
    final isDefault = ledger['is_default'] == true;
    final current = ledger['plaid_credential_id'] as int?;
    // -1 = "none / environment keys" (a distinct sentinel from dismissing the sheet)
    final picked = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: AppTheme.surface,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
            child: Text('Plaid keys for ${ledger['name']}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(
              'Used when someone links a NEW bank. Banks already linked keep working with the keys they were linked with.',
              style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
            ),
          ),
          ListTile(
            leading: Icon(current == null ? Icons.radio_button_checked : Icons.radio_button_unchecked),
            title: Text(isDefault ? 'Environment keys (docker compose)' : 'No Plaid'),
            onTap: () => Navigator.pop(ctx, -1),
          ),
          for (final c in _credentials)
            ListTile(
              leading: Icon(current == c['id'] ? Icons.radio_button_checked : Icons.radio_button_unchecked),
              title: Text(c['name'] as String),
              subtitle: Text(c['env'] as String),
              onTap: () => Navigator.pop(ctx, c['id'] as int),
            ),
          if (_credentials.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
              child: Text('No key sets yet — add one from the key icon at the top.',
                  style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
            ),
        ]),
      ),
    );
    if (picked == null) return;
    final id = picked == -1 ? null : picked;
    if (id == current) return;
    await _act(() => _api.adminAssignLedgerPlaid(ledger['id'] as int, id), ledgerId: ledger['id'] as int, failure: 'Could not change keys');
  }

  Future<void> _openPlaidKeys() async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => const AdminPlaidKeysScreen()));
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Ledgers'),
        actions: [
          IconButton(tooltip: 'Plaid keys', icon: const Icon(Icons.vpn_key_outlined), onPressed: _openPlaidKeys),
          IconButton(tooltip: 'New ledger', icon: const Icon(Icons.add_rounded), onPressed: _create),
        ],
      ),
      body: SafeArea(
        child: _loading
            ? const SkeletonListGroup(count: 4, padding: EdgeInsets.fromLTRB(20, 8, 20, 24))
            : RefreshIndicator(
                onRefresh: _load,
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
                  children: [
                    Text(
                      'A ledger holds the accounts, spending and budgets a group shares — everyone in it sees everything in it, '
                      'and nobody else does. As admin you manage ledgers and who is in them, but you only see inside one if you '
                      'add yourself.',
                      style: TextStyle(fontSize: 12, height: 1.4, color: AppTheme.textMuted),
                    ),
                    const SizedBox(height: 16),
                    if (_requests.isNotEmpty) ...[
                      _label('Join requests'),
                      for (final r in _requests) _requestCard(r),
                      const SizedBox(height: 12),
                    ],
                    _label('Ledgers'),
                    for (final l in _ledgers) _ledgerCard(l),
                  ],
                ),
              ),
      ),
    );
  }

  Widget _label(String t) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(t, style: TextStyle(color: AppTheme.textFaint, fontSize: 12, fontWeight: FontWeight.w600)),
      );

  Widget _requestCard(Map<String, dynamic> r) => Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppTheme.surfaceHigh,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppTheme.amber.withValues(alpha: 0.35)),
        ),
        child: Row(children: [
          Icon(Icons.how_to_reg_outlined, color: AppTheme.amber, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text.rich(TextSpan(children: [
              TextSpan(text: r['username'] as String, style: const TextStyle(fontWeight: FontWeight.w600)),
              const TextSpan(text: ' wants to join '),
              TextSpan(text: r['ledger_name'] as String, style: const TextStyle(fontWeight: FontWeight.w600)),
            ])),
          ),
          TextButton(
            onPressed: () => _act(() => _api.adminResolveJoinRequest(r['id'] as int, approve: false), failure: 'Could not deny'),
            child: const Text('Deny'),
          ),
          FilledButton(
            onPressed: () => _act(() => _api.adminResolveJoinRequest(r['id'] as int, approve: true), failure: 'Could not approve'),
            child: const Text('Approve'),
          ),
        ]),
      );

  Widget _ledgerCard(Map<String, dynamic> l) {
    final id = l['id'] as int;
    final busy = _busy.contains(id);
    final isDefault = l['is_default'] == true;
    final members = (l['members'] as List).cast<Map<String, dynamic>>();
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.surfaceHigh,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.08)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.menu_book_outlined, size: 20),
          const SizedBox(width: 8),
          Expanded(child: Text(l['name'] as String, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600))),
          if (isDefault)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(color: AppTheme.brand.withValues(alpha: 0.2), borderRadius: BorderRadius.circular(8)),
              child: Text('Default', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.brandLight)),
            ),
          if (busy)
            const Padding(padding: EdgeInsets.only(left: 8), child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))),
          PopupMenuButton<String>(
            onSelected: (v) => v == 'rename' ? _rename(l) : _delete(l),
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'rename', child: Text('Rename')),
              if (!isDefault) const PopupMenuItem(value: 'delete', child: Text('Delete…')),
            ],
          ),
        ]),
        const SizedBox(height: 8),
        if (members.isEmpty)
          Text('No one is in this ledger yet.', style: TextStyle(fontSize: 12, color: AppTheme.textMuted))
        else
          Wrap(spacing: 8, runSpacing: 4, children: [
            for (final m in members)
              InputChip(
                label: Text(m['username'] as String),
                onDeleted: busy ? null : () => _removeMember(l, m),
              ),
          ]),
        const SizedBox(height: 8),
        Row(children: [
          Icon(Icons.vpn_key_outlined, size: 15, color: AppTheme.textMuted),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Plaid: ${l['plaid_keys'] ?? 'not set up'}',
              style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
            ),
          ),
          TextButton(onPressed: busy ? null : () => _pickPlaid(l), child: const Text('Change')),
        ]),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: busy ? null : () => _addMember(l),
            icon: const Icon(Icons.person_add_alt_1_rounded, size: 16),
            label: const Text('Add person'),
          ),
        ),
      ]),
    );
  }
}
