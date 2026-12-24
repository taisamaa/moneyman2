/// Goals (v0.13.0): the Buckets list and Routing as one thing. A goal is where money is going; "income flow" is how income gets there.
/// Two views of the same data behind one switch: **Goals** (each goal with its progress ring and what funds it) and **Income flow**
/// (where each income goes, what to fix when a goal is short, and the flow diagram). Editing in either updates the other.
library;

import 'package:flutter/material.dart';
import 'package:frontend/core/goal_style.dart';
import 'package:frontend/core/money.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/app_notice.dart';
import 'package:frontend/screens/bucket_detail_screen.dart';
import 'package:frontend/screens/goal_editor_screen.dart';
import 'package:frontend/screens/routing_screen.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/add_row_button.dart';
import 'package:frontend/widgets/carefree_add_money.dart';
import 'package:frontend/widgets/carefree_card.dart';
import 'package:frontend/widgets/empty_state.dart';
import 'package:frontend/widgets/goal/bucket_card.dart';
import 'package:frontend/widgets/skeleton.dart';

class GoalsScreen extends StatefulWidget {
  final ApiService? api;
  const GoalsScreen({super.key, this.api});

  @override
  State<GoalsScreen> createState() => _GoalsScreenState();
}

class _GoalsScreenState extends State<GoalsScreen> {
  late final ApiService _api = widget.api ?? ApiService();
  List<dynamic> _buckets = [];
  List<dynamic> _carefreeFunds = [];
  bool _loading = true;
  bool _failed = false;
  String _view = 'goals'; // 'goals' | 'flow'
  int _flowVersion = 0; // bumped when something changed outside the flow view, so it reloads

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool quiet = false}) async {
    if (!quiet) setState(() => _loading = true);
    try {
      final buckets = await _api.getBuckets();
      List<dynamic> carefree = [];
      try {
        carefree = await _api.getCarefreeFunds();
      } catch (_) {} // the funds are extra: goals still show if they cannot be read
      if (!mounted) return;
      setState(() {
        _buckets = buckets;
        _carefreeFunds = carefree;
        _loading = false;
        _failed = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  void _changedElsewhere() {
    _load(quiet: true);
    setState(() => _flowVersion++);
  }

  Future<void> _openGoal(Map<String, dynamic> bucket) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => BucketDetailScreen(bucketId: bucket['id'] as int, api: widget.api)));
    if (mounted) _changedElsewhere();
  }

  /// Open a fund to look after it, or (no fund given) make another one.
  Future<void> _openCarefree([Map<String, dynamic>? fund]) async {
    final others = _carefreeFunds.cast<Map<String, dynamic>>().where((f) => f['id'] != fund?['id']).map((f) => f['name'] as String).toList();
    final changed = await CarefreeSheet.show(context, api: _api, fund: fund, otherNames: others);
    if (changed == true && mounted) _load(quiet: true);
  }

  /// Set money aside for a fund from an income stream (v0.16.0).
  Future<void> _addMoney(Map<String, dynamic> fund) async {
    final changed = await CarefreeAddMoneySheet.show(context, api: _api, fund: fund);
    if (changed == true && mounted) _load(quiet: true);
  }

  Future<void> _addGoal() async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => GoalEditorScreen(api: widget.api)));
    if (mounted) _changedElsewhere();
  }

  /// Active goals the server says are behind or past due.
  int get _behindCount => _buckets.where((b) {
        final pace = (b['pace'] as Map<String, dynamic>?)?['pace'] as String?;
        return (b['status'] ?? 'active') == 'active' && (pace == 'behind' || pace == 'past_due');
      }).length;

  bool get _anyDated => _buckets.any((b) => ((b['pace'] as Map<String, dynamic>?)?['pace'] as String?) != null && b['target_amount'] != null && b['target_date'] != null);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Goals'),
        actions: [
          IconButton(key: const ValueKey('add-goal'), tooltip: 'Add a goal', icon: const Icon(Icons.add_rounded), onPressed: _addGoal),
          IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh_rounded), onPressed: _changedElsewhere),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: SizedBox(
              width: double.infinity,
              child: SegmentedButton<String>(
                key: const ValueKey('goals-view'),
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(value: 'goals', label: Text('Goals${_buckets.isEmpty ? '' : '  ${_buckets.length}'}')),
                  const ButtonSegment(value: 'flow', label: Text('Income flow')),
                ],
                selected: {_view},
                onSelectionChanged: (s) => setState(() => _view = s.first),
              ),
            ),
          ),
          Expanded(
            child: _view == 'flow'
                ? RoutingScreen(key: ValueKey('flow-$_flowVersion'), api: widget.api, embedded: true, onChanged: () => _load(quiet: true))
                : _goalsView(),
          ),
        ],
      ),
    );
  }

  Widget _goalsView() {
    if (_loading) return const Padding(padding: EdgeInsets.all(16), child: SkeletonListGroup(count: 3, padding: EdgeInsets.zero));
    if (_failed && _buckets.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('Could not load your goals.', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w500)),
            const SizedBox(height: 8),
            Text('Check your connection and try again.', style: TextStyle(color: AppTheme.textMuted)),
            const SizedBox(height: 16),
            FilledButton(onPressed: _load, child: const Text('Try again')),
          ]),
        ),
      );
    }
    if (_buckets.isEmpty && _carefreeFunds.isEmpty) {
      // The Carefree fund does not depend on goals, so it is offered here too.
      return Column(children: [
        Expanded(
          child: EmptyStateView(
            icon: Icons.flag_outlined,
            title: 'No goals yet',
            subtitle: 'Create one to start saving toward something',
            addLabel: 'Add a goal',
            onAdd: _addGoal,
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          child: AddRowButton(label: 'Add a Carefree fund', onTap: _openCarefree),
        ),
      ]);
    }
    final behind = _behindCount;
    return RefreshIndicator(
      color: AppTheme.brand,
      onRefresh: () => _load(quiet: true),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 100),
        children: [
          for (final f in _carefreeFunds.cast<Map<String, dynamic>>())
            if (f['negative'] == true)
              _Banner(
                key: ValueKey('carefree-banner-${f['id']}'),
                icon: Icons.warning_amber_rounded,
                color: AppTheme.amber,
                text: '${f['name']} is over by ${usd2(-(f['balance'] as num))}',
                action: 'Open',
                onAction: () => _openCarefree(f),
              ),
          for (final f in _carefreeFunds.cast<Map<String, dynamic>>())
            Padding(padding: const EdgeInsets.only(bottom: 12), child: CarefreeCard(key: ValueKey('carefree-card-${f['id']}'), fund: f, onTap: () => _openCarefree(f), onAddMoney: () => _addMoney(f))),
          if (behind > 0)
            _Banner(
              key: const ValueKey('behind-banner'),
              icon: Icons.warning_amber_rounded,
              color: AppTheme.amber,
              text: '$behind goal${behind == 1 ? ' is' : 's are'} behind pace',
              action: 'Review',
              onAction: () => setState(() => _view = 'flow'),
            )
          else if (_anyDated)
            _Banner(key: const ValueKey('on-pace-banner'), icon: Icons.check_circle_outline_rounded, color: AppTheme.green, text: 'All goals are on pace'),
          for (var i = 0; i < _buckets.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: BucketGoalCard(
                key: ValueKey('goal-${_buckets[i]['id']}'),
                bucket: _buckets[i] as Map<String, dynamic>,
                color: goalColor(_buckets[i] as Map<String, dynamic>, i),
                fmt: usd2,
                onTap: () => _openGoal(_buckets[i] as Map<String, dynamic>),
              ),
            ),
          Padding(padding: const EdgeInsets.only(top: 4), child: AddRowButton(label: 'Add a goal', onTap: _addGoal)),
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: AddRowButton(label: _carefreeFunds.isEmpty ? 'Add a Carefree fund' : 'Add another Carefree fund', onTap: _openCarefree),
          ),
        ],
      ),
    );
  }
}

/// A one-line status above the goals: amber with a Review action when goals are behind, green when they are not.
class _Banner extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String text;
  final String? action;
  final VoidCallback? onAction;
  const _Banner({super.key, required this.icon, required this.color, required this.text, this.action, this.onAction});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(12, 4, 8, 4),
      decoration: noticeDecoration(),
      child: Row(children: [
        NoticeIcon(icon: icon, color: color),
        const SizedBox(width: 12),
        Expanded(child: Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text(text, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)))),
        if (action != null) TextButton(onPressed: onAction, style: TextButton.styleFrom(minimumSize: const Size(0, 40)), child: Text(action!)),
      ]),
    );
  }
}
