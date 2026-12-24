/// The Carefree fund (v0.13.1) on the Goals tab: a set amount arrives every month and every expense tagged "Carefree" comes out of it.
/// It runs from the day it is made until it is deleted and may go below zero, when the card turns orange.
library;

import 'package:flutter/material.dart';
import 'package:frontend/core/error_text.dart';
import 'package:frontend/core/money.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// "2026-07-01" -> "Jul 1"
String carefreeDate(String? iso) {
  final d = iso == null ? null : DateTime.tryParse(iso);
  return d == null ? '' : '${_months[d.month - 1]} ${d.day}';
}

/// "2026-07-01" -> "Jul 2026"
String carefreeMonth(String? iso) {
  final d = iso == null ? null : DateTime.tryParse(iso);
  return d == null ? '' : '${_months[d.month - 1]} ${d.year}';
}

double _n(Object? v) => (v as num?)?.toDouble() ?? 0;

class CarefreeCard extends StatelessWidget {
  final Map<String, dynamic> fund;
  final VoidCallback onTap;
  /// Opens "Add money" (set money aside from an income stream); no button when null.
  final VoidCallback? onAddMoney;
  const CarefreeCard({super.key, required this.fund, required this.onTap, this.onAddMoney});

  @override
  Widget build(BuildContext context) {
    final negative = fund['negative'] == true;
    final balance = _n(fund['balance']);
    final color = negative ? AppTheme.amber : AppTheme.green;
    final monthly = _n(fund['monthly_amount']);
    final nextDate = carefreeDate(fund['next_topup_on'] as String?);
    final nextAmount = fund['next_amount'] == null ? monthly : _n(fund['next_amount']);
    final started = (fund['started_on'] as String?) ?? '';
    final notStarted = started.compareTo(DateTime.now().toIso8601String().substring(0, 10)) > 0;
    return Semantics(
      button: true,
      label: '${fund['name']}, balance ${usd2(balance)}${negative ? ', below zero' : ''}',
      child: Material(
        color: negative ? AppTheme.amber.withValues(alpha: 0.12) : AppTheme.surface,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: negative ? AppTheme.amber.withValues(alpha: 0.7) : AppTheme.fg.withValues(alpha: 0.08)),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Icon(negative ? Icons.warning_amber_rounded : Icons.savings_outlined, size: 18, color: color),
                const SizedBox(width: 8),
                Expanded(
                  child: Text((fund['name'] as String),
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: negative ? AppTheme.amber : AppTheme.textMuted)),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(color: color.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(8)),
                  child: Text('+${usd(monthly)} / mo', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: color)),
                ),
                const SizedBox(width: 4),
                Icon(Icons.chevron_right_rounded, size: 18, color: AppTheme.textFaint),
              ]),
              const SizedBox(height: 8),
              Text(usd2(balance), key: const ValueKey('carefree-balance'), style: TextStyle(fontSize: 28, fontWeight: FontWeight.w600, color: negative ? AppTheme.amber : AppTheme.text)),
              const SizedBox(height: 2),
              Text(
                negative
                    ? 'Over by ${usd2(-balance)}. ${usd(nextAmount)} arrives on $nextDate.'
                    : notStarted
                        ? 'Starts on ${carefreeDate(started)}. ${usd(nextAmount)} arrives then.'
                        : 'to spend freely. ${usd(nextAmount)} more on $nextDate.',
                key: const ValueKey('carefree-sub'),
                style: TextStyle(fontSize: 12, color: negative ? AppTheme.amber : AppTheme.textMuted, fontWeight: negative ? FontWeight.w500 : FontWeight.w400),
              ),
              const SizedBox(height: 8),
              _row('Added so far', usd2(_n(fund['topped_up']) + _n(fund['extra_added']))),
              if (_n(fund['extra_added']) > 0) _row('  of it from your income', usd2(_n(fund['extra_added']))),
              _row('Spent (tagged)', _n(fund['spent']) == 0 ? usd2(0) : '−${usd2(_n(fund['spent']))}'),
              if (onAddMoney != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      key: ValueKey('carefree-add-money-${fund['id']}'),
                      onPressed: onAddMoney,
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('Add money'),
                    ),
                  ),
                ),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _row(String a, String b) => Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text(a, style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
          Text(b, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
        ]),
      );
}

