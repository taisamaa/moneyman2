import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/services/ledger_controller.dart';

/// Shows which ledger the app is working in and, when the user belongs to more than one, lets them switch.
/// Switching rebuilds the whole app under the chosen ledger (see LedgerGate).
class LedgerSwitcherTile extends StatelessWidget {
  /// Called after a ledger is picked (e.g. to close a drawer).
  final VoidCallback? onSwitched;
  const LedgerSwitcherTile({super.key, this.onSwitched});

  @override
  Widget build(BuildContext context) {
    final c = LedgerController.instance;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        if (c.ledgers.isEmpty) return const SizedBox.shrink();
        return ListTile(
          leading: const Icon(Icons.menu_book_outlined),
          title: Text(c.activeName, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(c.canSwitch ? 'Tap to switch ledger' : 'Your ledger'),
          trailing: c.canSwitch ? const Icon(Icons.unfold_more_rounded) : null,
          onTap: c.canSwitch ? () => showLedgerSwitcher(context, onSwitched: onSwitched) : null,
        );
      },
    );
  }
}

Future<void> showLedgerSwitcher(BuildContext context, {VoidCallback? onSwitched}) {
  final c = LedgerController.instance;
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppTheme.surface,
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 16, 8, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text('Switch ledger', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            ),
            for (final l in c.ledgers)
              ListTile(
                leading: Icon(l['id'] == c.activeId ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                    color: l['id'] == c.activeId ? AppTheme.brandLight : null),
                title: Text(l['name'] as String),
                subtitle: l['is_default'] == true ? const Text('Default') : null,
                onTap: () async {
                  Navigator.pop(ctx);
                  await c.switchTo(l['id'] as int);
                  onSwitched?.call();
                },
              ),
          ],
        ),
      ),
    ),
  );
}
