/// Choosing which Carefree fund an expense comes out of (v0.13.3): None, or one of the ledger's funds. Shared by the transaction sheet and
/// Add transaction, with the notice that follows when the choice tips a fund below zero.
library;

import 'package:flutter/material.dart';
import 'package:frontend/core/money.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/carefree_card.dart';

class CarefreeTagPicker extends StatelessWidget {
  final List<dynamic> funds;
  final int? selectedId;
  final ValueChanged<int?> onChanged;
  const CarefreeTagPicker({super.key, required this.funds, required this.selectedId, required this.onChanged});

  Widget _chip({required Key key, required String label, required bool on, required VoidCallback onTap, IconData? icon}) => GestureDetector(
        key: key,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: on ? AppTheme.brand.withValues(alpha: 0.2) : AppTheme.surfaceHigh,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: on ? AppTheme.brand : AppTheme.fg.withValues(alpha: 0.08)),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (icon != null) ...[Icon(icon, size: 13, color: on ? AppTheme.text : AppTheme.textMuted), const SizedBox(width: 8)],
            Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: on ? AppTheme.text : AppTheme.textMuted)),
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) {
    if (funds.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Carefree fund (optional)', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textFaint)),
      const SizedBox(height: 4),
      Text('It comes out of the fund. Your account balance is unaffected.', style: TextStyle(fontSize: 12, color: AppTheme.textFaint, height: 1.35)),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 8, children: [
        _chip(key: const ValueKey('carefree-chip-none'), label: 'None', on: selectedId == null, onTap: () => onChanged(null)),
        for (final f in funds.cast<Map<String, dynamic>>())
          _chip(
            key: ValueKey('carefree-chip-${f['id']}'),
            label: f['name'] as String,
            icon: Icons.savings_outlined,
            on: selectedId == f['id'],
            onTap: () => onChanged(f['id'] as int),
          ),
      ]),
    ]);
  }
}

/// After an expense was taken out of fund [fundId]: if that left the fund below zero, say so right away (and when it tops up).
Future<void> warnIfCarefreeOver(BuildContext context, ApiService api, int fundId) async {
  try {
    final funds = await api.getCarefreeFunds();
    final fund = funds.cast<Map<String, dynamic>>().where((f) => f['id'] == fundId).firstOrNull;
    if (fund != null && fund['negative'] == true && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('${fund['name']} is now ${usd2(fund['balance'] as num)}. It tops up on ${carefreeDate(fund['next_topup_on'] as String?)}.'),
        backgroundColor: AppTheme.amber,
      ));
    }
  } catch (_) {} // an extra: never get in the way of saving
}
