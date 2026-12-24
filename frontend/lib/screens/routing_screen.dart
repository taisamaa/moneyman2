/// Routing (v0.11.0, replaces the Map tab): how each income is split between goals, what that adds up to per month, what to fix when a goal
/// is short, and a flow diagram of it all. Nothing here moves money at the bank; rules decide how a recorded deposit is shared between goals.
library;

import 'package:flutter/material.dart';
import 'package:frontend/core/bucket_payload.dart';
import 'package:frontend/core/flow_layout.dart';
import 'package:frontend/core/goal_style.dart';
import 'package:frontend/core/money.dart';
import 'package:frontend/core/routing_rules.dart';
import 'package:frontend/core/error_text.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/bucket_detail_screen.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/app_badge.dart';
import 'package:frontend/widgets/app_card.dart';
import 'package:frontend/widgets/donut_ring.dart';
import 'package:frontend/widgets/goal/income_source_sheet.dart';
import 'package:frontend/widgets/goal/paycheck_details.dart';
import 'package:frontend/widgets/routing/flow_diagram.dart';

class RoutingScreen extends StatefulWidget {
  final ApiService? api;

  /// True when this is the "Income flow" view inside the Goals tab: no app bar, and [onChanged] is called after a change here (a rule
  /// edited, a shortfall fixed, an income added) so the Goals view beside it can refresh.
  final bool embedded;
  final VoidCallback? onChanged;
  const RoutingScreen({super.key, this.api, this.embedded = false, this.onChanged});

  @override
  State<RoutingScreen> createState() => _RoutingScreenState();
}

