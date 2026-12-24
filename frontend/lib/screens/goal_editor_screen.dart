/// Creates or edits a goal (a bucket): its name, an optional target and date, an icon and colour, and the rules that route deposits into
/// it, each of which can be tied to one of the ledger's income sources (v0.11.0). Replaces the old "New Bucket" screen and the edit dialog.
library;

import 'package:flutter/material.dart';
import 'package:frontend/core/account_type.dart';
import 'package:frontend/core/goal_style.dart';
import 'package:frontend/core/money.dart';
import 'package:frontend/core/routing_rules.dart';
import 'package:frontend/core/rule_draft.dart';
import 'package:frontend/core/error_text.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/goal/income_source_sheet.dart';
import 'package:frontend/widgets/skeleton.dart';

class GoalEditorScreen extends StatefulWidget {
  /// The bucket to edit (the server's JSON), or null to create a new one.
  final Map<String, dynamic>? bucket;
  final ApiService? api;
  const GoalEditorScreen({super.key, this.bucket, this.api});

  @override
  State<GoalEditorScreen> createState() => _GoalEditorScreenState();
}

class _GoalEditorScreenState extends State<GoalEditorScreen> {
  late final ApiService _api = widget.api ?? ApiService();
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _target = TextEditingController();
  final _balance = TextEditingController();
  final _legacyMax = TextEditingController();
  final Map<String, TextEditingController> _seeds = {};

  DateTime? _targetDate;
  String? _icon;
  String? _color;
  bool _stopAtTarget = true;
  final List<RuleDraft> _rules = [];
  // Retirement goal (v0.13.4): its balance is the live total of the accounts linked here, not money routed in by rules.
  late bool _retirement = widget.bucket?['kind'] == 'retirement';
  final Set<String> _linked = {};
  final Map<String, TextEditingController> _counted = {};

  List<dynamic> _accounts = [];
  List<dynamic> _buckets = [];
  List<dynamic> _sources = [];
  List<dynamic> _incomeCategories = [];
  bool _loading = true;
  bool _saving = false;

  bool get _editing => widget.bucket != null;
  int? get _id => widget.bucket?['id'] as int?;

  @override
  void initState() {
    super.initState();
    final b = widget.bucket;
    if (b != null) {
      _name.text = b['name'] as String? ?? '';
      final target = (b['target_amount'] as num?)?.toDouble();
      final cap = (b['max_limit'] as num?)?.toDouble();
      if (target != null) _target.text = _plain(target);
      _stopAtTarget =
          target != null && cap != null && (cap - target).abs() < 0.005;
      if (target == null && cap != null) _legacyMax.text = _plain(cap);
      _targetDate = DateTime.tryParse(b['target_date'] as String? ?? '');
      _icon = b['icon'] as String?;
      _color = b['color'] as String?;
      _balance.text = ((b['balance'] as num?)?.toDouble() ?? 0).toStringAsFixed(
        2,
      );
      for (final a in (b['allocations'] as List<dynamic>? ?? [])) {
        _rules.add(
          RuleDraft.fromAllocation(Map<String, dynamic>.from(a as Map)),
        );
      }
      for (final l in (b['linked_accounts'] as List<dynamic>? ?? [])) {
        final name = l['account_name'] as String;
        _linked.add(name);
        final counted = (l['counted_amount'] as num?)?.toDouble();
        if (counted != null)
          _counted[name] = TextEditingController(text: _plain(counted));
      }
    }
    _load();
  }

  static String _plain(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2);