/// Make the fund (when [fund] is null) or look after it: change the monthly amount, rename, see what came out, delete. Pops true when
/// something changed so the caller reloads.
class CarefreeSheet extends StatefulWidget {
  final ApiService api;
  final Map<String, dynamic>? fund;
  /// The names of the ledger's other funds: a new one starts with a blank name, and a clash is caught before asking the server.
  final List<String> otherNames;
  const CarefreeSheet({super.key, required this.api, this.fund, this.otherNames = const []});

  static Future<bool?> show(BuildContext context, {required ApiService api, Map<String, dynamic>? fund, List<String> otherNames = const []}) =>
      showModalBottomSheet<bool>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (_) => CarefreeSheet(api: api, fund: fund, otherNames: otherNames),
      );

  @override
  State<CarefreeSheet> createState() => _CarefreeSheetState();
}

class _CarefreeSheetState extends State<CarefreeSheet> {
  late final TextEditingController _name = TextEditingController(text: (widget.fund?['name'] as String?) ?? (widget.otherNames.isEmpty ? 'Carefree spending' : ''));
  late final TextEditingController _amount = TextEditingController(
      text: widget.fund == null ? '' : _plain(_n(widget.fund!['next_amount'] ?? widget.fund!['monthly_amount'])));
  String _start = 'this_month';
  bool _busy = false;
  bool _confirmDelete = false;
  String? _error;
  List<dynamic> _recent = [];

  bool get _creating => widget.fund == null;

  static String _plain(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(2);

  @override
  void initState() {
    super.initState();
    _amount.addListener(() => setState(() {}));
    if (!_creating) _loadRecent();
  }

  @override
  void dispose() {
    _name.dispose();
    _amount.dispose();
    super.dispose();
  }

  Future<void> _loadRecent() async {
    try {
      final rows = await widget.api.getCarefreeTransactions(widget.fund!['id'] as int, limit: 8);
      if (mounted) setState(() => _recent = rows);
    } catch (_) {}
  }

  double? get _value => double.tryParse(_amount.text.trim().replaceAll(',', '').replaceAll(r'$', ''));

  /// What saving would do, in words, next to the field.
  String? get _effect {
    final v = _value;
    if (v == null) return null;
    if (_creating) {
      return _start == 'this_month' ? '${usd(v)} is added now and on the 1st of every month.' : '${usd(v)} starts on the 1st of next month.';
    }
    final f = widget.fund!;
    final current = _n(f['monthly_amount']);
    final pending = f['next_amount'] == null ? current : _n(f['next_amount']);
    if ((v - pending).abs() < 0.005) return null;
    final when = carefreeDate(f['next_topup_on'] as String?);
    return '${usd(v)} starts on $when. The months already added keep their amount.';
  }

  Future<void> _save() async {
    final typed = _name.text.trim();
    if (_creating && widget.otherNames.isNotEmpty && typed.isEmpty) {
      setState(() => _error = 'Give this fund a name, so you can tell it from your other Carefree funds.');
      return;
    }
    if (widget.otherNames.map((n) => n.toLowerCase()).contains(typed.toLowerCase())) {
      setState(() => _error = 'You already have a Carefree fund called "$typed". Give this one another name.');
      return;
    }
    final v = _value;
    if (v == null || v < 0) {
      setState(() => _error = 'Enter the amount added each month.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_creating) {
        await widget.api.createCarefree(monthlyAmount: v, name: _name.text.trim(), start: _start);
      } else {
        final f = widget.fund!;
        final newName = _name.text.trim();
        final pending = f['next_amount'] == null ? _n(f['monthly_amount']) : _n(f['next_amount']);
        await widget.api.updateCarefree(
          f['id'] as int,
          name: newName.isNotEmpty && newName != f['name'] ? newName : null,
          monthlyAmount: (v - pending).abs() < 0.005 ? null : v,
        );
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = errorText(e, fallback: 'Could not save. Check your connection and try again.');
      });
    }
  }

