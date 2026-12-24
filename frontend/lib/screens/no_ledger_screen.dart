import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/services/ledger_controller.dart';
import 'package:frontend/widgets/app_lock.dart';

/// Shown to a signed-in user who isn't part of any ledger — nothing financial is visible to them until the
/// admin adds them to one. They can ask to join a ledger by name; the admin approves or denies.
class NoLedgerScreen extends StatefulWidget {
  final LedgerController controller;
  const NoLedgerScreen({super.key, required this.controller});

  @override
  State<NoLedgerScreen> createState() => _NoLedgerScreenState();
}

class _NoLedgerScreenState extends State<NoLedgerScreen> {
  List<Map<String, dynamic>> _requestable = [];
  bool _loading = true;
  int? _requesting;
  String? _message;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final r = await widget.controller.requestableLedgers();
      if (mounted) setState(() => _requestable = r);
    } catch (_) {
      // Not fatal: the explanation and the "check again" button still work.
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _request(int ledgerId) async {
    setState(() {
      _requesting = ledgerId;
      _message = null;
    });
    try {
      await widget.controller.requestToJoin(ledgerId);
      await widget.controller.refresh(); // picks up the pending request (or an approval that just happened)
      if (mounted) setState(() => _message = 'Request sent. Your admin will see it.');
    } catch (_) {
      if (mounted) setState(() => _message = 'Could not send the request. Try again.');
    } finally {
      if (mounted) setState(() => _requesting = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pending = widget.controller.pendingRequests;
    final pendingIds = pending.map((r) => r['ledger_id']).toSet();
    return Scaffold(
      appBar: AppBar(
        title: const Text('No ledger yet'),
        actions: [
          IconButton(tooltip: 'Log out', icon: const Icon(Icons.logout_rounded), onPressed: AppLock.logout),
        ],
      ),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: () async {
            await widget.controller.refresh();
            await _load();
          },
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
            children: [
              Icon(Icons.folder_off_outlined, size: 44, color: AppTheme.brandLight),
              const SizedBox(height: 12),
              const Text("You're not part of any ledger", style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
              const SizedBox(height: 8),
              Text(
                'A ledger holds the accounts, spending and budgets a group shares. Your admin needs to add you to one '
                "before you can see anything. You can ask to join one below, or contact your admin directly.",
                style: TextStyle(fontSize: 14, color: AppTheme.textMuted, height: 1.4),
              ),
              if (_message != null) ...[
                const SizedBox(height: 12),
                Text(_message!, style: TextStyle(color: AppTheme.brandLight, fontSize: 14)),
              ],
              const SizedBox(height: 20),
              Text('Ledgers you can join',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
              const SizedBox(height: 8),
              if (_loading)
                const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator()))
              else if (_requestable.isEmpty)
                Text('There are no ledgers to join yet.', style: TextStyle(color: AppTheme.textMuted))
              else
                for (final l in _requestable)
                  Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: AppTheme.surfaceHigh,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: AppTheme.fg.withValues(alpha: 0.06)),
                    ),
                    child: Row(children: [
                      const Icon(Icons.menu_book_outlined, size: 20),
                      const SizedBox(width: 12),
                      Expanded(child: Text(l['name'] as String, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500))),
                      if (pendingIds.contains(l['id']))
                        Text('Request pending', style: TextStyle(fontSize: 12, color: AppTheme.textMuted))
                      else
                        FilledButton.tonal(
                          // The theme's buttons are full-width; inside a Row that would be unbounded.
                          style: FilledButton.styleFrom(minimumSize: const Size(0, 40)),
                          onPressed: _requesting != null ? null : () => _request(l['id'] as int),
                          child: _requesting == l['id']
                              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                              : const Text('Ask to join'),
                        ),
                    ]),
                  ),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: widget.controller.loading ? null : () => widget.controller.refresh(),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Check again'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
