import 'package:flutter/material.dart';
import 'package:frontend/core/error_text.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/investments_screen.dart' show fmtMoney;
import 'package:frontend/services/api_service.dart';

/// Shared expenses, inside a transaction's sheet (v0.12.0).
///
/// On an expense: flag it shared, say how much others owe (optional), and match the payments (credits) that repay it. On a credit: see what
/// it has been matched to and match it to open shared expenses, with suggestions. Every change saves immediately, independent of the sheet's
/// own Save button. Nothing is ever matched automatically: suggestions only offer a button.
class SharedExpenseSection extends StatefulWidget {
  final Map<String, dynamic> transaction;
  final ApiService? api;
  /// Called after any change, so the list behind the sheet reloads.
  final VoidCallback? onChanged;
  const SharedExpenseSection({super.key, required this.transaction, this.api, this.onChanged});

  @override
  State<SharedExpenseSection> createState() => _SharedExpenseSectionState();
}

class _SharedExpenseSectionState extends State<SharedExpenseSection> {
  late final ApiService _api = widget.api ?? ApiService();
  late bool _shared = widget.transaction['is_shared'] == true;
  late final TextEditingController _owes = TextEditingController(text: _num(widget.transaction['others_share'] as num?));
  Map<String, dynamic>? _view;
  Map<String, dynamic>? _suggest;
  bool _busy = false;
  String? _error;
  String? _notice; // a short confirmation of what just saved

  int get _id => widget.transaction['id'] as int;
  String get _kind => widget.transaction['kind'] as String? ?? 'expense';
  bool get _isExpense => _kind == 'expense';
  bool get _isCredit => _kind == 'credit';

  static String _num(num? v) => v == null ? '' : (v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(2));

  @override
  void initState() {
    super.initState();
    if ((_isExpense && _shared) || _isCredit) _load();
  }