  @override
  void dispose() {
    _name.dispose();
    _target.dispose();
    _balance.dispose();
    _legacyMax.dispose();
    for (final c in _seeds.values) {
      c.dispose();
    }
    for (final r in _rules) {
      r.dispose();
    }
    for (final c in _counted.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final results = await Future.wait([
        _api.getAccounts(),
        _api.getBuckets(),
        _api.getIncomeSources(),
        _api.getCategories(kind: 'income'),
      ]);
      if (!mounted) return;
      setState(() {
        _accounts = results[0].where((a) => a['is_liability'] != true).toList();
        _buckets = results[1];
        _sources = results[2];
        _incomeCategories = results[3];
        if (!_retirement && _rules.isEmpty && _accounts.isNotEmpty) {
          _rules.add(
            RuleDraft(account: _accounts.first['name'] as String, text: '10'),
          );
        }
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      _snack('Could not load your accounts: ${_message(e)}');
    }
  }

  String _message(Object e) => errorText(e);

  void _snack(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  // ── Data the rules need ───────────────────────────────────────────────────

  Map<String, dynamic>? _sourceById(int? id) {
    for (final s in _sources) {
      if (s['id'] == id) return Map<String, dynamic>.from(s as Map);
    }
    return null;
  }

  /// The percentage rules of every other goal, by account, for the 100% check. Archived goals count: the server counts every rule.
  Map<String, List<PercentRow>> get _othersByAccount {
    final out = <String, List<PercentRow>>{};
    for (final b in _buckets) {
      if (b['id'] == _id) continue;
      for (final a in (b['allocations'] as List<dynamic>? ?? [])) {
        final pct = (a['percentage'] as num?)?.toInt();
        if (pct == null) continue;
        (out[a['account_name'] as String] ??= []).add((
          sourceId: (a['income_source_id'] as num?)?.toInt(),
          pct: pct,
        ));
      }
    }
    return out;
  }

  int _availableFor(RuleDraft rule) {
    final account = rule.account;
    if (account == null) return 100;
    final others = <PercentRow>[
      ...(_othersByAccount[account] ?? const []),
      for (final r in _rules)
        if (!identical(r, rule) && r.account == account) r.percentRow,
    ];
    return percentAvailable(others, rule.sourceId);
  }

  // ── Starting balances (new goals only) ────────────────────────────────────

  List<String> get _linkedAccounts {
    final seen = <String>{};
    return [
      for (final r in _rules)
        if (r.account != null && seen.add(r.account!)) r.account!,
    ];
  }

  TextEditingController _seedCtrl(String account) =>
      _seeds.putIfAbsent(account, () => TextEditingController());

  double _balanceOf(String account) {
    for (final a in _accounts) {
      if (a['name'] == account) return (a['balance'] as num).toDouble();
    }
    return 0;
  }

  /// What is still free to earmark from [account]: its balance minus what other goals already earmark.
  double _availableEarmark(String account) {
    var used = 0.0;
    for (final b in _buckets) {
      for (final s in (b['seeds'] as List<dynamic>? ?? [])) {
        if (s['account_name'] == account)
          used += (s['amount'] as num?)?.toDouble() ?? 0;
      }
    }
    final left = _balanceOf(account) - used;
    return left > 0 ? left : 0;
  }

  String? _seedProblem() {
    for (final account in _linkedAccounts) {
      final text = _seeds[account]?.text.trim() ?? '';
      if (text.isEmpty) continue;
      final amount = double.tryParse(text);
      if (amount == null || amount < 0)
        return 'Starting balance for $account must be a positive number.';
      if (amount > _availableEarmark(account) + 0.005) {
        return 'Starting balance for $account is more than is available (${usd2(_availableEarmark(account))}).';
      }
    }
    return null;
  }

  // ── Saving ────────────────────────────────────────────────────────────────

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    if (_retirement) return _saveRetirement();
    final problem =
        rulesProblem(_rules, _othersByAccount) ??
        (_editing ? null : _seedProblem());
    if (problem != null) {
      _snack(problem);
      return;
    }
    final target = double.tryParse(_target.text.trim());
    final legacy = double.tryParse(_legacyMax.text.trim());
    // "Stop routing at target" is the old max limit set to the target, so deposits pause once the goal is full.
    final double? cap = target != null
        ? (_stopAtTarget ? target : null)
        : (legacy != null && legacy > 0 ? legacy : null);
    final allocations = _rules.map((r) => r.toJson()).toList();

    setState(() => _saving = true);
    try {
      if (_editing) {
        final newName = _name.text.trim();
        await _api.updateBucket(
          _id!,
          allocations,
          balance: double.tryParse(_balance.text.trim()),
          maxLimit: cap,
          includeMaxLimit: true,
          name: newName == widget.bucket!['name'] ? null : newName,
          goal: {
            'target_amount': target,
            'target_date': _targetDate == null ? null : isoDate(_targetDate!),
            'icon': _icon,
            'color': _color,
          },
        );
      } else {
        final seeds = <Map<String, dynamic>>[];
        for (final account in _linkedAccounts) {
          final amount = double.tryParse(_seeds[account]?.text.trim() ?? '');
          if (amount != null && amount > 0)
            seeds.add({'account_name': account, 'amount': amount});
        }
        await _api.createBucket({
          'name': _name.text.trim(),
          'is_split_routing': _linkedAccounts.length > 1,
          'global_weight': 0,
          'allocations': allocations,
          if (seeds.isNotEmpty) 'seeds': seeds,
          'max_limit': ?cap,
          'target_amount': ?target,
          if (_targetDate != null) 'target_date': isoDate(_targetDate!),
          'icon': ?_icon,
          'color': ?_color,
        });
      }
      if (!mounted) return;
      _snack(_editing ? 'Goal updated.' : 'Goal created.');
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      _snack('Could not save: ${_message(e)}');
    }
  }

  /// A retirement goal: the accounts it totals (each whole, or only the amount typed) and the usual name, target, colour and icon.
  Future<void> _saveRetirement() async {
    if (_linked.isEmpty) {
      _snack('Choose at least one account for this retirement goal.');
      return;
    }
    final links = <Map<String, dynamic>>[
      for (final name in _linked)
        {
          'account_name': name,
          'counted_amount': double.tryParse(_counted[name]?.text.trim() ?? ''),
        },
    ];
    final target = double.tryParse(_target.text.trim());
    setState(() => _saving = true);
    try {
      if (_editing) {
        final newName = _name.text.trim();
        await _api.updateBucket(
          _id!,
          const [],
          linkedAccounts: links,
          name: newName == widget.bucket!['name'] ? null : newName,
          goal: {
            'target_amount': target,
            'target_date': _targetDate == null ? null : isoDate(_targetDate!),
            'icon': _icon,
            'color': _color,
          },
        );
      } else {
        await _api.createBucket({
          'name': _name.text.trim(),
          'kind': 'retirement',
          'is_split_routing': false,
          'global_weight': 0,
          'linked_accounts': links,
          'target_amount': ?target,
          if (_targetDate != null) 'target_date': isoDate(_targetDate!),
          'icon': ?_icon,
          'color': ?_color,
        });
      }
      if (!mounted) return;
      _snack(_editing ? 'Goal updated.' : 'Goal created.');
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      _snack('Could not save: ${_message(e)}');
    }
  }

  // ── Actions ───────────────────────────────────────────────────────────────

  Future<void> _pickTargetDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _targetDate ?? now.add(const Duration(days: 365)),
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 40),
      helpText: 'When do you want to reach it?',
    );
    if (picked != null) setState(() => _targetDate = picked);
  }

  Future<void> _addIncomeSource() async {
    final created = await showIncomeSourceSheet(
      context,
      accounts: _accounts,
      incomeCategories: _incomeCategories,
      api: _api,
    );
    if (created == null || !mounted) return;
    setState(() {
      _sources = [..._sources, created];
      // The new income is most likely what the rule being edited is for: point the last rule at it if that rule has no income yet.
      final last = _rules.isEmpty ? null : _rules.last;
      if (last != null && last.sourceId == null) {
        last.sourceId = created['id'] as int;
        last.account = created['account_name'] as String;
      }
    });
  }

  void _addRule() {
    setState(() {
      final first = _accounts.isEmpty
          ? null
          : _accounts.first['name'] as String;
      _rules.add(
        RuleDraft(
          account: _rules.isNotEmpty ? _rules.last.account : first,
          text: '5',
        ),
      );
    });
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_editing ? 'Edit ${widget.bucket!['name']}' : 'New goal'),
      ),
      body: _loading
          ? const SkeletonFormRows(count: 5, padding: EdgeInsets.all(24))
          : Form(
              key: _formKey,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
                children: [
                  Text(
                    _editing
                        ? 'Change the goal and which income feeds it.'
                        : 'Name it, set a target if you have one, and choose which income feeds it.',
                    style: TextStyle(
                      color: AppTheme.textMuted,
                      fontSize: 14,
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 20),
                  TextFormField(
                    key: const ValueKey('goal-name'),
                    controller: _name,
                    textCapitalization: TextCapitalization.words,
                    decoration: const InputDecoration(
                      labelText: 'Goal name',
                      hintText:
                          'e.g., Travel, Emergency Fund, Home Downpayment',
                      prefixIcon: Icon(Icons.label_important_outline_rounded),
                    ),
                    validator: (v) => v == null || v.trim().isEmpty
                        ? 'Name is required'
                        : null,
                  ),
                  if (!_editing)
                    SwitchListTile(
                      key: const ValueKey('goal-retirement'),
                      contentPadding: EdgeInsets.zero,
                      value: _retirement,
                      onChanged: (v) => setState(() => _retirement = v),
                      title: const Text('Retirement goal'),
                      subtitle: Text(
                        'Adds up the accounts you link (401k, IRAs). Nothing is routed in and nothing is taken out.',
                        style: TextStyle(
                          fontSize: 12,
                          color: AppTheme.textMuted,
                        ),
                      ),
                    ),
                  const SizedBox(height: 24),
                  _sectionTitle(
                    'Goal',
                    'Optional. A target lets MoneyMan show whether you are on pace.',
                  ),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: TextFormField(
                          key: const ValueKey('goal-target'),
                          controller: _target,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          onChanged: (_) => setState(() {}),
                          decoration: const InputDecoration(
                            labelText: 'Target amount',
                            prefixText: r'$ ',
                          ),
                          validator: (v) {
                            if (v == null || v.trim().isEmpty) return null;
                            final n = double.tryParse(v.trim());
                            return (n == null || n <= 0)
                                ? 'Enter an amount above zero'
                                : null;
                          },
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: InkWell(
                          key: const ValueKey('goal-date'),
                          onTap: _pickTargetDate,
                          borderRadius: BorderRadius.circular(12),
                          child: InputDecorator(
                            decoration: InputDecoration(
                              labelText: 'Target date',
                              suffixIcon: _targetDate == null
                                  ? const Icon(
                                      Icons.calendar_today_outlined,
                                      size: 18,
                                    )
                                  : IconButton(
                                      tooltip: 'Clear the date',
                                      icon: const Icon(
                                        Icons.close_rounded,
                                        size: 18,
                                      ),
                                      onPressed: () =>
                                          setState(() => _targetDate = null),
                                    ),
                            ),
                            child: Text(
                              _targetDate == null
                                  ? 'None'
                                  : monthYear(_targetDate!),
                              style: TextStyle(
                                color: _targetDate == null
                                    ? AppTheme.textFaint
                                    : AppTheme.text,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (_retirement)
                    ...[]
                  else if (_target.text.trim().isNotEmpty) ...[
                    const SizedBox(height: 8),
                    SwitchListTile(
                      key: const ValueKey('goal-stop'),
                      contentPadding: EdgeInsets.zero,
                      value: _stopAtTarget,
                      onChanged: (v) => setState(() => _stopAtTarget = v),
                      title: const Text('Stop adding at target'),
                      subtitle: Text(
                        'Deposits skip this goal once it is full, and resume if the balance drops.',
                        style: TextStyle(
                          fontSize: 12,
                          color: AppTheme.textMuted,
                        ),
                      ),
                    ),
                  ] else if (_legacyMax.text.isNotEmpty ||
                      (_editing && widget.bucket!['max_limit'] != null)) ...[
                    const SizedBox(height: 12),
                    TextFormField(
                      key: const ValueKey('goal-legacy-max'),
                      controller: _legacyMax,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Max limit',
                        helperText:
                            'Pause contributions once the balance hits this. Clear it to remove the limit.',
                        prefixText: r'$ ',
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  _iconAndColor(),
                  if (_editing && !_retirement) ...[
                    const SizedBox(height: 20),
                    TextFormField(
                      key: const ValueKey('goal-balance'),
                      controller: _balance,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                        signed: true,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Balance',
                        helperText:
                            'Changing this is recorded in the goal\'s history as a manual edit.',
                        prefixText: r'$ ',
                      ),
                    ),
                  ],
                  const SizedBox(height: 28),
                  if (_retirement)
                    ..._retirementSection()
                  else ...[
                    _sectionTitle(
                      'Where the money comes from',
                      'Each rule sends a share of a deposit to this goal.',
                    ),
                    for (var i = 0; i < _rules.length; i++) _ruleCard(i),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton.icon(
                          key: const ValueKey('goal-add-rule'),
                          onPressed: _addRule,
                          icon: const Icon(Icons.add_rounded, size: 18),
                          label: const Text('Add a rule'),
                        ),
                        OutlinedButton.icon(
                          key: const ValueKey('goal-add-source'),
                          onPressed: _addIncomeSource,
                          icon: const Icon(Icons.bolt_rounded, size: 18),
                          label: const Text('New income source'),
                        ),
                      ],
                    ),
                    if (!_editing) ..._seedSection(),
                  ],
                  const SizedBox(height: 28),
                  FilledButton(
                    key: const ValueKey('goal-save'),
                    onPressed: _saving ? null : _save,
                    child: _saving
                        ? SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: AppTheme.onBrand,
                            ),
                          )
                        : Text(_editing ? 'Save changes' : 'Create goal'),
                  ),
                ],
              ),
            ),
    );
  }

  List<Widget> _retirementSection() => [
    _sectionTitle(
      'Accounts it adds up',
      'The goal shows the total of the accounts you tick, and keeps up as their balances change. To count only part of an account, type that amount.',
    ),
    for (final a in _accounts)
      Builder(
        builder: (context) {
          final name = a['name'] as String;
          final on = _linked.contains(name);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CheckboxListTile(
                key: ValueKey('link-$name'),
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: on,
                onChanged: (v) => setState(
                  () => v == true ? _linked.add(name) : _linked.remove(name),
                ),
                title: Text(name),
                subtitle: Text(
                  '${accountTypeLabel(a['type'] as String?)}  ·  ${usd2((a['balance'] as num?) ?? 0)}',
                  style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                ),
              ),
              if (on)
                Padding(
                  padding: const EdgeInsets.only(left: 40, bottom: 8),
                  child: TextField(
                    key: ValueKey('counted-$name'),
                    controller: _counted.putIfAbsent(
                      name,
                      () => TextEditingController(),
                    ),
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Count only (optional)',
                      hintText: 'The whole balance',
                      prefixText: r'$ ',
                    ),
                  ),
                ),
            ],
          );
        },
      ),
  ];

  Widget _sectionTitle(String title, String hint) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 2),
        Text(
          hint,
          style: TextStyle(
            fontSize: 12,
            color: AppTheme.textMuted,
            height: 1.35,
          ),
        ),
      ],
    ),
  );

  Widget _iconAndColor() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Colour',
          style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          children: [
            for (final key in kGoalColorKeys)
              GestureDetector(
                key: ValueKey('color-$key'),
                onTap: () =>
                    setState(() => _color = _color == key ? null : key),
                child: Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: goalColorForKey(key),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: _color == key ? AppTheme.text : Colors.transparent,
                      width: 2.5,
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          'Icon',
          style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final e in kGoalIcons.entries)
              InkWell(
                key: ValueKey('icon-${e.key}'),
                onTap: () =>
                    setState(() => _icon = _icon == e.key ? null : e.key),
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: _icon == e.key
                        ? AppTheme.brand.withValues(alpha: 0.18)
                        : AppTheme.surfaceHigh,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: _icon == e.key
                          ? AppTheme.brand.withValues(alpha: 0.6)
                          : AppTheme.fg.withValues(alpha: 0.1),
                    ),
                  ),
                  child: Icon(
                    e.value,
                    size: 20,
                    color: _icon == e.key ? AppTheme.text : AppTheme.textMuted,
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _ruleCard(int index) {
    final rule = _rules[index];
    final source = _sourceById(rule.sourceId);
    final available = rule.fixed ? null : _availableFor(rule);
    return Container(
      key: ValueKey('rule-$index'),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Rule ${index + 1}',
                  style: const TextStyle(fontWeight: FontWeight.w500),
                ),
              ),
              if (_rules.length > 1)
                IconButton(
                  key: ValueKey('rule-remove-$index'),
                  tooltip: 'Remove this rule',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    Icons.delete_outline_rounded,
                    size: 20,
                    color: AppTheme.textMuted,
                  ),
                  onPressed: () =>
                      setState(() => _rules.removeAt(index).dispose()),
                ),
            ],
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<int?>(
            key: ValueKey('rule-income-$index-${rule.sourceId}'),
            initialValue: rule.sourceId,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Which income'),
            dropdownColor: Theme.of(
              context,
            ).colorScheme.surfaceContainerHighest,
            items: [
              const DropdownMenuItem<int?>(
                value: null,
                child: Text('Every deposit into an account'),
              ),
              for (final s in _sources)
                DropdownMenuItem<int?>(
                  value: s['id'] as int,
                  child: Text(
                    '${s['name']} · ${s['account_name']}',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: (v) => setState(() {
              rule.sourceId = v;
              final s = _sourceById(v);
              if (s != null) rule.account = s['account_name'] as String;
            }),
          ),
          const SizedBox(height: 12),
          if (source == null)
            DropdownButtonFormField<String>(
              key: ValueKey('rule-account-$index'),
              initialValue: rule.account,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Account'),
              dropdownColor: Theme.of(
                context,
              ).colorScheme.surfaceContainerHighest,
              items: [
                for (final a in _accounts)
                  DropdownMenuItem(
                    value: a['name'] as String,
                    child: Text(
                      a['name'] as String,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: (v) => setState(() => rule.account = v),
            )
          else
            Text(
              'Arrives in ${source['account_name']}',
              style: TextStyle(fontSize: 14, color: AppTheme.textMuted),
            ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SegmentedButton<bool>(
                key: ValueKey('rule-kind-$index'),
                segments: const [
                  ButtonSegment(value: false, label: Text('%')),
                  ButtonSegment(value: true, label: Text(r'$')),
                ],
                selected: {rule.fixed},
                showSelectedIcon: false,
                onSelectionChanged: (s) => setState(() => rule.fixed = s.first),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  key: ValueKey('rule-value-$index'),
                  controller: rule.value,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    labelText: rule.fixed
                        ? 'Dollars per deposit'
                        : 'Percent of each deposit',
                    errorText: rule.value.text.isEmpty ? null : rule.problem,
                  ),
                ),
              ),
            ],
          ),
          if (available != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                available >= rule.percent
                    ? 'Up to $available% available for this income.'
                    : 'Only $available% is available for this income.',
                key: ValueKey('rule-hint-$index'),
                style: TextStyle(
                  fontSize: 12,
                  color: available >= rule.percent
                      ? AppTheme.textFaint
                      : AppTheme.red,
                ),
              ),
            ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Icon(
                Icons.date_range_outlined,
                size: 14,
                color: AppTheme.textFaint,
              ),
              _DateChip(
                label:
                    'From: ${rule.start == null ? 'Any' : monthYear(rule.start!)}',
                set: rule.start != null,
                onTap: () async => _pickRuleDate(rule, true),
                onClear: rule.start == null
                    ? null
                    : () => setState(() => rule.start = null),
              ),
              _DateChip(
                label: 'To: ${rule.end == null ? 'Any' : monthYear(rule.end!)}',
                set: rule.end != null,
                onTap: () async => _pickRuleDate(rule, false),
                onClear: rule.end == null
                    ? null
                    : () => setState(() => rule.end = null),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _pickRuleDate(RuleDraft rule, bool start) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: (start ? rule.start : rule.end) ?? DateTime.now(),
      firstDate: DateTime(2020),
      lastDate: DateTime(2040),
    );
    if (picked == null) return;
    setState(() => start ? rule.start = picked : rule.end = picked);
  }

  List<Widget> _seedSection() {
    final accounts = _linkedAccounts;
    if (accounts.isEmpty) return const [];
    return [
      const SizedBox(height: 28),
      _sectionTitle(
        'Starting balance (optional)',
        'Earmark money already sitting in a linked account. Capped at what the account holds.',
      ),
      for (final account in accounts)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextFormField(
                key: ValueKey('seed-$account'),
                controller: _seedCtrl(account),
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: accounts.length > 1
                      ? 'From $account'
                      : 'Starting balance',
                  hintText: '0.00',
                  prefixText: r'$ ',
                  helperText:
                      'Available to earmark: ${usd2(_availableEarmark(account))}${accounts.length == 1 ? '  ·  $account' : ''}',
                ),
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: ValueKey('seed-use-$account'),
                  onPressed: _availableEarmark(account) <= 0
                      ? null
                      : () => setState(
                          () => _seedCtrl(account).text = _availableEarmark(
                            account,
                          ).toStringAsFixed(2),
                        ),
                  icon: const Icon(
                    Icons.account_balance_wallet_outlined,
                    size: 16,
                  ),
                  label: Text(
                    _availableEarmark(account) + 0.005 < _balanceOf(account)
                        ? 'Use available balance (${usd2(_availableEarmark(account))})'
                        : 'Use account balance (${usd2(_balanceOf(account))})',
                  ),
                ),
              ),
            ],
          ),
        ),
    ];
  }
}

class _DateChip extends StatelessWidget {
  final String label;
  final bool set;
  final VoidCallback onTap;
  final VoidCallback? onClear;
  const _DateChip({
    required this.label,
    required this.set,
    required this.onTap,
    this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    return InputChip(
      label: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          color: set ? AppTheme.text : AppTheme.textMuted,
        ),
      ),
      onPressed: onTap,
      onDeleted: onClear,
      visualDensity: VisualDensity.compact,
    );
  }
}
