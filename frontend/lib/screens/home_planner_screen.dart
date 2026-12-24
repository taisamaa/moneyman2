/// The Home planner (v0.11.0): turns a price into a monthly payment, the cash needed, and a savings plan tied to a goal, for any buyer
/// (first-time buyer is an option). Starts empty; "Prefill from my ledger" fills income and savings. The interest rate starts at the weekly
/// national average and can be changed, with one tap back to the average. Estimates only.
library;

import 'package:flutter/material.dart';
import 'package:frontend/core/bucket_payload.dart';
import 'package:frontend/core/money.dart';
import 'package:frontend/core/mortgage_math.dart';
import 'package:frontend/core/error_text.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/app_badge.dart';
import 'package:frontend/widgets/home/home_result_cards.dart';

class HomePlannerScreen extends StatefulWidget {
  final ApiService? api;
  final DateTime? now;
  const HomePlannerScreen({super.key, this.api, this.now});

  @override
  State<HomePlannerScreen> createState() => _HomePlannerScreenState();
}

class _HomePlannerScreenState extends State<HomePlannerScreen> with SingleTickerProviderStateMixin {
  late final ApiService _api = widget.api ?? ApiService();
  late final TabController _tabs = TabController(length: 3, vsync: this);
  DateTime get _now => widget.now ?? DateTime.now();

  // What the member entered.
  HomeInputs _in = const HomeInputs(ratePct: 0);
  double _downSaved = 0; // for "What can I afford"
  double _extra = 0;
  bool _advanced = false;

  final _price = TextEditingController();
  final _income = TextEditingController();
  final _debts = TextEditingController();
  final _rate = TextEditingController();
  final _downSavedCtrl = TextEditingController();
  final _tax = TextEditingController(text: '1.25');
  final _insurance = TextEditingController(text: '1500');
  final _hoa = TextEditingController(text: '0');
  final _closing = TextEditingController(text: '3');
  final _moving = TextEditingController(text: '2000');

  // Weekly average rates from the server (null until loaded, or when they could not be).
  Map<int, double>? _avg;
  String? _avgAsOf;
  bool _ratesTried = false;
  bool _rateCustom = false;

  // Ledger prefill and the goal being saved toward the home.
  bool _prefilled = false;
  bool _prefillBusy = false;
  List<Map<String, dynamic>> _goals = [];
  int? _goalId;

  List<Map<String, dynamic>> _scenarios = [];

  @override
  void initState() {
    super.initState();
    _loadRates();
    _loadScenarios();
  }

  @override
  void dispose() {
    _tabs.dispose();
    for (final c in [_price, _income, _debts, _rate, _downSavedCtrl, _tax, _insurance, _hoa, _closing, _moving]) {
      c.dispose();
    }
    super.dispose();
  }

  // ── Loading ───────────────────────────────────────────────────────────────

  Future<void> _loadRates() async {
    try {
      final data = await _api.getHomeRates();
      final rates = data['rates'] as Map<String, dynamic>?;
      if (!mounted) return;
      setState(() {
        _ratesTried = true;
        if (rates != null) {
          _avg = {for (final e in rates.entries) int.parse(e.key): (e.value as num).toDouble()};
          _avgAsOf = data['as_of'] as String?;
          if (!_rateCustom) _useAverage();
        }
      });
    } catch (_) {
      if (mounted) setState(() => _ratesTried = true);
    }
  }

  Future<void> _loadScenarios() async {
    try {
      final list = await _api.getHomeScenarios();
      if (mounted) setState(() => _scenarios = list.map((e) => Map<String, dynamic>.from(e as Map)).toList());
    } catch (_) {
      // The Scenarios tab just stays empty; the planner itself does not depend on it.
    }
  }

  String _message(Object e) => errorText(e);