  Future<void> _delete() async {
    setState(() => _busy = true);
    try {
      await widget.api.deleteCarefree(widget.fund!['id'] as int);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = errorText(e, fallback: 'Could not delete. Check your connection and try again.');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final f = widget.fund;
    final schedule = ((f?['schedule'] as List<dynamic>?) ?? const []).cast<Map<String, dynamic>>();
    final effect = _effect;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 8, 20, 16 + MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(_creating ? (widget.otherNames.isEmpty ? 'Create a Carefree fund' : 'Add another Carefree fund') : (f!['name'] as String), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          Text(
            'A set amount is added every month. Anything you tag Carefree is taken out of it. Your account balances do not change.',
            style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.4),
          ),
          const SizedBox(height: 16),
          TextField(key: const ValueKey('carefree-name'), controller: _name, maxLength: 60, decoration: InputDecoration(labelText: 'Name', hintText: widget.otherNames.isEmpty ? null : 'e.g. Eating out', counterText: '')),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('carefree-amount'),
            controller: _amount,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Added every month', prefixText: r'$ '),
          ),
          if (effect != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(effect, key: const ValueKey('carefree-effect'), style: TextStyle(fontSize: 12, color: AppTheme.brandLight, fontWeight: FontWeight.w500)),
            ),
          if (_creating) ...[
            const SizedBox(height: 12),
            Text('Starts', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textFaint)),
            const SizedBox(height: 8),
            SegmentedButton<String>(
              key: const ValueKey('carefree-start'),
              showSelectedIcon: false,
              segments: const [ButtonSegment(value: 'this_month', label: Text('This month')), ButtonSegment(value: 'next_month', label: Text('Next month'))],
              selected: {_start},
              onSelectionChanged: (s) => setState(() => _start = s.first),
            ),
          ],
          if (schedule.length > 1) ...[
            const SizedBox(height: 16),
            Text('Schedule', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textFaint)),
            for (final s in schedule)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  Text(s['until'] == null ? 'From ${carefreeDate(s['from'] as String?)}' : '${carefreeDate(s['from'] as String?)} to ${carefreeDate(s['until'] as String?)}',
                      style: TextStyle(fontSize: 14, color: AppTheme.textMuted)),
                  Text('${usd(_n(s['amount']))}${s['pending'] == true ? ' (pending)' : ''}', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: s['pending'] == true ? AppTheme.green : AppTheme.text)),
                ]),
              ),
          ],
          if (_recent.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text('Recently taken out', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textFaint)),
            for (final t in _recent.cast<Map<String, dynamic>>())
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(children: [
                  Expanded(child: Text(t['description'] as String, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14))),
                  Text(usd2(-_n(t['amount'])), style: TextStyle(fontSize: 14, color: AppTheme.textMuted)),
                ]),
              ),
          ],
          if (_error != null)
            Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: TextStyle(color: AppTheme.red, fontSize: 12))),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: FilledButton(key: const ValueKey('carefree-save'), onPressed: _busy ? null : _save, child: Text(_creating ? 'Create fund' : 'Save')),
          ),
          if (!_creating) ...[
            const SizedBox(height: 4),
            if (!_confirmDelete)
              SizedBox(
                width: double.infinity,
                child: TextButton(key: const ValueKey('carefree-delete'), onPressed: _busy ? null : () => setState(() => _confirmDelete = true), child: Text('Delete fund', style: TextStyle(color: AppTheme.red))),
              )
            else ...[
              Text('This removes the fund and its history. Your transactions stay, just no longer tagged Carefree.', style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.4)),
              Row(children: [
                Expanded(child: TextButton(onPressed: () => setState(() => _confirmDelete = false), child: const Text('Keep it'))),
                Expanded(child: TextButton(key: const ValueKey('carefree-delete-confirm'), onPressed: _busy ? null : _delete, child: Text('Delete', style: TextStyle(color: AppTheme.red)))),
              ]),
            ],
          ],
        ]),
      ),
    );
  }
}