class _RoutingScreenState extends State<RoutingScreen> {
  late final ApiService _api = widget.api ?? ApiService();
  Map<String, dynamic>? _routing;
  List<dynamic> _buckets = [];
  List<dynamic> _accounts = [];
  List<dynamic> _incomeCategories = [];
  bool _loading = true;
  bool _failed = false;
  bool _busy = false;
  String _tab = 'income';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool quiet = false}) async {
    if (!quiet) setState(() => _loading = true);
    try {
      final results = await Future.wait([_api.getRouting(), _api.getBuckets(), _api.getAccounts(), _api.getCategories(kind: 'income')]);
      if (!mounted) return;
      setState(() {
        _routing = results[0] as Map<String, dynamic>;
        _buckets = results[1] as List<dynamic>;
        _accounts = results[2] as List<dynamic>;
        _incomeCategories = results[3] as List<dynamic>;
        _loading = false;
        _failed = false;
      });
      // A quiet reload follows a change made here, so the Goals view beside this one (when embedded) refreshes too.
      if (quiet) widget.onChanged?.call();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  List<Map<String, dynamic>> get _streams => ((_routing?['streams'] as List<dynamic>?) ?? []).map((s) => Map<String, dynamic>.from(s as Map)).toList();
  List<Map<String, dynamic>> get _issues => ((_routing?['issues'] as List<dynamic>?) ?? []).map((s) => Map<String, dynamic>.from(s as Map)).toList();

  Map<String, dynamic>? _bucket(int id) {
    for (final b in _buckets) {
      if (b['id'] == id) return Map<String, dynamic>.from(b as Map);
    }
    return null;
  }

  String _message(Object e) => errorText(e);

  void _snack(String text, {SnackBarAction? action}) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      // persist: false, or a snackbar with an action (Undo) never goes away and covers what is under it.
      ..showSnackBar(SnackBar(content: Text(text), action: action, persist: false, duration: Duration(seconds: action == null ? 4 : 8)));
  }

  // ── Fixes ─────────────────────────────────────────────────────────────────

  Future<void> _fix(Map<String, dynamic> issue, {int option = 0}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final id = issue['bucket_id'] as int;
      final result = await _api.applyRoutingFix(id, optionIndex: option);
      final name = (result['bucket'] as Map)['name'];
      await _load(quiet: true);
      if (!mounted) return;
      _snack('$name now gets what it needs',
          action: SnackBarAction(label: 'Undo', onPressed: () => _undo({id: (result['undo'] as List<dynamic>).cast<Map<String, dynamic>>()})));
    } catch (e) {
      if (mounted) _snack('Could not apply that fix: ${_message(e)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _fixAll() async {
    if (_busy) return;
    setState(() => _busy = true);
    final undo = <int, List<Map<String, dynamic>>>{};
    var failed = 0;
    try {
      // Each fix changes what the others should do, so ask the server again between them.
      for (var guard = 0; guard < 20; guard++) {
        final next = _issues.where((i) => i['type'] == 'short' && (i['options'] as List).isNotEmpty && !undo.containsKey(i['bucket_id'])).toList();
        if (next.isEmpty) break;
        final id = next.first['bucket_id'] as int;
        try {
          final result = await _api.applyRoutingFix(id);
          undo[id] = (result['undo'] as List<dynamic>).cast<Map<String, dynamic>>();
        } catch (_) {
          failed++;
          undo[id] = const [];
        }
        await _load(quiet: true);
      }
      if (!mounted) return;
      final applied = undo.values.where((u) => u.isNotEmpty).length;
      if (applied == 0) {
        _snack('No income has room left to fix these.');
      } else {
        _snack(failed == 0 ? 'Applied $applied fixes' : 'Applied $applied fixes. $failed could not be applied.',
            action: SnackBarAction(label: 'Undo', onPressed: () => _undo(undo)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _undo(Map<int, List<Map<String, dynamic>>> byBucket) async {
    try {
      for (final e in byBucket.entries) {
        if (e.value.isNotEmpty) await _api.updateBucket(e.key, e.value);
      }
      await _load(quiet: true);
      if (mounted) _snack('Undone');
    } catch (e) {
      if (mounted) _snack('Could not undo: ${_message(e)}');
    }
  }

  void _otherWays(Map<String, dynamic> issue) {
    final options = (issue['options'] as List<dynamic>).cast<Map<String, dynamic>>();
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(issue['title'] as String, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
              const SizedBox(height: 8),
              Text(issue['detail'] as String, style: TextStyle(color: AppTheme.textMuted, height: 1.4, fontSize: 14)),
              const SizedBox(height: 12),
              for (var i = 0; i < options.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: InkWell(
                    key: ValueKey('option-$i'),
                    borderRadius: BorderRadius.circular(12),
                    onTap: () {
                      Navigator.pop(ctx);
                      _fix(issue, option: i);
                    },
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(color: AppTheme.surfaceHigh, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppTheme.fg.withValues(alpha: 0.1))),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(options[i]['title'] as String, style: const TextStyle(fontWeight: FontWeight.w500)),
                        const SizedBox(height: 4),
                        Text(options[i]['detail'] as String, style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.4)),
                      ]),
                    ),
                  ),
                ),
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Not now')),
            ],
          ),
        ),
      ),
    );
  }

  // ── Editing a rule from here ──────────────────────────────────────────────

  /// The bucket's own rule that a Routing rule line stands for (Routing lines carry the stream, not a rule id).
  int? _allocationIndex(Map<String, dynamic> bucket, Map<String, dynamic> stream, Map<String, dynamic> rule) {
    final allocs = (bucket['allocations'] as List<dynamic>? ?? []);
    for (var i = 0; i < allocs.length; i++) {
      final a = allocs[i] as Map;
      final fixed = a['fixed_amount'] != null;
      final value = fixed ? (a['fixed_amount'] as num).toDouble() : (a['percentage'] as num?)?.toDouble();
      if (a['account_name'] == stream['account_name'] && a['income_source_id'] == stream['source_id'] && fixed == (rule['kind'] == r'$') && value == (rule['value'] as num).toDouble()) {
        return i;
      }
    }
    return null;
  }

  Future<void> _step(Map<String, dynamic> stream, Map<String, dynamic> rule, int dir) async {
    if (_busy) return;
    final bucket = _bucket(rule['bucket_id'] as int);
    if (bucket == null) return;
    final fixed = rule['kind'] == r'$';
    final step = fixed ? 10.0 : 1.0;
    final next = (rule['value'] as num).toDouble() + dir * step;
    if (next < step) {
      _snack('To remove a rule, edit the goal.');
      return;
    }
    if (dir > 0 && stream['base_monthly'] != null) {
      final base = (stream['base_monthly'] as num).toDouble();
      final gain = fixed ? step * ((stream['deposits_per_month'] as num?)?.toDouble() ?? 1) : base * step / 100;
      if ((stream['left_monthly'] as num?) != null && gain > (stream['left_monthly'] as num).toDouble() + 0.005) {
        _snack('All of this income is already routed.');
        return;
      }
    }
    final index = _allocationIndex(bucket, stream, rule);
    if (index == null) {
      _snack('That rule changed. Pull down to refresh.');
      return;
    }
    final payload = allocationsPayload(bucket);
    if (fixed) {
      payload[index]['fixed_amount'] = next;
    } else {
      payload[index]['percentage'] = next.round();
    }
    setState(() => _busy = true);
    try {
      await _api.updateBucket(bucket['id'] as int, payload);
      await _load(quiet: true);
    } catch (e) {
      if (mounted) _snack('Could not change that: ${_message(e)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addGoalTo(Map<String, dynamic> stream) async {
    final sourceId = stream['source_id'] as int?;
    final account = stream['account_name'] as String;
    final taken = {for (final r in (stream['rules'] as List<dynamic>)) r['bucket_id'] as int};
    final candidates = _buckets.cast<Map<String, dynamic>>().where((b) => (b['status'] ?? 'active') == 'active' && !taken.contains(b['id'])).toList();
    if (candidates.isEmpty) {
      _snack('Every active goal already uses this income.');
      return;
    }
    final chosen = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Add a goal to ${stream['name']}', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
              const SizedBox(height: 8),
              Text('Pick a goal to send 5% of this income to. You can change the amount afterwards.', style: TextStyle(color: AppTheme.textMuted, height: 1.4, fontSize: 14)),
              const SizedBox(height: 12),
              for (final b in candidates)
                ListTile(
                  key: ValueKey('add-goal-${b['id']}'),
                  contentPadding: EdgeInsets.zero,
                  title: Text(b['name'] as String),
                  subtitle: Text('${usd((b['balance'] as num?) ?? 0)} saved'),
                  onTap: () => Navigator.pop(ctx, b),
                ),
            ],
          ),
        ),
      ),
    );
    if (chosen == null || !mounted) return;
    // A new 5% rule must fit under the 100% cap for this income.
    final existing = <PercentRow>[
      for (final b in _buckets)
        for (final a in (b['allocations'] as List<dynamic>? ?? []))
          if (a['account_name'] == account && a['percentage'] != null) (sourceId: (a['income_source_id'] as num?)?.toInt(), pct: (a['percentage'] as num).toInt()),
    ];
    if (percentAvailable(existing, sourceId) < 5) {
      _snack('This income has no room left. Lower another rule first.');
      return;
    }
    final payload = allocationsPayload(chosen)..add({'account_name': account, 'percentage': 5, 'income_source_id': ?sourceId});
    setState(() => _busy = true);
    try {
      await _api.updateBucket(chosen['id'] as int, payload);
      await _load(quiet: true);
      if (mounted) _snack('${chosen['name']} now gets 5% of ${stream['name']}');
    } catch (e) {
      if (mounted) _snack('Could not add that: ${_message(e)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _newIncomeSource() async {
    final created = await showIncomeSourceSheet(context, accounts: _accounts, incomeCategories: _incomeCategories, api: _api);
    if (created != null && mounted) {
      await _load(quiet: true);
      if (mounted) _snack('${created['name']} added. Give a goal a share of it.');
    }
  }

  Future<void> _setTypicalAmount(Map<String, dynamic> stream) async {
    final id = stream['source_id'] as int?;
    if (id == null) return;
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => _TypicalAmountDialog(name: stream['name'] as String, current: (stream['monthly_amount'] as num?)?.toDouble()),
    );
    if (value == null) return;
    final amount = value.isEmpty ? null : double.tryParse(value);
    if (value.isNotEmpty && (amount == null || amount < 0)) {
      _snack('Enter a number, or leave it empty.');
      return;
    }
    try {
      await _api.updateIncomeSource(id, {'monthly_amount': amount});
      await _load(quiet: true);
    } catch (e) {
      if (mounted) _snack('Could not save: ${_message(e)}');
    }
  }

  Future<void> _editPaycheck(Map<String, dynamic> stream) async {
    final id = stream['source_id'] as int?;
    if (id == null) return;
    Map<String, dynamic>? source;
    try {
      source = (await _api.getIncomeSources()).cast<Map<String, dynamic>>().where((s) => s['id'] == id).firstOrNull;
    } catch (e) {
      if (mounted) _snack('Could not load that income: ${_message(e)}');
      return;
    }
    if (source == null || !mounted) return;
    final saved = await showPaycheckDetailsSheet(context, source: source, api: _api);
    if (saved != null && mounted) {
      await _load(quiet: true);
      if (mounted) _snack('Paycheck details saved for ${stream['name']}.');
    }
  }

  void _openGoal(int id) => Navigator.push(context, MaterialPageRoute(builder: (_) => BucketDetailScreen(bucketId: id, api: widget.api))).then((_) {
        if (mounted) _load(quiet: true);
      });

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final body = _loading
          ? Center(child: CircularProgressIndicator(color: AppTheme.brand))
          : _failed && _routing == null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const Text('Could not load the income flow.', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w500)),
                      const SizedBox(height: 8),
                      Text('Check your connection and try again.', style: TextStyle(color: AppTheme.textMuted)),
                      const SizedBox(height: 16),
                      FilledButton(onPressed: _load, child: const Text('Try again')),
                    ]),
                  ),
                )
              : RefreshIndicator(
                  color: AppTheme.brand,
                  onRefresh: () => _load(quiet: true),
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
                    children: _content(),
                  ),
                );
    // Embedded in the Goals tab (its "Income flow" view) there is no app bar of its own.
    if (widget.embedded) return body;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Income flow'),
        actions: [IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh_rounded), onPressed: () => _load()), const SizedBox(width: 8)],
      ),
      body: body,
    );
  }

  List<Widget> _content() {
    final streams = _streams;
    final issues = _issues;
    if (streams.isEmpty && issues.isEmpty) {
      return [
        _howItWorks(),
        const SizedBox(height: 16),
        AppCard(
          radius: 20,
          padding: const EdgeInsets.all(24),
          child: Column(children: [
            Icon(Icons.hub_outlined, size: 40, color: AppTheme.textFaint),
            const SizedBox(height: 12),
            const Text('Nothing to route yet', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w500)),
            const SizedBox(height: 8),
            Text('Add an income source, such as a paycheck, then give a goal a share of it. The income flow then shows where each deposit goes.',
                textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textMuted, height: 1.45)),
            const SizedBox(height: 16),
            FilledButton(key: const ValueKey('routing-add-source'), onPressed: _newIncomeSource, child: const Text('Add an income source')),
          ]),
        ),
      ];
    }
    return [
      _howItWorks(),
      const SizedBox(height: 12),
      _summary(streams),
      const SizedBox(height: 12),
      _fixes(issues),
      const SizedBox(height: 12),
      SegmentedButton<String>(
        key: const ValueKey('routing-tab'),
        segments: const [ButtonSegment(value: 'income', label: Text('By income')), ButtonSegment(value: 'flow', label: Text('Flow'))],
        selected: {_tab},
        showSelectedIcon: false,
        onSelectionChanged: (s) => setState(() => _tab = s.first),
      ),
      const SizedBox(height: 12),
      if (_tab == 'income') ..._byIncome(streams) else _flow(streams),
    ];
  }

  Widget _howItWorks() {
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: Container(
        decoration: BoxDecoration(color: AppTheme.brand.withValues(alpha: 0.07), borderRadius: BorderRadius.circular(16), border: Border.all(color: AppTheme.brand.withValues(alpha: 0.28))),
        // Material so the tile's ink is painted above the tinted box, not hidden under it.
        child: Material(
          type: MaterialType.transparency,
          child: ExpansionTile(
          key: ValueKey('routing-how'),
          tilePadding: EdgeInsets.symmetric(horizontal: 12),
          childrenPadding: EdgeInsets.fromLTRB(12, 0, 12, 12),
          title: Text('How income flow works', style: TextStyle(fontWeight: FontWeight.w500, fontSize: 14)),
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '1. When you record a deposit, you say which income it is (for example "Sam paycheck").\n'
                '2. Each goal can take a percentage, or a dollar amount, of that income.\n'
                '3. The rest stays in the account. Nothing moves at the bank. Only goal balances change.\n\n'
                'Dollar figures here come from the deposits you have recorded in the last 3 months, or from a typical amount you set on the income.',
                style: TextStyle(color: AppTheme.textMuted, height: 1.5, fontSize: 14),
              ),
            ),
          ],
        ),
        ),
      ),
    );
  }

  Widget _summary(List<Map<String, dynamic>> streams) {
    final s = Map<String, dynamic>.from((_routing?['summary'] as Map?) ?? const {});
    final base = (s['base_monthly'] as num?)?.toDouble() ?? 0;
    final routed = (s['routed_monthly'] as num?)?.toDouble() ?? 0;
    final pct = (s['routed_pct'] as num?)?.toDouble();
    final byGoal = <int, double>{};
    final names = <int, String>{};
    for (final st in streams) {
      for (final r in [...(st['rules'] as List<dynamic>), ...(st['inherited_rules'] as List<dynamic>? ?? [])]) {
        final m = (r['monthly'] as num?)?.toDouble();
        if (m == null || r['active'] == false) continue;
        byGoal[r['bucket_id'] as int] = (byGoal[r['bucket_id'] as int] ?? 0) + m;
        names[r['bucket_id'] as int] = r['bucket_name'] as String;
      }
    }
    final ids = byGoal.keys.toList()..sort((a, b) => byGoal[b]!.compareTo(byGoal[a]!));
    return AppCard(
      radius: 20,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Income reaching your goals', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: AppTheme.textFaint)),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(base > 0 ? '${usd(routed)} of ${usd(base)} a month' : 'Record a deposit, or set a typical amount, to see dollars.',
                        style: TextStyle(color: AppTheme.textMuted, fontSize: 14, height: 1.4)),
                    if (base > 0) ...[
                      const SizedBox(height: 8),
                      Wrap(spacing: 12, runSpacing: 8, children: [
                        for (var i = 0; i < ids.length; i++) _legend(names[ids[i]]!, usd(byGoal[ids[i]]!), _goalColor(ids[i], i)),
                        _legend('Stays in accounts', usd(base - routed), AppTheme.surfaceHigher),
                      ]),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 12),
              // MoneyMan's chart: each goal's share of the month's income, the rest left as the empty part of the ring.
              DonutRing(
                key: const ValueKey('routing-donut'),
                size: 118,
                thickness: 20,
                total: base > 0 ? base : 1,
                segments: [for (var i = 0; i < ids.length; i++) DonutSegment(byGoal[ids[i]]!, _goalColor(ids[i], i))],
                semanticsLabel: pct == null ? 'No income amount yet' : '${pct.round()} percent of income reaches your goals',
                center: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(pct == null ? '—' : '${pct.round()}%', key: const ValueKey('routing-pct'), style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w600)),
                  Text('to goals', style: TextStyle(fontSize: 11, color: AppTheme.textFaint)),
                ]),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Color _goalColor(int bucketId, int fallbackIndex) {
    final b = _bucket(bucketId);
    return goalColor(b ?? const {}, fallbackIndex);
  }

  Widget _legend(String label, String value, Color color) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 7, height: 7, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        const SizedBox(width: 8),
        Text('$label ', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
        Text(value, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
      ]);

  Widget _fixes(List<Map<String, dynamic>> issues) {
    if (issues.isEmpty) {
      return Container(
        key: const ValueKey('routing-ok'),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: AppTheme.green.withValues(alpha: 0.07), borderRadius: BorderRadius.circular(16), border: Border.all(color: AppTheme.green.withValues(alpha: 0.25))),
        child: Row(children: [
          Icon(Icons.check_rounded, color: AppTheme.green),
          SizedBox(width: 8),
          Expanded(child: Text('Every goal with a date is getting what it needs.', style: TextStyle(fontSize: 14))),
        ]),
      );
    }
    final fixable = issues.where((i) => i['type'] == 'short' && (i['options'] as List).isNotEmpty).length;
    return Container(
      key: const ValueKey('routing-fixes'),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      decoration: BoxDecoration(color: AppTheme.amber.withValues(alpha: 0.05), borderRadius: BorderRadius.circular(16), border: Border.all(color: AppTheme.amber.withValues(alpha: 0.25))),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(children: [
              Expanded(child: Text('Fixes · ${issues.length}', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: AppTheme.textFaint))),
              if (fixable > 1) TextButton(key: const ValueKey('fix-all'), onPressed: _busy ? null : _fixAll, child: Text('Fix all $fixable goals')),
            ]),
          ),
          for (var i = 0; i < issues.length; i++) ...[
            if (i > 0) Divider(height: 1, color: AppTheme.fg.withValues(alpha: 0.07)),
            _issueRow(issues[i], i),
          ],
        ],
      ),
    );
  }

  Widget _issueRow(Map<String, dynamic> issue, int index) {
    final type = issue['type'] as String;
    final options = (issue['options'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final will = type == 'short' ? (options.isEmpty ? 'No income has room left. Lower another goal first.' : 'Fix: ${_lowerFirst(options.first['title'] as String)}.') : null;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(color: AppTheme.tinted(AppTheme.amber), borderRadius: BorderRadius.circular(8)),
            child: Icon(Icons.warning_amber_rounded, size: 17, color: AppTheme.amber),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(issue['title'] as String, style: const TextStyle(fontSize: 14, height: 1.3)),
              const SizedBox(height: 2),
              Text(issue['detail'] as String, style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.35)),
              if (will != null) Padding(padding: const EdgeInsets.only(top: 2), child: Text(will, style: TextStyle(fontSize: 12, color: AppTheme.brandLight, height: 1.35))),
            ]),
          ),
          const SizedBox(width: 8),
          if (type == 'short' && options.isNotEmpty)
            Column(children: [
              FilledButton(
                key: ValueKey('fix-$index'),
                onPressed: _busy ? null : () => _fix(issue),
                style: FilledButton.styleFrom(minimumSize: const Size(0, 34), padding: const EdgeInsets.symmetric(horizontal: 12), textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                child: const Text('Fix'),
              ),
              TextButton(key: ValueKey('other-$index'), onPressed: () => _otherWays(issue), style: TextButton.styleFrom(minimumSize: const Size(0, 28), padding: const EdgeInsets.symmetric(horizontal: 8), textStyle: const TextStyle(fontSize: 12)), child: const Text('Other ways')),
            ])
          else if (issue['bucket_id'] != null)
            OutlinedButton(key: ValueKey('open-$index'), onPressed: () => _openGoal(issue['bucket_id'] as int), child: const Text('Open')),
        ],
      ),
    );
  }

  List<Widget> _byIncome(List<Map<String, dynamic>> streams) {
    return [
      for (final s in streams) Padding(padding: const EdgeInsets.only(bottom: 12), child: _streamCard(s)),
      OutlinedButton.icon(key: const ValueKey('routing-add-source'), onPressed: _newIncomeSource, icon: const Icon(Icons.add_rounded, size: 18), label: const Text('Add an income source')),
    ];
  }

  Widget _streamCard(Map<String, dynamic> s) {
    final rules = (s['rules'] as List<dynamic>).cast<Map<String, dynamic>>();
    final inherited = (s['inherited_rules'] as List<dynamic>).cast<Map<String, dynamic>>();
    final known = s['base_known'] == true;
    final base = (s['base_monthly'] as num?)?.toDouble();
    final routedPct = (s['routed_pct'] as num?)?.toDouble();
    final left = (s['left_monthly'] as num?)?.toDouble();
    final status = s['status'] as String;
    final badge = switch (status) {
      'over' => AppBadge(label: 'Over', color: AppTheme.red),
      'full' => AppBadge(label: 'Fully routed', color: AppTheme.amber),
      'unknown' => AppBadge(label: 'Amount unknown', color: AppTheme.textMuted),
      _ => AppBadge(label: '${(routedPct ?? 0).round()}% routed', color: AppTheme.brandLight),
    };
    final category = s['income_category_name'] as String?;
    return AppCard(
      key: ValueKey('stream-${s['key']}'),
      radius: 20,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Container(width: 34, height: 34, decoration: BoxDecoration(color: AppTheme.brandLight.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(12)), child: Icon(Icons.bolt_rounded, size: 18, color: AppTheme.brandLight)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(s['name'] as String, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500)),
                Text('${s['account_name']} · ${category ?? 'any income'}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: AppTheme.textFaint)),
              ]),
            ),
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Text(base == null ? '—' : usd(base), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              Text('a month', style: TextStyle(fontSize: 11, color: AppTheme.textFaint)),
            ]),
          ]),
          const SizedBox(height: 12),
          Row(children: [
            DonutRing(
              key: ValueKey('stream-donut-${s['key']}'),
              size: 66,
              thickness: 12,
              total: _streamTotal(rules, base, known, left),
              segments: [for (var i = 0; i < rules.length; i++) DonutSegment(_weight(rules[i], base).toDouble(), _goalColor(rules[i]['bucket_id'] as int, i))],
              semanticsLabel: routedPct == null ? 'Income flow for ${s['name']}' : '${routedPct.round()} percent of ${s['name']} is routed',
              center: Text(routedPct == null ? '—' : '${routedPct.round()}%', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                badge,
                const SizedBox(height: 8),
                Text(
                  known ? '${usd((s['routed_monthly'] as num).toDouble())} goes to goals' : 'Dollar amounts need an income amount',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: AppTheme.textFaint),
                ),
              ]),
            ),
          ]),
          if (s['source_id'] != null)
            Align(alignment: Alignment.centerLeft, child: TextButton(key: ValueKey('paycheck-${s['source_id']}'), onPressed: () => _editPaycheck(s), child: const Text('Paycheck details'))),
          if (!known && s['source_id'] != null)
            Align(alignment: Alignment.centerLeft, child: TextButton(key: ValueKey('typical-${s['source_id']}'), onPressed: () => _setTypicalAmount(s), child: const Text('Set a typical monthly amount'))),
          const SizedBox(height: 4),
          if (rules.isEmpty) Padding(padding: EdgeInsets.symmetric(vertical: 8), child: Text('No goal uses this income yet.', style: TextStyle(color: AppTheme.textMuted, fontSize: 14))),
          for (var i = 0; i < rules.length; i++) _ruleRow(s, rules[i], i),
          if (inherited.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('Also takes ${inherited.map((r) => '${r['bucket_name']} ${r['kind'] == '%' ? '${(r['value'] as num).round()}%' : usd2(r['value'] as num)}').join(', ')} from every deposit into ${s['account_name']}.',
                  style: TextStyle(fontSize: 12, color: AppTheme.textFaint, height: 1.4)),
            ),
          const Divider(height: 22),
          Row(children: [
            Expanded(
              child: Text(left == null ? 'Stays in ${s['account_name']}' : 'Stays in ${s['account_name']}: ${usd(left < 0 ? 0 : left)}${routedPct == null ? '' : ' (${(100 - routedPct).clamp(0, 100).round()}%)'}', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
            ),
            TextButton(key: ValueKey('add-to-${s['key']}'), onPressed: _busy ? null : () => _addGoalTo(s), child: const Text('+ Add goal')),
          ]),
        ],
      ),
    );
  }

  /// What a full circle means for one income's ring: its rules' slices plus the part that stays in the account.
  double _streamTotal(List<Map<String, dynamic>> rules, double? base, bool known, double? left) {
    final slices = rules.fold<double>(0, (a, r) => a + _weight(r, base));
    final rest = (!known || (left ?? 0) > 0) ? (known ? left!.round().clamp(1, 100000000).toDouble() : 40.0) : 0.0;
    final total = slices + rest;
    return total > 0 ? total : 1;
  }

  int _weight(Map<String, dynamic> rule, double? base) {
    final m = (rule['monthly'] as num?)?.toDouble();
    if (m != null && base != null && base > 0) return m.round().clamp(1, 100000000);
    // No dollar figure: draw a percentage rule by its percentage, anything else as a small slice.
    return rule['kind'] == '%' ? (rule['value'] as num).round().clamp(1, 100) * 10 : 30;
  }

  Widget _ruleRow(Map<String, dynamic> stream, Map<String, dynamic> rule, int i) {
    final fixed = rule['kind'] == r'$';
    final value = (rule['value'] as num).toDouble();
    final monthly = (rule['monthly'] as num?)?.toDouble();
    final color = _goalColor(rule['bucket_id'] as int, i);
    final b = _bucket(rule['bucket_id'] as int);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(children: [
        Container(width: 32, height: 32, decoration: BoxDecoration(color: color.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(8)), child: Icon(goalIcon(b ?? const {}), size: 16, color: color)),
        const SizedBox(width: 12),
        Expanded(
          child: InkWell(
            onTap: () => _openGoal(rule['bucket_id'] as int),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(rule['bucket_name'] as String, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w500)),
              Text(monthly == null ? 'amount unknown' : 'about ${usd(monthly)} a month${rule['active'] == false ? ' · not active now' : ''}', style: TextStyle(fontSize: 12, color: AppTheme.textFaint)),
            ]),
          ),
        ),
        Container(
          decoration: BoxDecoration(color: AppTheme.surfaceHigh, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppTheme.fg.withValues(alpha: 0.1))),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            _stepButton('less', Icons.remove_rounded, () => _step(stream, rule, -1), '${stream['key']}-${rule['bucket_id']}'),
            SizedBox(width: 56, child: Text(fixed ? usd(value) : '${value.round()}%', textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w500, fontSize: 14))),
            _stepButton('more', Icons.add_rounded, () => _step(stream, rule, 1), '${stream['key']}-${rule['bucket_id']}'),
          ]),
        ),
      ]),
    );
  }

  Widget _stepButton(String name, IconData icon, VoidCallback onTap, String keyId) {
    return InkWell(
      key: ValueKey('step-$name-$keyId'),
      onTap: _busy ? null : onTap,
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(width: 38, height: 38, child: Icon(icon, size: 18, color: _busy ? AppTheme.fg.withValues(alpha: 0.24) : AppTheme.textMuted)),
    );
  }

  Widget _flow(List<Map<String, dynamic>> streams) {
    final layout = FlowLayout.fromStreams(streams);
    final colors = <int, Color>{for (var i = 0; i < layout.right.length; i++) layout.right[i].bucketId!: _goalColor(layout.right[i].bucketId!, i)};
    return AppCard(
      radius: 20,
      padding: const EdgeInsets.fromLTRB(8, 12, 8, 12),
      child: layout.isEmpty
          ? Padding(padding: EdgeInsets.all(16), child: Text('Nothing to draw yet. The diagram shows rules whose dollar amounts are known.', style: TextStyle(color: AppTheme.textMuted, height: 1.4)))
          : Column(children: [
              FlowDiagram(key: const ValueKey('flow-diagram'), layout: layout, goalColors: colors, onOpenGoal: _openGoal),
              Padding(
                padding: EdgeInsets.fromLTRB(8, 8, 8, 4),
                child: Text('Ribbon width is dollars a month. The rest of each deposit stays in its account. Tap a goal to open it.', style: TextStyle(fontSize: 12, color: AppTheme.textFaint, height: 1.4)),
              ),
            ]),
    );
  }
}