  void _snack(String text) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));

  // ── Rate ──────────────────────────────────────────────────────────────────

  double? get _avgForTerm => _avg?[_in.termYears];

  void _useAverage() {
    final avg = _avgForTerm;
    if (avg == null) return;
    _in = _in.copyWith(ratePct: avg);
    _rate.text = _fmtRate(avg);
    _rateCustom = false;
  }

  static String _fmtRate(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();

  void _rateChanged(double v) {
    _in = _in.copyWith(ratePct: v);
    final avg = _avgForTerm;
    _rateCustom = avg == null || (v - avg).abs() > 0.0005;
  }

  void _stepRate(double delta) {
    setState(() {
      final next = ((_in.ratePct == 0 ? (_avgForTerm ?? 6.5) : _in.ratePct) + delta).clamp(0.5, 20.0);
      final rounded = (next * 1000).round() / 1000;
      _rateChanged(rounded);
      _rate.text = _fmtRate(rounded);
    });
  }

  void _setTerm(int years) {
    setState(() {
      _in = _in.copyWith(termYears: years);
      if (!_rateCustom && _avgForTerm != null) _useAverage();
    });
  }

  // ── Prefill ───────────────────────────────────────────────────────────────

  Future<void> _prefill() async {
    if (_prefillBusy) return;
    setState(() => _prefillBusy = true);
    try {
      final data = await _api.getHomePrefill();
      final buckets = await _api.getBuckets();
      if (!mounted) return;
      final byId = {for (final b in buckets) b['id'] as int: Map<String, dynamic>.from(b as Map)};
      final goals = [
        for (final g in (data['goals'] as List<dynamic>? ?? []))
          if (byId[g['id']] != null) byId[g['id']]!,
      ];
      final gross = (data['estimated_annual_gross'] as num?)?.toDouble();
      final suggested = (data['suggested_goal_id'] as num?)?.toInt();
      setState(() {
        _goals = goals;
        _goalId = suggested ?? (goals.isEmpty ? null : goals.first['id'] as int);
        if (gross != null) {
          _in = _in.copyWith(income: gross);
          _income.text = gross.round().toString();
        }
        final saved = _goalBalance;
        if (saved != null) {
          _downSaved = saved;
          _downSavedCtrl.text = saved.round().toString();
        }
        _prefilled = true;
        _prefillBusy = false;
      });
      _snack(gross == null
          ? 'Nothing to fill in from your paychecks yet. Enter your income yourself.'
          : 'Filled from your ledger. Income is estimated from your ${data['income_source']}, so check it against a pay stub.');
    } catch (e) {
      if (!mounted) return;
      setState(() => _prefillBusy = false);
      _snack('Could not read your ledger: ${_message(e)}');
    }
  }

  void _clearPrefill() {
    setState(() {
      _in = _in.copyWith(income: 0, monthlyDebts: 0);
      _income.clear();
      _debts.clear();
      _downSaved = 0;
      _downSavedCtrl.clear();
      _goals = [];
      _goalId = null;
      _prefilled = false;
    });
  }

  Map<String, dynamic>? get _goal {
    for (final g in _goals) {
      if (g['id'] == _goalId) return g;
    }
    return null;
  }

  double? get _goalBalance => (_goal?['balance'] as num?)?.toDouble();
  double? get _goalMonthly => ((_goal?['pace'] as Map?)?['sources_monthly'] as num?)?.toDouble();

  Future<void> _setGoal(double target) async {
    final g = _goal;
    if (g == null) return;
    try {
      final updated = await _api.updateBucket(g['id'] as int, allocationsPayload(g), goal: {'target_amount': target});
      if (!mounted) return;
      setState(() => g['target_amount'] = (updated['target_amount'] as num?)?.toDouble() ?? target);
      _snack('${g['name']} now has a target of ${usd(target)}.');
    } catch (e) {
      if (mounted) _snack('Could not change the goal: ${_message(e)}');
    }
  }

  // ── Scenarios ─────────────────────────────────────────────────────────────

  Future<void> _saveScenario() async {
    if (_in.price <= 0) {
      _snack('Enter a home price first.');
      return;
    }
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => _NameDialog(initial: 'Scenario ${_scenarios.length + 1}'),
    );
    if (name == null || name.trim().isEmpty) return;
    try {
      final saved = await _api.createHomeScenario(name.trim(), _in.toJson());
      if (!mounted) return;
      setState(() => _scenarios = [..._scenarios, saved]);
      _snack('Scenario saved.');
    } catch (e) {
      if (mounted) _snack('Could not save that: ${_message(e)}');
    }
  }

  Future<void> _deleteScenario(Map<String, dynamic> s) async {
    try {
      await _api.deleteHomeScenario(s['id'] as int);
      if (mounted) setState(() => _scenarios.removeWhere((x) => x['id'] == s['id']));
    } catch (e) {
      if (mounted) _snack('Could not remove that: ${_message(e)}');
    }
  }

  void _openScenario(Map<String, dynamic> s) {
    final loaded = HomeInputs.fromJson(Map<String, dynamic>.from(s['data'] as Map));
    _load(loaded);
    _tabs.animateTo(0);
  }

  /// Replaces every input (a saved scenario, or a "what if" the member tapped) and brings the text boxes in line.
  void _load(HomeInputs next) {
    setState(() {
      _in = next;
      _price.text = next.price > 0 ? next.price.round().toString() : '';
      _income.text = next.income > 0 ? next.income.round().toString() : '';
      _debts.text = next.monthlyDebts > 0 ? next.monthlyDebts.round().toString() : '';
      _rate.text = next.ratePct > 0 ? _fmtRate(next.ratePct) : '';
      _tax.text = _fmtRate(next.taxPct);
      _insurance.text = next.insurancePerYear.round().toString();
      _hoa.text = next.hoaPerMonth.round().toString();
      _closing.text = _fmtRate(next.closingPct);
      _moving.text = next.moving.round().toString();
      final avg = _avgForTerm;
      _rateCustom = avg == null || (next.ratePct - avg).abs() > 0.0005;
    });
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  double get _minDown => minDownPct(_in.loan, firstTime: _in.firstTime);

  HomeResult? get _result => (_in.price > 0 && _in.ratePct > 0) ? calcHome(_in) : null;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Home planner'),
        bottom: TabBar(
          controller: _tabs,
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          indicatorPadding: const EdgeInsets.symmetric(vertical: 4),
          tabs: const [Tab(text: 'Plan a purchase'), Tab(text: 'What can I afford'), Tab(text: 'Scenarios')],
        ),
      ),
      body: TabBarView(controller: _tabs, children: [_planTab(), _affordTab(), _scenariosTab()]),
    );
  }

  // ── Pieces shared by the two input tabs ───────────────────────────────────

  Widget _prefillCard() {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: AppTheme.brand.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(16), border: Border.all(color: AppTheme.brand.withValues(alpha: 0.3))),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_prefilled ? 'Filled from your ledger' : 'Start from your ledger', style: const TextStyle(fontWeight: FontWeight.w500)),
          const SizedBox(height: 4),
          Text(
            _prefilled
                ? 'Income is estimated from your Paycheck deposits, so check it against a pay stub. Savings come from your goal.'
                : 'Fills income from your Paycheck deposits and savings from the goal you are saving for the home with. You can edit everything.',
            style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.4),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            key: const ValueKey('prefill'),
            onPressed: _prefillBusy ? null : (_prefilled ? _clearPrefill : _prefill),
            child: _prefillBusy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : Text(_prefilled ? 'Clear these numbers' : 'Prefill from my ledger'),
          ),
          if (_prefilled && _goals.length > 1) ...[
            const SizedBox(height: 12),
            DropdownButtonFormField<int>(
              key: const ValueKey('goal-pick'),
              initialValue: _goalId,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Saving for this home in'),
              dropdownColor: Theme.of(context).colorScheme.surfaceContainerHighest,
              items: [for (final g in _goals) DropdownMenuItem(value: g['id'] as int, child: Text('${g['name']} · ${usd((g['balance'] as num?) ?? 0)}', overflow: TextOverflow.ellipsis))],
              onChanged: (v) => setState(() {
                _goalId = v;
                final saved = _goalBalance;
                if (saved != null) {
                  _downSaved = saved;
                  _downSavedCtrl.text = saved.round().toString();
                }
              }),
            ),
          ],
        ],
      ),
    );
  }

  Widget _rateCard() {
    final avg = _avgForTerm;
    final custom = _rateCustom;
    final noRates = _ratesTried && _avg == null;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: AppTheme.surfaceHigh, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppTheme.fg.withValues(alpha: 0.1))),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Expanded(child: Text('Interest rate', style: TextStyle(fontSize: 12, color: AppTheme.textMuted))),
            if (avg != null) (custom ? AppBadge(label: 'Your rate', color: AppTheme.amber) : AppBadge(label: 'Weekly average', color: AppTheme.green)),
          ]),
          const SizedBox(height: 8),
          Container(
            decoration: BoxDecoration(color: AppTheme.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppTheme.fg.withValues(alpha: 0.1))),
            child: Row(children: [
              IconButton(key: const ValueKey('rate-less'), tooltip: 'Lower the rate', onPressed: () => _stepRate(-0.125), icon: const Icon(Icons.remove_rounded)),
              Expanded(
                child: TextField(
                  key: const ValueKey('rate-field'),
                  controller: _rate,
                  textAlign: TextAlign.center,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
                  decoration: const InputDecoration(border: InputBorder.none, enabledBorder: InputBorder.none, focusedBorder: InputBorder.none, filled: false, hintText: 'e.g. 6.75', suffixText: '%'),
                  onChanged: (v) => setState(() => _rateChanged(double.tryParse(v) ?? 0)),
                ),
              ),
              IconButton(key: const ValueKey('rate-more'), tooltip: 'Raise the rate', onPressed: () => _stepRate(0.125), icon: const Icon(Icons.add_rounded)),
            ]),
          ),
          const SizedBox(height: 8),
          if (avg != null)
            Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
              Expanded(
                child: Text(
                  custom
                      ? 'You changed the rate. The weekly average is ${_fmtRate(avg)}%.'
                      : '${_fmtRate(avg)}% is the ${_in.termYears}-year fixed average from the Freddie Mac survey${_avgAsOf == null ? '' : ', week of ${_weekOf(_avgAsOf!)}'}.${_in.termYears == 20 ? ' The 20-year figure is an estimate between the 30- and 15-year averages.' : ''} Change it to your lender\'s quote any time.',
                  key: const ValueKey('rate-note'),
                  style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.45),
                ),
              ),
              if (custom) ...[
                const SizedBox(width: 8),
                OutlinedButton(
                  key: const ValueKey('use-average'),
                  onPressed: () => setState(() {
                    _useAverage();
                    _snack('Back to the weekly average');
                  }),
                  style: OutlinedButton.styleFrom(minimumSize: const Size(0, 34), padding: const EdgeInsets.symmetric(horizontal: 12), textStyle: const TextStyle(fontSize: 12)),
                  child: const Text('Use weekly average'),
                ),
              ],
            ])
          else
            Text(
              noRates
                  ? 'The weekly average could not be loaded. Enter the rate your lender quoted.'
                  : 'Loading the weekly average. You can also type your lender\'s quote.',
              key: const ValueKey('rate-note'),
              style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.45),
            ),
        ],
      ),
    );
  }

  String _weekOf(String iso) {
    final d = DateTime.tryParse(iso);
    return d == null ? iso : monthDay(d);
  }

  Widget _termAndLoan() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Term', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<int>(
            key: const ValueKey('term-seg'),
            segments: [for (final t in const [30, 20, 15]) ButtonSegment(value: t, label: Text('$t years'))],
            selected: {_in.termYears},
            showSelectedIcon: false,
            onSelectionChanged: (s) => _setTerm(s.first),
          ),
        ),
        const SizedBox(height: 12),
        Text('Loan type', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<LoanType>(
            key: const ValueKey('loan-seg'),
            segments: const [
              ButtonSegment(value: LoanType.conventional, label: Text('Conventional')),
              ButtonSegment(value: LoanType.fha, label: Text('FHA')),
              ButtonSegment(value: LoanType.va, label: Text('VA')),
            ],
            selected: {_in.loan},
            showSelectedIcon: false,
            onSelectionChanged: (s) => setState(() {
              _in = _in.copyWith(loan: s.first);
              final min = minDownPct(s.first, firstTime: _in.firstTime);
              if (_in.downPct < min) _in = _in.copyWith(downPct: min);
            }),
          ),
        ),
      ],
    );
  }

  Widget _numberField(String label, TextEditingController c, ValueChanged<double> on, {String? hint, String? prefix = r'$ ', Key? key, String? suffix}) {
    return TextField(
      key: key,
      controller: c,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      decoration: InputDecoration(labelText: label, hintText: hint, prefixText: prefix, suffixText: suffix),
      onChanged: (v) => setState(() => on(double.tryParse(v) ?? 0)),
    );
  }

  // ── Plan a purchase ───────────────────────────────────────────────────────

  Widget _planTab() {
    final r = _result;
    final goal = _goal;
    final min = _minDown;
    final downValue = _in.downPct.clamp(min, 50.0);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
      children: [
        PaymentHero(inputs: _in, result: r),
        const SizedBox(height: 12),
        _prefillCard(),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(color: AppTheme.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07))),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(spacing: 8, children: [
                FilterChip(
                  key: const ValueKey('first-time'),
                  label: const Text('First-time buyer'),
                  selected: _in.firstTime,
                  onSelected: (v) => setState(() {
                    _in = _in.copyWith(firstTime: v);
                    final m = minDownPct(_in.loan, firstTime: v);
                    if (_in.downPct < m) _in = _in.copyWith(downPct: m);
                  }),
                ),
              ]),
              const SizedBox(height: 16),
              Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                Text('Home price', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
                Text(_in.price > 0 ? usd(_in.price) : '—', key: const ValueKey('price-label'), style: const TextStyle(fontWeight: FontWeight.w600)),
              ]),
              Slider(
                key: const ValueKey('price-slider'),
                value: _in.price.clamp(100000, 1500000),
                min: 100000,
                max: 1500000,
                divisions: 280,
                onChanged: (v) => setState(() {
                  final p = (v / 5000).round() * 5000.0;
                  _in = _in.copyWith(price: p);
                  _price.text = p.round().toString();
                }),
              ),
              _numberField('Home price', _price, (v) => _in = _in.copyWith(price: v), hint: 'e.g. 350000', key: const ValueKey('price-field')),
              const SizedBox(height: 16),
              Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                Text('Down payment', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
                Text(_in.price > 0 ? '${_fmtRate(downValue)}% · ${usd(_in.price * downValue / 100)}' : '${_fmtRate(downValue)}%', key: const ValueKey('down-label'), style: const TextStyle(fontWeight: FontWeight.w600)),
              ]),
              Slider(
                key: const ValueKey('down-slider'),
                value: downValue,
                min: min,
                max: 50,
                divisions: ((50 - min) / 0.5).round(),
                onChanged: (v) => setState(() => _in = _in.copyWith(downPct: (v * 2).round() / 2)),
              ),
              Text(
                downValue < min
                    ? 'Minimum for this loan is ${_fmtRate(min)}%'
                    : _in.loan == LoanType.conventional && downValue < 20
                        ? 'Under 20% down adds mortgage insurance (PMI).'
                        : _in.loan == LoanType.conventional
                            ? '20% or more: no PMI.'
                            : _in.loan == LoanType.fha
                                ? 'FHA loans add an upfront premium and a monthly premium.'
                                : 'VA loans have a one-time funding fee and no monthly insurance.',
                key: const ValueKey('down-note'),
                style: TextStyle(fontSize: 12, color: downValue >= 20 && _in.loan == LoanType.conventional ? AppTheme.green : AppTheme.textMuted),
              ),
              const SizedBox(height: 16),
              _rateCard(),
              _termAndLoan(),
              const SizedBox(height: 16),
              Row(children: [
                Expanded(child: _numberField('Income before tax', _income, (v) => _in = _in.copyWith(income: v), hint: 'per year', key: const ValueKey('income-field'))),
                const SizedBox(width: 12),
                Expanded(child: _numberField('Monthly debts', _debts, (v) => _in = _in.copyWith(monthlyDebts: v), hint: 'per month', key: const ValueKey('debts-field'))),
              ]),
              const SizedBox(height: 8),
              Text('Monthly debts are what you pay each month on cards, loans and the like. MoneyMan does not track those payments, so enter them.', style: TextStyle(fontSize: 12, color: AppTheme.textFaint, height: 1.4)),
              const SizedBox(height: 12),
              OutlinedButton(key: const ValueKey('advanced-toggle'), onPressed: () => setState(() => _advanced = !_advanced), child: Align(alignment: Alignment.centerLeft, child: Text('${_advanced ? 'Hide' : 'Show'} taxes, insurance and fees'))),
              if (_advanced) _advancedFields(),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (r != null) ...[
          FitCard(inputs: _in, result: r),
          CashCard(
            inputs: _in,
            result: r,
            now: _now,
            goalName: goal?['name'] as String?,
            saved: _goalBalance,
            monthlyIntoGoal: _goalMonthly,
            goalTarget: (goal?['target_amount'] as num?)?.toDouble(),
            onSetGoal: goal == null ? null : () => _setGoal(CashCard.roundedTarget(r.cashNeeded)),
          ),
          LoanCard(inputs: _in, result: r, extra: _extra, onExtra: (v) => setState(() => _extra = v), onSchedule: () => _showSchedule(r), now: _now),
          WhatIfCard(inputs: _in, result: r, onApply: (next) {
            _load(next);
            _snack('Applied. Change it back any time.');
          }),
          if (_in.firstTime) const FirstTimeCard(),
        ] else
          PlannerSection(
            title: 'Nothing to calculate yet',
            child: Text('Enter a home price and an interest rate, or start from your ledger. You will see the monthly payment, the cash you need, and how it fits your income.',
                style: TextStyle(color: AppTheme.textMuted, height: 1.45, fontSize: 14)),
          ),
        const PlannerFinePrint('Estimates only, not a loan offer. Rates, taxes, insurance and fees vary by lender and location.'),
      ],
    );
  }

  Widget _advancedFields() {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Expanded(child: _numberField('Property tax %', _tax, (v) => _in = _in.copyWith(taxPct: v), prefix: null, key: const ValueKey('tax-field'))),
            const SizedBox(width: 12),
            Expanded(child: _numberField('Insurance / yr', _insurance, (v) => _in = _in.copyWith(insurancePerYear: v), key: const ValueKey('insurance-field'))),
          ]),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: _numberField('HOA / month', _hoa, (v) => _in = _in.copyWith(hoaPerMonth: v), key: const ValueKey('hoa-field'))),
            const SizedBox(width: 12),
            Expanded(child: _numberField('Closing costs %', _closing, (v) => _in = _in.copyWith(closingPct: v), prefix: null, key: const ValueKey('closing-field'))),
          ]),
          const SizedBox(height: 12),
          _numberField('Moving and setup', _moving, (v) => _in = _in.copyWith(moving: v), key: const ValueKey('moving-field')),
          const SizedBox(height: 12),
          DropdownButtonFormField<CreditBand>(
            key: const ValueKey('credit-field'),
            initialValue: _in.credit,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Credit score'),
            dropdownColor: Theme.of(context).colorScheme.surfaceContainerHighest,
            items: [for (final b in CreditBand.values) DropdownMenuItem(value: b, child: Text(b.label))],
            onChanged: (v) => setState(() => _in = _in.copyWith(credit: v)),
          ),
          const SizedBox(height: 8),
          Text('Property tax defaults to 1.25% of the price, a common national figure. Credit score only changes the PMI estimate.', style: TextStyle(fontSize: 12, color: AppTheme.textFaint, height: 1.4)),
        ],
      ),
    );
  }

  void _showSchedule(HomeResult r) {
    final a = amortize(r.loan, _in.ratePct, _in.termYears, extra: _extra, price: _in.price);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.8,
        builder: (ctx, scroll) => ListView(
          controller: scroll,
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
          children: [
            const Text('Year by year', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Text('${usd(r.loan)} at ${_fmtRate(_in.ratePct)}% for ${_in.termYears} years${_extra > 0 ? ', with +\$${_extra.toInt()} extra a month' : ''}.', style: TextStyle(color: AppTheme.textMuted, fontSize: 14)),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(child: Text('Year', style: TextStyle(fontSize: 11, color: AppTheme.textFaint))),
              Expanded(child: Text('Interest', textAlign: TextAlign.right, style: TextStyle(fontSize: 11, color: AppTheme.textFaint))),
              Expanded(child: Text('Principal', textAlign: TextAlign.right, style: TextStyle(fontSize: 11, color: AppTheme.textFaint))),
              Expanded(child: Text('Balance', textAlign: TextAlign.right, style: TextStyle(fontSize: 11, color: AppTheme.textFaint))),
            ]),
            const Divider(),
            for (var i = 1; i < a.years.length; i++)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(children: [
                  Expanded(child: Text('${a.years[i].year}')),
                  Expanded(child: Text(usd(a.years[i].interestToDate - a.years[i - 1].interestToDate), textAlign: TextAlign.right)),
                  // the balance falls by exactly the principal paid that year
                  Expanded(child: Text(usd(a.years[i - 1].balance - a.years[i].balance), textAlign: TextAlign.right)),
                  Expanded(child: Text(usd(a.years[i].balance), textAlign: TextAlign.right)),
                ]),
              ),
          ],
        ),
      ),
    );
  }

  // ── What can I afford ─────────────────────────────────────────────────────

  Widget _affordTab() {
    final levels = affordLevels(_in, _downSaved);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
      children: [
        _prefillCard(),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(color: AppTheme.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07))),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Tell MoneyMan what you earn, owe and have saved. It works backward to the price range that fits.', style: TextStyle(color: AppTheme.textMuted, fontSize: 14, height: 1.4)),
              const SizedBox(height: 12),
              Wrap(spacing: 8, children: [
                FilterChip(
                  key: const ValueKey('first-time-afford'),
                  label: const Text('First-time buyer'),
                  selected: _in.firstTime,
                  onSelected: (v) => setState(() => _in = _in.copyWith(firstTime: v)),
                ),
              ]),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(child: _numberField('Income before tax', _income, (v) => _in = _in.copyWith(income: v), hint: 'per year', key: const ValueKey('afford-income'))),
                const SizedBox(width: 12),
                Expanded(child: _numberField('Monthly debts', _debts, (v) => _in = _in.copyWith(monthlyDebts: v), hint: 'per month', key: const ValueKey('afford-debts'))),
              ]),
              const SizedBox(height: 12),
              _numberField('Down payment saved', _downSavedCtrl, (v) => _downSaved = v, hint: '0', key: const ValueKey('afford-down')),
              const SizedBox(height: 16),
              _rateCard(),
              _termAndLoan(),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (_in.income <= 0)
          PlannerSection(title: 'Add your income first', child: Text('Enter what you earn before tax, or tap Prefill above. MoneyMan then works out the price range that fits.', style: TextStyle(color: AppTheme.textMuted, height: 1.45, fontSize: 14)))
        else if (_in.ratePct <= 0)
          PlannerSection(title: 'Add an interest rate', child: Text('Enter a rate above, or wait for the weekly average to load.', style: TextStyle(color: AppTheme.textMuted, height: 1.45, fontSize: 14)))
        else
          AffordCard(
            levels: levels,
            onPlan: (l) {
              final price = AffordCard.roundedPrice(l.price);
              setState(() {
                _in = _in.copyWith(price: price, downPct: (_downSaved / price * 100).clamp(_minDown, 50.0));
                _price.text = price.round().toString();
              });
              _tabs.animateTo(0);
              _snack('Price copied to Plan a purchase.');
            },
          ),
        const PlannerFinePrint('Estimates only, not a loan offer.'),
      ],
    );
  }

  // ── Scenarios ─────────────────────────────────────────────────────────────

  Widget _scenariosTab() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
      children: [
        Row(children: [
          Expanded(child: Text('Saved scenarios · ${_scenarios.length}', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: AppTheme.textFaint))),
          OutlinedButton(key: const ValueKey('save-scenario'), onPressed: _saveScenario, child: const Text('+ Save current')),
        ]),
        const SizedBox(height: 12),
        if (_scenarios.isEmpty)
          PlannerSection(title: 'No scenarios yet', child: Text('Save a version of your plan from Plan a purchase, then compare a few side by side here. Scenarios are private to you.', style: TextStyle(color: AppTheme.textMuted, height: 1.45, fontSize: 14)))
        else ...[
          _compareTable(),
          const SizedBox(height: 12),
          for (final s in _scenarios)
            Container(
              key: ValueKey('scenario-${s['id']}'),
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: AppTheme.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07))),
              child: Row(children: [
                Expanded(child: Text(s['name'] as String, style: const TextStyle(fontWeight: FontWeight.w500), overflow: TextOverflow.ellipsis)),
                TextButton(key: ValueKey('open-scenario-${s['id']}'), onPressed: () => _openScenario(s), child: const Text('Open')),
                TextButton(key: ValueKey('remove-scenario-${s['id']}'), onPressed: () => _deleteScenario(s), child: const Text('Remove')),
              ]),
            ),
        ],
      ],
    );
  }

  Widget _compareTable() {
    final rows = <(String, String Function(HomeInputs, HomeResult?))>[
      ('Price', (i, r) => usd(i.price)),
      ('Down', (i, r) => '${_fmtRate(i.downPct)}%'),
      ('Rate', (i, r) => '${_fmtRate(i.ratePct)}%'),
      ('Loan', (i, r) => switch (i.loan) { LoanType.conventional => 'Conv.', LoanType.fha => 'FHA', LoanType.va => 'VA' }),
      ('Monthly', (i, r) => r == null ? '—' : usd(r.housing)),
      ('Cash needed', (i, r) => r == null ? '—' : usd(r.cashNeeded)),
    ];
    final cols = [
      for (final s in _scenarios.take(4))
        (name: s['name'] as String, inputs: HomeInputs.fromJson(Map<String, dynamic>.from(s['data'] as Map))),
    ];
    HomeResult? calc(HomeInputs i) => (i.price > 0 && i.ratePct > 0) ? calcHome(i) : null;
    return Container(
      key: const ValueKey('compare-table'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: AppTheme.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07))),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DataTable(
          columnSpacing: 22,
          headingRowHeight: 38,
          dataRowMinHeight: 34,
          dataRowMaxHeight: 38,
          columns: [const DataColumn(label: Text('')), for (final c in cols) DataColumn(label: Text(c.name, style: const TextStyle(fontSize: 12))) ],
          rows: [
            for (final row in rows)
              DataRow(cells: [
                DataCell(Text(row.$1, style: TextStyle(color: AppTheme.textMuted, fontSize: 12))),
                for (final c in cols) DataCell(Text(row.$2(c.inputs, calc(c.inputs)), style: TextStyle(fontSize: 12, fontWeight: row.$1 == 'Monthly' ? FontWeight.w600 : FontWeight.w400))),
              ]),
          ],
        ),
      ),
    );
  }
}

/// Asks for a scenario name. Owns its controller so it is disposed only once the dialog is gone.
class _NameDialog extends StatefulWidget {
  final String initial;
  const _NameDialog({required this.initial});

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final TextEditingController _ctrl = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Name this scenario'),
      content: TextField(key: const ValueKey('scenario-name'), controller: _ctrl, autofocus: true, maxLength: 60, decoration: const InputDecoration(labelText: 'Name')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(key: const ValueKey('scenario-save'), onPressed: () => Navigator.pop(context, _ctrl.text), child: const Text('Save')),
      ],
    );
  }
}
