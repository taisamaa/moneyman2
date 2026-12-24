import 'package:flutter/material.dart';
import 'package:frontend/core/error_text.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/investments_screen.dart' show fmtMoney;
import 'package:frontend/services/api_service.dart';

const _kMonthNames = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// "2026-10" -> "Oct 2026".
String monthLabel(String ym) {
  final p = ym.split('-');
  if (p.length < 2) return ym;
  final m = int.tryParse(p[1]) ?? 1;
  return '${_kMonthNames[(m - 1).clamp(0, 11)]} ${p[0]}';
}

String _ym(int year, int month) {
  final idx = year * 12 + (month - 1);
  return '${(idx ~/ 12).toString().padLeft(4, '0')}-${(idx % 12 + 1).toString().padLeft(2, '0')}';
}

/// The monthly shares of [net] over [months] months in whole cents; the last takes the odd cents (the same split the server makes).
List<double> splitShares(double net, int months) {
  final base = (net / months * 100).round() / 100;
  final shares = List<double>.filled(months - 1, base, growable: true);
  shares.add(((net - base * (months - 1)) * 100).round() / 100);
  return shares;
}

/// A row of small bars, one per month: past months solid, the current one bright, future ones dim.
class SpreadBars extends StatelessWidget {
  final List<String> states; // 'past' | 'current' | 'future'
  final List<String> labels; // one letter under each bar
  const SpreadBars({super.key, required this.states, required this.labels});

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      SizedBox(
        height: 44,
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          for (final s in states)
            Expanded(
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 1.5),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(4),
                  color: switch (s) {
                    'current' => AppTheme.brandLight,
                    'past' => AppTheme.brand.withValues(alpha: 0.65),
                    _ => AppTheme.brand.withValues(alpha: 0.3),
                  },
                ),
              ),
            ),
        ]),
      ),
      const SizedBox(height: 4),
      Row(children: [for (final l in labels) Expanded(child: Center(child: Text(l, style: TextStyle(fontSize: 11, color: AppTheme.textFaint))))]),
    ]);
  }
}

/// What the sheet hands back: where the spread starts ('YYYY-MM') and for how many months.
class SpreadChoice {
  final String startMonth;
  final int months;
  const SpreadChoice(this.startMonth, this.months);
}

/// The "Spread this charge" sheet: ask for the starting month and how long (no hidden default), show what each month will count, and say
/// plainly that the account balance does not change.
/// `suggestion` pre-fills the choices for a charge that is not spread yet (the member still confirms); `current` is an existing spread being changed.
Future<SpreadChoice?> showSpreadSheet(BuildContext context, {required String description, required double amount, required String paidOn, SpreadChoice? current, SpreadChoice? suggestion}) {
  return showModalBottomSheet<SpreadChoice>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
      child: SafeArea(child: SingleChildScrollView(child: _SpreadSheet(description: description, amount: amount, paidOn: paidOn, current: current, suggestion: suggestion))),
    ),
  );
}

class _SpreadSheet extends StatefulWidget {
  final String description;
  final double amount;
  final String paidOn;
  final SpreadChoice? current;
  final SpreadChoice? suggestion;
  const _SpreadSheet({required this.description, required this.amount, required this.paidOn, this.current, this.suggestion});

  @override
  State<_SpreadSheet> createState() => _SpreadSheetState();
}

class _SpreadSheetState extends State<_SpreadSheet> {
  static const _presets = [3, 6, 12, 24];
  late String _start;
  late int _months;
  bool _other = false;
  final _otherCtl = TextEditingController();

  @override
  void initState() {
    super.initState();
    final d = DateTime.tryParse(widget.paidOn) ?? DateTime.now();
    final prefill = widget.current ?? widget.suggestion;
    _start = prefill?.startMonth ?? _ym(d.year, d.month);
    _months = prefill?.months ?? 12;
    if (!_presets.contains(_months)) {
      _other = true;
      _otherCtl.text = '$_months';
    }
  }

