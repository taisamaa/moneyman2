import 'package:flutter/material.dart';

import 'package:frontend/core/money.dart';
import 'package:frontend/core/theme.dart';

/// Switching a bank-linked account back to Synced: what the bank recorded while it was by hand, and which of the member's own typed
/// lines look like bank lines (same account, same amount, within a few days). Each such pair is Merge (the default: the typed line
/// becomes the bank's, keeping the member's name, category and notes) or Keep both. Returns {typed id: 'merge' | 'keep'} when the member
/// resumes, or null when they choose to keep it by hand.
class ResumeSyncSheet extends StatefulWidget {
  final String accountName;
  final Map<String, dynamic> preview;
  const ResumeSyncSheet({super.key, required this.accountName, required this.preview});

  static Future<Map<int, String>?> show(BuildContext context, {required String accountName, required Map<String, dynamic> preview}) {
    return showModalBottomSheet<Map<int, String>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => ResumeSyncSheet(accountName: accountName, preview: preview),
    );
  }

  @override
  State<ResumeSyncSheet> createState() => _ResumeSyncSheetState();
}

class _ResumeSyncSheetState extends State<ResumeSyncSheet> {
  late final List<Map<String, dynamic>> _matches = ((widget.preview['matches'] as List<dynamic>?) ?? const []).cast<Map<String, dynamic>>();
  late final Map<int, bool> _merge = {for (final m in _matches) (m['typed'] as Map)['id'] as int: true};

  int get _incoming => ((widget.preview['incoming'] as List<dynamic>?) ?? const []).length;
  int get _fresh => (widget.preview['new_count'] as num?)?.toInt() ?? 0;

  static String _count(int n, String noun) => '$n $noun${n == 1 ? '' : 's'}';

  Widget _line(IconData icon, String name, String detail, num amount) {
    return Row(children: [
      Container(
        width: 32,
        height: 32,
        decoration: BoxDecoration(color: AppTheme.surfaceHigh, borderRadius: BorderRadius.circular(8)),
        child: Icon(icon, size: 16, color: AppTheme.textMuted),
      ),
      const SizedBox(width: 8),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
          Text(detail, style: TextStyle(fontSize: 12, color: AppTheme.textFaint)),
        ]),
      ),
      Text(usd2(amount.abs()), style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(20, 4, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Resume syncing ${widget.accountName}', key: const ValueKey('resume-title'), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          Text(
            'While it was by hand, your bank recorded ${_count(_incoming, 'transaction')}. '
            '${_matches.length == 1 ? '1 looks like one' : '${_matches.length} look like ones'} you already entered.',
            style: TextStyle(color: AppTheme.textMuted, fontSize: 14, height: 1.4),
          ),
          const SizedBox(height: 12),
          for (final m in _matches) ...[
            Container(
              key: ValueKey('pair-${(m['typed'] as Map)['id']}'),
              padding: const EdgeInsets.all(12),
              margin: const EdgeInsets.only(bottom: 8),
              decoration: BoxDecoration(border: Border.all(color: AppTheme.fg.withValues(alpha: 0.12)), borderRadius: BorderRadius.circular(12)),
              child: Column(children: [
                _line(Icons.edit_outlined, (m['typed'] as Map)['description'] as String, 'You entered this', (m['typed'] as Map)['amount'] as num),
                const SizedBox(height: 8),
                _line(Icons.account_balance_rounded, (m['bank'] as Map)['description'] as String, 'From your bank · ${(m['bank'] as Map)['date']}', (m['bank'] as Map)['amount'] as num),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<bool>(
                    key: ValueKey('choice-${(m['typed'] as Map)['id']}'),
                    showSelectedIcon: false,
                    segments: const [ButtonSegment(value: true, label: Text('Merge into one')), ButtonSegment(value: false, label: Text('Keep both'))],
                    selected: {_merge[(m['typed'] as Map)['id'] as int]!},
                    onSelectionChanged: (s) => setState(() => _merge[(m['typed'] as Map)['id'] as int] = s.first),
                  ),
                ),
              ]),
            ),
          ],
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: AppTheme.surfaceHigh, borderRadius: BorderRadius.circular(12)),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(Icons.info_outline_rounded, size: 16, color: AppTheme.brandLight),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Merging keeps your category and notes on the bank\'s record.${_fresh > 0 ? ' ${_count(_fresh, 'other transaction')} will be added as new.' : ''}',
                  style: TextStyle(fontSize: 12, height: 1.4, color: AppTheme.text),
                ),
              ),
            ]),
          ),
          const SizedBox(height: 12),
          FilledButton(
            key: const ValueKey('resume-confirm'),
            onPressed: () => Navigator.pop(context, {for (final e in _merge.entries) e.key: e.value ? 'merge' : 'keep'}),
            child: const Text('Resume syncing'),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            key: const ValueKey('resume-cancel'),
            onPressed: () => Navigator.pop(context),
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
            child: const Text('Keep it by hand'),
          ),
        ],
      ),
    );
  }
}
