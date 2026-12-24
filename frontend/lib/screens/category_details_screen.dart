import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:frontend/core/spend_total.dart';

import 'package:frontend/core/category_icons.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/investments_screen.dart' show fmtMoney;
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/skeleton.dart';

const _kMonthNames = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December',
];
const _kMonthAbbr = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

// Same floor as the Expenses tab's own Month picker (kEarliestSelectableMonth
// in expenses_screen.dart) — no real usage history before this, for either
// a month or a year.
final _kFloorYear = 2026;

String _iso(DateTime dt) =>
    '${dt.year.toString().padLeft(4, '0')}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';

Color _hex(String? hex, {Color? fallback}) {
  fallback ??= AppTheme.brand;
  if (hex == null || hex.isEmpty) return fallback;
  var h = hex.replaceFirst('#', '');
  if (h.length == 6) h = 'FF$h';
  final v = int.tryParse(h, radix: 16);
  return v == null ? fallback : Color(v);
}

/// Full-screen drill-in from the Expenses tab's "BY CATEGORY" / "BY SOURCE"
/// card: a swipeable month-or-year view with a tap-to-select donut + legend
/// (multi-select, mirrors the tab's own pill-row filter) and the matching
/// transaction list, grouped by month when paging by year. Reuses the same
/// summary/transactions endpoints the Expenses tab itself calls — no new
/// backend surface, just a focused, page-able view on the same data.
class CategoryDetailsScreen extends StatefulWidget {
  final String periodType; // 'month' | 'year'
  final DateTime initialDate;
  final String kind; // 'expense' | 'income'
  final List<dynamic> categories; // this kind's categories, already loaded by the caller
  final Set<int>? initialSelectedCategoryIds; // null = every category (matches the tab's own filter state)

  const CategoryDetailsScreen({
    super.key,
    required this.periodType,
    required this.initialDate,
    required this.kind,
    required this.categories,
    required this.initialSelectedCategoryIds,
  });

  @override
  State<CategoryDetailsScreen> createState() => _CategoryDetailsScreenState();
}

class _CategoryDetailsScreenState extends State<CategoryDetailsScreen> {
  final _api = ApiService();
  late String _periodType;
  late DateTime _anchor; // first of the month, or Jan 1 of the year
  Set<int>? _selected; // null = unfiltered (every category, including uncategorized)
  bool _loading = true;
  String? _error;
  List<dynamic> _breakdown = []; // this period's full, unfiltered per-category totals — drives the donut/legend
  List<dynamic> _transactions = []; // filtered to _selected — drives the list below

  @override
  void initState() {
    super.initState();
    _periodType = widget.periodType;
    _anchor = _periodType == 'month'
        ? DateTime(widget.initialDate.year, widget.initialDate.month, 1)
        : DateTime(widget.initialDate.year, 1, 1);
    _selected = widget.initialSelectedCategoryIds;
    _load();
  }

  Set<int> get _allIds => widget.categories.map((c) => c['id'] as int).toSet();

  (DateTime, DateTime) get _range {
    if (_periodType == 'month') {
      return (_anchor, DateTime(_anchor.year, _anchor.month + 1, 0));
    }
    return (DateTime(_anchor.year, 1, 1), DateTime(_anchor.year, 12, 31));
  }

  bool get _canGoPrev => _periodType == 'month' ? _anchor.year > _kFloorYear || _anchor.month > 1 : _anchor.year > _kFloorYear;

  bool get _canGoNext {
    final now = DateTime.now();
    if (_periodType == 'month') {
      final next = DateTime(_anchor.year, _anchor.month + 1, 1);
      return !next.isAfter(DateTime(now.year, now.month, 1));
    }
    return _anchor.year < now.year;
  }

