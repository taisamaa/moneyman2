import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/no_ledger_screen.dart';
import 'package:frontend/services/ledger_controller.dart';

/// Sits between login and the app. Loads the user's ledgers, shows the "contact your admin" screen when
/// they belong to none, and otherwise renders [child] keyed by the ACTIVE ledger — so switching ledgers
/// rebuilds everything under the new one (every screen reloads from scratch instead of showing stale data).
class LedgerGate extends StatefulWidget {
  final Widget child;
  const LedgerGate({super.key, required this.child});

  @override
  State<LedgerGate> createState() => _LedgerGateState();
}

class _LedgerGateState extends State<LedgerGate> {
  final _controller = LedgerController.instance;

  @override
  void initState() {
    super.initState();
    if (!_controller.loaded) _controller.refresh();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        if (!_controller.loaded) {
          if (_controller.error != null) {
            return Scaffold(
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_controller.error!, style: TextStyle(color: AppTheme.red)),
                      const SizedBox(height: 12),
                      FilledButton(onPressed: _controller.refresh, child: const Text('Try again')),
                    ],
                  ),
                ),
              ),
            );
          }
          return const Scaffold(body: Center(child: CircularProgressIndicator()));
        }
        if (_controller.hasNoLedger) return NoLedgerScreen(controller: _controller);
        return KeyedSubtree(key: ValueKey<int?>(_controller.activeId), child: widget.child);
      },
    );
  }
}