  @override
  void dispose() {
    _otherCtl.dispose();
    super.dispose();
  }

  List<String> get _startOptions {
    final d = DateTime.tryParse(widget.paidOn) ?? DateTime.now();
    final opts = [for (var i = -1; i < 12; i++) _ym(d.year, d.month + i)];
    if (!opts.contains(_start)) opts.insert(0, _start);
    return opts;
  }

  String _endMonth() {
    final p = _start.split('-');
    return _ym(int.parse(p[0]), int.parse(p[1]) + _months - 1);
  }

  bool get _valid => _months >= 2 && _months <= 60;

  @override
  Widget build(BuildContext context) {
    final shares = _valid ? splitShares(widget.amount, _months) : <double>[];
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Text(widget.current == null ? 'Spread this charge' : 'Change the spread', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        Text('${widget.description} · ${fmtMoney(widget.amount)} · paid ${widget.paidOn}', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
        const SizedBox(height: 16),
        Text('Starts in', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textFaint)),
        const SizedBox(height: 8),
        DropdownButtonFormField<String>(
          key: const ValueKey('spread-start'),
          initialValue: _start,
          items: [for (final m in _startOptions) DropdownMenuItem(value: m, child: Text(monthLabel(m)))],
          onChanged: (v) => setState(() => _start = v ?? _start),
        ),
        const SizedBox(height: 12),
        Text('For how long', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textFaint)),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final n in _presets)
            ChoiceChip(
              key: ValueKey('spread-months-$n'),
              label: Text('$n months'),
              selected: !_other && _months == n,
              onSelected: (_) => setState(() {
                _other = false;
                _months = n;
              }),
            ),
          ChoiceChip(
            key: const ValueKey('spread-months-other'),
            label: const Text('Other…'),
            selected: _other,
            onSelected: (_) => setState(() => _other = true),
          ),
        ]),
        if (_other)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: TextField(
              key: const ValueKey('spread-other-field'),
              controller: _otherCtl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Months (2 to 60)'),
              onChanged: (t) => setState(() => _months = int.tryParse(t.trim()) ?? 0),
            ),
          ),
        const SizedBox(height: 16),
        if (_valid)
          Container(
            key: const ValueKey('spread-preview'),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), color: AppTheme.surfaceHigh),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(fmtMoney(shares.first), key: const ValueKey('spread-monthly'), style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              Text('a month · ${monthLabel(_start)} → ${monthLabel(_endMonth())}', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
              const SizedBox(height: 8),
              SpreadBars(states: List.filled(_months > 36 ? 36 : _months, 'future'), labels: const []),
              if ((shares.last - shares.first).abs() >= 0.005)
                Padding(padding: const EdgeInsets.only(top: 8), child: Text('The last month takes the odd cents (${fmtMoney(shares.last)}).', style: TextStyle(fontSize: 12, color: AppTheme.textFaint))),
            ]),
          )
        else
          Text('A spread covers 2 to 60 months.', key: const ValueKey('spread-invalid'), style: TextStyle(fontSize: 12, color: AppTheme.red)),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), color: AppTheme.brand.withValues(alpha: 0.12)),
          child: Text(
            "Your account balance doesn't change. Only the month-by-month totals do: lists, budget and MoneyMap show ${_valid ? fmtMoney(shares.first) : 'the monthly share'} a month instead of the whole ${fmtMoney(widget.amount)} in the month it was paid.",
            style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
          ),
        ),
        const SizedBox(height: 16),
        Row(children: [
          Expanded(child: OutlinedButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel'))),
          const SizedBox(width: 12),
          Expanded(
            child: FilledButton(
              key: const ValueKey('spread-confirm'),
              onPressed: _valid ? () => Navigator.pop(context, SpreadChoice(_start, _months)) : null,
              child: Text(widget.current == null ? 'Spread it' : 'Save'),
            ),
          ),
        ]),
      ]),
    );
  }
}