  void _shift(int delta) {
    if (delta < 0 && !_canGoPrev) return;
    if (delta > 0 && !_canGoNext) return;
    setState(() {
      _anchor = _periodType == 'month'
          ? DateTime(_anchor.year, _anchor.month + delta, 1)
          : DateTime(_anchor.year + delta, 1, 1);
    });
    _load();
  }

  String get _periodLabel =>
      _periodType == 'month' ? '${_kMonthNames[_anchor.month - 1]} ${_anchor.year}' : '${_anchor.year}';

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final (start, end) = _range;
      final results = await Future.wait([
        // Unfiltered — the donut/legend need every category's real share of
        // the period, not just the currently-selected subset.
        _api.getExpenseSummary(start: _iso(start), end: _iso(end)),
        _api.getTransactions(
          kind: widget.kind,
          categoryIds: _selected?.toList(),
          start: _iso(start),
          end: _iso(end),
          limit: 1000,
        ),
      ]);
      if (!mounted) return;
      final summary = results[0] as Map<String, dynamic>;
      setState(() {
        _breakdown = (summary[widget.kind == 'expense' ? 'expense_by_category' : 'income_by_category'] as List?) ?? [];
        _transactions = results[1] as List<dynamic>;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load details.';
      });
    }
  }

  void _toggle(int id) {
    final current = {...(_selected ?? _allIds)};
    if (current.contains(id)) {
      if (current.length == 1) return; // always at least one selected
      current.remove(id);
    } else {
      current.add(id);
    }
    final normalized = current.length >= _allIds.length && _allIds.every(current.contains) ? null : current;
    setState(() => _selected = normalized);
    _load();
  }

  void _selectAll() {
    if (_selected == null) return;
    setState(() => _selected = null);
    _load();
  }

  double get _selectedTotal => heroTotal(_transactions);

  Map<int, dynamic> get _categoriesById => {for (final c in widget.categories) c['id'] as int: c};

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.bg,
      appBar: AppBar(
        backgroundColor: AppTheme.bg,
        title: Text(_periodLabel),
        actions: [
          IconButton(
            icon: const Icon(Icons.chevron_left_rounded),
            tooltip: _periodType == 'month' ? 'Previous month' : 'Previous year',
            onPressed: _canGoPrev ? () => _shift(-1) : null,
          ),
          IconButton(
            icon: const Icon(Icons.chevron_right_rounded),
            tooltip: _periodType == 'month' ? 'Next month' : 'Next year',
            onPressed: _canGoNext ? () => _shift(1) : null,
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragEnd: (details) {
          final v = details.primaryVelocity ?? 0;
          if (v.abs() < 200) return;
          // Swipe left (negative velocity) -> next period, same convention
          // as a calendar month view; swipe right -> previous.
          if (v < 0) {
            _shift(1);
          } else {
            _shift(-1);
          }
        },
        child: _loading
            ? const Padding(padding: EdgeInsets.all(16), child: SkeletonListGroup(count: 5, padding: EdgeInsets.zero))
            : _error != null
                ? Center(child: Text(_error!, style: TextStyle(color: AppTheme.red)))
                : RefreshIndicator(
                    onRefresh: _load,
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
                      children: [
                        _SelectedSpendCard(total: _selectedTotal, summary: _selectionSummary()),
                        const SizedBox(height: 16),
                        _DonutLegendCard(
                          kind: widget.kind,
                          breakdown: _breakdown,
                          categoriesById: {for (final c in widget.categories) c['id'] as int: c},
                          selected: _selected ?? _allIds,
                          onToggle: _toggle,
                          onSelectAll: _selectAll,
                        ),
                        const SizedBox(height: 24),
                        if (_periodType == 'year')
                          ..._buildGroupedByMonth()
                        else
                          ..._buildFlatList(),
                      ],
                    ),
                  ),
      ),
    );
  }

  String _selectionSummary() {
    final selectedCount = (_selected ?? _allIds).length;
    final total = _allIds.length;
    if (selectedCount == 0) return '0 of $total categories selected';
    final (start, end) = _range;
    final rangeLabel = _periodType == 'month'
        ? '${_kMonthAbbr[start.month - 1]} 1–${end.day}, ${start.year}'
        : 'Jan 1–Dec 31, ${start.year}';
    return '$selectedCount of $total categories · $rangeLabel';
  }

  List<Widget> _buildFlatList() {
    return [
      Padding(
        padding: const EdgeInsets.only(left: 4, bottom: 8),
        child: Text(
          'Transactions (${_transactions.length})',
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.textMuted),
        ),
      ),
      if (_transactions.isEmpty)
        _emptyTxnState()
      else
        for (final t in _transactions) ...[
          _txnRow(t as Map<String, dynamic>),
          const SizedBox(height: 8),
        ],
    ];
  }

  Widget _txnRow(Map<String, dynamic> t) {
    final cat = _categoriesById[t['category_id'] as int?];
    return _DetailsTxnRow(txn: t, categoryIconName: cat?['icon'] as String?, categoryColor: cat?['color'] as String?);
  }

  List<Widget> _buildGroupedByMonth() {
    // Group the already-fetched, already-filtered list by calendar month —
    // no separate fetch per month, just a client-side partition of one
    // full-year result set (real per-account data, capped at 1000 rows,
    // comfortably covers a personal year even across several categories).
    final groups = <String, List<dynamic>>{};
    for (final t in _transactions) {
      final d = DateTime.parse(t['date'] as String);
      final key = '${_kMonthNames[d.month - 1]} ${d.year}';
      groups.putIfAbsent(key, () => []).add(t);
    }
    final sortedKeys = groups.keys.toList()
      ..sort((a, b) => (groups[b]!.first['date'] as String).compareTo(groups[a]!.first['date'] as String));

    return [
      Padding(
        padding: const EdgeInsets.only(left: 4, bottom: 8),
        child: Text(
          'Transactions (${_transactions.length})',
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.textMuted),
        ),
      ),
      if (_transactions.isEmpty)
        _emptyTxnState()
      else
        for (final key in sortedKeys) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
            child: Text(key, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
          ),
          for (final t in groups[key]!) ...[
            _txnRow(t as Map<String, dynamic>),
            const SizedBox(height: 8),
          ],
        ],
    ];
  }

  Widget _emptyTxnState() => Padding(
        padding: const EdgeInsets.symmetric(vertical: 36),
        child: Center(
          child: Text(
            'Select a category above to see its transactions.',
            style: TextStyle(color: AppTheme.textFaint, fontSize: 14),
          ),
        ),
      );
}

