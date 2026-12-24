import 'package:flutter/material.dart';

import 'package:frontend/core/error_text.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/investments_screen.dart' show fmtMoney;
import 'package:frontend/services/api_service.dart';

/// Money flow (v0.14.0): money the member moved from a bank to a brokerage, found by amount and date (never by any bank's wording).
/// Confirmed moves show what was bought with them (oldest cash first) and what is still cash. Pairs the app found wait for a yes; one tap
/// confirms (the bank line then stops counting as spending) or rejects (never proposed again). Confirming can be undone with Unlink.
class MoneyFlowScreen extends StatefulWidget {
  final ApiService? api;
  const MoneyFlowScreen({super.key, this.api});

  @override
  State<MoneyFlowScreen> createState() => _MoneyFlowScreenState();
}

class _MoneyFlowScreenState extends State<MoneyFlowScreen> {
  late final ApiService _api = widget.api ?? ApiService();
  bool _loading = true;
  String? _error;
  String? _actionError;
  Map<String, dynamic> _data = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await _api.getMoneyFlow();
      if (!mounted) return;
      setState(() {
        _data = d;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = errorText(e, fallback: 'Could not load your money flow.');
      });
    }
  }

  List<Map<String, dynamic>> _list(String k) => ((_data[k] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();

  Future<void> _do(Future<void> Function() action, String fallback) async {
    setState(() => _actionError = null);
    try {
      await action();
      await _load();
    } catch (e) {
      if (mounted) setState(() => _actionError = errorText(e, fallback: fallback));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Money flow')),
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
                ? Center(child: Text(_error!, key: const ValueKey('flow-error'), style: TextStyle(color: AppTheme.red)))
                : RefreshIndicator(onRefresh: _load, child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 40), children: _body())),
      ),
    );
  }

  List<Widget> _body() {
    final moved = Map<String, dynamic>.from((_data['moved'] as Map?) ?? const {});
    final suggestions = _list('suggestions'), banks = _list('between_banks'), unmatched = _list('unmatched_deposits'), transfers = _list('transfers');
    return [
      Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), color: AppTheme.surfaceHigh),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('MOVED FROM CHECKING ${moved['year'] ?? ''}', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textFaint)),
          const SizedBox(height: 4),
          Text(fmtMoney((moved['amount'] as num?) ?? 0), key: const ValueKey('flow-moved'), style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: _stat('Invested', (_data['invested'] as num?) ?? 0, const ValueKey('flow-invested'))),
            Expanded(child: _stat('Still cash', (_data['still_cash'] as num?) ?? 0, const ValueKey('flow-cash'))),
          ]),
        ]),
      ),
      const SizedBox(height: 12),
      if (_actionError != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(_actionError!, key: const ValueKey('flow-action-error'), style: TextStyle(color: AppTheme.red, fontSize: 12))),
      if (suggestions.isNotEmpty) ...[_label('Waiting for your yes'), for (final s in suggestions) _suggestion(s)],
      if (banks.isNotEmpty) ...[_label('Between your bank accounts'), for (final b in banks) _bankPair(b)],
      if (unmatched.isNotEmpty) ...[
        _label('Arrived with no matching payment'),
        for (final u in unmatched)
          Padding(
            key: ValueKey('unmatched-${u['inv_txn_id']}'),
            padding: const EdgeInsets.only(bottom: 8),
            child: Text('${fmtMoney((u['amount'] as num).toDouble())} arrived in ${u['account_name']} on ${u['date']}. If it came from a paycheck or a stock sale, there is nothing to match.', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
          ),
      ],
      _label('Moves'),
      if (transfers.isEmpty)
        Text('Nothing confirmed yet. When you move money from checking to a brokerage, it appears above for your yes.', key: const ValueKey('flow-empty'), style: TextStyle(color: AppTheme.textFaint)),
      for (final t in transfers) _transfer(t),
    ];
  }

  Widget _stat(String label, num v, Key key) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
        Text(fmtMoney(v), key: key, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
      ]);

  Widget _label(String t) => Padding(padding: const EdgeInsets.only(bottom: 8, top: 8), child: Text(t, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textFaint)));

  Widget _suggestion(Map<String, dynamic> s) {
    final dep = Map<String, dynamic>.from(s['deposit'] as Map), txn = Map<String, dynamic>.from(s['txn'] as Map);
    return Container(
      key: ValueKey('sugg-${dep['inv_txn_id']}'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), color: AppTheme.tinted(AppTheme.amber), border: Border.all(color: AppTheme.amber.withValues(alpha: 0.5))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${fmtMoney((dep['amount'] as num).toDouble())} left ${txn['account_name']} on ${txn['date']} and arrived in ${dep['account_name']} on ${dep['date']}', style: const TextStyle(fontWeight: FontWeight.w500)),
        Text('${txn['description']}', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(child: FilledButton(key: ValueKey('confirm-${dep['inv_txn_id']}'), onPressed: () => _do(() => _api.confirmBrokerageTransfer(outTxnId: txn['id'] as int, invTxnId: dep['inv_txn_id'] as int), 'Could not link those.'), child: const Text('Yes, same money'))),
          const SizedBox(width: 8),
          Expanded(child: OutlinedButton(key: ValueKey('reject-${dep['inv_txn_id']}'), onPressed: () => _do(() => _api.rejectTransfer(outTxnId: txn['id'] as int, invTxnId: dep['inv_txn_id'] as int), 'Could not save that.'), child: const Text('Not this'))),
        ]),
      ]),
    );
  }

  Widget _bankPair(Map<String, dynamic> b) {
    final o = Map<String, dynamic>.from(b['out'] as Map), i = Map<String, dynamic>.from(b['in'] as Map);
    return Container(
      key: ValueKey('bank-${o['id']}-${i['id']}'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), color: AppTheme.surfaceHigh),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${fmtMoney((i['amount'] as num).toDouble())} from ${o['account_name']} (${o['date']}) to ${i['account_name']} (${i['date']})', style: const TextStyle(fontWeight: FontWeight.w500)),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(child: FilledButton(key: ValueKey('bank-confirm-${o['id']}'), onPressed: () => _do(() => _api.confirmBankTransfer(outTxnId: o['id'] as int, inTxnId: i['id'] as int), 'Could not link those.'), child: const Text('Yes, a transfer'))),
          const SizedBox(width: 8),
          Expanded(child: OutlinedButton(key: ValueKey('bank-reject-${o['id']}'), onPressed: () => _do(() => _api.rejectTransfer(outTxnId: o['id'] as int, inTxnId: i['id'] as int), 'Could not save that.'), child: const Text('Not this'))),
        ]),
      ]),
    );
  }

  Widget _transfer(Map<String, dynamic> t) {
    final bought = ((t['bought'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    final left = (t['left'] as num?)?.toDouble() ?? 0;
    return Container(
      key: ValueKey('move-${t['link_id']}'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), color: AppTheme.surfaceHigh),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text('${fmtMoney((t['amount'] as num).toDouble())} · ${t['date']}', style: const TextStyle(fontWeight: FontWeight.w600))),
          TextButton(key: ValueKey('unlink-${t['link_id']}'), onPressed: () => _do(() => _api.unlinkTransfer(t['link_id'] as int), 'Could not unlink that.'), child: const Text('Unlink')),
        ]),
        Text('${t['from_account'] ?? 'Bank'} → ${t['to_account'] ?? 'Brokerage'}', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
        const SizedBox(height: 8),
        for (final b in bought) Text('Bought ${b['ticker']} ${fmtMoney((b['amount'] as num).toDouble())} on ${b['date']}', style: const TextStyle(fontSize: 14)),
        Text(left > 0 ? '${fmtMoney(left)} still cash' : 'All invested', key: ValueKey('left-${t['link_id']}'), style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: left > 0 ? AppTheme.amber : AppTheme.green)),
      ]),
    );
  }
}
