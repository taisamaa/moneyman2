import 'package:flutter/material.dart';
import 'package:frontend/core/theme.dart';

/// One account in the "pick which accounts to track" step after connecting a bank.
///
/// When the account looks like one MoneyMan already has from a connection that is gone (same last digits, same bank), the tile offers to
/// *take that account over*: its history is kept and nothing is imported twice. That is on by default; switching it off adds a fresh account.
class AccountPickTile extends StatelessWidget {
  final Map<String, dynamic> account; // a Plaid account option, with an optional `adopt_candidate`
  final bool selected;
  final bool adopting;
  final bool enabled;
  final ValueChanged<bool> onSelected;
  final ValueChanged<bool> onAdoptChanged;

  const AccountPickTile({
    super.key,
    required this.account,
    required this.selected,
    required this.adopting,
    required this.onSelected,
    required this.onAdoptChanged,
    this.enabled = true,
  });

  @override
  Widget build(BuildContext context) {
    final id = account['plaid_account_id'] as String;
    final mask = account['mask'] as String?;
    final subtitle = [if (account['subtype'] != null) account['subtype'] as String, if (mask != null) '••$mask'].join(' · ');
    final candidate = account['adopt_candidate'] as Map<String, dynamic>?;
    final duplicate = account['duplicate_of'] as Map<String, dynamic>?;
    // A Material, not a coloured box: a list tile paints its tap ripple on the nearest Material, which a box with a colour would hide.
    return Material(
      color: AppTheme.surfaceHigh,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: AppTheme.fg.withValues(alpha: 0.06))),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          CheckboxListTile(
            key: ValueKey('pick-$id'),
            value: selected,
            onChanged: enabled ? (v) => onSelected(v == true) : null,
            title: Text(account['name'] as String? ?? 'Account', style: TextStyle(color: AppTheme.text, fontWeight: FontWeight.w500)),
            subtitle: Text(subtitle, style: TextStyle(color: AppTheme.textMuted, fontSize: 12)),
          ),
          if (duplicate != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Row(
                children: [
                  Icon(Icons.copy_all_rounded, size: 16, color: AppTheme.amber),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      selected
                          ? 'Already added as "${duplicate['name']}". Adding it again counts its money twice.'
                          : 'Already added as "${duplicate['name']}".',
                      key: ValueKey('dup-text-$id'),
                      style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.35),
                    ),
                  ),
                ],
              ),
            ),
          if (candidate != null && selected)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 8, 8),
              child: Row(
                children: [
                  Icon(Icons.history_rounded, size: 16, color: AppTheme.green),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      adopting
                          ? 'Takes over your existing "${candidate['name']}". Its history is kept and nothing is imported twice.'
                          : 'Will be added as a new account. "${candidate['name']}" stays as it is.',
                      key: ValueKey('adopt-text-$id'),
                      style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.35),
                    ),
                  ),
                  Switch(key: ValueKey('adopt-$id'), value: adopting, onChanged: enabled ? onAdoptChanged : null),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
