import 'package:flutter/material.dart';
import 'package:frontend/core/error_text.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/goal/paycheck_details.dart';

/// Creates an income source: a named income that arrives in one of the ledger's manual accounts ("Sam paycheck" = Paycheck deposits into
/// Checking). Returns the new source (the server's JSON) through the sheet's result, or null if cancelled.
Future<Map<String, dynamic>?> showIncomeSourceSheet(
  BuildContext context, {
  required List<dynamic> accounts,
  required List<dynamic> incomeCategories,
  ApiService? api,
}) {
  return showModalBottomSheet<Map<String, dynamic>>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (ctx) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
      child: IncomeSourceSheet(accounts: accounts, incomeCategories: incomeCategories, api: api),
    ),
  );
}

class IncomeSourceSheet extends StatefulWidget {
  final List<dynamic> accounts;
  final List<dynamic> incomeCategories;
  final ApiService? api;
  const IncomeSourceSheet({super.key, required this.accounts, required this.incomeCategories, this.api});

  @override
  State<IncomeSourceSheet> createState() => _IncomeSourceSheetState();
}

class _IncomeSourceSheetState extends State<IncomeSourceSheet> {
  late final ApiService _api = widget.api ?? ApiService();
  final _name = TextEditingController();
  final _monthly = TextEditingController();
  final _paycheck = PaycheckForm();
  int? _accountId;
  int? _categoryId;
  bool _saving = false;
  String? _error;

  /// Cash accounts a deposit can be recorded into by hand (not cards or loans, and not accounts synced from a bank).
  late final List<Map<String, dynamic>> _usable = widget.accounts
      .cast<Map<String, dynamic>>()
      .where((a) => a['is_liability'] != true && a['plaid_account_id'] == null && a['is_investment'] != true)
      .toList();

  @override
  void initState() {
    super.initState();
    if (_usable.isNotEmpty) _accountId = _usable.first['id'] as int;
    // Paycheck is the usual income, so offer it first.
    final cats = widget.incomeCategories.cast<Map<String, dynamic>>();
    final paycheck = cats.where((c) => c['name'] == 'Paycheck');
    if (paycheck.isNotEmpty) _categoryId = paycheck.first['id'] as int;
  }

  @override
  void dispose() {
    _name.dispose();
    _monthly.dispose();
    _paycheck.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Give this income a name, such as "Sam paycheck".');
      return;
    }
    if (_accountId == null) {
      setState(() => _error = 'Choose the account this income arrives in.');
      return;
    }
    final monthly = double.tryParse(_monthly.text.trim());
    if (_monthly.text.trim().isNotEmpty && (monthly == null || monthly < 0)) {
      setState(() => _error = 'The typical monthly amount must be a number.');
      return;
    }
    if (_paycheck.problem != null) {
      setState(() => _error = _paycheck.problem);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final created = await _api.createIncomeSource({
        'name': name,
        'account_id': _accountId,
        'income_category_id': _categoryId,
        'monthly_amount': ?monthly,
        // Only sent when filled in: a source without a breakdown is exactly what it was before.
        if (!_paycheck.isEmpty) ..._paycheck.toJson(),
      });
      if (mounted) Navigator.pop(context, created);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'Could not save: ${_friendly(e)}';
        });
      }
    }
  }

  String _friendly(Object e) => errorText(e);

  @override
  Widget build(BuildContext context) {
    final cats = widget.incomeCategories.cast<Map<String, dynamic>>();
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('New income source', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            Text(
              'A named income that arrives in one of your accounts, such as a paycheck. Goals can take a share of it.',
              style: TextStyle(color: AppTheme.textMuted, height: 1.4, fontSize: 14),
            ),
            const SizedBox(height: 16),
            TextField(
              key: const ValueKey('source-name'),
              controller: _name,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'Name', hintText: "e.g. Priya's paycheck"),
            ),
            const SizedBox(height: 12),
            if (_usable.isEmpty)
              Text('Add a cash account on the Accounts tab first. Income cannot go into a card, a loan or a synced account.',
                  style: TextStyle(color: AppTheme.amber, height: 1.4))
            else
              DropdownButtonFormField<int>(
                key: const ValueKey('source-account'),
                initialValue: _accountId,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Arrives in'),
                dropdownColor: Theme.of(context).colorScheme.surfaceContainerHighest,
                items: [for (final a in _usable) DropdownMenuItem(value: a['id'] as int, child: Text(a['name'] as String))],
                onChanged: (v) => setState(() => _accountId = v),
              ),
            const SizedBox(height: 12),
            DropdownButtonFormField<int?>(
              key: const ValueKey('source-category'),
              initialValue: _categoryId,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Income category'),
              dropdownColor: Theme.of(context).colorScheme.surfaceContainerHighest,
              items: [
                const DropdownMenuItem<int?>(value: null, child: Text('Any income')),
                for (final c in cats) DropdownMenuItem<int?>(value: c['id'] as int, child: Text(c['name'] as String)),
              ],
              onChanged: (v) => setState(() => _categoryId = v),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('source-monthly'),
              controller: _monthly,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                labelText: 'Typical amount per month (optional)',
                helperText: 'Leave blank to work it out from the deposits you record.',
                prefixText: r'$ ',
              ),
            ),
            Theme(
              data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                key: const ValueKey('paycheck-expander'),
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(bottom: 4),
                title: const Text('Paycheck details (optional)', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
                children: [PaycheckFields(form: _paycheck)],
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, key: const ValueKey('source-error'), style: TextStyle(color: AppTheme.red, fontSize: 14)),
            ],
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(child: OutlinedButton(onPressed: _saving ? null : () => Navigator.pop(context), child: const Text('Cancel'))),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton(
                    key: const ValueKey('source-save'),
                    onPressed: (_saving || _usable.isEmpty) ? null : _save,
                    child: _saving
                        ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.onBrand))
                        : const Text('Add income'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
