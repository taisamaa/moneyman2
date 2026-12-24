/// Settings -> Accounts & syncing (v0.13.0). Every account, grouped by type; each bank-linked one has its own switch, Synced or By hand,
/// with the state written next to it. Switching to By hand is instant (nothing is lost; Undo is offered). Switching back asks the bank
/// what happened meanwhile and, if the member typed in things that look like bank lines, lets them merge or keep both before it resumes.
/// There is no ledger-wide Manual/Auto mode any more.
library;

import 'package:flutter/material.dart';
import 'package:frontend/core/data_signal.dart';
import 'package:frontend/core/error_text.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/app_card.dart';
import 'package:frontend/widgets/resume_sync_sheet.dart';
import 'package:frontend/widgets/skeleton.dart';

class AccountsSyncScreen extends StatefulWidget {
  final ApiService? api;
  const AccountsSyncScreen({super.key, this.api});

  /// The order the groups appear in, and which group an account belongs to.
  static const groups = ['Checking', 'Savings', 'Credit cards', 'Investments', 'Retirement', 'Other'];

  static String groupOf(Map<String, dynamic> a) {
    final type = ((a['type'] as String?) ?? '').toLowerCase();
    if (a['is_liability'] == true || type.contains('credit')) return 'Credit cards';
    if (type.contains('401') || type.contains('ira') || type.contains('retire') || type.contains('403') || type.contains('pension')) return 'Retirement';
    if (a['is_investment'] == true || type.contains('stock') || type.contains('brokerage') || type.contains('hsa') || type.contains('health')) return 'Investments';
    if (type.contains('sav') || type.contains('hysa') || type.contains('money market')) return 'Savings';
    if (type.contains('check') || type.contains('cash') || type.contains('debit')) return 'Checking';
    return 'Other';
  }

  static IconData iconOf(String group) => switch (group) {
        'Checking' => Icons.account_balance_rounded,
        'Savings' => Icons.savings_rounded,
        'Credit cards' => Icons.credit_card_rounded,
        'Investments' => Icons.trending_up_rounded,
        'Retirement' => Icons.shield_outlined,
        _ => Icons.account_balance_wallet_outlined,
      };

  @override
  State<AccountsSyncScreen> createState() => _AccountsSyncScreenState();
}