  @override
  void dispose() {
    _owes.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      if (_isExpense) {
        final v = await _api.getExpenseRepayments(_id);
        if (mounted) setState(() => _view = v);
      } else if (_isCredit) {
        final v = await _api.getCreditRepayments(_id);
        final s = await _api.getRepaymentSuggestions(_id);
        if (mounted) setState(() { _view = v; _suggest = s; });
      }
    } catch (_) {
      // The extras are optional; the rest of the sheet works without them.
    }
  }

  Future<void> _run(Future<void> Function() action, {String fallback = 'That did not save. Please try again.', String? saved}) async {
    setState(() { _busy = true; _error = null; _notice = null; });
    try {
      await action();
      widget.onChanged?.call();
      await _load();
      if (mounted && saved != null) setState(() => _notice = saved);
    } catch (e) {
      if (mounted) setState(() => _error = errorText(e, fallback: fallback));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toggleShared(bool on) async {
    if (!on && ((_view?['repaid'] as num?) ?? 0) > 0) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Stop sharing this?'),
          content: const Text('The payments matched to it are unmatched, and what others owed is cleared. The payments themselves stay as credits.'),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep sharing')), FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Stop sharing'))],
        ),
      );
      if (ok != true) return;
    }
    await _run(() async {
      await _api.updateTransaction(_id, isShared: on);
      setState(() { _shared = on; if (!on) { _owes.clear(); _view = null; } });
    });
  }

  Future<void> _saveOwes() async {
    final raw = _owes.text.replaceAll(RegExp(r'[^0-9.]'), '');
    final value = raw.isEmpty ? null : double.tryParse(raw);
    await _run(() async {
      if (value == null) {
        await _api.updateTransaction(_id, clearOthersShare: true);
      } else {
        await _api.updateTransaction(_id, othersShare: value);
      }
    }, fallback: 'That amount cannot be saved.', saved: value == null ? 'Saved. No amount set.' : 'Saved. Others owe ${fmtMoney(value)}.');
  }

  Future<void> _pickCredit() async {
    List<dynamic> credits;
    try {
      credits = await _api.getOpenCredits();
    } catch (e) {
      setState(() => _error = errorText(e, fallback: 'Could not load your payments.'));
      return;
    }
    if (!mounted) return;
    if (credits.isEmpty) {
      setState(() => _error = 'No payments with money left to match. A Venmo or Zelle payment shows up as a credit once it is imported.');
      return;
    }
    final pick = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.7),
          child: ListView(shrinkWrap: true, children: [
            const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 4), child: Text('Which payment repaid this?', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600))),
            Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 8), child: Text('Only payments with money left are listed.', style: TextStyle(fontSize: 12, color: AppTheme.textMuted))),
            for (final c in credits)
              ListTile(
                key: ValueKey('credit-${(c as Map)['id']}'),
                title: Text(c['description'] as String? ?? 'Payment'),
                subtitle: Text(c['date'] as String? ?? ''),
                trailing: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
                  Text('${fmtMoney((c['unallocated'] as num).abs())} left', style: const TextStyle(fontWeight: FontWeight.w600)),
                  if ((c['unallocated'] as num) < (c['amount'] as num)) Text('of ${fmtMoney((c['amount'] as num).abs())}', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
                ]),
                onTap: () => Navigator.pop(ctx, Map<String, dynamic>.from(c)),
              ),
          ]),
        ),
      ),
    );
    if (pick == null) return;
    // No amount: the server matches as much as fits, so it can never propose more than the payment or the expense has left.
    await _run(() async {
      await _api.createRepayment(expenseId: _id, creditId: pick['id'] as int);
    }, fallback: 'Could not match that payment.', saved: 'Matched.');
  }

  Future<void> _matchOpen(Map<String, dynamic> open) async {
    final free = (_suggest?['unallocated'] as num?)?.toDouble() ?? 0;
    final remaining = (open['remaining'] as num).toDouble();
    final amount = remaining < free ? remaining : free;
    await _run(() async {
      await _api.createRepayment(expenseId: open['expense_id'] as int, creditId: _id, amount: double.parse(amount.toStringAsFixed(2)));
    }, fallback: 'Could not match that payment.');
  }

  Future<void> _matchCombo(List<int> ids) async {
    final opens = ((_suggest?['open_expenses'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    await _run(() async {
      for (final id in ids) {
        final open = opens.firstWhere((o) => o['expense_id'] == id);
        await _api.createRepayment(expenseId: id, creditId: _id, amount: (open['remaining'] as num).toDouble());
      }
    }, fallback: 'Could not match those expenses.');
  }

  Future<void> _remove(int repaymentId) => _run(() async => _api.deleteRepayment(repaymentId), saved: 'Unmatched.');

  Future<void> _writeOff(bool off) => _run(() async => _api.updateTransaction(_id, shareWrittenOff: off));

  @override
  Widget build(BuildContext context) {
    if (!_isExpense && !_isCredit) return const SizedBox.shrink();
    return Container(
      key: const ValueKey('shared-section'),
      margin: const EdgeInsets.only(top: 16),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), color: AppTheme.surfaceHigh),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (_isExpense) ..._expense() else ..._credit(),
        if (_notice != null && _error == null)
          Padding(padding: const EdgeInsets.only(top: 8), child: Text(_notice!, key: const ValueKey('shared-notice'), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: AppTheme.green))),
        if (_error != null)
          Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, key: const ValueKey('shared-error'), style: TextStyle(fontSize: 12, color: AppTheme.red))),
      ]),
    );
  }

  List<Widget> _expense() {
    final v = _view;
    final status = v?['status'] as String?;
    final repaid = (v?['repaid'] as num?)?.toDouble() ?? 0;
    final repayments = ((v?['repayments'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    final writtenOff = status == 'written_off';
    return [
      Row(children: [
        const Expanded(child: Text('Shared with others', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600))),
        Switch(key: const ValueKey('shared-switch'), value: _shared, onChanged: _busy ? null : _toggleShared),
      ]),
      Text(_shared ? 'Payments you get back reduce what this costs you, in the month and category it was spent.' : 'Turn this on if friends or family will pay part of it back.',
          style: TextStyle(fontSize: 12, height: 1.35, color: AppTheme.textMuted)),
      if (_shared) ...[
        const SizedBox(height: 12),
        TextField(
          key: const ValueKey('owes-field'),
          controller: _owes,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(labelText: 'Others owe (optional)', prefixText: r'$', helperText: 'Leave empty if you are not sure', isDense: true),
          onSubmitted: (_) => _saveOwes(),
          onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
        ),
        Align(alignment: Alignment.centerRight, child: TextButton(key: const ValueKey('owes-save'), onPressed: _busy ? null : _saveOwes, child: const Text('Save amount'))),
        if (v != null)
          Text(
            key: const ValueKey('shared-status'),
            switch (status) {
              'settled' => 'Settled · ${fmtMoney(repaid)} repaid',
              'written_off' => 'Written off · you are no longer expecting this back',
              'partly' => 'Partly repaid · ${fmtMoney(repaid)} back${v['others_share'] == null ? '' : ' of ${fmtMoney(v['others_share'] as num)}'}',
              _ => 'Waiting · nothing matched yet',
            },
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
          ),
        for (final r in repayments)
          ListTile(
            key: ValueKey('repayment-${r['id']}'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text('${fmtMoney(r['amount'] as num)} from ${r['credit_description']}'),
            subtitle: Text(r['credit_date'] as String),
            trailing: IconButton(key: ValueKey('remove-${r['id']}'), tooltip: 'Unmatch this payment', icon: const Icon(Icons.close_rounded, size: 18), onPressed: _busy ? null : () => _remove(r['id'] as int)),
          ),
        Wrap(spacing: 8, children: [
          OutlinedButton.icon(key: const ValueKey('match-payment'), onPressed: _busy || writtenOff ? null : _pickCredit, icon: const Icon(Icons.link_rounded, size: 18), label: const Text('Match a payment')),
          TextButton(key: const ValueKey('write-off'), onPressed: _busy ? null : () => _writeOff(!writtenOff), child: Text(writtenOff ? 'Expect it again' : 'Write off')),
        ]),
      ],
    ];
  }

  List<Widget> _credit() {
    final v = _view;
    final s = _suggest;
    final free = (v?['unallocated'] as num?)?.toDouble() ?? (widget.transaction['amount'] as num).toDouble();
    final repayments = ((v?['repayments'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    final opens = ((s?['open_expenses'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    final exact = ((s?['exact'] as List?) ?? const []).map((e) => (e as num).toInt()).toSet();
    final combos = ((s?['combos'] as List?) ?? const []).map((c) => (c as List).map((e) => (e as num).toInt()).toList()).toList();
    final byId = {for (final o in opens) o['expense_id'] as int: o};
    return [
      const Text('Repays a shared expense?', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
      const SizedBox(height: 2),
      Text(v == null ? 'Match this payment to the expenses it covers.' : '${fmtMoney(v['allocated'] as num)} matched · ${fmtMoney(free)} not matched yet',
          key: const ValueKey('credit-status'), style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
      for (final r in repayments)
        ListTile(
          key: ValueKey('repayment-${r['id']}'),
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: Text('${fmtMoney(r['amount'] as num)} toward ${r['expense_description']}'),
          subtitle: Text(r['expense_date'] as String),
          trailing: IconButton(key: ValueKey('remove-${r['id']}'), tooltip: 'Unmatch', icon: const Icon(Icons.close_rounded, size: 18), onPressed: _busy ? null : () => _remove(r['id'] as int)),
        ),
      if (combos.isNotEmpty)
        for (var i = 0; i < combos.length; i++)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: OutlinedButton(
              key: ValueKey('combo-$i'),
              onPressed: _busy ? null : () => _matchCombo(combos[i]),
              child: Text('Looks like ${combos[i].length} expenses: ${combos[i].map((id) => byId[id]?['description'] ?? '#$id').join(', ')}'),
            ),
          ),
      if (free > 0.005 && opens.isEmpty && v != null)
        Padding(padding: const EdgeInsets.only(top: 8), child: Text('No shared expenses are waiting for a payment. Turn on Shared on an expense first.', style: TextStyle(fontSize: 12, color: AppTheme.textMuted))),
      if (free > 0.005)
        for (final o in opens)
          ListTile(
            key: ValueKey('open-${o['expense_id']}'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(o['description'] as String),
            subtitle: Text('${o['date']} · ${fmtMoney(o['remaining'] as num)} still owed${exact.contains(o['expense_id']) ? ' · exact match' : ''}'),
            trailing: TextButton(key: ValueKey('match-${o['expense_id']}'), onPressed: _busy ? null : () => _matchOpen(o), child: const Text('Match')),
          ),
    ];
  }
}
