import 'package:flutter/material.dart';
import 'package:frontend/core/error_text.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/investments_screen.dart' show fmtMoney;
import 'package:frontend/services/api_service.dart';

/// The paycheck details of an income source (v0.12.0): per paycheck, the gross pay, the tax withheld and the pre-tax savings (401k, HSA).
/// When filled in, the Money Map starts from gross pay and shows the tax as Taxes and the pre-tax savings as Savings, money you never received.
class PaycheckForm {
  final gross = TextEditingController();
  final tax = TextEditingController();
  final pretax = TextEditingController();

  PaycheckForm({num? gross, num? tax, num? pretax}) {
    this.gross.text = _t(gross);
    this.tax.text = _t(tax);
    this.pretax.text = _t(pretax);
  }

  static String _t(num? v) => v == null ? '' : (v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(2));

  void dispose() {
    gross.dispose();
    tax.dispose();
    pretax.dispose();
  }

  static double? _n(String s) {
    final t = s.trim().replaceAll(',', '');
    return t.isEmpty ? null : double.tryParse(t);
  }

  double? get grossValue => _n(gross.text);
  double? get taxValue => _n(tax.text);
  double? get pretaxValue => _n(pretax.text);

  bool get isEmpty => gross.text.trim().isEmpty && tax.text.trim().isEmpty && pretax.text.trim().isEmpty;

  /// What lands in the account per paycheck, or null without a gross pay.
  double? get net => grossValue == null ? null : grossValue! - (taxValue ?? 0) - (pretaxValue ?? 0);

  /// A problem the member can fix, or null when the figures make sense (including when everything is blank).
  String? get problem {
    for (final c in [gross, tax, pretax]) {
      final t = c.text.trim();
      if (t.isNotEmpty && (_n(t) == null || _n(t)! < 0)) return 'Paycheck figures must be numbers, zero or more.';
    }
    if (grossValue == null && (taxValue != null || pretaxValue != null)) return 'Enter the gross pay before the tax or pre-tax savings.';
    if (net != null && net! <= 0) return 'Tax and pre-tax savings add up to more than the gross pay.';
    return null;
  }

  /// The fields to send. Blank means "no breakdown" and is sent as null so an earlier breakdown is cleared.
  Map<String, dynamic> toJson() => {'gross_pay': grossValue, 'tax_withheld': grossValue == null ? null : taxValue, 'pretax_savings': grossValue == null ? null : pretaxValue};
}

class PaycheckFields extends StatefulWidget {
  final PaycheckForm form;
  const PaycheckFields({super.key, required this.form});

  @override
  State<PaycheckFields> createState() => _PaycheckFieldsState();
}

class _PaycheckFieldsState extends State<PaycheckFields> {
  Widget _field(String key, String label, TextEditingController c, {String? helper}) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextField(
          key: ValueKey(key),
          controller: c,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: label, helperText: helper, prefixText: r'$ '),
          onChanged: (_) => setState(() {}),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final f = widget.form;
    final net = f.net;
    final problem = f.problem;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Per paycheck. The Money Map uses these to show the tax and pre-tax savings that never reach your account.', style: TextStyle(fontSize: 12, height: 1.4, color: AppTheme.textMuted)),
      const SizedBox(height: 12),
      _field('paycheck-gross', 'Gross pay', f.gross),
      _field('paycheck-tax', 'Tax withheld', f.tax, helper: 'Income tax, Social Security, Medicare'),
      _field('paycheck-pretax', 'Pre-tax savings', f.pretax, helper: '401k, HSA and similar'),
      if (net != null && problem == null)
        Text(r'Lands in your account: ' '${fmtMoney(net)}', key: const ValueKey('paycheck-net'), style: const TextStyle(fontWeight: FontWeight.w600)),
      if (problem != null) Text(problem, key: const ValueKey('paycheck-problem'), style: TextStyle(color: AppTheme.red, fontSize: 14)),
    ]);
  }
}

/// Edits the paycheck details of an existing income source. Returns the updated source, or null if cancelled.
Future<Map<String, dynamic>?> showPaycheckDetailsSheet(BuildContext context, {required Map<String, dynamic> source, ApiService? api}) {
  return showModalBottomSheet<Map<String, dynamic>>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (ctx) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
      child: _PaycheckDetailsSheet(source: source, api: api),
    ),
  );
}

class _PaycheckDetailsSheet extends StatefulWidget {
  final Map<String, dynamic> source;
  final ApiService? api;
  const _PaycheckDetailsSheet({required this.source, this.api});

  @override
  State<_PaycheckDetailsSheet> createState() => _PaycheckDetailsSheetState();
}

class _PaycheckDetailsSheetState extends State<_PaycheckDetailsSheet> {
  late final ApiService _api = widget.api ?? ApiService();
  late final PaycheckForm _form = PaycheckForm(
    gross: widget.source['gross_pay'] as num?,
    tax: widget.source['tax_withheld'] as num?,
    pretax: widget.source['pretax_savings'] as num?,
  );
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _form.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_form.problem != null) {
      setState(() => _error = _form.problem);
      return;
    }
    setState(() { _saving = true; _error = null; });
    try {
      final updated = await _api.updateIncomeSource(widget.source['id'] as int, _form.toJson());
      if (mounted) Navigator.pop(context, updated);
    } catch (e) {
      if (mounted) setState(() { _saving = false; _error = 'Could not save: ${errorText(e)}'; });
    }
  }

  @override
  Widget build(BuildContext context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Paycheck details: ${widget.source['name']}', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
            const SizedBox(height: 12),
            PaycheckFields(form: _form),
            if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, key: const ValueKey('paycheck-error'), style: TextStyle(color: AppTheme.red, fontSize: 14))),
            const SizedBox(height: 16),
            Row(children: [
              Expanded(child: OutlinedButton(onPressed: _saving ? null : () => Navigator.pop(context), child: const Text('Cancel'))),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton(
                  key: const ValueKey('paycheck-save'),
                  onPressed: _saving ? null : _save,
                  child: _saving ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.onBrand)) : const Text('Save'),
                ),
              ),
            ]),
          ]),
        ),
      );
}
