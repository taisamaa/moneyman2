import 'package:flutter/material.dart';
import 'package:frontend/core/theme.dart';

/// The selection meaning "this deposit is not one of the listed incomes".
const int kOtherIncome = -1;

/// The id to send with a deposit for a chosen [selection]: the income's id, or null for "another income" (or no choice).
int? incomeSourceIdFor(int? selection) => (selection == null || selection == kOtherIncome) ? null : selection;

/// "Which income was this?" for a deposit into an account that has income sources. The member must pick one (or "Another income"), so a
/// deposit is never attributed to the wrong income by default: that decides which goals receive it.
class IncomeSourceChips extends StatelessWidget {
  final List<Map<String, dynamic>> sources;
  final int? selected;
  final ValueChanged<int> onSelected;
  final bool enabled;

  const IncomeSourceChips({super.key, required this.sources, required this.selected, required this.onSelected, this.enabled = true});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Which income was this?', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final s in sources)
              ChoiceChip(
                key: ValueKey('income-${s['id']}'),
                label: Text(s['name'] as String, style: const TextStyle(fontSize: 12)),
                selected: selected == s['id'],
                onSelected: enabled ? (_) => onSelected(s['id'] as int) : null,
                visualDensity: VisualDensity.compact,
              ),
            ChoiceChip(
              key: const ValueKey('income-other'),
              label: const Text('Another income', style: TextStyle(fontSize: 12)),
              selected: selected == kOtherIncome,
              onSelected: enabled ? (_) => onSelected(kOtherIncome) : null,
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
      ],
    );
  }
}
