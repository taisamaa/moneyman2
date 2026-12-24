import 'package:flutter/material.dart';

import 'package:frontend/core/error_text.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/investments_screen.dart' show fmtMoney;
import 'package:frontend/screens/recurring_screen.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/skeleton.dart';
import 'package:frontend/widgets/spread_section.dart' show SpreadChoice, monthLabel, showSpreadSheet;

enum _Tab { all, recurring, spread }

/// Recurring & spread (v0.14.0): one number for what the member can count on each month. Recurring charges (weekly, biweekly, monthly)
/// plus the monthly share of every spread charge, with the spread plans, yearly or quarterly charges the app found but that are not
/// spread yet (a suggestion: accept or "Not now"), and what renews soon. Yearly charges are not in the monthly number until spread.
class RecurringSpreadScreen extends StatefulWidget {
  final ApiService? api;
  const RecurringSpreadScreen({super.key, this.api});

  @override
  State<RecurringSpreadScreen> createState() => _RecurringSpreadScreenState();
}

class _RecurringSpreadScreenState extends State<RecurringSpreadScreen> {
  late final ApiService _api = widget.api ?? ApiService();
  bool _loading = true;
  String? _error;
  String? _actionError;
  Map<String, dynamic> _data = {};
  _Tab _tab = _Tab.all;
  final Set<String> _notNow = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = _data.isEmpty;
      _error = null;
    });
    try {
      final d = await _api.getSpreadOverview();
      if (!mounted) return;
      setState(() {
        _data = d;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load recurring and spread costs.';
      });
    }
  }

  List<Map<String, dynamic>> _list(String key) => ((_data[key] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();

  /// A found charge is offered with a suggested length, but the member always confirms the start month and months in the same sheet an
  /// expense opens (no hidden default).
  Future<void> _spreadFound(Map<String, dynamic> f) async {
    setState(() => _actionError = null);
    final choice = await showSpreadSheet(
      context,
      description: f['merchant'] as String? ?? 'Charge',
      amount: (f['average_amount'] as num?)?.toDouble() ?? 0,
      paidOn: f['last_seen'] as String? ?? '',
      suggestion: SpreadChoice(f['suggested_start_month'] as String, f['suggested_months'] as int),
    );
    if (choice == null || !mounted) return;
    try {
      await _api.setSpread(f['transaction_id'] as int, startMonth: choice.startMonth, months: choice.months);
      await _load();
    } catch (e) {
      if (mounted) setState(() => _actionError = errorText(e, fallback: 'Could not spread that charge.'));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Recurring & spread')),
      body: SafeArea(
        child: _loading
            ? const Padding(padding: EdgeInsets.all(16), child: SkeletonListGroup(count: 5, padding: EdgeInsets.zero))
            : _error != null
                ? Center(child: Text(_error!, key: const ValueKey('rs-error'), style: TextStyle(color: AppTheme.red)))
                : RefreshIndicator(onRefresh: _load, child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 40), children: _body())),
      ),
    );
  }

  List<Widget> _body() {
    final spread = _list('spread'), finished = _list('finished'), recurring = _list('recurring');
    final found = _list('found').where((f) => !_notNow.contains(f['merchant_normalized'])).toList();
    final nextUp = _list('next_up');
    final showRecurring = _tab != _Tab.spread, showSpread = _tab != _Tab.recurring;
    final nothing = spread.isEmpty && finished.isEmpty && recurring.isEmpty && found.isEmpty;
    return [
      _summary(),
      const SizedBox(height: 12),
      _tabs(),
      const SizedBox(height: 12),
      if (_actionError != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(_actionError!, key: const ValueKey('rs-action-error'), style: TextStyle(color: AppTheme.red, fontSize: 12))),
      if (nothing)
        Padding(
          key: const ValueKey('rs-empty'),
          padding: const EdgeInsets.symmetric(vertical: 40),
          child: Text(
            'Nothing yet. Recurring charges appear once the same merchant shows up twice with a steady amount. Open any expense and choose Spread over months to share a yearly bill across the months it covers.',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppTheme.textFaint),
          ),
        ),
      if (showSpread) ...[
        for (final f in found) _foundCard(f),
        if (spread.isNotEmpty) ...[_label(_tab == _Tab.all ? 'Spread over months' : 'Active'), for (final v in spread) _spreadRow(v), const SizedBox(height: 8)],
        if (_tab == _Tab.spread && finished.isNotEmpty) ...[_label('Finished'), for (final v in finished) _finishedRow(v), const SizedBox(height: 8)],
        if (_tab == _Tab.spread && nextUp.isNotEmpty) ...[_label('Next to come up'), for (final n in nextUp) _nextUpCard(n), const SizedBox(height: 8)],
      ],
      if (showRecurring && recurring.isNotEmpty) ...[_label('Recurring every month'), for (final r in recurring) _recurringRow(r)],
      const SizedBox(height: 16),
      TextButton(
        key: const ValueKey('rs-all-recurring'),
        onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const RecurringScreen())),
        child: const Text('See every detected recurring charge'),
      ),
    ];
  }

  Widget _summary() {
    final recurringTotal = (_data['recurring_total'] as num?)?.toDouble() ?? 0;
    final spreadTotal = (_data['spread_total'] as num?)?.toDouble() ?? 0;
    final total = (_data['total'] as num?)?.toDouble() ?? 0;
    final yearly = (_data['yearly'] as num?)?.toDouble() ?? 0;
    final r = (recurringTotal * 100).round(), s = (spreadTotal * 100).round();
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), color: AppTheme.surfaceHigh, border: Border.all(color: AppTheme.brand.withValues(alpha: 0.5))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Costs you can count on this month', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textFaint)),
        const SizedBox(height: 8),
        Text(fmtMoney(total), key: const ValueKey('rs-total'), style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w600)),
        Text('about ${fmtMoney(yearly)} a year', key: const ValueKey('rs-yearly'), style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
        const SizedBox(height: 12),
        if (r + s > 0)
          ClipRRect(
            borderRadius: BorderRadius.circular(99),
            child: SizedBox(
              height: 8,
              child: Row(children: [
                if (r > 0) Expanded(flex: r, child: Container(color: AppTheme.brand)),
                if (s > 0) Expanded(flex: s, child: Container(color: AppTheme.brandLight)),
              ]),
            ),
          ),
        const SizedBox(height: 8),
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text.rich(TextSpan(children: [TextSpan(text: '● ', style: TextStyle(color: AppTheme.brand)), TextSpan(text: 'Recurring ${fmtMoney(recurringTotal)}')]), key: const ValueKey('rs-recurring-total'), style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
          Text.rich(TextSpan(children: [TextSpan(text: '● ', style: TextStyle(color: AppTheme.brandLight)), TextSpan(text: 'Spread ${fmtMoney(spreadTotal)}')]), key: const ValueKey('rs-spread-total'), style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
        ]),
      ]),
    );
  }

  Widget _tabs() {
    Widget tab(_Tab t, String label) => Expanded(
          child: GestureDetector(
            key: ValueKey('rs-tab-${t.name}'),
            onTap: () => setState(() => _tab = t),
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 8),
              alignment: Alignment.center,
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(8), color: _tab == t ? AppTheme.selectedFill : Colors.transparent),
              child: Text(label, style: TextStyle(fontWeight: FontWeight.w500, color: _tab == t ? AppTheme.text : AppTheme.textMuted)),
            ),
          ),
        );
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), border: Border.all(color: AppTheme.trackBorder)),
      child: Row(children: [tab(_Tab.all, 'All'), tab(_Tab.recurring, 'Recurring'), tab(_Tab.spread, 'Spread')]),
    );
  }

  Widget _label(String t) => Padding(
        padding: const EdgeInsets.only(bottom: 8, top: 4),
        child: Text(t, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textFaint)),
      );

  Widget _foundCard(Map<String, dynamic> f) {
    final months = f['suggested_months'] as int;
    final every = f['frequency'] == 'yearly' ? 'once a year' : 'every 3 months';
    return Container(
      key: ValueKey('rs-found-${f['merchant_normalized']}'),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), color: AppTheme.tinted(AppTheme.amber), border: Border.all(color: AppTheme.amber.withValues(alpha: 0.6))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Found, not spread yet', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.amber)),
        const SizedBox(height: 4),
        Text('${f['merchant']} · ${fmtMoney((f['average_amount'] as num).toDouble())} $every', style: const TextStyle(fontSize: 14)),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(flex: 3, child: FilledButton(key: ValueKey('rs-spread-${f['merchant_normalized']}'), onPressed: () => _spreadFound(f), child: Text('Spread over $months months'))),
          const SizedBox(width: 8),
          Expanded(flex: 2, child: OutlinedButton(key: ValueKey('rs-notnow-${f['merchant_normalized']}'), onPressed: () => setState(() => _notNow.add(f['merchant_normalized'] as String)), child: const Text('Not now'))),
        ]),
      ]),
    );
  }

  Widget _spreadRow(Map<String, dynamic> v) {
    final months = v['months'] as int, left = v['months_left'] as int, n = v['month_number'] as int;
    final upcoming = v['status'] == 'upcoming';
    final detail = upcoming
        ? 'starts ${monthLabel(v['start_month'] as String)} · $months months'
        : '${fmtMoney((v['monthly'] as num).toDouble())}/mo · $left ${left == 1 ? 'month' : 'months'} left';
    return Container(
      key: ValueKey('rs-spread-row-${v['transaction_id']}'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), color: AppTheme.surfaceHigh),
      child: Column(children: [
        Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(v['description'] as String? ?? 'Charge', style: const TextStyle(fontWeight: FontWeight.w600)),
              Text(detail, style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
            ]),
          ),
          Text(fmtMoney((v['amount'] as num).toDouble()), style: const TextStyle(fontWeight: FontWeight.w600)),
        ]),
        const SizedBox(height: 8),
        ClipRRect(borderRadius: BorderRadius.circular(99), child: LinearProgressIndicator(value: upcoming ? 0 : (n / months).clamp(0.0, 1.0), minHeight: 5, color: AppTheme.brand, backgroundColor: AppTheme.surfaceHigher)),
      ]),
    );
  }

  Widget _finishedRow(Map<String, dynamic> v) => Container(
        key: ValueKey('rs-finished-${v['transaction_id']}'),
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), color: AppTheme.surfaceHigh),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(v['description'] as String? ?? 'Charge', style: const TextStyle(fontWeight: FontWeight.w600)),
              Text(v['status'] == 'refunded' ? 'Refunded in full, counts nowhere' : '${monthLabel(v['start_month'] as String)} → ${monthLabel(v['ends'] as String)}', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
            ]),
          ),
          Text(fmtMoney((v['amount'] as num).toDouble()), style: const TextStyle(fontWeight: FontWeight.w600)),
        ]),
      );

  Widget _nextUpCard(Map<String, dynamic> n) {
    final away = n['months_away'] as int;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), color: AppTheme.surfaceHigh),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${n['description']} renews', style: const TextStyle(fontWeight: FontWeight.w600)),
            Text('about ${monthLabel(n['renews'] as String)} · last ${fmtMoney((n['last_amount'] as num).toDouble())}', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
          ]),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), color: AppTheme.tinted(AppTheme.amber)),
          child: Text('in $away ${away == 1 ? 'month' : 'months'}', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.amber)),
        ),
      ]),
    );
  }

  Widget _recurringRow(Map<String, dynamic> r) => Container(
        key: ValueKey('rs-recurring-${r['merchant_normalized']}'),
        margin: const EdgeInsets.only(bottom: 4),
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(r['merchant'] as String? ?? '', style: const TextStyle(fontWeight: FontWeight.w600)),
              Text('next ${r['next_expected']}', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
            ]),
          ),
          Text(fmtMoney((r['monthly'] as num).toDouble()), style: const TextStyle(fontWeight: FontWeight.w600)),
        ]),
      );
}