/// Spread over months, inside a transaction's sheet (v0.14.0).
///
/// On an expense: offer to spread it, or show the plan (month x of N, the monthly share, how much is counted so far) with Change months and
/// Stop spreading. On a credit: when it looks like a refund of a spread charge, offer to match it (the spread then shrinks to what was not
/// refunded in every month, past ones too). Every change saves at once; nothing is matched automatically.
class SpreadSection extends StatefulWidget {
  final Map<String, dynamic> transaction;
  final ApiService? api;
  final VoidCallback? onChanged;
  const SpreadSection({super.key, required this.transaction, this.api, this.onChanged});

  @override
  State<SpreadSection> createState() => _SpreadSectionState();
}

class _SpreadSectionState extends State<SpreadSection> {
  late final ApiService _api = widget.api ?? ApiService();
  Map<String, dynamic>? _view; // the plan, when this expense is spread
  List<Map<String, dynamic>> _refunds = [];
  bool _busy = false;
  String? _error;
  String? _notice;

  int get _id => widget.transaction['id'] as int;
  String get _kind => widget.transaction['kind'] as String? ?? 'expense';
  bool get _isExpense => _kind == 'expense';
  bool get _isCredit => _kind == 'credit';
  double get _amount => ((widget.transaction['amount'] as num?)?.toDouble() ?? 0).abs() - ((widget.transaction['repaid'] as num?)?.toDouble() ?? 0);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      if (_isExpense && widget.transaction['spread'] != null) {
        final v = await _api.getSpread(_id);
        if (mounted) setState(() => _view = v);
      } else if (_isCredit) {
        final s = await _api.getRefundSuggestions(_id);
        if (mounted) setState(() => _refunds = ((s['suggestions'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList());
      }
    } catch (_) {
      // optional extras: the rest of the sheet works without them
    }
  }

  Future<void> _run(Future<void> Function() action, {String fallback = 'That did not save. Please try again.', String? saved}) async {
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
    });
    try {
      await action();
      widget.onChanged?.call();
      if (mounted && saved != null) setState(() => _notice = saved);
    } catch (e) {
      if (mounted) setState(() => _error = errorText(e, fallback: fallback));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _spread({SpreadChoice? current}) async {
    final choice = await showSpreadSheet(
      context,
      description: widget.transaction['description'] as String? ?? 'Charge',
      amount: _amount,
      paidOn: widget.transaction['date'] as String? ?? '',
      current: current,
    );
    if (choice == null) return;
    await _run(() async {
      final v = await _api.setSpread(_id, startMonth: choice.startMonth, months: choice.months);
      if (mounted) setState(() => _view = v);
    }, fallback: 'Could not spread this charge.', saved: 'Spread over ${choice.months} months.');
  }

  Future<void> _stop() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Stop spreading?'),
        content: const Text('The whole charge counts in the month it was paid again.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep spreading')),
          FilledButton(key: const ValueKey('spread-stop-confirm'), onPressed: () => Navigator.pop(ctx, true), child: const Text('Stop spreading')),
        ],
      ),
    );
    if (ok != true) return;
    await _run(() async {
      await _api.removeSpread(_id);
      if (mounted) setState(() => _view = null);
    }, fallback: 'Could not stop the spread.', saved: 'No longer spread.');
  }

  Future<void> _match(Map<String, dynamic> s) => _run(() async {
        await _api.matchSpreadRefund(s['expense_id'] as int, creditId: _id);
        if (mounted) setState(() => _refunds = []);
      }, fallback: 'Could not match that refund.', saved: 'Matched. The spread now covers only what was not refunded.');

  @override
  Widget build(BuildContext context) {
    if (_isCredit && _refunds.isEmpty && _notice == null) return const SizedBox.shrink();
    if (!_isExpense && !_isCredit) return const SizedBox.shrink();
    return Container(
      key: const ValueKey('spread-section'),
      margin: const EdgeInsets.only(top: 16),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), color: AppTheme.surfaceHigh),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (_isExpense) ..._expense() else ..._credit(),
        if (_notice != null && _error == null)
          Padding(padding: const EdgeInsets.only(top: 8), child: Text(_notice!, key: const ValueKey('spread-notice'), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: AppTheme.green))),
        if (_error != null)
          Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, key: const ValueKey('spread-error'), style: TextStyle(fontSize: 12, color: AppTheme.red))),
      ]),
    );
  }

  List<Widget> _expense() {
    final v = _view;
    if (v == null) {
      return [
        Text('Spread over months', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textFaint)),
        const SizedBox(height: 8),
        Text('An annual or six-month bill lands in one month and makes the others look free. Spread it to see what it really costs each month.',
            style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
        const SizedBox(height: 8),
        OutlinedButton(key: const ValueKey('spread-open'), onPressed: _busy ? null : () => _spread(), child: const Text('Spread over months')),
      ];
    }
    final schedule = ((v['schedule'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    final status = v['status'] as String? ?? 'active';
    final chip = switch (status) {
      'finished' => 'Finished',
      'upcoming' => 'Starts ${monthLabel(v['start_month'] as String)}',
      _ => 'Month ${v['month_number']} of ${v['months']}',
    };
    final refunded = (v['refunded'] as num?)?.toDouble() ?? 0;
    return [
      Row(children: [
        Expanded(child: Text('Spread over months', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textFaint))),
        Container(
          key: const ValueKey('spread-chip'),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), color: AppTheme.green.withValues(alpha: 0.15)),
          child: Text(chip, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.green)),
        ),
      ]),
      const SizedBox(height: 8),
      Text('${fmtMoney((v['monthly'] as num).toDouble())} a month', key: const ValueKey('spread-plan-monthly'), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
      Text('${monthLabel(v['start_month'] as String)} → ${monthLabel(v['ends'] as String)}', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
      const SizedBox(height: 8),
      SpreadBars(
        states: [for (final s in schedule) s['state'] as String],
        labels: [for (final s in schedule) (monthLabel(s['month'] as String)).substring(0, 1)],
      ),
      const SizedBox(height: 8),
      Text('${fmtMoney((v['counted_so_far'] as num).toDouble())} counted so far · ${fmtMoney((v['still_to_come'] as num).toDouble())} still to come',
          key: const ValueKey('spread-progress'), style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
      if (refunded > 0)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text('${fmtMoney(refunded)} of this was refunded, so the spread covers ${fmtMoney((v['net'] as num).toDouble())}.', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
        ),
      const SizedBox(height: 12),
      Row(children: [
        Expanded(
          child: OutlinedButton(
            key: const ValueKey('spread-change'),
            onPressed: _busy ? null : () => _spread(current: SpreadChoice(v['start_month'] as String, v['months'] as int)),
            child: const Text('Change months'),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: OutlinedButton(
            key: const ValueKey('spread-stop'),
            style: OutlinedButton.styleFrom(foregroundColor: AppTheme.red),
            onPressed: _busy ? null : _stop,
            child: const Text('Stop spreading'),
          ),
        ),
      ]),
    ];
  }

  List<Widget> _credit() {
    return [
      for (final s in _refunds.take(3)) ...[
        Row(children: [
          Icon(Icons.undo_rounded, size: 18, color: AppTheme.brandLight),
          const SizedBox(width: 8),
          Expanded(child: Text('This looks like a refund of ${s['description']} (${s['date']})', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600))),
        ]),
        const SizedBox(height: 8),
        Text(
          'That charge is spread over ${monthLabel(s['start_month'] as String)} for ${s['months']} months. A full refund removes it from every month, including ones already past. A partial refund shrinks the spread by that part.',
          style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
        ),
        const SizedBox(height: 8),
        FilledButton(key: ValueKey('match-refund-${s['expense_id']}'), onPressed: _busy ? null : () => _match(s), child: const Text('Match refund & remove the spread')),
        const SizedBox(height: 8),
      ],
    ];
  }
}
