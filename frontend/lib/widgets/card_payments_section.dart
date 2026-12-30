import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/investments_screen.dart' show fmtMoney;
import 'package:frontend/services/api_service.dart';

/// Payments to each card, checked against the card itself: what is owed, on what date the bank said so, which payments arrived, and
/// which are missing a side. Shows nothing without a card, or on a server that does not have it.
class CardPaymentsSection extends StatefulWidget {
  final ApiService api;
  final VoidCallback onChanged;

  /// Goes up each time the screen reloads. The figures on show stay until the new ones arrive, so the section never shrinks
  /// under the finger that just used it.
  final int revision;
  const CardPaymentsSection({super.key, required this.api, required this.onChanged, this.revision = 0});

  @override
  State<CardPaymentsSection> createState() => _CardPaymentsSectionState();
}

class _CardPaymentsSectionState extends State<CardPaymentsSection> {
  Map<String, dynamic>? _data;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(CardPaymentsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.revision != widget.revision) _load();
  }

  Future<void> _load() async {
    try {
      final data = await widget.api.getCardPayments();
      if (mounted) setState(() => _data = data);
    } catch (_) {} // an extra: the list above still works without it
  }

  Future<void> _hide(int transactionId) async {
    try {
      await widget.api.updateTransaction(transactionId, kind: 'billpay');
      widget.onChanged();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  static double _num(dynamic v) => (v as num?)?.toDouble() ?? 0;

  Widget _line(String text, {Color? color}) => Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Text(text, style: TextStyle(fontSize: 12, color: color ?? AppTheme.textMuted)),
      );

  @override
  Widget build(BuildContext context) {
    final cards = (_data?['cards'] as List<dynamic>?) ?? const [];
    if (cards.isEmpty) return const SizedBox.shrink();
    final missing = (_data!['not_arrived'] as List<dynamic>?) ?? const [];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 20),
        const Text('Card payments', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        for (final c in cards) _card(c as Map<String, dynamic>),
        if (missing.isNotEmpty) ...[
          _line('Left your bank, not seen on any card here:', color: AppTheme.amber),
          for (final m in missing) _line('${m['date']}  ${fmtMoney(_num(m['amount']))} from ${m['account_name']}'),
        ],
      ],
    );
  }

  Widget _card(Map<String, dynamic> c) {
    final paired = c['paired'] as List<dynamic>;
    final unmatched = c['unmatched'] as List<dynamic>;
    final asOf = c['as_of'] as String?;
    return Container(
      key: ValueKey('card-payments-${c['account_id']}'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: AppTheme.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: Text(c['name'] as String, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600))),
          Text('Owed ${fmtMoney(_num(c['owed']))}', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
        ]),
        _line(asOf == null ? 'From the entries in this app' : 'Reported by the bank on $asOf'),
        if (paired.isEmpty && unmatched.isEmpty) _line('No payments in the last ${_data!['window_days']} days'),
        for (final p in paired) ...[
          _line('${p['card']['date']}  Paid ${fmtMoney(_num(p['card']['amount']))} from ${p['bank']['account_name']}'),
          if (p['counted_as_spending'] == true)
            Row(children: [
              Expanded(child: Text('The bank side is still counted as spending', style: TextStyle(fontSize: 12, color: AppTheme.amber))),
              TextButton(onPressed: () => _hide(p['bank']['id'] as int), child: const Text('Hide it')),
            ]),
        ],
        for (final u in unmatched)
          _line('${u['date']}  ${fmtMoney(_num(u['amount']))} received, no bank account here sent it', color: AppTheme.amber),
      ]),
    );
  }
}