class _SelectedSpendCard extends StatelessWidget {
  final double total;
  final String summary;
  const _SelectedSpendCard({required this.total, required this.summary});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: AppTheme.surfaceHigh,
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.08)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Selected spend', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
          const SizedBox(height: 8),
          Text(fmtMoney(total), style: const TextStyle(fontSize: 36, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          Text(summary, style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
        ],
      ),
    );
  }
}

class _DonutLegendCard extends StatelessWidget {
  final String kind;
  final List<dynamic> breakdown; // unfiltered per-category totals for the period
  final Map<int, dynamic> categoriesById;
  final Set<int> selected;
  final ValueChanged<int> onToggle;
  final VoidCallback onSelectAll;

  const _DonutLegendCard({
    required this.kind,
    required this.breakdown,
    required this.categoriesById,
    required this.selected,
    required this.onToggle,
    required this.onSelectAll,
  });

  @override
  Widget build(BuildContext context) {
    final total = breakdown.fold(0.0, (s, r) => s + ((r['amount'] as num?)?.toDouble() ?? 0));
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07)),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  kind == 'expense' ? 'By category · tap to select' : 'By source · tap to select',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.textMuted),
                ),
              ),
              TextButton(
                onPressed: onSelectAll,
                style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: Size.zero, tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                child: Text('Select all', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.brandLight)),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (breakdown.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 20),
              child: Center(child: Text('Nothing in this period.', style: TextStyle(color: AppTheme.textFaint, fontSize: 14))),
            )
          else
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 108,
                  height: 108,
                  child: PieChart(
                    PieChartData(
                      sectionsSpace: 2,
                      centerSpaceRadius: 34,
                      sections: [
                        for (final r in breakdown)
                          PieChartSectionData(
                            value: (r['amount'] as num?)?.toDouble() ?? 0,
                            color: selected.contains(r['category_id'] as int?)
                                ? _hex(r['color'] as String?)
                                : AppTheme.fg.withValues(alpha: 0.12),
                            title: '',
                            radius: 20,
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final r in breakdown)
                        _LegendRow(
                          name: (r['category_name'] as String?) ?? 'Uncategorized',
                          amountFmt: fmtMoney((r['amount'] as num?)?.toDouble() ?? 0),
                          pctLabel: total > 0 ? '${(((r['amount'] as num?)?.toDouble() ?? 0) / total * 100).toStringAsFixed(0)}%' : '0%',
                          color: _hex(r['color'] as String?),
                          icon: categoryIcon(categoriesById[r['category_id'] as int?]?['icon'] as String?),
                          isSelected: selected.contains(r['category_id'] as int?),
                          onTap: r['category_id'] == null ? null : () => onToggle(r['category_id'] as int),
                        ),
                    ],
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

class _LegendRow extends StatelessWidget {
  final String name;
  final String amountFmt;
  final String pctLabel;
  final Color color;
  final IconData icon;
  final bool isSelected;
  final VoidCallback? onTap;
  const _LegendRow({
    required this.name,
    required this.amountFmt,
    required this.pctLabel,
    required this.color,
    required this.icon,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
        child: Opacity(
          opacity: isSelected ? 1 : 0.45,
          child: Row(
            children: [
              Container(
                width: 22, height: 22,
                decoration: BoxDecoration(color: color.withValues(alpha: 0.18), shape: BoxShape.circle),
                alignment: Alignment.center,
                child: Icon(icon, size: 11, color: color),
              ),
              const SizedBox(width: 8),
              Expanded(child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500))),
              const SizedBox(width: 8),
              Text(amountFmt, style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
              const SizedBox(width: 4),
              Text(pctLabel, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textFaint)),
              const SizedBox(width: 8),
              if (onTap != null)
                Icon(
                  isSelected ? Icons.check_circle_rounded : Icons.circle_outlined,
                  size: 16,
                  color: isSelected ? color : AppTheme.fg.withValues(alpha: 0.25),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DetailsTxnRow extends StatelessWidget {
  final Map<String, dynamic> txn;
  final String? categoryIconName;
  final String? categoryColor;
  const _DetailsTxnRow({required this.txn, required this.categoryIconName, required this.categoryColor});

  @override
  Widget build(BuildContext context) {
    final amount = (txn['amount'] as num).toDouble();
    final categoryName = txn['category_name'] as String?;
    final color = _hex(categoryColor);
    final date = DateTime.tryParse(txn['date'] as String? ?? '');
    final dateLabel = date == null ? '' : '${_kMonthAbbr[date.month - 1]} ${date.day}';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.06)),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Container(
            width: 34, height: 34,
            decoration: BoxDecoration(color: color.withValues(alpha: 0.16), shape: BoxShape.circle),
            alignment: Alignment.center,
            child: Icon(categoryIcon(categoryIconName), size: 17, color: color),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(txn['description'] as String? ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
                const SizedBox(height: 2),
                Text(
                  [dateLabel, categoryName ?? 'Uncategorized', txn['account_name'] as String?].whereType<String>().join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: AppTheme.textFaint),
                ),
              ],
            ),
          ),
          Text(fmtMoney(amount.abs(), sign: false), style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }
}
