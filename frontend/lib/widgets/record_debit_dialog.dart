import 'package:flutter/material.dart';
import 'package:frontend/core/theme.dart';

/// Asks how much to take out of a bucket and, for a bucket fed by several accounts, which account it came from.
class RecordDebitDialog extends StatefulWidget {
  final Map<String, dynamic> bucket;
  final Future<void> Function(double amount, String? sourceAccountName) onSave;

  const RecordDebitDialog({super.key, required this.bucket, required this.onSave});

  @override
  State<RecordDebitDialog> createState() => RecordDebitDialogState();
}

class RecordDebitDialogState extends State<RecordDebitDialog> {
  final _amountCtrl = TextEditingController();
  String? _selectedAccount;
  List<String> _availableAccounts = [];
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    final allocs = widget.bucket['allocations'] as List<dynamic>? ?? [];
    final seen = <String>{};
    _availableAccounts = allocs
        .map((a) => a['account_name'].toString())
        .where((n) => seen.add(n))
        .toList();
    if (_availableAccounts.isNotEmpty) {
      _selectedAccount = _availableAccounts.first;
    }
  }

  @override
  void dispose() {
    _amountCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final amount = double.tryParse(_amountCtrl.text);
    if (amount == null || amount <= 0) return;
    setState(() => _isSaving = true);
    await widget.onSave(amount, _selectedAccount);
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final needsSourceAccount =
        widget.bucket['is_split_routing'] == true || _availableAccounts.length > 1;

    return AlertDialog(
      title: Text('Debit: ${widget.bucket['name']}'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Record money spent or transferred out of this goal.',
            style: TextStyle(color: AppTheme.textMuted, fontSize: 14),
          ),
          const SizedBox(height: 20),
          TextField(
            controller: _amountCtrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            autofocus: true,
            decoration: const InputDecoration(
              labelText: 'Amount',
              prefixIcon: Icon(Icons.attach_money_rounded),
            ),
          ),
          if (needsSourceAccount) ...[
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              value: _selectedAccount,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Debit from account',
                prefixIcon: Icon(Icons.account_balance_wallet_outlined),
              ),
              dropdownColor: theme.colorScheme.surfaceContainerHighest,
              items: _availableAccounts
                  .map((a) => DropdownMenuItem(value: a, child: Text(a)))
                  .toList(),
              onChanged: (v) => setState(() => _selectedAccount = v),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _isSaving ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            minimumSize: Size.zero,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
            backgroundColor: AppTheme.amber,
          ),
          onPressed: _isSaving ? null : _save,
          child: _isSaving
              ? SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.onBrand))
              : const Text('Record'),
        ),
      ],
    );
  }
}
