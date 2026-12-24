/// The Dashboard's Overview tab (v0.11.0): a member's own set of widgets, which they can reorder, resize, hide and reset.
///
/// Everyone starts from the MoneyMan default layout; customizing saves a private copy for that member in that ledger. Each widget
/// loads only the data it needs, and only once it is on screen, so a hidden widget costs nothing. A widget that cannot load shows a short
/// message instead of breaking the rest.
library;

import 'package:flutter/material.dart';
import 'package:frontend/core/dashboard_layout.dart';
import 'package:frontend/core/money.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/app_card.dart';
import 'package:frontend/widgets/net_worth_widgets.dart';
import 'package:frontend/widgets/overview/overview_widgets.dart';

class DashboardOverview extends StatefulWidget {
  final ApiService? api;

  /// Already loaded by the Dashboard screen.
  final List<dynamic> buckets;
  final List<dynamic> netWorthHistory;
  final Map<String, dynamic>? netWorthBreakdown;
  final String netWorthRange;
  final ValueChanged<String> onNetWorthRange;

  final ValueChanged<Map<String, dynamic>> onOpenGoal;
  final VoidCallback? onSeeGoals;
  final VoidCallback? onOpenBudgets;
  final VoidCallback? onOpenRecurring;
  final VoidCallback? onOpenTrips;
  final VoidCallback? onOpenInvest;
  final VoidCallback? onOpenTransactions;
  final VoidCallback? onReviewUncategorized;
  final VoidCallback? onUpdateBalances;
  final void Function(Map<String, dynamic> problem)? onFixBank;

  /// Pull-to-refresh: refresh what the Dashboard screen owns; the Overview then reloads its own data.
  final Future<void> Function()? onRefresh;
  final DateTime? now;

  const DashboardOverview({
    super.key,
    this.api,
    required this.buckets,
    required this.netWorthHistory,
    required this.netWorthBreakdown,
    required this.netWorthRange,
    required this.onNetWorthRange,
    required this.onOpenGoal,
    this.onSeeGoals,
    this.onOpenBudgets,
    this.onOpenRecurring,
    this.onOpenTrips,
    this.onOpenInvest,
    this.onOpenTransactions,
    this.onReviewUncategorized,
    this.onUpdateBalances,
    this.onFixBank,
    this.onRefresh,
    this.now,
  });

  @override
  State<DashboardOverview> createState() => _DashboardOverviewState();
}

/// What each widget needs from the server. Widgets that share a source share one request.
const Map<String, String> _sourceOf = {
  'runway': 'overview',
  'savings': 'overview',
  'cashflow': 'overview',
  'spending': 'overview',
  'attention': 'overview',
  'budget': 'budget',
  'upcoming': 'recurring',
  'recent': 'recent',
  'invest': 'invest',
  'trips': 'trips',
};

class _DashboardOverviewState extends State<DashboardOverview> {
  late final ApiService _api = widget.api ?? ApiService();

  OverviewLayout? _layout; // what the server has for this member
  OverviewLayout? _draft; // non-null while customizing
  bool _layoutFailed = false;
  bool _saving = false;

  final Map<String, Object?> _data = {};
  final Set<String> _loading = {};
  final Set<String> _failed = {};

  bool get _editing => _draft != null;
  DateTime get _now => widget.now ?? DateTime.now();

  @override
  void initState() {
    super.initState();
    _loadLayout();
  }

  Future<void> _loadLayout() async {
    try {
      final json = await _api.getDashboardLayout();
      if (!mounted) return;
      setState(() {
        _layout = OverviewLayout.fromJson(json);
        _layoutFailed = false;
      });
    } catch (_) {
      // The Overview still works with the default layout; saving a customization will say if the server is unreachable.
      if (!mounted) return;
      setState(() {
        _layout = defaultOverviewLayout();
        _layoutFailed = true;
      });
    }
    _loadVisible();
  }

  void _loadVisible() {
    for (final p in (_draft ?? _layout)?.visible ?? const <Placement>[]) {
      final source = _sourceOf[p.id];
      if (source != null) _load(source);
    }
  }

  Future<void> _load(String source, {bool force = false}) async {
    if (_loading.contains(source) || (!force && (_data.containsKey(source) || _failed.contains(source)))) return;
    setState(() {
      _loading.add(source);
      _failed.remove(source);
    });
    try {
      final Object? value = switch (source) {
        'overview' => await _api.getDashboardOverview(),
        'budget' => await _api.getBudgets(),
        'recurring' => await Future.wait([_api.getRecurring(kind: 'expense'), _api.getRecurring(kind: 'income')]),
        'recent' => await _api.getTransactions(limit: 5),
        'invest' => await _api.getInvestments(),
        'trips' => await Future.wait([_api.getTrips(), _api.getTripBucket()]),
        _ => null,
      };
      if (!mounted) return;
      setState(() {
        _data[source] = value;
        _loading.remove(source);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _failed.add(source);
        _loading.remove(source);
      });
    }
  }

