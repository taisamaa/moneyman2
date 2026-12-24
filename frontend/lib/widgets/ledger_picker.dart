import 'package:flutter/material.dart';
import 'package:frontend/core/theme.dart';

/// Multi-select chips of ledgers — used when creating a user or an invite to say which ledgers they join.
/// An empty selection means "the default ledger".
class LedgerPicker extends StatelessWidget {
  final List<Map<String, dynamic>> ledgers;
  final Set<int> selected;
  final ValueChanged<Set<int>> onChanged;
  const LedgerPicker({super.key, required this.ledgers, required this.selected, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    if (ledgers.length < 2) return const SizedBox.shrink(); // only one ledger: nothing to choose
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Ledgers', style: TextStyle(color: AppTheme.textFaint, fontSize: 11, fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        Text('Leave empty for the default ledger.', style: TextStyle(color: AppTheme.textFaint, fontSize: 12)),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 4, children: [
          for (final l in ledgers)
            FilterChip(
              label: Text(l['name'] as String),
              selected: selected.contains(l['id']),
              onSelected: (on) {
                final next = {...selected};
                on ? next.add(l['id'] as int) : next.remove(l['id'] as int);
                onChanged(next);
              },
            ),
        ]),
      ],
    );
  }
}
