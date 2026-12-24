import 'package:flutter/material.dart';
import 'package:frontend/core/bank_health.dart';
import 'package:frontend/core/error_text.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/bank/bank_status.dart';
import 'package:frontend/widgets/bank/bank_timeline_sheet.dart';

/// Opens the sheet that helps a member fix one bank connection. Returns true if anything changed (the caller should reload).
///
/// [runRepair] opens Plaid Link in update mode for the bank and returns its new state, or null if the member backed out. It is a
/// parameter so the sheet can be tested without Plaid's native screen.
/// [onConnectAgain] is for a connection that cannot be repaired (removed): the caller starts a fresh connect, which re-attaches the
/// existing accounts.
Future<bool?> showBankRepairSheet(
  BuildContext context, {
  required Map<String, dynamic> item,
  required Future<Map<String, dynamic>?> Function(int itemId) runRepair,
  VoidCallback? onConnectAgain,
  ApiService? api,
  DateTime Function()? clock,
}) {
  return showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    backgroundColor: AppTheme.surface,
    builder: (_) => BankRepairSheet(item: item, runRepair: runRepair, onConnectAgain: onConnectAgain, api: api, clock: clock),
  );
}

class BankRepairSheet extends StatefulWidget {
  final Map<String, dynamic> item;
  final Future<Map<String, dynamic>?> Function(int itemId) runRepair;
  final VoidCallback? onConnectAgain;
  final ApiService? api;
  final DateTime Function()? clock;
  const BankRepairSheet({super.key, required this.item, required this.runRepair, this.onConnectAgain, this.api, this.clock});

  @override
  State<BankRepairSheet> createState() => _BankRepairSheetState();
}

class _BankRepairSheetState extends State<BankRepairSheet> {
  late final ApiService _api = widget.api ?? ApiService();
  late Map<String, dynamic> _item = widget.item;
  bool _busy = false;
  bool _changed = false;
  String? _note;

  DateTime get _now => (widget.clock ?? () => DateTime.now().toUtc())();
  int get _id => _item['id'] as int;
  String get _name => _item['institution_name'] as String? ?? 'Your bank';
  BankStatus get _status => BankStatus.fromItem(_item);

  void _absorb(Map<String, dynamic> updated, {required String stillBroken}) {
    _item = updated;
    _changed = true;
    final s = BankStatus.fromItem(updated);
    _note = s.isHealthy ? null : stillBroken;
  }

  Future<void> _fix() async {
    setState(() {
      _busy = true;
      _note = null;
    });
    try {
      final updated = await widget.runRepair(_id);
      if (!mounted) return;
      setState(() {
        _busy = false;
        if (updated != null) _absorb(updated, stillBroken: 'That did not clear it yet. Check the steps below and try again.');
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _note = 'Could not start the sign-in: ${errorText(e)}';
      });
    }
  }

  Future<void> _retry() async {
    setState(() {
      _busy = true;
      _note = null;
    });
    try {
      final updated = await _api.checkPlaidItem(_id);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _absorb(updated, stillBroken: 'Still not working. MoneyMan keeps trying in the background.');
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _note = '${errorText(e, fallback: 'Could not try again right now.')} Check your connection and retry.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = _status;
    final color = bankHealthColor(s.health);
    final resolved = s.isHealthy && _changed;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.88),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(color: (resolved ? AppTheme.green : color).withValues(alpha: 0.16), shape: BoxShape.circle),
                  child: Icon(resolved ? Icons.check_circle_rounded : bankHealthIcon(s.health), color: resolved ? AppTheme.green : color),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(_name, style: TextStyle(color: AppTheme.textMuted, fontSize: 12)),
                    Text(resolved ? 'Connected again' : s.title,
                        key: const ValueKey('repair-title'), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600, height: 1.25)),
                  ]),
                ),
              ]),
              const SizedBox(height: 12),
              if (resolved) ...[
                Text('MoneyMan is syncing this bank normally again. Nothing was lost.', style: TextStyle(color: AppTheme.textMuted, height: 1.45)),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(key: const ValueKey('bank-done'), onPressed: () => Navigator.pop(context, true), child: const Text('Done')),
                ),
              ] else ...[
                if (s.what.isNotEmpty) Text(s.what, style: TextStyle(color: AppTheme.textMuted, height: 1.45)),
                if (s.steps.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  for (var i = 0; i < s.steps.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        // Steps the member must do are numbered; "nothing to do, we keep trying" is reassurance, so it gets bullets.
                        if (s.action == BankAction.none)
                          Container(
                            width: 22,
                            height: 22,
                            alignment: Alignment.center,
                            child: Icon(Icons.circle, size: 7, color: color),
                          )
                        else
                          Container(
                            width: 22,
                            height: 22,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(color: color.withValues(alpha: 0.16), shape: BoxShape.circle),
                            child: Text('${i + 1}', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: color)),
                          ),
                        const SizedBox(width: 12),
                        Expanded(child: Text(s.steps[i], style: const TextStyle(height: 1.4))),
                      ]),
                    ),
                ],
                const SizedBox(height: 4),
                // The line adds something only when it has a time in it (the next automatic try, the day access ends).
                if (s.health == BankHealth.delayed || s.health == BankHealth.expiring)
                  Text(s.line(_now), key: const ValueKey('repair-line'), style: TextStyle(color: color, fontSize: 12)),
                if (s.action == BankAction.repair || s.action == BankAction.relink)
                  Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text('Your accounts and past transactions stay exactly as they are.', style: TextStyle(color: AppTheme.textFaint, fontSize: 12)),
                  ),
                if (_note != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Container(
                      key: const ValueKey('repair-note'),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(color: AppTheme.tinted(AppTheme.amber), borderRadius: BorderRadius.circular(12)),
                      child: Text(_note!, style: const TextStyle(fontSize: 14, height: 1.4)),
                    ),
                  ),
                const SizedBox(height: 16),
                if (_busy)
                  const Center(child: Padding(padding: EdgeInsets.all(8), child: CircularProgressIndicator()))
                else ...[
                  SizedBox(
                    width: double.infinity,
                    child: switch (s.action) {
                      BankAction.repair => FilledButton.icon(
                          key: const ValueKey('bank-fix'), onPressed: _fix, icon: const Icon(Icons.lock_open_rounded, size: 18), label: const Text('Fix now')),
                      BankAction.relink => FilledButton.icon(
                          key: const ValueKey('bank-relink'),
                          onPressed: () {
                            Navigator.pop(context, _changed);
                            widget.onConnectAgain?.call();
                          },
                          icon: const Icon(Icons.add_link_rounded, size: 18),
                          label: const Text('Connect again')),
                      _ => FilledButton.icon(
                          key: const ValueKey('bank-retry'), onPressed: _retry, icon: const Icon(Icons.refresh_rounded, size: 18), label: const Text('Try again now')),
                    },
                  ),
                  if (s.action == BankAction.repair)
                    Align(
                      alignment: Alignment.center,
                      child: TextButton(key: const ValueKey('bank-retry'), onPressed: _retry, child: const Text('I already fixed it, check again')),
                    ),
                  Center(child: Wrap(alignment: WrapAlignment.center, children: [
                    TextButton(
                      key: const ValueKey('bank-details'),
                      onPressed: () => showBankTimelineSheet(context, itemId: _id, bankName: _name, api: _api, clock: widget.clock),
                      child: const Text('What happened'),
                    ),
                    TextButton(key: const ValueKey('bank-later'), onPressed: () => Navigator.pop(context, _changed), child: const Text('Remind me later')),
                  ])),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}