  Future<void> _refresh() async {
    await widget.onRefresh?.call();
    _data.clear();
    _failed.clear();
    await _loadLayout();
  }

  // ── Customizing ───────────────────────────────────────────────────────────

  void _startEditing() => setState(() => _draft = _layout ?? defaultOverviewLayout());

  void _cancelEditing() => setState(() => _draft = null);

  void _edit(OverviewLayout next) {
    setState(() => _draft = next);
    _loadVisible();
  }

  Future<void> _saveEditing() async {
    final draft = _draft;
    if (draft == null) return;
    setState(() => _saving = true);
    try {
      final saved = await _api.saveDashboardLayout(draft.widgets.map((w) => w.toJson()).toList());
      if (!mounted) return;
      setState(() {
        _layout = OverviewLayout.fromJson(saved);
        _draft = null;
        _saving = false;
      });
      _snack('Layout saved');
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      _snack('Could not save the layout. Check your connection and try again.');
    }
  }

  Future<void> _resetLayout() async {
    final ok = await showModalBottomSheet<bool>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Reset to the MoneyMan default?', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
              const SizedBox(height: 8),
              Text('Your widgets, their order and sizes go back to the default. Other members keep their own layouts.',
                  style: TextStyle(color: AppTheme.textMuted, height: 1.4)),
              const SizedBox(height: 16),
              Row(children: [
                Expanded(child: OutlinedButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel'))),
                const SizedBox(width: 8),
                Expanded(child: FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Reset layout'))),
              ]),
            ],
          ),
        ),
      ),
    );
    if (ok != true) return;
    try {
      final reset = await _api.resetDashboardLayout();
      if (!mounted) return;
      setState(() {
        _layout = OverviewLayout.fromJson(reset);
        _draft = null;
      });
      _loadVisible();
      _snack('Back to the MoneyMan default');
    } catch (_) {
      if (mounted) _snack('Could not reset the layout. Check your connection and try again.');
    }
  }

  void _snack(String text) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final layout = _draft ?? _layout;
    if (layout == null) {
      return Center(child: CircularProgressIndicator(color: AppTheme.brand));
    }
    return RefreshIndicator(
      color: AppTheme.brand,
      onRefresh: _refresh,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(child: _header(layout)),
          if (_editing) ..._editSlivers(layout) else _viewSliver(layout),
          const SliverToBoxAdapter(child: SizedBox(height: 100)),
        ],
      ),
    );
  }

  Widget _header(OverviewLayout layout) {
    if (_editing) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 12, 8, 12),
          decoration: BoxDecoration(
            color: AppTheme.brand.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppTheme.brand.withValues(alpha: 0.3)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Customizing your dashboard', style: TextStyle(fontWeight: FontWeight.w600)),
                    SizedBox(height: 2),
                    Text('Drag the handle to reorder. Hide what you do not use.', style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.35)),
                  ],
                ),
              ),
              TextButton(onPressed: _saving ? null : _cancelEditing, child: const Text('Cancel')),
              FilledButton(
                key: const ValueKey('overview-done'),
                onPressed: _saving ? null : _saveEditing,
                style: FilledButton.styleFrom(minimumSize: const Size(0, 38), padding: const EdgeInsets.symmetric(horizontal: 16)),
                child: _saving
                    ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.onBrand))
                    : const Text('Done'),
              ),
            ],
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Your dashboard', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                Text(
                  _layoutFailed
                      ? 'Could not load your layout. Showing the default.'
                      : layout.isDefault
                          ? 'MoneyMan default layout'
                          : 'Your custom layout · only you see it',
                  style: TextStyle(fontSize: 12, color: _layoutFailed ? AppTheme.amber : AppTheme.textMuted),
                ),
              ],
            ),
          ),
          OutlinedButton(
            key: const ValueKey('overview-customize'),
            onPressed: _startEditing,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 36),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              side: BorderSide(color: AppTheme.fg.withValues(alpha: 0.12)),
              foregroundColor: AppTheme.textMuted,
            ),
            child: const Text('Customize'),
          ),
        ],
      ),
    );
  }

  // Normal view: widgets in order, adjacent half-size widgets sharing a row.
  Widget _viewSliver(OverviewLayout layout) {
    final rows = <Widget>[];
    final vis = layout.visible;
    var i = 0;
    while (i < vis.length) {
      final p = vis[i];
      if (p.size == WidgetSize.half) {
        final next = i + 1 < vis.length && vis[i + 1].size == WidgetSize.half ? vis[i + 1] : null;
        // IntrinsicHeight so two half-size cards in a row end up the same height.
        rows.add(IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: _slot(p)),
              const SizedBox(width: 12),
              Expanded(child: next == null ? const SizedBox.shrink() : _slot(next)),
            ],
          ),
        ));
        i += next == null ? 1 : 2;
      } else {
        rows.add(_slot(p));
        i += 1;
      }
    }
    if (rows.isEmpty) {
      rows.add(Padding(
        padding: EdgeInsets.symmetric(vertical: 40),
        child: Text('Every widget is hidden. Tap Customize to add some back.', textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textMuted)),
      ));
    }
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      sliver: SliverList(
        delegate: SliverChildBuilderDelegate(
          (context, index) => Padding(padding: const EdgeInsets.only(bottom: 12), child: rows[index]),
          childCount: rows.length,
        ),
      ),
    );
  }

  List<Widget> _editSlivers(OverviewLayout layout) {
    final vis = layout.visible;
    final hidden = layout.hiddenWidgets;
    return [
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        sliver: SliverReorderableList(
          itemCount: vis.length,
          // onReorderItem already accounts for the removed item, so newIndex is the slot among the other visible widgets.
          onReorderItem: (oldIndex, newIndex) => _edit(layout.moveVisible(oldIndex, newIndex)),
          itemBuilder: (context, index) {
            final p = vis[index];
            // Material so chips and ink still work while the tile is dragged (a dragged tile floats in the overlay, outside the page).
            return Padding(
              key: ValueKey('edit-${p.id}'),
              padding: const EdgeInsets.only(bottom: 8),
              child: Material(
                type: MaterialType.transparency,
                child: _EditTile(
                index: index,
                spec: specFor(p.id)!,
                size: p.size,
                onToggleSize: () => _edit(layout.toggleSize(p.id)),
                onHide: () => _edit(layout.hide(p.id)),
              ),
              ),
            );
          },
        ),
      ),
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        sliver: SliverToBoxAdapter(child: _tray(layout, hidden)),
      ),
    ];
  }

  Widget _tray(OverviewLayout layout, List<Placement> hidden) {
    return AppCard(
      radius: 20,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(hidden.isEmpty ? 'All widgets are on your dashboard' : 'Add a widget',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
          for (final p in hidden)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(specFor(p.id)!.title, style: const TextStyle(fontWeight: FontWeight.w500)),
                        Text(specFor(p.id)!.description, style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.35)),
                      ],
                    ),
                  ),
                  IconButton(
                    key: ValueKey('add-${p.id}'),
                    tooltip: 'Add ${specFor(p.id)!.title}',
                    onPressed: () => _edit(layout.show(p.id)),
                    style: IconButton.styleFrom(
                      backgroundColor: AppTheme.brand.withValues(alpha: 0.16),
                      side: BorderSide(color: AppTheme.brand.withValues(alpha: 0.5)),
                    ),
                    icon: const Icon(Icons.add_rounded, size: 20),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 12),
          OutlinedButton(
            key: const ValueKey('overview-reset'),
            onPressed: _resetLayout,
            child: const Text('Reset to the MoneyMan default'),
          ),
        ],
      ),
    );
  }

  // ── One widget ────────────────────────────────────────────────────────────

  Widget _slot(Placement p) {
    final half = p.size == WidgetSize.half;
    final source = _sourceOf[p.id];
    if (source != null) {
      if (_failed.contains(source)) return _message(p.id, 'Could not load this right now. Pull down to try again.');
      if (!_data.containsKey(source)) return _loadingCard(p.id);
    }
    return switch (p.id) {
      'nw' => _netWorth(),
      'goals' => GoalsCard(buckets: widget.buckets, onOpen: widget.onOpenGoal, onSeeAll: widget.onSeeGoals),
      'runway' => RunwayCard(runway: _overview['runway'] as Map<String, dynamic>?),
      'savings' => SavingsRateCard(lastThirty: (_overview['cash_flow'] as Map<String, dynamic>?)?['last_30'] as Map<String, dynamic>?),
      'cashflow' => CashFlowCard(cashFlow: _overview['cash_flow'] as Map<String, dynamic>? ?? const {}),
      'spending' => SpendingCard(rows: _overview['spending'] as List<dynamic>? ?? const []),
      'attention' => AttentionCard(
          attention: _overview['attention'] as Map<String, dynamic>? ?? const {},
          onReview: widget.onReviewUncategorized,
          onUpdateBalances: widget.onUpdateBalances,
          onFixBank: widget.onFixBank,
        ),
      'budget' => BudgetCard(budgets: Map<String, dynamic>.from(_data['budget'] as Map), now: widget.now, onMore: widget.onOpenBudgets),
      'upcoming' => _upcoming(),
      'recent' => RecentCard(transactions: _data['recent'] as List<dynamic>, onMore: widget.onOpenTransactions),
      'invest' => InvestCard(accounts: _data['invest'] as List<dynamic>, onMore: widget.onOpenInvest),
      'trips' => _trips(half),
      _ => const SizedBox.shrink(),
    };
  }

  Map<String, dynamic> get _overview => Map<String, dynamic>.from((_data['overview'] as Map?) ?? const {});

  Widget _netWorth() {
    return Column(
      children: [
        NetWorthTrendSection(
          points: widget.netWorthHistory,
          range: widget.netWorthRange,
          fmt: usd2,
          onRangeChanged: widget.onNetWorthRange,
          outerPadding: EdgeInsets.zero,
        ),
        if (widget.netWorthHistory.length >= 2) ...[
          const SizedBox(height: 8),
          NetWorthStatsStrip(points: widget.netWorthHistory, now: widget.now),
        ],
        NetWorthBreakdownCard(breakdown: widget.netWorthBreakdown, fmt: usd2, outerPadding: const EdgeInsets.only(top: 8)),
      ],
    );
  }

  Widget _upcoming() {
    final lists = _data['recurring'] as List<dynamic>;
    return UpcomingCard(
      items: upcomingItems(lists[0] as List<dynamic>, lists[1] as List<dynamic>, now: _now),
      now: _now,
      onMore: widget.onOpenRecurring,
    );
  }

  Widget _trips(bool half) {
    final lists = _data['trips'] as List<dynamic>;
    final link = Map<String, dynamic>.from(lists[1] as Map);
    return TripsCard(
      trip: tripToShow(lists[0] as List<dynamic>, _now),
      linkedBucket: link['linked'] as Map<String, dynamic>?,
      now: _now,
      half: half,
      onMore: widget.onOpenTrips,
    );
  }

  Widget _loadingCard(String id) {
    return AppCard(
      radius: 20,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(specFor(id)?.title ?? '',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
          const SizedBox(height: 12),
          ClipRRect(borderRadius: BorderRadius.circular(4), child: const LinearProgressIndicator(minHeight: 4)),
        ],
      ),
    );
  }

  Widget _message(String id, String text) {
    return AppCard(
      radius: 20,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(specFor(id)?.title ?? '',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
          const SizedBox(height: 8),
          Text(text, style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.4)),
        ],
      ),
    );
  }
}

