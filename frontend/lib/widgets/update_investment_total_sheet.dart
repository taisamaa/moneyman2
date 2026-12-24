import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/investments_screen.dart' show fmtMoney;
import 'package:frontend/services/api_service.dart';
import 'package:frontend/core/error_text.dart';

/// Quick "type this month's new total" bottom sheet for a manually-tracked
/// (not itemized, not Plaid-synced) investment account — the exact gap
/// behind "I have to manually update a family member's 401k every month, and there's
/// nowhere to actually do that". Reuses the same account-balance endpoint
/// every other manual account already updates through
/// (`updateAccountBalance`) — investment accounts were always allowed to set
/// their `balance` directly, there just wasn't a UI for it yet.
///
/// Pops `true` on a successful save (callers should reload), `null`/`false`
/// on cancel.
Future<bool?> showUpdateInvestmentTotalSheet(
  BuildContext context, {
  required int accountId,
  required String accountName,
  required double currentTotal,
}) {
  return showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _UpdateInvestmentTotalSheet(
      accountId: accountId,
      accountName: accountName,
      currentTotal: currentTotal,
    ),
  );
}

class _UpdateInvestmentTotalSheet extends StatefulWidget {
  final int accountId;
  final String accountName;
  final double currentTotal;
  const _UpdateInvestmentTotalSheet({required this.accountId, required this.accountName, required this.currentTotal});

  @override
  State<_UpdateInvestmentTotalSheet> createState() => _UpdateInvestmentTotalSheetState();
}

class _UpdateInvestmentTotalSheetState extends State<_UpdateInvestmentTotalSheet> {
  final _api = ApiService();
  late final TextEditingController _ctrl;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.currentTotal.toStringAsFixed(2));
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final value = double.tryParse(_ctrl.text.trim());
    if (value == null || value < 0) {
      setState(() => _error = 'Enter a valid amount.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await _api.updateAccountBalance(widget.accountId, value);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'Could not save: ${errorText(e)}';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final delta = double.tryParse(_ctrl.text.trim()) == null ? null : double.parse(_ctrl.text.trim()) - widget.currentTotal;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + bottomInset),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Update total', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Text(widget.accountName, style: TextStyle(fontSize: 14, color: AppTheme.textMuted)),
            const SizedBox(height: 16),
            TextField(
              controller: _ctrl,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: 'New total',
                prefixIcon: const Icon(Icons.attach_money_rounded),
                helperText: 'Currently ${fmtMoney(widget.currentTotal)}',
                errorText: _error,
              ),
              onSubmitted: (_) => _save(),
            ),
            if (delta != null && delta.abs() >= 0.005) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Icon(
                    delta > 0 ? Icons.north_east_rounded : Icons.south_west_rounded,
                    size: 14,
                    color: delta > 0 ? AppTheme.green : AppTheme.red,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${fmtMoney(delta, sign: true)} from the last total',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: delta > 0 ? AppTheme.green : AppTheme.red),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: _saving ? null : _save,
                child: _saving
                    ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.onBrand))
                    : const Text('Save'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
