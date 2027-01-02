import 'dart:async';

import 'package:flutter/material.dart';
import 'package:plaid_flutter/plaid_flutter.dart';

import 'package:frontend/core/data_refresh.dart';
import 'package:frontend/core/error_text.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/services/plaid_script.dart';
import 'package:frontend/widgets/bank/account_pick_tile.dart';

/// Connect a bank via Plaid Link, then choose which of its accounts to
/// track for expenses. Linked accounts are excluded entirely from the
/// Ledger/net worth (is_plaid_linked) — this screen only ever creates
/// expense-tracking accounts, never touches the general Add Account flow.
class PlaidLinkScreen extends StatefulWidget {
  /// Set to re-open Link for an EXISTING bank (update mode) to grant it
  /// investments access, instead of connecting a new one. Reuses the same
  /// Plaid connection, so it doesn't count against the user's Item limit.
  final int? updateItemId;
  final String? updateInstitutionName;

  /// Set to REPAIR an existing bank whose login the bank wants again: Link opens in update mode on the same connection, then the server
  /// checks it and syncs. Pops with the bank's new state (a map). No new connection is created.
  final int? repairItemId;

  /// What's being connected: 'expenses' (checking/cards) or 'investments'
  /// (brokerage/401k/IRA). Decides the Plaid products requested and which
  /// accounts are offered afterwards.
  final String purpose;

  const PlaidLinkScreen({
    super.key,
    this.updateItemId,
    this.updateInstitutionName,
    this.repairItemId,
    this.purpose = 'expenses',
  });

  @override
  State<PlaidLinkScreen> createState() => _PlaidLinkScreenState();
}

enum _Stage { idle, linking, pickingAccounts, saving }

class _PlaidLinkScreenState extends State<PlaidLinkScreen> {
  final _api = ApiService();
  _Stage _stage = _Stage.idle;
  String? _error;

  int? _itemId;
  String? _institutionName;
  List<Map<String, dynamic>> _availableAccounts = [];
  final Set<String> _selected = {};
  // Plaid accounts that take over an existing local account (a re-link); on by default wherever the server found a match.
  final Set<String> _adopt = {};

  StreamSubscription<LinkSuccess>? _successSub;
  StreamSubscription<LinkExit>? _exitSub;

  @override
  void initState() {
    super.initState();
    // A repair starts as soon as the screen opens: the member already tapped "Fix now", so a second "Continue" would be one tap too many.
    // If Plaid cannot start, the screen stays with the message and the button to try again.
    if (widget.repairItemId != null) WidgetsBinding.instance.addPostFrameCallback((_) => _startLink());
  }

  @override
  void dispose() {
    _successSub?.cancel();
    _exitSub?.cancel();
    super.dispose();
  }

