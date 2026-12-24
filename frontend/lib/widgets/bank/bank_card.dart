import 'package:flutter/material.dart';
import 'package:frontend/core/bank_health.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/bank/bank_status.dart';

/// One linked bank in Settings: its name, a coloured state, one plain line about it, and the buttons that apply right now.
/// Tapping the card opens the repair sheet (when something is wrong) or the history (when all is well).
class BankCard extends StatelessWidget {
  final Map<String, dynamic> item;
  final bool busy;
  final DateTime now;
  final VoidCallback onOpen;
  final VoidCallback onSync;
  final VoidCallback onFix;
  final VoidCallback onConnectAgain;
  final VoidCallback onEnableInvestments;
  final VoidCallback onDisconnect;
  final VoidCallback? onRescan;
  final VoidCallback? onRecheck;

  const BankCard({
    super.key,
    required this.item,
    required this.busy,
    required this.now,
    required this.onOpen,
    required this.onSync,
    required this.onFix,
    required this.onConnectAgain,
    required this.onEnableInvestments,
    required this.onDisconnect,
    this.onRescan,
    this.onRecheck,
  });

  @override
  Widget build(BuildContext context) {
    final s = BankStatus.fromItem(item);
    final color = bankHealthColor(s.health);
    final disconnected = s.health == BankHealth.disconnected;
    final invStatus = item['investments_status'] as String?;
    final needsConsent = invStatus == 'needs_consent' && !disconnected;
    final invText = switch (invStatus) {
      'ok' => 'Investments synced',
      'unsupported' => 'No investment data from this bank',
      'error' => 'Investments will sync again soon',
      _ => null,
    };
    final fixLabel = s.action == BankAction.repair ? 'Fix now' : s.action == BankAction.relink ? 'Connect again' : null;

    return Opacity(
      opacity: disconnected ? 0.7 : 1,
      child: Material(
        color: AppTheme.surfaceHigh,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey('bank-card-${item['id']}'),
          onTap: onOpen,
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: s.attention ? color.withValues(alpha: 0.5) : AppTheme.fg.withValues(alpha: 0.08)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(color: color.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(12)),
                      child: Icon(Icons.account_balance_rounded, color: color, size: 20),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(children: [
                            Flexible(
                              child: Text(item['institution_name'] as String? ?? 'Bank',
                                  maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
                            ),
                            const SizedBox(width: 8),
                            BankStatusChip(health: s.health),
                          ]),
                          const SizedBox(height: 4),
                          Text(s.line(now), key: ValueKey('bank-line-${item['id']}'), style: TextStyle(color: color, fontSize: 12, height: 1.3)),
                          if (invText != null && !disconnected)
                            Text(invText, style: TextStyle(color: invStatus == 'error' ? AppTheme.amber : AppTheme.textMuted, fontSize: 12)),
                        ],
                      ),
                    ),
                    if (busy)
                      const SizedBox(height: 16, width: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    else if (!disconnected && s.health != BankHealth.revoked)
                      PopupMenuButton<String>(
                        key: ValueKey('bank-menu-${item['id']}'),
                        icon: Icon(Icons.more_vert_rounded, size: 20, color: AppTheme.textMuted),
                        onSelected: (v) {
                          switch (v) {
                            case 'sync':
                              onSync();
                            case 'recheck':
                              onRecheck?.call();
                            case 'rescan':
                              onRescan?.call();
                            case 'disconnect':
                              onDisconnect();
                          }
                        },
                        itemBuilder: (_) => [
                          const PopupMenuItem(value: 'sync', child: Text('Sync now')),
                          if (onRecheck != null) const PopupMenuItem(value: 'recheck', child: Text('Ask bank to re-check')),
                          if (onRescan != null) const PopupMenuItem(value: 'rescan', child: Text('Re-categorize with Plaid categories')),
                          const PopupMenuItem(value: 'disconnect', child: Text('Disconnect')),
                        ],
                      ),
                  ],
                ),
                if (!busy && fixLabel != null) ...[
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.tonalIcon(
                      key: ValueKey('bank-card-fix-${item['id']}'),
                      onPressed: s.action == BankAction.repair ? onFix : onConnectAgain,
                      icon: Icon(s.action == BankAction.repair ? Icons.lock_open_rounded : Icons.add_link_rounded, size: 18),
                      label: Text(fixLabel),
                    ),
                  ),
                ],
                if (!busy && needsConsent) ...[
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: onEnableInvestments,
                    icon: const Icon(Icons.show_chart_rounded, size: 16),
                    label: const Text('Enable investments'),
                    style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact, textStyle: const TextStyle(fontSize: 12)),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