class _AccountsSyncScreenState extends State<AccountsSyncScreen> {
  late final ApiService _api = widget.api ?? ApiService();
  List<Map<String, dynamic>> _accounts = [];
  bool _plaidConfigured = true;
  bool _loading = true;
  bool _failed = false;
  final Set<int> _busy = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final accounts = (await _api.getAccounts()).cast<Map<String, dynamic>>();
      var configured = true;
      try {
        configured = (await _api.getMe())['plaid_configured'] == true;
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        // A synced account that is part of the picture but not an account of its own (an investment account's cash sweep is listed too).
        _accounts = accounts;
        _plaidConfigured = configured;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  bool _isLinked(Map<String, dynamic> a) => a['is_plaid_synced'] == true;
  bool _isSyncing(Map<String, dynamic> a) => a['sync_enabled'] != false;

  void _replace(Map<String, dynamic> updated) {
    final i = _accounts.indexWhere((a) => a['id'] == updated['id']);
    if (i >= 0) setState(() => _accounts[i] = {..._accounts[i], ...updated});
  }

  void _say(String message, {VoidCallback? undo}) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(message),
        action: undo == null ? null : SnackBarAction(label: 'Undo', onPressed: undo),
        persist: false, // a snackbar with an action otherwise stays until dismissed and covers the button under it
        duration: Duration(seconds: undo == null ? 4 : 7),
      ));
  }

  Future<void> _toggle(Map<String, dynamic> account, bool wantSynced) async {
    final id = account['id'] as int;
    if (_busy.contains(id)) return;
    setState(() => _busy.add(id));
    try {
      if (!wantSynced) {
        _replace(await _api.pauseAccountSync(id));
        DataSignal.transactionsChanged();
        if (mounted) _say('${account['name']} is now by hand. Syncing stopped; your bank link and history stay.', undo: () => _toggle({..._accounts.firstWhere((a) => a['id'] == id)}, true));
      } else {
        await _resume(account);
      }
    } catch (e) {
      if (mounted) _say(errorText(e));
    } finally {
      if (mounted) setState(() => _busy.remove(id));
    }
  }

  /// Ask the bank what happened meanwhile; only when the member typed lines that look like bank lines is there anything to decide.
  Future<void> _resume(Map<String, dynamic> account) async {
    final id = account['id'] as int;
    final preview = await _api.previewAccountResume(id);
    var decisions = <int, String>{};
    if (((preview['matches'] as List<dynamic>?) ?? const []).isNotEmpty) {
      if (!mounted) return;
      final chosen = await ResumeSyncSheet.show(context, accountName: account['name'] as String, preview: preview);
      if (chosen == null) return; // kept by hand
      decisions = chosen;
    }
    final updated = await _api.resumeAccountSync(id, decisions: decisions);
    _replace(updated);
    DataSignal.transactionsChanged();
    final fresh = (preview['new_count'] as num?)?.toInt() ?? 0;
    final merged = decisions.values.where((d) => d == 'merge').length;
    if (mounted) {
      _say('Syncing resumed for ${account['name']}. '
          '${fresh > 0 ? '$fresh new transaction${fresh == 1 ? '' : 's'} added' : 'Nothing new to add'}${merged > 0 ? ', $merged merged' : ''}.');
    }
  }

  String _subtitle(Map<String, dynamic> a) {
    if (!_isLinked(a)) return 'Entered by hand';
    final bank = a['institution_name'] as String?;
    final last = DateTime.tryParse((a['last_synced_at'] as String?) ?? '');
    if (_isSyncing(a)) return last == null ? 'Synced${bank == null ? '' : ' from $bank'}' : 'Last synced ${_ago(last)}';
    final since = DateTime.tryParse((a['sync_paused_at'] as String?) ?? '');
    return 'By hand${since == null ? '' : ' since ${since.month}/${since.day}'}${last == null ? '' : ' · last synced ${_ago(last)}'}';
  }

  static String _ago(DateTime t) {
    final d = DateTime.now().toUtc().difference(t.toUtc());
    if (d.inMinutes < 2) return 'just now';
    if (d.inHours < 1) return '${d.inMinutes} minutes ago';
    if (d.inHours < 24) return '${d.inHours} hour${d.inHours == 1 ? '' : 's'} ago';
    if (d.inDays < 2) return 'yesterday';
    return '${d.inDays} days ago';
  }

  Widget _row(Map<String, dynamic> a, String group) {
    // A linked account always has its switch, even if the Plaid keys are gone: switching to By hand needs no bank, and a member must
    // always be able to take over an account. (Switching back needs the bank, and says so if it cannot reach it.)
    final linked = _isLinked(a);
    final syncing = _isSyncing(a);
    final id = a['id'] as int;
    final busy = _busy.contains(id);
    return Padding(
      key: ValueKey('account-$id'),
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(children: [
        Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(color: AppTheme.brand.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(12)),
          child: Icon(AccountsSyncScreen.iconOf(group), size: 17, color: AppTheme.brandLight),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(a['name'] as String, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
            const SizedBox(height: 2),
            Text(_subtitle(a), style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
          ]),
        ),
        const SizedBox(width: 8),
        if (linked)
          SizedBox(
            width: 70,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              busy
                  ? const SizedBox(width: 24, height: 24, child: Padding(padding: EdgeInsets.all(2), child: CircularProgressIndicator(strokeWidth: 2.5)))
                  : Switch(
                      key: ValueKey('sync-$id'),
                      value: syncing,
                      onChanged: (v) => _toggle(a, v),
                    ),
              Text(syncing ? 'Synced' : 'By hand', key: ValueKey('state-$id'), style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
            ]),
          )
        else
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(color: AppTheme.surfaceHigh, borderRadius: BorderRadius.circular(999)),
            child: Text('By hand', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
          ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final linked = _accounts.where(_isLinked).toList();
    final syncing = linked.where(_isSyncing).length;
    return Scaffold(
      appBar: AppBar(title: const Text('Accounts & syncing')),
      body: _loading
          ? const Padding(padding: EdgeInsets.all(16), child: SkeletonListGroup(count: 5, padding: EdgeInsets.zero))
          : _failed
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const Text('Could not load your accounts.', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w500)),
                      const SizedBox(height: 8),
                      Text('Check your connection and try again.', style: TextStyle(color: AppTheme.textMuted)),
                      const SizedBox(height: 16),
                      FilledButton(onPressed: _load, child: const Text('Try again')),
                    ]),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
                    children: [
                      if (!_plaidConfigured)
                        AppCard(
                          key: const ValueKey('not-set-up'),
                          radius: 16,
                          padding: const EdgeInsets.all(12),
                          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Icon(Icons.account_balance_rounded, color: AppTheme.brandLight),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Text(linked.isEmpty ? 'Bank linking is not set up' : 'Plaid keys are missing', style: const TextStyle(fontWeight: FontWeight.w600)),
                                const SizedBox(height: 4),
                                Text(
                                  linked.isEmpty
                                      ? 'Every account is by hand until you add your Plaid keys in Settings. Nothing else changes.'
                                      : 'Linked accounts cannot sync until the Plaid keys are added. You can still switch an account to By hand, and back once the keys are in.',
                                  style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.4),
                                ),
                              ]),
                            ),
                          ]),
                        )
                      else
                        Text(
                          'Linked accounts sync from your bank on their own. Switch one to By hand to stop syncing and edit it yourself. Switch it back any time.',
                          style: TextStyle(fontSize: 14, color: AppTheme.textMuted, height: 1.45),
                        ),
                      if (linked.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Container(
                          key: const ValueKey('summary'),
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: (syncing == linked.length ? AppTheme.green : AppTheme.amber).withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text('$syncing of ${linked.length} linked account${linked.length == 1 ? '' : 's'} syncing',
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: syncing == linked.length ? AppTheme.green : AppTheme.amber)),
                        ),
                      ],
                      for (final group in AccountsSyncScreen.groups)
                        if (_accounts.any((a) => AccountsSyncScreen.groupOf(a) == group)) ...[
                          const SizedBox(height: 16),
                          Padding(
                            padding: const EdgeInsets.only(left: 2, bottom: 8),
                            child: Text(group, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textFaint)),
                          ),
                          AppCard(
                            radius: 16,
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            child: Column(children: [
                              for (final a in _accounts.where((a) => AccountsSyncScreen.groupOf(a) == group)) ...[
                                _row(a, group),
                                if (a != _accounts.where((x) => AccountsSyncScreen.groupOf(x) == group).last) Divider(height: 1, color: AppTheme.fg.withValues(alpha: 0.07)),
                              ],
                            ]),
                          ),
                        ],
                      // Only worth saying to someone who has a bank linked.
                      if (linked.isNotEmpty) ...[
                        const SizedBox(height: 16),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(color: AppTheme.surfaceHigh, borderRadius: BorderRadius.circular(12)),
                          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Icon(Icons.info_outline_rounded, size: 16, color: AppTheme.brandLight),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text('Switching to By hand keeps your bank connection and all history. To remove a bank completely, disconnect it under Bank accounts in Settings.',
                                  style: TextStyle(fontSize: 12, height: 1.4, color: AppTheme.text)),
                            ),
                          ]),
                        ),
                      ],
                    ],
                  ),
                ),
    );
  }
}
