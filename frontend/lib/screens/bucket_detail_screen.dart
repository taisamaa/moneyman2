/// One goal (bucket): how far along it is and whether it is on pace, what feeds it each month, its history, and what you can do with it.
library;

import 'package:flutter/material.dart';
import 'package:frontend/widgets/donut_ring.dart';
import 'package:frontend/core/bucket_payload.dart';
import 'package:frontend/core/goal_style.dart';
import 'package:frontend/core/money.dart';
import 'package:frontend/core/error_text.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/goal_editor_screen.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/app_card.dart';
import 'package:frontend/widgets/goal/goal_history_chart.dart';
import 'package:frontend/widgets/goal/goal_progress.dart';
import 'package:frontend/widgets/record_debit_dialog.dart';

List<Color> get _sourceColors => [AppTheme.p.goalBrand, AppTheme.p.goalGreen, AppTheme.p.goalAmber, AppTheme.p.goalPink, AppTheme.p.goalCyan];

class BucketDetailScreen extends StatefulWidget {
  final int bucketId;
  final ApiService? api;
  final DateTime? now;
  const BucketDetailScreen({
    super.key,
    required this.bucketId,
    this.api,
    this.now,
  });

  @override
  State<BucketDetailScreen> createState() => _BucketDetailScreenState();
}

class _BucketDetailScreenState extends State<BucketDetailScreen> {
  // Filled and outlined buttons have different default heights; the pair at the bottom should match.
  static final ButtonStyle _actionButtonStyle = ButtonStyle(
    minimumSize: WidgetStatePropertyAll(Size(0, 52)),
  );

  late final ApiService _api = widget.api ?? ApiService();
  Map<String, dynamic>? _bucket;
  List<dynamic> _history = [];
  List<Map<String, dynamic>> _ruleLines =
      []; // this goal's rules with their monthly amounts, from Routing
  bool _loading = true;
  bool _gone = false;