  Future<void> _startLink() async {
    setState(() {
      _stage = _Stage.linking;
      _error = null;
    });
    try {
      final linkToken = widget.repairItemId != null
          ? await _api.createPlaidRepairToken(widget.repairItemId!)
          : await _api.createPlaidLinkToken(itemId: widget.updateItemId, purpose: widget.purpose);
      if (!mounted) return;

      _successSub?.cancel();
      _exitSub?.cancel();
      _successSub = PlaidLink.onSuccess.listen(_onLinkSuccess);
      _exitSub = PlaidLink.onExit.listen(_onLinkExit);

      await ensurePlaidScript(); // web only: Plaid's script is fetched now, not on every page load
      if (!mounted) return;
      await PlaidLink.create(configuration: LinkTokenConfiguration(token: linkToken));
      if (!mounted) return;
      await PlaidLink.open();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _stage = _Stage.idle;
        _error = 'Could not open your bank: ${errorText(e)}';
      });
    }
  }

  Future<void> _onLinkSuccess(LinkSuccess success) async {
    if (!mounted) return;
    if (widget.repairItemId != null) {
      // Repair: same connection, signed in again. The server verifies it, syncs at once and says how the bank is now.
      try {
        final repaired = await _api.plaidItemRepaired(widget.repairItemId!);
        if (!mounted) return;
        DataRefresh.bump();
        Navigator.pop(context, repaired);
      } catch (e) {
        if (!mounted) return;
        setState(() {
          _stage = _Stage.idle;
          _error = 'You signed in, but MoneyMan could not finish checking the connection: ${errorText(e)}';
        });
      }
      return;
    }
    if (widget.updateItemId != null) {
      // Update mode: same Item, just newly consented — no token exchange or
      // account picking. Sync right away so holdings appear immediately.
      try {
        await _api.syncPlaidItem(widget.updateItemId!);
        DataRefresh.bump();
        if (!mounted) return;
        Navigator.pop(context, true);
      } catch (e) {
        if (!mounted) return;
        setState(() {
          _stage = _Stage.idle;
          _error = 'Access granted, but the sync failed: ${errorText(e)}';
        });
      }
      return;
    }
    try {
      final item = await _api.exchangePlaidPublicToken(
        success.publicToken,
        institutionId: success.metadata.institution?.id,
        institutionName: success.metadata.institution?.name,
        purpose: widget.purpose,
      );
      if (!mounted) return;
      final itemId = item['id'] as int;
      final accounts = await _api.getPlaidItemAccounts(itemId);
      if (!mounted) return;
      setState(() {
        _itemId = itemId;
        _institutionName = item['institution_name'] as String? ?? success.metadata.institution?.name;
        _availableAccounts = accounts.cast<Map<String, dynamic>>();
        // Default to everything selected — "select all the accounts from
        // Plaid" was the explicit ask; users uncheck what they don't want.
        // Except accounts this bank already added: ticking those counts them twice.
        _selected
          ..clear()
          ..addAll(_availableAccounts.where((a) => a['duplicate_of'] == null).map((a) => a['plaid_account_id'] as String));
        _adopt
          ..clear()
          ..addAll(_availableAccounts.where((a) => a['adopt_candidate'] != null).map((a) => a['plaid_account_id'] as String));
        _stage = _Stage.pickingAccounts;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _stage = _Stage.idle;
        _error = 'Connected, but could not load accounts: ${errorText(e)}';
      });
    }
  }

  void _onLinkExit(LinkExit exit) {
    if (!mounted) return;
    if (_stage != _Stage.linking) return; // already moved on to account picking
    setState(() {
      _stage = _Stage.idle;
      _error = exit.error != null ? 'Link closed: ${exit.error!.displayMessage ?? exit.error!.message}' : null;
    });
  }

  Future<void> _saveSelectedAccounts() async {
    if (_itemId == null || _selected.isEmpty) return;
    setState(() => _stage = _Stage.saving);
    try {
      final adopt = <String, int>{
        for (final a in _availableAccounts)
          if (_selected.contains(a['plaid_account_id']) && _adopt.contains(a['plaid_account_id']) && a['adopt_candidate'] != null)
            a['plaid_account_id'] as String: (a['adopt_candidate'] as Map<String, dynamic>)['account_id'] as int,
      };
      await _api.commitPlaidAccounts(_itemId!, _selected.toList(), adopt: adopt);
      // Fetch transactions / holdings now rather than at the next scheduled run. The accounts are saved either way, and a failed
      // sync shows up on the connection itself, so it does not stop the screen from closing.
      try {
        await _api.syncPlaidItem(_itemId!);
      } catch (_) {}
      DataRefresh.bump();
      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _stage = _Stage.pickingAccounts;
        _error = 'Could not save selected accounts: ${errorText(e)}';
      });
    }
  }

  /// Every account is already there: drop the second connection instead of leaving it empty.
  Future<void> _discardConnection() async {
    setState(() => _stage = _Stage.saving);
    try {
      await _api.disconnectPlaidItem(_itemId!);
      if (!mounted) return;
      Navigator.pop(context, false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _stage = _Stage.pickingAccounts;
        _error = 'Could not remove the second connection: ${errorText(e)}';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.repairItemId != null
            ? 'Fix connection'
            : widget.updateItemId != null
                ? 'Enable investments'
                : (widget.purpose == 'investments' ? 'Connect a brokerage' : 'Connect a bank')),
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: switch (_stage) {
            _Stage.pickingAccounts => _buildAccountPicker(),
            _ => _buildIdleOrLinking(),
          },
        ),
      ),
    );
  }

  Widget _buildIdleOrLinking() {
    final linking = _stage == _Stage.linking;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 12),
        Icon(Icons.account_balance_rounded, color: AppTheme.brandLight, size: 40),
        const SizedBox(height: 16),
        Text(
          widget.repairItemId != null
              ? 'Sign in again to ${widget.updateInstitutionName ?? 'your bank'}'
              : widget.updateItemId != null
              ? 'Enable investments for ${widget.updateInstitutionName ?? 'this bank'}'
              : (widget.purpose == 'investments' ? 'Connect a brokerage' : 'Connect a bank'),
          style: TextStyle(color: AppTheme.text, fontSize: 20, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        Text(
          widget.repairItemId != null
              ? 'Your bank asked for a fresh sign-in. This reconnects the same link, so your accounts, history and settings stay exactly as '
                  'they are, and no new connection is used.'
              : widget.updateItemId != null
              ? 'Sign in once more so Plaid can share your brokerage / 401k '
                  'holdings. Nothing new is connected — this reuses the '
                  'existing link.'
              : (widget.purpose == 'investments'
                  ? 'Sign in through Plaid to pull holdings and activity from your '
                      'brokerage, 401k or IRA. They appear in the Invest tab '
                      'and count toward net worth. They\'re read-only — refreshed '
                      'from the brokerage on every sync.'
                  : 'Sign in through Plaid to pull transactions from checking and '
                      'credit card accounts into the Expenses tab. Checking '
                      'and savings also count toward net worth; credit cards are '
                      'used for spending only.'),
          style: TextStyle(color: AppTheme.textMuted, fontSize: 14, height: 1.5),
        ),
        const SizedBox(height: 28),
        if (_error != null) ...[
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppTheme.tinted(AppTheme.red),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppTheme.red.withValues(alpha: 0.3)),
            ),
            child: Text(_error!, style: TextStyle(color: AppTheme.red, fontSize: 12)),
          ),
          const SizedBox(height: 16),
        ],
        FilledButton.icon(
          onPressed: linking ? null : _startLink,
          icon: linking
              ? const SizedBox(height: 16, width: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.link_rounded),
          label: Text(linking
              ? 'Connecting…'
              : (widget.repairItemId != null || widget.updateItemId != null
                  ? 'Continue'
                  : (widget.purpose == 'investments' ? 'Connect a brokerage' : 'Connect a bank'))),
        ),
      ],
    );
  }

  Widget _buildAccountPicker() {
    final saving = _stage == _Stage.saving;
    final allAdded = _availableAccounts.isNotEmpty && _availableAccounts.every((a) => a['duplicate_of'] != null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          _institutionName ?? 'Choose accounts',
          style: TextStyle(color: AppTheme.text, fontSize: 20, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 4),
        Text(
          allAdded ? 'This bank is already connected. There is nothing new to add.' : 'Pick which accounts to track.',
          style: TextStyle(color: AppTheme.textMuted, fontSize: 14),
        ),
        const SizedBox(height: 16),
        if (_error != null) ...[
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppTheme.tinted(AppTheme.red),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(_error!, style: TextStyle(color: AppTheme.red, fontSize: 12)),
          ),
          const SizedBox(height: 12),
        ],
        Expanded(
          child: ListView.separated(
            itemCount: _availableAccounts.length,
            separatorBuilder: (_, __) => const SizedBox(height: 8),
            itemBuilder: (context, i) {
              final a = _availableAccounts[i];
              final id = a['plaid_account_id'] as String;
              return AccountPickTile(
                account: a,
                selected: _selected.contains(id),
                adopting: _adopt.contains(id),
                enabled: !saving,
                onSelected: (checked) => setState(() => checked ? _selected.add(id) : _selected.remove(id)),
                onAdoptChanged: (on) => setState(() => on ? _adopt.add(id) : _adopt.remove(id)),
              );
            },
          ),
        ),
        const SizedBox(height: 12),
        FilledButton(
          onPressed: saving ? null : (_selected.isNotEmpty ? _saveSelectedAccounts : (allAdded ? _discardConnection : null)),
          child: saving
              ? const SizedBox(height: 16, width: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : Text(allAdded && _selected.isEmpty
                  ? "Don't connect it twice"
                  : 'Add ${_selected.length} account${_selected.length == 1 ? '' : 's'}'),
        ),
      ],
    );
  }
}