/// A widget as it appears while customizing: its name and description, a drag handle, a size switch and a hide button.
class _EditTile extends StatelessWidget {
  final int index;
  final WidgetSpec spec;
  final WidgetSize size;
  final VoidCallback onToggleSize;
  final VoidCallback onHide;
  const _EditTile({required this.index, required this.spec, required this.size, required this.onToggleSize, required this.onHide});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
      decoration: BoxDecoration(
        color: AppTheme.brand.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.brandLight.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          ReorderableDragStartListener(
            index: index,
            child: Container(
              key: ValueKey('grip-${spec.id}'),
              width: 40,
              height: 40,
              margin: const EdgeInsets.only(right: 8),
              decoration: BoxDecoration(color: AppTheme.surfaceHigher, borderRadius: BorderRadius.circular(12)),
              child: Icon(Icons.drag_indicator_rounded, size: 20, color: AppTheme.textMuted),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(spec.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w500)),
                Text(spec.description, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.3)),
              ],
            ),
          ),
          if (spec.canResize)
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: ChoiceChip(
                key: ValueKey('size-${spec.id}'),
                label: Text(size == WidgetSize.half ? 'Half' : 'Wide'),
                selected: false,
                onSelected: (_) => onToggleSize(),
                visualDensity: VisualDensity.compact,
              ),
            ),
          IconButton(
            key: ValueKey('hide-${spec.id}'),
            tooltip: 'Hide ${spec.title}',
            onPressed: onHide,
            icon: Icon(Icons.visibility_off_outlined, size: 20, color: AppTheme.textMuted),
          ),
        ],
      ),
    );
  }
}
