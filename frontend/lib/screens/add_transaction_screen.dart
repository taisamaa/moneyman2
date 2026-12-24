import 'package:flutter/material.dart';
import 'package:frontend/core/account_type.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/carefree_tag.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/skeleton.dart';

/// Manual expense/income entry — for anything that never shows up on a
/// statement to import (rent paid by check/ACH straight from checking is the
/// motivating case, along with logging a paycheck the moment it lands).
class AddTransactionScreen extends StatefulWidget {
  final String initialKind; // 'expense' | 'income'
  final ApiService? api; // for tests
  const AddTransactionScreen({super.key, this.initialKind = 'expense', this.api});

  @override
  State<AddTransactionScreen> createState() => _AddTransactionScreenState();
}

class _AddTransactionScreenState extends State<AddTransactionScreen> {
  late final ApiService _api = widget.api ?? ApiService();

  late String _kind = widget.initialKind;
  final _amountCtrl = TextEditingController();
  final _descriptionCtrl = TextEditingController();
  DateTime _date = DateTime.now();

  List<Map<String, dynamic>> _accounts = [];
  bool _hasAnyAccount = false; // any account at all, so "none yet" and "all synced" are told apart
  List<Map<String, dynamic>> _categories = [];
  List<dynamic> _carefreeFunds = []; // the ledger's Carefree funds
  int? _carefreeFundId; // the one this expense comes out of, if any
  int? _accountId;
  int? _categoryId;
  bool _loading = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _loadOptions();
  }

  @override
  void dispose() {
    _amountCtrl.dispose();
    _descriptionCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadOptions() async {
    try {
      final results = await Future.wait([_api.getAccounts(), _api.getCategories()]);
      List<dynamic> carefree = [];
      try {
        carefree = await _api.getCarefreeFunds();
      } catch (_) {}
      final accounts = results[0]
          .where((a) => a['is_investment'] != true && a['is_actively_synced'] != true)
          .cast<Map<String, dynamic>>()
          .toList();
      setState(() {
        _hasAnyAccount = results[0].isNotEmpty;
        _accounts = accounts;
        _categories = results[1].cast<Map<String, dynamic>>();
        _carefreeFunds = carefree;
        _accountId ??= accounts.isNotEmpty ? accounts.first['id'] as int : null;
        _loading = false;
      });
    } catch (_) {
      setState(() => _loading = false);
    }
  }

  List<Map<String, dynamic>> get _kindCategories =>
      _categories.where((c) => c['kind'] == _kind).toList();

  void _setKind(String k) {
    setState(() {
      _kind = k;
      _categoryId = null; // the category list changes with kind
    });
  }

  double? get _amount => double.tryParse(_amountCtrl.text.trim());

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2000),
      lastDate: DateTime.now(),
    );
    if (picked != null) setState(() => _date = picked);
  }

  String _iso(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Future<void> _save() async {
    if (_accountId == null) return _toast('Choose an account.');
    if (_descriptionCtrl.text.trim().isEmpty) return _toast('Enter a description.');
    final amount = _amount;
    if (amount == null || amount <= 0) return _toast('Enter an amount.');

    setState(() => _saving = true);
    try {
      await _api.addTransaction(
        accountId: _accountId!,
        date: _iso(_date),
        amount: amount,
        description: _descriptionCtrl.text.trim(),
        kind: _kind,
        categoryId: _categoryId,
        carefreeFundId: _kind == 'expense' ? _carefreeFundId : null,
      );
      if (_kind == 'expense' && _carefreeFundId != null && mounted) await warnIfCarefreeOver(context, _api, _carefreeFundId!);
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      _toast('Could not save. Check your connection.');
    }
  }

  void _toast(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(
        body: SkeletonFormRows(count: 4, padding: EdgeInsets.all(20)),
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Add transaction')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
        children: [
          _KindToggle(kind: _kind, onChanged: _setKind),
          const SizedBox(height: 20),
          _label('Amount'),
          const SizedBox(height: 8),
          TextField(
            controller: _amountCtrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
            decoration: InputDecoration(
              // Always visible (prefixText only shows once the field has focus), so the empty box says what goes in it.
              prefixIcon: Padding(padding: const EdgeInsets.only(left: 16, right: 8), child: Text('\$', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: AppTheme.textMuted))),
              prefixIconConstraints: const BoxConstraints(minWidth: 0, minHeight: 0),
              hintText: '0.00',
            ),
          ),
          const SizedBox(height: 20),
          _label('Payee / description'),
          const SizedBox(height: 8),
          TextField(
            controller: _descriptionCtrl,
            decoration: const InputDecoration(hintText: 'e.g. Sunrise Apartments — August rent'),
          ),
          const SizedBox(height: 20),
          _label('Date'),
          const SizedBox(height: 8),
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: _pickDate,
            child: InputDecorator(
              decoration: const InputDecoration(prefixIcon: Icon(Icons.calendar_today_rounded, size: 18)),
              child: Text(_iso(_date)),
            ),
          ),
          const SizedBox(height: 20),
          _label('Account'),
          const SizedBox(height: 8),
          _accounts.isEmpty
              ? Text(
                  _hasAnyAccount
                      ? 'Every account syncs from your bank. Switch one to By hand in Settings → Accounts & syncing to add transactions yourself.'
                      : 'You have no accounts yet. Add one on the Dashboard (Accounts tab), then come back to add a transaction.',
                  key: const ValueKey('no-account-note'),
                  style: TextStyle(color: AppTheme.textFaint, height: 1.4))
              : DropdownButtonFormField<int>(
                  initialValue: _accountId,
                  isExpanded: true,
                  items: _accounts
                      .map((a) => DropdownMenuItem<int>(
                            value: a['id'] as int,
                            child: Text('${a['name']}  ·  ${accountTypeLabel(a['type'] as String?)}'),
                          ))
                      .toList(),
                  onChanged: (v) => setState(() => _accountId = v),
                ),
          const SizedBox(height: 20),
          _label('Category'),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final c in _kindCategories)
                GestureDetector(
                  onTap: () => setState(() => _categoryId = c['id'] as int),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: _categoryId == c['id']
                          ? AppTheme.brand.withValues(alpha: 0.18)
                          : AppTheme.surfaceHigh,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: _categoryId == c['id'] ? AppTheme.brand : AppTheme.fg.withValues(alpha: 0.08),
                      ),
                    ),
                    child: Text(
                      c['name'] as String,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: _categoryId == c['id'] ? AppTheme.text : AppTheme.textMuted,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'Leave uncategorized to have it auto-categorized where possible.',
              style: TextStyle(fontSize: 12, color: AppTheme.textFaint),
            ),
          ),
          if (_carefreeFunds.isNotEmpty && _kind == 'expense') ...[
            const SizedBox(height: 20),
            CarefreeTagPicker(funds: _carefreeFunds, selectedId: _carefreeFundId, onChanged: (id) => setState(() => _carefreeFundId = id)),
          ],
          const SizedBox(height: 28),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(_kind == 'expense' ? 'Save expense' : 'Save income'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _label(String t) => Text(
        t,
        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.textMuted),
      );
}

class _KindToggle extends StatelessWidget {
  final String kind;
  final ValueChanged<String> onChanged;
  const _KindToggle({required this.kind, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(border: Border.all(color: AppTheme.trackBorder), borderRadius: BorderRadius.circular(12)),
      child: Row(
        children: [
          Expanded(child: _seg(context, 'Expense', 'expense')),
          Expanded(child: _seg(context, 'Income', 'income')),
        ],
      ),
    );
  }

  Widget _seg(BuildContext context, String label, String value) {
    final active = kind == value;
    return GestureDetector(
      onTap: () => onChanged(value),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(vertical: 8),
        decoration: BoxDecoration(
          color: active ? AppTheme.selectedFill : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        alignment: Alignment.center,
        child: Text(
          label,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w500,
            color: active ? AppTheme.text : AppTheme.textMuted,
          ),
        ),
      ),
    );
  }
}