/// Asks for an income's typical monthly amount. Owns its text controller so it is disposed only once the dialog is really gone.
class _TypicalAmountDialog extends StatefulWidget {
  final String name;
  final double? current;
  const _TypicalAmountDialog({required this.name, required this.current});

  @override
  State<_TypicalAmountDialog> createState() => _TypicalAmountDialogState();
}

class _TypicalAmountDialogState extends State<_TypicalAmountDialog> {
  late final TextEditingController _ctrl = TextEditingController(text: widget.current == null ? '' : widget.current!.toStringAsFixed(0));

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('${widget.name}: typical amount'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('How much of this income arrives in a typical month. Leave it empty to work it out from the deposits you record.',
              style: TextStyle(color: AppTheme.textMuted, height: 1.4)),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('typical-amount'),
            controller: _ctrl,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(prefixText: r'$ ', labelText: 'Per month'),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(key: const ValueKey('typical-save'), onPressed: () => Navigator.pop(context, _ctrl.text.trim()), child: const Text('Save')),
      ],
    );
  }
}

/// "Raise Sam paycheck from 15% to 21%" -> "raise Sam paycheck ..." (only the first letter: the rest holds names the member typed).
String _lowerFirst(String t) => t.isEmpty ? t : t[0].toLowerCase() + t.substring(1);