  DateTime get _now => widget.now ?? DateTime.now();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final buckets = await _api.getBuckets();
      final mine = buckets.cast<Map<String, dynamic>>().where(
        (b) => b['id'] == widget.bucketId,
      );
      if (mine.isEmpty) {
        if (mounted) {
          setState(() {
            _gone = true;
            _loading = false;
          });
        }
        return;
      }
      final bucket = Map<String, dynamic>.from(mine.first);
      List<dynamic> history = [];
      var lines = <Map<String, dynamic>>[];
      try {
        history = await _api.getBucketHistory(widget.bucketId, limit: 200);
      } catch (_) {}
      try {
        lines = _rulesFromRouting(await _api.getRouting());
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _bucket = bucket;
        _history = history;
        _ruleLines = lines;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      _snack('Could not load this goal: ${_message(e)}');
    }
  }

  /// This goal's rules out of the Routing response, each with the income they come from and what they add up to per month.
  List<Map<String, dynamic>> _rulesFromRouting(Map<String, dynamic> routing) {
    final out = <Map<String, dynamic>>[];
    for (final s in (routing['streams'] as List<dynamic>? ?? [])) {
      for (final list in [s['rules'], s['inherited_rules']]) {
        for (final r in (list as List<dynamic>? ?? [])) {
          if (r['bucket_id'] == widget.bucketId) {
            out.add({
              ...Map<String, dynamic>.from(r as Map),
              'stream': s['name'],
              'account': s['account_name'],
            });
          }
        }
      }
    }
    return out;
  }

  String _message(Object e) => errorText(e);

  void _snack(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  // ── Actions ───────────────────────────────────────────────────────────────

  Future<void> _setStatus(String status, String message) async {
    final b = _bucket!;
    try {
      await _api.updateBucket(
        b['id'] as int,
        allocationsPayload(b),
        goal: {'status': status},
      );
      if (!mounted) return;
      _snack(message);
      await _load();
    } catch (e) {
      if (mounted) _snack('Could not update: ${_message(e)}');
    }
  }

  Future<void> _edit() async {
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => GoalEditorScreen(bucket: _bucket, api: widget.api),
      ),
    );
    if (saved == true && mounted) await _load();
  }

  void _recordSpend() {
    final b = _bucket!;
    showDialog(
      context: context,
      builder: (_) => RecordDebitDialog(
        bucket: b,
        onSave: (amount, account) async {
          try {
            await _api.recordBucketPayment(b['id'] as int, amount, account);
            if (mounted) {
              _snack('Spend recorded.');
              await _load();
            }
          } catch (e) {
            if (mounted) _snack('Could not record that: ${_message(e)}');
          }
        },
      ),
    );
  }

  Future<void> _delete() async {
    final name = _bucket!['name'];
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete $name?'),
        content: const Text(
          'The goal and its history are removed. The money stays in your accounts. This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Delete', style: TextStyle(color: AppTheme.red)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await _api.deleteBucket(widget.bucketId);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) _snack('Could not delete: ${_message(e)}');
    }
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final b = _bucket;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          b?['name'] as String? ?? 'Goal',
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (b != null)
            PopupMenuButton<String>(
              key: const ValueKey('goal-menu'),
              onSelected: (v) {
                switch (v) {
                  case 'edit':
                    _edit();
                  case 'complete':
                    _setStatus('completed', 'Marked complete.');
                  case 'archive':
                    _setStatus('archived', 'Archived.');
                  case 'restore':
                    _setStatus('active', 'Moved back to active.');
                  case 'delete':
                    _delete();
                }
              },
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'edit', child: Text('Edit goal')),
                if (b['status'] == 'active')
                  const PopupMenuItem(
                    value: 'complete',
                    child: Text('Mark complete'),
                  ),
                if (b['status'] == 'active')
                  const PopupMenuItem(value: 'archive', child: Text('Archive')),
                if (b['status'] != 'active')
                  const PopupMenuItem(
                    value: 'restore',
                    child: Text('Move back to active'),
                  ),
                PopupMenuItem(
                  value: 'delete',
                  child: Text('Delete', style: TextStyle(color: AppTheme.red)),
                ),
              ],
            ),
        ],
      ),
      body: _loading
          ? Center(
              child: CircularProgressIndicator(color: AppTheme.brand),
            )
          : _gone || b == null
          ? Center(
              child: Text(
                'This goal no longer exists.',
                style: TextStyle(color: AppTheme.textMuted),
              ),
            )
          : _content(b),
    );
  }

  Widget _content(Map<String, dynamic> b) {
    final color = goalColor(b, 0);
    final pace = b['pace'] as Map<String, dynamic>? ?? const {};
    final paceName = pace['pace'] as String?;
    final goal = hasTarget(b);
    final balance = (b['balance'] as num?)?.toDouble() ?? 0;
    final target = (b['target_amount'] as num?)?.toDouble() ?? 0;
    final targetDate = DateTime.tryParse(b['target_date'] as String? ?? '');
    final status = b['status'] as String? ?? 'active';
    return RefreshIndicator(
      color: AppTheme.brand,
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        children: [
          _hero(b, color, pace, paceName, goal, balance, target),
          if (goal) _callout(b, pace, paceName, status, targetDate),
          if (goal) _stats(pace, targetDate),
          const SizedBox(height: 8),
          b['kind'] == 'retirement' ? _linkedCard(b) : _sourcesCard(b, pace),
          const SizedBox(height: 16),
          _chartCard(b, color, balance, target, targetDate),
          const SizedBox(height: 16),
          _activityCard(),
          const SizedBox(height: 20),
          if (status == 'active')
            Row(
              children: [
                if (b['kind'] != 'retirement') ...[
                  Expanded(
                    child: FilledButton(
                      key: const ValueKey('goal-spend'),
                      style: _actionButtonStyle,
                      onPressed: _recordSpend,
                      child: const Text('Record spend'),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: OutlinedButton(
                    key: const ValueKey('goal-edit'),
                    style: _actionButtonStyle,
                    onPressed: _edit,
                    child: const Text('Edit goal'),
                  ),
                ),
              ],
            )
          else
            OutlinedButton(
              onPressed: () => _setStatus('active', 'Moved back to active.'),
              child: const Text('Move back to active'),
            ),
        ],
      ),
    );
  }

  Widget _hero(
    Map<String, dynamic> b,
    Color color,
    Map<String, dynamic> pace,
    String? paceName,
    bool goal,
    double balance,
    double target,
  ) {
    final progress = (pace['progress_pct'] as num?)?.toDouble() ?? 0;
    final status = b['status'] as String? ?? 'active';
    return AppCard(
      radius: 22,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Saved',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  color: AppTheme.textFaint,
                ),
              ),
              if (status != 'active')
                _pill(
                  status == 'completed' ? 'Completed' : 'Archived',
                  status == 'completed' ? AppTheme.brandLight : AppTheme.textMuted,
                )
              else if (goal)
                PaceBadge(pace: paceName),
            ],
          ),
          const SizedBox(height: 8),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              usd(balance),
              key: const ValueKey('goal-balance-text'),
              style: const TextStyle(
                fontSize: 36,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (goal) ...[
            const SizedBox(height: 12),
            // MoneyMan's chart: the share saved, with a tick where the goal should be today.
            Row(
              children: [
                DonutRing(
                  key: const ValueKey('goal-detail-ring'),
                  size: 96,
                  thickness: 14,
                  total: 100,
                  segments: [DonutSegment(progress.clamp(0, 100).toDouble(), color)],
                  marker: status == 'active' && expectedPct(b) != null ? (expectedPct(b)! / 100).clamp(0.0, 1.0) : null,
                  semanticsLabel: '${progress.round()} percent saved',
                  center: Text('${progress.round()}%', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('of ${usd(target)} target', style: TextStyle(color: AppTheme.textMuted, fontSize: 14)),
                      if (expectedPct(b) != null && status == 'active')
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            'Pace today ${usd((pace['expected_amount'] as num).toDouble())}',
                            style: TextStyle(fontSize: 12, color: AppTheme.textFaint),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ] else
            Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text(
                'No target yet. Edit the goal to add one and see whether you are on pace.',
                style: TextStyle(
                  fontSize: 12,
                  color: AppTheme.textMuted,
                  height: 1.4,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _pill(String text, Color c) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    decoration: BoxDecoration(
      color: c.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: c.withValues(alpha: 0.25)),
    ),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w600,
        color: c,
      ),
    ),
  );

  Widget _callout(
    Map<String, dynamic> b,
    Map<String, dynamic> pace,
    String? paceName,
    String status,
    DateTime? targetDate,
  ) {
    String? text;
    Color color = AppTheme.brand;
    IconData icon = Icons.flag_outlined;
    final balance = (b['balance'] as num?)?.toDouble() ?? 0;
    final expected = (pace['expected_amount'] as num?)?.toDouble();
    final needed = (pace['needed_per_month'] as num?)?.toDouble();
    final projected = DateTime.tryParse(
      pace['projected_date'] as String? ?? '',
    );
    switch (paceName) {
      case 'ahead':
        text =
            "You're ${usd(balance - (expected ?? balance))} ahead of pace.${projected == null ? '' : ' At this rate you finish ${monthYear(projected)}.'}";
        color = AppTheme.green;
        icon = Icons.check_circle_outline_rounded;
      case 'on_track'
          when projected != null &&
              targetDate != null &&
              projected.isAfter(targetDate.add(const Duration(days: 31))):
        // The schedule says "fine so far" (e.g. a new goal), but the saving rate so far would miss the date: say both.
        text =
            'On schedule so far, but at the current rate you would finish ${monthYear(projected)}, after ${monthYear(targetDate)}.${needed == null ? '' : ' About ${usd(needed)} a month gets you there on time.'}';
        color = AppTheme.amber;
      case 'on_track':
        text =
            'On pace for ${targetDate == null ? 'your date' : monthYear(targetDate)}.${needed == null ? '' : ' Keep ${usd(needed)} a month going.'}';
        color = AppTheme.green;
        icon = Icons.check_circle_outline_rounded;
      case 'behind':
        text =
            '${usd((expected ?? balance) - balance)} behind pace.${needed == null || targetDate == null ? '' : ' You need about ${usd(needed)} a month to finish by ${monthYear(targetDate)}.'}';
        color = AppTheme.amber;
      case 'past_due':
        text =
            'The target date has passed. ${usd((pace['remaining'] as num?)?.toDouble() ?? 0)} to go.';
        color = AppTheme.red;
      case 'no_date':
        text = 'Add a target date to see whether you are on pace.';
      case 'complete':
        if (status == 'active') {
          return Padding(
            padding: const EdgeInsets.only(top: 12),
            child: _box(
              AppTheme.brand,
              Icons.flag_outlined,
              Row(
                children: [
                  const Expanded(
                    child: Text('You reached your target. Nice work.'),
                  ),
                  FilledButton(
                    key: const ValueKey('goal-complete'),
                    onPressed: () =>
                        _setStatus('completed', 'Marked complete.'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 36),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                    ),
                    child: const Text('Complete'),
                  ),
                ],
              ),
            ),
          );
        }
    }
    if (text == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: _box(
        color,
        icon,
        Text(text, style: const TextStyle(fontSize: 14, height: 1.45)),
      ),
    );
  }

  Widget _box(Color color, IconData icon, Widget child) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.09),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: color.withValues(alpha: 0.28)),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: color),
        const SizedBox(width: 8),
        Expanded(child: child),
      ],
    ),
  );

  Widget _stats(Map<String, dynamic> pace, DateTime? targetDate) {
    final needed = (pace['needed_per_month'] as num?)?.toDouble();
    final months = (pace['months_left'] as num?)?.toDouble();
    final avg = (pace['avg_monthly'] as num?)?.toDouble() ?? 0;
    final projected = DateTime.tryParse(
      pace['projected_date'] as String? ?? '',
    );
    final complete = pace['pace'] == 'complete';
    Widget tile(String label, String value, String hint) => Expanded(
      child: AppCard(
        radius: 16,
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w500,
                color: AppTheme.textFaint,
              ),
            ),
            const SizedBox(height: 8),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                value,
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(height: 2),
            Text(
              hint,
              style: TextStyle(fontSize: 12, color: AppTheme.textFaint),
            ),
          ],
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        children: [
          Row(
            children: [
              tile(
                'To go',
                usd((pace['remaining'] as num?)?.toDouble() ?? 0),
                targetDate == null
                    ? 'no deadline'
                    : 'by ${monthYear(targetDate)}',
              ),
              const SizedBox(width: 8),
              tile(
                'Needed / mo',
                needed == null ? '—' : usd(needed),
                months == null ? 'set a date' : '${months.round()} months left',
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              tile('Saving / mo', usd(avg), 'avg, last 3 months'),
              const SizedBox(width: 8),
              tile(
                'Projected',
                complete
                    ? 'Done'
                    : (projected == null ? '—' : monthYear(projected)),
                'at current pace',
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// A retirement goal: the accounts it adds up and what it counts of each.
  Widget _linkedCard(Map<String, dynamic> b) {
    final links = (b['linked_accounts'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    return AppCard(
      key: const ValueKey('linked-accounts'),
      radius: 20,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Accounts it adds up · ${links.length}',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
          const SizedBox(height: 4),
          Text('The total follows these balances. Nothing is routed in and nothing is taken out.',
              style: TextStyle(fontSize: 12, color: AppTheme.textFaint, height: 1.4)),
          const SizedBox(height: 12),
          for (final l in links)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(l['account_name'] as String, style: const TextStyle(fontWeight: FontWeight.w500)),
                    if (l['counted_amount'] != null)
                      Text('Counting ${usd2(l['counted'] as num)} of ${usd2(l['balance'] as num)}',
                          style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
                  ]),
                ),
                Text(usd2(l['counted'] as num), style: const TextStyle(fontWeight: FontWeight.w600)),
              ]),
            ),
        ],
      ),
    );
  }

  Widget _sourcesCard(Map<String, dynamic> b, Map<String, dynamic> pace) {
    final total = (pace['sources_monthly'] as num?)?.toDouble();
    final complete = pace['sources_complete'] == true;
    final needed = (pace['needed_per_month'] as num?)?.toDouble();
    final rules = _ruleLines;
    final allocations = b['allocations'] as List<dynamic>? ?? [];
    String? verdict;
    Color verdictColor = AppTheme.textMuted;
    if (needed != null &&
        total != null &&
        complete &&
        pace['pace'] != 'complete') {
      final diff = total - needed;
      verdict = diff >= 0
          ? 'Covers the ${usd(needed)} a month you need, with ${usd(diff)} to spare.'
          : 'Short by ${usd(-diff)} a month. Edit the goal to raise a rule or add another income.';
      verdictColor = diff >= 0 ? AppTheme.green : AppTheme.amber;
    }
    return AppCard(
      radius: 20,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Funding sources · ${allocations.length}',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: AppTheme.textMuted,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Income that arrives in an account and sends a share to this goal. Nothing moves at the bank.',
            style: TextStyle(fontSize: 12, color: AppTheme.textFaint, height: 1.4),
          ),
          const SizedBox(height: 12),
          if (rules.isNotEmpty) ...[
            // MoneyMan's chart: each funding source's share of what this goal receives a month.
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                DonutRing(
                  key: const ValueKey('funding-ring'),
                  size: 84,
                  thickness: 13,
                  segments: [
                    for (var i = 0; i < rules.length; i++)
                      DonutSegment(((rules[i]['monthly'] as num?)?.toDouble() ?? 1).clamp(1, 1000000).toDouble(), _sourceColors[i % _sourceColors.length]),
                  ],
                  semanticsLabel: 'Funding from ${rules.length} source${rules.length == 1 ? '' : 's'}',
                  center: Text('${rules.length}', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Adds up to about', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
                      const SizedBox(height: 2),
                      Text(total == null ? '—' : '${usd(total)} a month', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
                    ],
                  ),
                ),
              ],
            ),
            if (verdict != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  verdict,
                  style: TextStyle(
                    fontSize: 12,
                    color: verdictColor,
                    height: 1.4,
                  ),
                ),
              ),
            const Divider(height: 24),
          ],
          if (rules.isEmpty && allocations.isEmpty)
            Text(
              'No rules yet. Edit the goal to choose which income feeds it.',
              style: TextStyle(color: AppTheme.textMuted, fontSize: 14),
            ),
          if (rules.isEmpty)
            for (final a in allocations)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        (a['income_source_name'] ?? a['account_name'])
                            .toString(),
                      ),
                    ),
                    Text(
                      a['fixed_amount'] != null
                          ? '${usd2((a['fixed_amount'] as num))} per deposit'
                          : '${a['percentage']}%',
                      style: TextStyle(color: AppTheme.textMuted),
                    ),
                  ],
                ),
              ),
          for (var i = 0; i < rules.length; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: _sourceColors[i % 5],
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          rules[i]['stream'].toString(),
                          style: const TextStyle(fontWeight: FontWeight.w500),
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          '${rules[i]['account']}${rules[i]['active'] == false ? ' · not active now' : ''}',
                          style: TextStyle(
                            fontSize: 12,
                            color: AppTheme.textFaint,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        rules[i]['kind'] == '%'
                            ? '${(rules[i]['value'] as num).round()}%'
                            : '${usd2(rules[i]['value'] as num)} / deposit',
                        style: const TextStyle(
                          fontWeight: FontWeight.w500,
                          fontSize: 14,
                        ),
                      ),
                      Text(
                        rules[i]['monthly'] == null
                            ? 'amount unknown'
                            : '≈ ${usd(rules[i]['monthly'] as num)}/mo',
                        style: TextStyle(
                          fontSize: 12,
                          color: AppTheme.textFaint,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          if (rules.any((r) => r['monthly'] == null))
            Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text(
                'Record a deposit, or set a typical monthly amount on the income, to see dollar figures for percentage rules.',
                style: TextStyle(
                  fontSize: 12,
                  color: AppTheme.textFaint,
                  height: 1.4,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _chartCard(
    Map<String, dynamic> b,
    Color color,
    double balance,
    double target,
    DateTime? targetDate,
  ) {
    final started = DateTime.tryParse(b['started_on'] as String? ?? '');
    final pts = historyPoints(_history, balance, _now);
    final startBal = _history.reversed
        .where((r) => r['kind'] == 'opening' || r['kind'] == 'seed')
        .fold<double>(0, (s, r) => s + (r['amount'] as num).toDouble());
    return AppCard(
      radius: 20,
      padding: const EdgeInsets.fromLTRB(12, 16, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 4),
            child: Text(
              'Balance over time',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppTheme.textMuted,
              ),
            ),
          ),
          const SizedBox(height: 12),
          GoalHistoryChart(
            points: pts,
            color: color,
            target: hasTarget(b) ? target : null,
            targetDate: targetDate,
            startedOn: started,
            startBalance: startBal,
          ),
          if (targetDate != null)
            Padding(
              padding: EdgeInsets.only(left: 4, top: 8),
              child: Text(
                'The dashed line is the pace to reach the target on time.',
                style: TextStyle(fontSize: 12, color: AppTheme.textFaint),
              ),
            ),
        ],
      ),
    );
  }

  Widget _activityCard() {
    final rows = _history.take(6).toList();
    String label(Map<String, dynamic> r) => switch (r['kind']) {
      'deposit' => (r['note'] as String?) ?? 'Deposit',
      'payment' => 'Spend recorded',
      'manual' => 'Balance edited',
      'trip' => 'Trip spend',
      'accounts' => 'Account balances changed',
      'seed' => 'Starting balance',
      'opening' => 'Balance before history began',
      _ => 'Change',
    };
    return AppCard(
      radius: 20,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Recent activity',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: AppTheme.textMuted,
            ),
          ),
          const SizedBox(height: 8),
          if (rows.isEmpty)
            Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'No activity yet. Money routed into this goal shows up here.',
                style: TextStyle(color: AppTheme.textMuted, fontSize: 14),
              ),
            ),
          for (final r in rows.cast<Map<String, dynamic>>())
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(label(r), style: const TextStyle(fontSize: 14)),
                        Text(
                          _dateLabel(r['created_at'] as String?),
                          style: TextStyle(
                            fontSize: 12,
                            color: AppTheme.textFaint,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Text(
                    '${(r['amount'] as num) >= 0 ? '+' : '−'}${usd((r['amount'] as num).abs())}',
                    style: TextStyle(
                      fontWeight: FontWeight.w500,
                      color: (r['amount'] as num) >= 0
                          ? AppTheme.green
                          : AppTheme.red,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  String _dateLabel(String? iso) {
    final d = DateTime.tryParse(iso ?? '');
    return d == null ? '' : '${monthDay(d)}, ${d.year}';
  }
}
