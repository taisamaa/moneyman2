import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/investments_screen.dart' show fmtMoney;
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/empty_state.dart';
import 'package:frontend/widgets/goal/income_source_chips.dart';
import 'package:frontend/widgets/skeleton.dart';

/// Bulk "new balances" screen. For each account the user types the new total;
/// the change is routed into buckets exactly like "Add new balance":
///   - an increase is deposited (routed into linked buckets by allocation %)
///   - a decrease is debited from a chosen linked bucket
/// Accounts with a decrease but no linked goal can't be routed here and are
/// flagged (edit them on the account sheet instead).
class UpdateBalancesScreen extends StatefulWidget {
  final List<Map<String, dynamic>> accounts;
  final List<Map<String, dynamic>> buckets;

  /// The ledger's income sources (v0.11.0). A deposit into an account that has some asks which income it was.
  final List<Map<String, dynamic>> incomeSources;
  final ApiService? api;

  const UpdateBalancesScreen({
    super.key,
    required this.accounts,
    required this.buckets,
    this.incomeSources = const [],
    this.api,
  });

  @override
  State<UpdateBalancesScreen> createState() => _UpdateBalancesScreenState();
}

class _UpdateBalancesScreenState extends State<UpdateBalancesScreen> {
  final Map<int, TextEditingController> _ctrls = {};
  final Map<int, int?> _bucketChoice = {}; // accountId -> bucketId for decreases
  final Map<int, int?> _sourceChoice = {}; // accountId -> chosen income (kOtherIncome = another), for increases
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    for (final a in widget.accounts) {
      final id = a['id'] as int;
      final bal = (a['balance'] as num).toDouble();
      _ctrls[id] = TextEditingController(text: bal.toStringAsFixed(2));
      final linked = _bucketsLinkedTo(a['name'] as String);
      _bucketChoice[id] = linked.isNotEmpty ? linked.first['id'] as int : null;
    }
  }

  @override
  void dispose() {
    for (final c in _ctrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  List<Map<String, dynamic>> _bucketsLinkedTo(String accountName) {
    return widget.buckets.where((b) {
      final allocs = b['allocations'] as List<dynamic>? ?? [];
      return allocs.any((a) => a['account_name'] == accountName);
    }).cast<Map<String, dynamic>>().toList();
  }

  List<Map<String, dynamic>> _sourcesFor(Map<String, dynamic> account) =>
      widget.incomeSources.where((s) => s['account_id'] == account['id']).toList();

  double _current(Map<String, dynamic> a) => (a['balance'] as num).toDouble();

  double? _delta(Map<String, dynamic> a) {
    final raw = _ctrls[a['id'] as int]!.text.trim();
    final parsed = double.tryParse(raw);
    if (parsed == null) return null;
    return parsed - _current(a);
  }

  /// A row contributes to the save when it has a meaningful, valid change.
  bool _rowValid(Map<String, dynamic> a) {
    final d = _delta(a);
    if (d == null || d.abs() < 0.005) return false;
    if (d < 0) {
      final hasBuckets = _bucketsLinkedTo(a['name'] as String).isNotEmpty;
      return hasBuckets && _bucketChoice[a['id'] as int] != null;
    }
    // An increase into an account with income sources must say which income it was.
    if (_sourcesFor(a).isNotEmpty && _sourceChoice[a['id'] as int] == null) return false;
    return true;
  }

  /// A decrease with no bucket to route it into — can't be applied here.
  bool _rowBlocked(Map<String, dynamic> a) {
    final d = _delta(a);
    if (d == null || d >= -0.005) return false;
    return _bucketsLinkedTo(a['name'] as String).isEmpty;
  }

  int get _changeCount => widget.accounts.where(_rowValid).length;

  /// Rows that have a change typed in but still need an income (or a bucket) picked before they can be saved.
  int get _awaitingChoice => widget.accounts.where((a) {
        final d = _delta(a);
        return d != null && d.abs() >= 0.005 && !_rowValid(a) && !_rowBlocked(a);
      }).length;
  bool get _anyBlocked => widget.accounts.any(_rowBlocked);

  Future<void> _save() async {
    final rows = widget.accounts.where(_rowValid).toList();
    if (rows.isEmpty) return;
    setState(() => _saving = true);

    final api = widget.api ?? ApiService();
    int ok = 0;
    final failures = <String>[];
    for (final a in rows) {
      final d = _delta(a)!;
      try {
        if (d > 0) {
          await api.recordAccountDeposit(a['id'] as int, d, incomeSourceId: incomeSourceIdFor(_sourceChoice[a['id'] as int]));
        } else {
          await api.recordBucketPayment(
            _bucketChoice[a['id'] as int]!,
            -d,
            a['name'] as String,
          );
        }
        ok++;
      } catch (e) {
        failures.add(a['name'] as String);
      }
    }

    if (!mounted) return;
    if (failures.isEmpty) {
      Navigator.pop(context, true);
      return;
    }
    setState(() => _saving = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Updated $ok, failed: ${failures.join(', ')}')),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Update Balances')),
      body: SafeArea(
        child: widget.accounts.isEmpty
            ? const EmptyStateView(
                icon: Icons.sync_rounded,
                title: 'Nothing to update by hand',
                subtitle: 'Synced accounts get their balances from your bank.',
              )
            : Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
              child: Row(
                children: [
                  Icon(Icons.info_outline_rounded, size: 16, color: AppTheme.textFaint),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Enter each new total. Changes route into goals, just '
                      'like "Add new balance".',
                      style: TextStyle(color: AppTheme.textMuted, fontSize: 12, height: 1.4),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                itemCount: widget.accounts.length,
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (_, i) => _buildRow(widget.accounts[i]),
              ),
            ),
            _buildSaveBar(),
          ],
        ),
      ),
    );
  }

  void _openHistorySheet(Map<String, dynamic> a) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _BalanceHistorySheet(
        accountId: a['id'] as int,
        accountName: a['name'] as String,
      ),
    );
  }

  Widget _buildRow(Map<String, dynamic> a) {
    final id = a['id'] as int;
    final current = _current(a);
    final d = _delta(a);
    final linked = _bucketsLinkedTo(a['name'] as String);
    final blocked = _rowBlocked(a);

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      a['name'].toString(),
                      style: TextStyle(
                        color: AppTheme.text,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Now ${fmtMoney(current)}',
                      style: TextStyle(color: AppTheme.textFaint, fontSize: 12),
                    ),
                  ],
                ),
              ),
              IconButton(
                icon: Icon(Icons.history_rounded, size: 20, color: AppTheme.textFaint),
                tooltip: 'Add or edit past balances',
                visualDensity: VisualDensity.compact,
                onPressed: () => _openHistorySheet(a),
              ),
              Icon(Icons.arrow_forward_rounded, size: 16, color: AppTheme.fg.withValues(alpha: 0.24)),
              const SizedBox(width: 8),
              SizedBox(
                width: 130,
                child: TextField(
                  controller: _ctrls[id],
                  enabled: !_saving,
                  textAlign: TextAlign.right,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'New total',
                    contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                  ),
                ),
              ),
            ],
          ),
          if (d != null && d.abs() >= 0.005) ...[
            const SizedBox(height: 8),
            if (d > 0) ...[
              _DeltaNote(
                color: AppTheme.green,
                icon: Icons.south_west_rounded,
                text: '+${fmtMoney(d)} routes into linked buckets',
              ),
              if (_sourcesFor(a).isNotEmpty) ...[
                const SizedBox(height: 8),
                IncomeSourceChips(
                  sources: _sourcesFor(a),
                  selected: _sourceChoice[id],
                  enabled: !_saving,
                  onSelected: (v) => setState(() => _sourceChoice[id] = v),
                ),
              ],
            ] else if (blocked)
              _DeltaNote(
                color: AppTheme.red,
                icon: Icons.error_outline_rounded,
                text: '${fmtMoney(d)} — no linked goal. Edit on the account screen.',
              )
            else
              Row(
                children: [
                  _DeltaNote(
                    color: AppTheme.amber,
                    icon: Icons.north_east_rounded,
                    text: '${fmtMoney(d)} from',
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: DropdownButtonFormField<int>(
                      value: _bucketChoice[id],
                      isExpanded: true,
                      isDense: true,
                      decoration: const InputDecoration(
                        isDense: true,
                        contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      ),
                      items: linked
                          .map((b) => DropdownMenuItem(
                                value: b['id'] as int,
                                child: Text(
                                  b['name'] as String,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 14),
                                ),
                              ))
                          .toList(),
                      onChanged: _saving ? null : (v) => setState(() => _bucketChoice[id] = v),
                    ),
                  ),
                ],
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildSaveBar() {
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        border: Border(top: BorderSide(color: AppTheme.fg.withValues(alpha: 0.08))),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_anyBlocked)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  'Some decreases have no linked goal and will be skipped.',
                  style: TextStyle(color: AppTheme.red.withValues(alpha: 0.9), fontSize: 12),
                ),
              ),
            FilledButton(
              onPressed: (_changeCount == 0 || _saving) ? null : _save,
              child: _saving
                  ? SizedBox(
                      height: 20,
                      width: 20,
                      child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.onBrand),
                    )
                  : Text(_changeCount == 0
                      ? (_awaitingChoice > 0 ? 'Choose an option above' : 'No changes')
                      : 'Save $_changeCount ${_changeCount == 1 ? 'change' : 'changes'}'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Lists an account's manually-recorded balance history (past months you've
/// backfilled) with add/edit/delete — separate from the "New total" flow
/// above, which always applies to right now and routes through buckets.
/// These entries only add points to the trend chart on Account Analysis.
class _BalanceHistorySheet extends StatefulWidget {
  final int accountId;
  final String accountName;
  const _BalanceHistorySheet({required this.accountId, required this.accountName});

  @override
  State<_BalanceHistorySheet> createState() => _BalanceHistorySheetState();
}

class _BalanceHistorySheetState extends State<_BalanceHistorySheet> {
  final _api = ApiService();
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _entries = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final hist = await _api.getAccountHistory(widget.accountId);
      final points = ((hist['points'] as List?) ?? [])
          .cast<Map<String, dynamic>>()
          .where((p) => p['id'] != null)
          .toList()
        ..sort((x, y) => (y['recorded_at'] as String).compareTo(x['recorded_at'] as String));
      if (!mounted) return;
      setState(() {
        _entries = points;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load balance history.';
      });
    }
  }

  Future<void> _addOrEdit({Map<String, dynamic>? existing}) async {
    final result = await showDialog<_BalanceEntryResult>(
      context: context,
      builder: (_) => _BalanceEntryDialog(
        initialDate: existing != null ? DateTime.parse(existing['recorded_at'] as String) : null,
        initialBalance: existing != null ? (existing['balance'] as num).toDouble() : null,
      ),
    );
    if (result == null) return;

    try {
      if (existing != null) {
        await _api.updateBalanceHistoryEntry(
          widget.accountId,
          existing['id'] as int,
          balance: result.balance,
          recordedAt: result.date,
        );
      } else {
        await _api.addBalanceHistoryEntry(widget.accountId, result.balance, result.date);
      }
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not save that entry.')),
      );
    }
  }

  Future<void> _delete(Map<String, dynamic> entry) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Delete entry?'),
        content: Text('Remove the ${fmtMoney((entry['balance'] as num).toDouble())} entry '
            'from ${_fmtDate(DateTime.parse(entry['recorded_at'] as String))}?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('Delete', style: TextStyle(color: AppTheme.red)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await _api.deleteBalanceHistoryEntry(widget.accountId, entry['id'] as int);
      await _load();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not delete that entry.')),
      );
    }
  }

  static String _fmtDate(DateTime d) {
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${months[d.month - 1]} ${d.day}, ${d.year}';
  }

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      initialChildSize: 0.7,
      minChildSize: 0.4,
      maxChildSize: 0.92,
      expand: false,
      builder: (context, scrollController) => Container(
        decoration: BoxDecoration(
          color: AppTheme.surface,
          borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
        ),
        child: Column(
          children: [
            const SizedBox(height: 8),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: AppTheme.fg.withValues(alpha: 0.24),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '${widget.accountName} — past balances',
                      style: TextStyle(
                          color: AppTheme.text, fontSize: 16, fontWeight: FontWeight.w600),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () => _addOrEdit(),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('Add'),
                  ),
                ],
              ),
            ),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: 20),
              child: Text(
                'Backfill an earlier month\'s balance to fill in the trend chart. '
                'This never changes the account\'s current balance.',
                style: TextStyle(color: AppTheme.textFaint, fontSize: 12, height: 1.4),
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: _loading
                  ? SkeletonListGroup(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                      showTrailing: false,
                    )
                  : _error != null
                      ? ErrorStateView(message: _error!, onRetry: _load)
                      : _entries.isEmpty
                          ? const EmptyStateView(
                              icon: Icons.history_toggle_off_rounded,
                              title: 'No backfilled entries yet',
                              subtitle: 'Add an earlier month\'s balance to fill in the chart',
                              scrollable: false,
                            )
                          : ListView.separated(
                              controller: scrollController,
                              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                              itemCount: _entries.length,
                              separatorBuilder: (_, __) => const SizedBox(height: 8),
                              itemBuilder: (_, i) {
                                final e = _entries[i];
                                final date = DateTime.parse(e['recorded_at'] as String);
                                return Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                  decoration: BoxDecoration(
                                    color: AppTheme.surfaceHigh,
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(color: AppTheme.fg.withValues(alpha: 0.06)),
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(_fmtDate(date),
                                                style: TextStyle(
                                                    color: AppTheme.textMuted, fontSize: 12)),
                                            const SizedBox(height: 2),
                                            Text(
                                              fmtMoney((e['balance'] as num).toDouble()),
                                              style: TextStyle(
                                                  color: AppTheme.text,
                                                  fontSize: 16,
                                                  fontWeight: FontWeight.w600),
                                            ),
                                          ],
                                        ),
                                      ),
                                      IconButton(
                                        icon: Icon(Icons.edit_outlined, size: 18, color: AppTheme.textFaint),
                                        visualDensity: VisualDensity.compact,
                                        onPressed: () => _addOrEdit(existing: e),
                                      ),
                                      IconButton(
                                        icon: Icon(Icons.delete_outline_rounded, size: 18, color: AppTheme.red),
                                        visualDensity: VisualDensity.compact,
                                        onPressed: () => _delete(e),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BalanceEntryResult {
  final DateTime date;
  final double balance;
  _BalanceEntryResult(this.date, this.balance);
}

class _BalanceEntryDialog extends StatefulWidget {
  final DateTime? initialDate;
  final double? initialBalance;
  const _BalanceEntryDialog({this.initialDate, this.initialBalance});

  @override
  State<_BalanceEntryDialog> createState() => _BalanceEntryDialogState();
}

class _BalanceEntryDialogState extends State<_BalanceEntryDialog> {
  late DateTime _date;
  late final TextEditingController _balanceCtrl;

  @override
  void initState() {
    super.initState();
    _date = widget.initialDate ?? DateTime.now();
    _balanceCtrl = TextEditingController(
        text: widget.initialBalance != null ? widget.initialBalance!.toStringAsFixed(2) : '');
  }

  @override
  void dispose() {
    _balanceCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2000),
      lastDate: DateTime.now(),
    );
    if (picked != null) setState(() => _date = picked);
  }

  void _submit() {
    final balance = double.tryParse(_balanceCtrl.text.trim());
    if (balance == null) return;
    Navigator.pop(context, _BalanceEntryResult(_date, balance));
  }

  @override
  Widget build(BuildContext context) {
    final valid = double.tryParse(_balanceCtrl.text.trim()) != null;
    return AlertDialog(
      title: Text(widget.initialDate != null ? 'Edit balance' : 'Add past balance'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _balanceCtrl,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: 'Balance'),
          ),
          const SizedBox(height: 16),
          InkWell(
            onTap: _pickDate,
            child: InputDecorator(
              decoration: const InputDecoration(labelText: 'Date'),
              child: Text(_BalanceHistorySheetState._fmtDate(_date)),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: valid ? _submit : null, child: const Text('Save')),
      ],
    );
  }
}

class _DeltaNote extends StatelessWidget {
  final Color color;
  final IconData icon;
  final String text;
  const _DeltaNote({required this.color, required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: color),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            text,
            style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w500),
          ),
        ),
      ],
    );
  }
}
