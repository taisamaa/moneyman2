import 'package:flutter/material.dart';

import 'package:frontend/core/category_icons.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/budget_categories_screen.dart';
import 'package:frontend/screens/investments_screen.dart' show fmtMoney;
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/skeleton.dart';
import 'package:frontend/core/error_text.dart';

const _monthNames = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const _fullMonthNames = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December',
];

String _monthKey(DateTime m) => '${m.year.toString().padLeft(4, '0')}-${m.month.toString().padLeft(2, '0')}';

DateTime _parseKey(String key) {
  final p = key.split('-');
  return DateTime(int.parse(p[0]), int.parse(p[1]));
}

/// 'Jun 2026' for a 'YYYY-MM' key.
String _keyLabel(String key) {
  final m = _parseKey(key);
  return '${_monthNames[m.month - 1]} ${m.year}';
}

Color _hexColor(String? hex) {
  if (hex == null || hex.isEmpty) return AppTheme.brandLight;
  return Color(int.parse('FF${hex.replaceFirst('#', '')}', radix: 16));
}

/// Budget vs. actual, in a table — for one month, or for the ledger's whole
/// budget year up to a chosen month. Budgets are effective-dated (a change
/// applies to one month or from that month on), so any past month can be
/// looked at as it was budgeted then. Groups (budget categories) and which
/// expense categories they hold are managed on BudgetCategoriesScreen.
class BudgetSnapshotScreen extends StatefulWidget {
  const BudgetSnapshotScreen({super.key});

  @override
  State<BudgetSnapshotScreen> createState() => _BudgetSnapshotScreenState();
}

class _BudgetSnapshotScreenState extends State<BudgetSnapshotScreen> {
  final _api = ApiService();
  late DateTime _month;
  String _view = 'month';
  bool _loading = true;
  String? _error;
  Map<String, dynamic>? _data;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _month = DateTime(now.year, now.month);
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final d = await _api.getBudgetSnapshot(month: _monthKey(_month), view: _view);
      if (mounted) setState(() => _data = d);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not load the budget snapshot.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _shift(int months) {
    setState(() => _month = DateTime(_month.year, _month.month + months));
    _load();
  }

  Future<void> _pickMonth() async {
    final picked = await showDialog<DateTime>(context: context, builder: (_) => _MonthPickerDialog(initial: _month));
    if (picked != null) {
      setState(() => _month = picked);
      _load();
    }
  }

  Future<void> _manageCategories() async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => const BudgetCategoriesScreen()));
    if (mounted) await _load();
  }

  Future<void> _openLedgerSettings() async {
    final changed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppTheme.surface,
      builder: (_) => const _LedgerSettingsSheet(),
    );
    if (changed == true && mounted) await _load();
  }

  Future<void> _editBudget(Map<String, dynamic> row) async {
    final changed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppTheme.surface,
      builder: (_) => _EditBudgetSheet(row: row, month: _month, isYearView: _view == 'year'),
    );
    if (changed == true && mounted) await _load();
  }

  Future<void> _linkTripBucket() async {
    final changed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppTheme.surface,
      builder: (_) => const _TripBucketSheet(),
    );
    if (changed == true && mounted) await _load();
  }

  Future<void> _fillMissing(Map<String, dynamic> row) async {
    final changed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppTheme.surface,
      builder: (_) => _FillMissingSheet(row: row),
    );
    if (changed == true && mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Budget snapshot'),
        actions: [
          IconButton(tooltip: 'Budget categories', icon: const Icon(Icons.tune_rounded), onPressed: _loading ? null : _manageCategories),
          IconButton(tooltip: 'Budget year & members', icon: const Icon(Icons.group_outlined), onPressed: _openLedgerSettings),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
          children: [
            _controls(),
            const SizedBox(height: 12),
            if (_loading && _data == null)
              const SkeletonListGroup(count: 6, padding: EdgeInsets.zero)
            else if (_error != null)
              Padding(padding: const EdgeInsets.only(top: 40), child: Center(child: Text(_error!, style: TextStyle(color: AppTheme.red))))
            else if (_data != null)
              Opacity(opacity: _loading ? 0.5 : 1, child: _view == 'year' ? _yearBody(_data!) : _monthBody(_data!)),
          ],
        ),
      ),
    );
  }

  Widget _controls() {
    final isYear = _view == 'year';
    final year = _data?['budget_year'] as Map<String, dynamic>?;
    return Column(
      children: [
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<String>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 'month', label: Text('Month'), icon: Icon(Icons.calendar_view_month_rounded)),
              ButtonSegment(value: 'year', label: Text('Budget year'), icon: Icon(Icons.date_range_rounded)),
            ],
            selected: {_view},
            onSelectionChanged: (s) {
              setState(() => _view = s.first);
              _load();
            },
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            IconButton(onPressed: () => _shift(-1), icon: const Icon(Icons.chevron_left_rounded)),
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: _pickMonth,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Column(
                    children: [
                      Text(
                        isYear ? (year?['label'] as String? ?? '…') : '${_fullMonthNames[_month.month - 1]} ${_month.year}',
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                      ),
                      if (isYear)
                        Text('through ${_fullMonthNames[_month.month - 1]} ${_month.year}',
                            style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
                    ],
                  ),
                ),
              ),
            ),
            IconButton(onPressed: () => _shift(1), icon: const Icon(Icons.chevron_right_rounded)),
          ],
        ),
      ],
    );
  }

  // ── month view: the table ───────────────────────────────────────────────

  Widget _monthBody(Map<String, dynamic> d) {
    final rows = (d['budget_categories'] as List).cast<Map<String, dynamic>>();
    final totals = d['totals'] as Map<String, dynamic>;
    final trips = (d['trips']['actual'] as num).toDouble();
    final tripBucket = d['trips']['bucket'] as Map<String, dynamic>?;
    final unbudgeted = d['unbudgeted'] as Map<String, dynamic>;
    final unbudgetedTotal = (unbudgeted['actual'] as num).toDouble();
    final carefree = _carefree(d);

    if (rows.isEmpty && trips == 0 && unbudgetedTotal == 0 && tripBucket == null && carefree == 0) {
      return _emptyState();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _tableShell([
          const _HeaderRow(cols: ['Items', 'Budget', 'Actual']),
          for (final r in rows) _monthRow(r),
          if (trips > 0 || tripBucket != null) _tripsRow(trips, tripBucket),
          if (unbudgetedTotal > 0)
            _plainRow('Unbudgeted', null, unbudgetedTotal,
                icon: Icons.help_outline_rounded,
                subtitle: (unbudgeted['categories'] as List).map((c) => c['name']).take(3).join(', ')),
          if (carefree > 0)
            _plainRow('Carefree', null, carefree, icon: Icons.savings_outlined, subtitle: _carefreeNote(d)),
          _plainRow('Total expense', (totals['budget'] as num).toDouble(), (totals['actual'] as num).toDouble(), bold: true, topRule: true),
          _plainRow('Total income', null, (totals['income'] as num).toDouble()),
          _plainRow('Total credits', null, (totals['credits'] as num).toDouble(),
              subtitle: 'Zelle, Venmo, refunds'),
          _plainRow('Net saved', null, (totals['net_saved'] as num).toDouble(),
              bold: true, colorByValue: true, topRule: true, subtitle: 'Income + credits − spend'),
          // HYSA moves are not part of Net saved: they only adjust what carries into next month.
          _plainRow('From HYSA', null, (totals['hysa_from'] as num).toDouble(), icon: Icons.south_west_rounded),
          _plainRow('To HYSA', null, -(totals['hysa_to'] as num).toDouble(), icon: Icons.north_east_rounded),
          _plainRow('Next month starts with', null, (totals['next_month_start'] as num).toDouble(),
              bold: true, topRule: true, subtitle: 'Saved + from − to HYSA'),
        ]),
        const SizedBox(height: 16),
        _fixedVariableCard(totals['by_type'] as Map<String, dynamic>, label: _fullMonthNames[_month.month - 1]),
      ],
    );
  }

  /// Money set aside for Carefree funds in the period (v0.16.0); 0 from a server that does not send it.
  double _carefree(Map<String, dynamic> d) => ((d['carefree'] as Map<String, dynamic>?)?['actual'] as num?)?.toDouble() ?? 0;

  /// The funds the money was set aside for: "Fun, Eating out".
  String _carefreeNote(Map<String, dynamic> d) => ((d['carefree']['funds'] as List?) ?? const []).map((f) => f['name']).take(3).join(', ');

  Widget _monthRow(Map<String, dynamic> r) {
    final set = r['budget_set'] as bool;
    final over = r['over'] as bool;
    return InkWell(
      onTap: () => _editBudget(r),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(flex: 4, child: _nameCell(r, subtitle: set ? null : 'Budget not set')),
            Expanded(flex: 3, child: _numCell(set ? fmtMoney(r['budget'] as num) : '—', dim: !set)),
            Expanded(flex: 3, child: _numCell(fmtMoney(r['actual'] as num), over: over)),
          ],
        ),
      ),
    );
  }

  // ── year view ───────────────────────────────────────────────────────────

  Widget _yearBody(Map<String, dynamic> d) {
    final rows = (d['budget_categories'] as List).cast<Map<String, dynamic>>();
    final totals = d['totals'] as Map<String, dynamic>;
    final year = d['budget_year'] as Map<String, dynamic>;
    final missing = (d['missing_months'] as List).cast<String>();
    final trips = (d['trips']['actual'] as num).toDouble();
    final tripBucket = d['trips']['bucket'] as Map<String, dynamic>?;
    final unbudgetedTotal = (d['unbudgeted']['actual'] as num).toDouble();
    final carefree = _carefree(d);
    final elapsed = year['months_elapsed'] as int;
    final left = year['months_remaining'] as int;
    if (rows.isEmpty && trips == 0 && unbudgetedTotal == 0 && tripBucket == null && carefree == 0) return _emptyState();

    final annual = (totals['annual_budget'] as num).toDouble();
    final actual = (totals['actual'] as num).toDouble();
    final remaining = (totals['remaining'] as num).toDouble();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (d['has_missing_budgets'] == true) _missingBanner(rows, missing),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            color: AppTheme.surfaceHigh,
            border: Border.all(color: AppTheme.fg.withValues(alpha: 0.08)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Spent so far · $elapsed of 12 months', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
              const SizedBox(height: 8),
              Text(fmtMoney(actual), style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w600)),
              const SizedBox(height: 8),
              _statRow('Budget to date', fmtMoney(totals['budget'] as num)),
              _statRow('Full-year budget', fmtMoney(annual)),
              _statRow(remaining >= 0 ? 'Left for the year' : 'Over the year\'s budget',
                  '${fmtMoney(remaining.abs())}${left > 0 && remaining >= 0 ? ' · $left mo left' : ''}',
                  color: remaining >= 0 ? AppTheme.green : AppTheme.red),
              _statRow('Income', fmtMoney(totals['income'] as num)),
              _statRow('Credits', fmtMoney(totals['credits'] as num)),
              _statRow('Net saved', fmtMoney(totals['net_saved'] as num), color: (totals['net_saved'] as num) >= 0 ? AppTheme.green : AppTheme.red),
            ],
          ),
        ),
        const SizedBox(height: 12),
        for (final r in rows) _yearCard(r, left),
        if (trips > 0 || tripBucket != null) _yearTripsCard(trips, tripBucket),
        if (unbudgetedTotal > 0)
          _yearExtraCard('Unbudgeted', unbudgetedTotal, Icons.help_outline_rounded,
              (d['unbudgeted']['categories'] as List).map((c) => c['name']).take(3).join(', ')),
        if (carefree > 0) _yearExtraCard('Carefree', carefree, Icons.savings_outlined, _carefreeNote(d)),
        const SizedBox(height: 4),
        _fixedVariableCard(totals['by_type'] as Map<String, dynamic>, label: 'the year so far'),
      ],
    );
  }

  Widget _missingBanner(List<Map<String, dynamic>> rows, List<String> missing) {
    final withMissing = rows.where((r) => (r['missing_months'] as List).isNotEmpty).toList();
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.tinted(AppTheme.amber),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.amber.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(Icons.warning_amber_rounded, size: 18, color: AppTheme.amber),
            const SizedBox(width: 8),
            const Expanded(child: Text('Not every month\'s budget is entered', style: TextStyle(fontWeight: FontWeight.w600))),
          ]),
          const SizedBox(height: 4),
          Text(
            'This year\'s totals only include budgets that were entered. Missing: ${missing.map(_keyLabel).join(', ')}.',
            style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
          ),
          const SizedBox(height: 8),
          for (final r in withMissing)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(children: [
                Expanded(
                  child: Text('${r['name']}: ${(r['missing_months'] as List).cast<String>().map((k) => _monthNames[_parseKey(k).month - 1]).join(', ')}',
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
                ),
                TextButton(onPressed: () => _fillMissing(r), child: const Text('Fill in')),
              ]),
            ),
        ],
      ),
    );
  }

  Widget _yearCard(Map<String, dynamic> r, int monthsLeft) {
    final set = r['budget_set'] as bool;
    final toDate = (r['budget_to_date'] as num).toDouble();
    final actual = (r['actual_to_date'] as num).toDouble();
    final over = r['over'] as bool;
    final missing = (r['missing_months'] as List).cast<String>();
    final color = _hexColor(r['color'] as String?);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(color: AppTheme.surfaceHigh, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppTheme.fg.withValues(alpha: 0.06))),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => _editBudget(r),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Container(
                  width: 30, height: 30,
                  decoration: BoxDecoration(color: color.withValues(alpha: 0.18), shape: BoxShape.circle),
                  alignment: Alignment.center,
                  child: Icon(categoryIcon(r['icon'] as String?), size: 15, color: color),
                ),
                const SizedBox(width: 8),
                Expanded(child: _nameCell(r, subtitle: set ? null : 'Budget not set', showType: true)),
                Text(fmtMoney(actual), style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: over ? AppTheme.red : null)),
              ]),
              if (set) ...[
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: LinearProgressIndicator(
                    value: toDate > 0 ? (actual / toDate).clamp(0.0, 1.0) : (actual > 0 ? 1 : 0),
                    minHeight: 6,
                    backgroundColor: AppTheme.fg.withValues(alpha: 0.1),
                    color: over ? AppTheme.red : AppTheme.green,
                  ),
                ),
                const SizedBox(height: 8),
                Row(children: [
                  _miniStat('Budget to date', fmtMoney(toDate)),
                  _miniStat('Full year', fmtMoney(r['annual_budget'] as num)),
                  _miniStat(
                    (r['remaining'] as num) >= 0 ? 'Left${monthsLeft > 0 ? ' · $monthsLeft mo' : ''}' : 'Over',
                    fmtMoney((r['remaining'] as num).abs()),
                    color: (r['remaining'] as num) >= 0 ? AppTheme.green : AppTheme.red,
                  ),
                ]),
              ],
              if (missing.isNotEmpty) ...[
                const SizedBox(height: 8),
                InkWell(
                  onTap: () => _fillMissing(r),
                  child: Row(children: [
                    Icon(Icons.warning_amber_rounded, size: 14, color: AppTheme.amber),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text('Budget missing for ${missing.map((k) => _monthNames[_parseKey(k).month - 1]).join(', ')}',
                          style: TextStyle(fontSize: 12, color: AppTheme.amber)),
                    ),
                    Text('Fill in', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.brandLight)),
                  ]),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Trips: spend added to a trip, plus — when a bucket is linked — how much
  /// of that bucket is left after ALL trip spend. Tap to link/unlink.
  Widget _tripsRow(double actual, Map<String, dynamic>? bucket) {
    return InkWell(
      onTap: _linkTripBucket,
      child: _plainRow(
        'Trips', null, actual,
        icon: Icons.flight_takeoff_rounded,
        subtitle: bucket == null ? 'Tap to link a goal' : null,
        extra: bucket == null ? null : _bucketLine(bucket),
      ),
    );
  }

  Widget _bucketLine(Map<String, dynamic> bucket) {
    final left = (bucket['balance'] as num).toDouble();
    return Text(
      left >= 0 ? '${bucket['name']} bucket · ${fmtMoney(left)} left' : '${bucket['name']} bucket · ${fmtMoney(-left)} over',
      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: left >= 0 ? AppTheme.green : AppTheme.red),
    );
  }

  Widget _yearTripsCard(double actual, Map<String, dynamic>? bucket) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(color: AppTheme.surfaceHigh, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppTheme.fg.withValues(alpha: 0.06))),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: _linkTripBucket,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(children: [
            Icon(Icons.flight_takeoff_rounded, size: 18, color: AppTheme.textMuted),
            const SizedBox(width: 8),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Trips', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                if (bucket == null)
                  Text('Tap to link a goal', style: TextStyle(fontSize: 12, color: AppTheme.textFaint))
                else
                  _bucketLine(bucket),
              ]),
            ),
            Text(fmtMoney(actual), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          ]),
        ),
      ),
    );
  }

  Widget _yearExtraCard(String title, double actual, IconData icon, String subtitle) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: AppTheme.surfaceHigh, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppTheme.fg.withValues(alpha: 0.06))),
      child: Row(children: [
        Icon(icon, size: 18, color: AppTheme.textMuted),
        const SizedBox(width: 8),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
            if (subtitle.isNotEmpty) Text(subtitle, style: TextStyle(fontSize: 12, color: AppTheme.textFaint), maxLines: 1, overflow: TextOverflow.ellipsis),
          ]),
        ),
        Text(fmtMoney(actual), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
      ]),
    );
  }

  // ── shared pieces ───────────────────────────────────────────────────────

  Widget _fixedVariableCard(Map<String, dynamic> byType, {required String label}) {
    Map<String, dynamic> t(String k) => byType[k] as Map<String, dynamic>;
    final fixed = t('fixed'), variable = t('variable'), other = t('unclassified');
    final totalBudget = (fixed['budget'] as num) + (variable['budget'] as num) + (other['budget'] as num);
    final totalActual = (fixed['actual'] as num) + (variable['actual'] as num) + (other['actual'] as num);
    Widget line(String name, Map<String, dynamic> v, {bool bold = false, String? hint}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(children: [
            Expanded(
              flex: 5,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(name, style: TextStyle(fontSize: 14, fontWeight: bold ? FontWeight.w600 : FontWeight.w500)),
                if (hint != null) Text(hint, style: TextStyle(fontSize: 11, color: AppTheme.textFaint)),
              ]),
            ),
            Expanded(flex: 3, child: _numCell(fmtMoney(v['budget'] as num), bold: bold)),
            Expanded(flex: 3, child: _numCell(fmtMoney(v['actual'] as num), bold: bold)),
          ]),
        );
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
      decoration: BoxDecoration(color: AppTheme.surfaceHigh, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppTheme.fg.withValues(alpha: 0.06))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Fixed vs variable · ${label}', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
        const SizedBox(height: 4),
        const _HeaderRow(cols: ['', 'Budget', 'Actual'], compact: true),
        line('Fixed', fixed, hint: 'Rent, internet, insurance…'),
        line('Variable', variable, hint: 'Groceries, gas, dining…'),
        if ((other['budget'] as num) > 0 || (other['actual'] as num) > 0)
          line('Unclassified', other, hint: 'Not tagged, plus trips & unbudgeted'),
        const Divider(height: 14),
        line('Total', {'budget': totalBudget, 'actual': totalActual}, bold: true),
        Text('Tap a category to mark it Fixed or Variable.', style: TextStyle(fontSize: 11, color: AppTheme.textFaint)),
      ]),
    );
  }

  Widget _tableShell(List<Widget> children) {
    return Container(
      decoration: BoxDecoration(color: AppTheme.surfaceHigh, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppTheme.fg.withValues(alpha: 0.06))),
      clipBehavior: Clip.antiAlias,
      child: Column(children: [
        for (var i = 0; i < children.length; i++) ...[
          children[i],
          if (i < children.length - 1) Divider(height: 1, thickness: 1, color: AppTheme.fg.withValues(alpha: 0.05)),
        ],
      ]),
    );
  }

  Widget _plainRow(String name, double? budget, double actual,
      {bool bold = false, bool topRule = false, bool colorByValue = false, IconData? icon, String? subtitle, Widget? extra}) {
    final color = colorByValue ? (actual >= 0 ? AppTheme.green : AppTheme.red) : null;
    return Container(
      decoration: topRule ? BoxDecoration(border: Border(top: BorderSide(color: AppTheme.fg.withValues(alpha: 0.25), width: 1.5))) : null,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          flex: 5,
          child: Row(children: [
            if (icon != null) ...[Icon(icon, size: 15, color: AppTheme.textMuted), const SizedBox(width: 8)],
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(name, style: TextStyle(fontSize: 14, fontWeight: bold ? FontWeight.w600 : FontWeight.w500)),
                if (subtitle != null && subtitle.isNotEmpty)
                  Text(subtitle, style: TextStyle(fontSize: 11, color: AppTheme.textFaint), maxLines: 1, overflow: TextOverflow.ellipsis),
                ?extra,
              ]),
            ),
          ]),
        ),
        Expanded(flex: 3, child: _numCell(budget == null ? '—' : fmtMoney(budget), bold: bold, dim: budget == null)),
        Expanded(flex: 3, child: _numCell(fmtMoney(actual), bold: bold, color: color)),
      ]),
    );
  }

  Widget _nameCell(Map<String, dynamic> r, {String? subtitle, bool showType = false}) {
    final type = r['expense_type'] as String?;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Flexible(child: Text(r['name'] as String, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500), overflow: TextOverflow.ellipsis)),
        if (type != null) ...[
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
            decoration: BoxDecoration(color: AppTheme.fg.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(8)),
            child: Text(type == 'fixed' ? 'Fixed' : 'Variable', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
          ),
        ],
      ]),
      if (subtitle != null) Text(subtitle, style: TextStyle(fontSize: 11, color: AppTheme.amber.withValues(alpha: 0.85))),
    ]);
  }

  Widget _numCell(String text, {bool over = false, bool dim = false, bool bold = false, Color? color}) {
    return Container(
      alignment: Alignment.centerRight,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: over ? BoxDecoration(color: AppTheme.red.withValues(alpha: 0.22), borderRadius: BorderRadius.circular(8)) : null,
      // A number never wraps ("$1,420.0" / "0"): it shrinks to fit its column instead.
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerRight,
        child: Text(
          text,
          maxLines: 1,
          softWrap: false,
          style: TextStyle(
            fontSize: 14,
            fontWeight: bold || over ? FontWeight.w600 : FontWeight.w500,
            color: color ?? (dim ? AppTheme.textFaint : null),
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }

  Widget _statRow(String label, String value, {Color? color}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(children: [
          Expanded(child: Text(label, style: TextStyle(fontSize: 14, color: AppTheme.textMuted))),
          Text(value, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: color)),
        ]),
      );

  Widget _miniStat(String label, String value, {Color? color}) => Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: TextStyle(fontSize: 11, color: AppTheme.textMuted)),
          const SizedBox(height: 2),
          Text(value, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: color)),
        ]),
      );

  Widget _emptyState() => Padding(
        padding: const EdgeInsets.symmetric(vertical: 50),
        child: Column(children: [
          Text('No budget categories or spending here yet.', style: TextStyle(color: AppTheme.textFaint)),
          const SizedBox(height: 12),
          OutlinedButton.icon(onPressed: _manageCategories, icon: const Icon(Icons.add_rounded, size: 18), label: const Text('Set up budget categories')),
        ]),
      );
}

class _HeaderRow extends StatelessWidget {
  final List<String> cols;
  final bool compact;
  const _HeaderRow({required this.cols, this.compact = false});

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.text.withValues(alpha: compact ? 0.45 : 0.85));
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: compact ? 0 : 12, vertical: compact ? 2 : 8),
      child: Row(children: [
        Expanded(flex: 4, child: Text(cols[0], style: style)),
        Expanded(flex: 3, child: Text(cols[1], style: style, textAlign: TextAlign.right)),
        Expanded(flex: 3, child: Text(cols[2], style: style, textAlign: TextAlign.right)),
      ]),
    );
  }
}

/// A year stepper over a 3x4 grid of months.
class _MonthPickerDialog extends StatefulWidget {
  final DateTime initial;
  const _MonthPickerDialog({required this.initial});

  @override
  State<_MonthPickerDialog> createState() => _MonthPickerDialogState();
}

class _MonthPickerDialogState extends State<_MonthPickerDialog> {
  late int _year = widget.initial.year;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppTheme.surface,
      title: Row(children: [
        IconButton(onPressed: () => setState(() => _year--), icon: const Icon(Icons.chevron_left_rounded)),
        Expanded(child: Text('$_year', textAlign: TextAlign.center)),
        IconButton(onPressed: () => setState(() => _year++), icon: const Icon(Icons.chevron_right_rounded)),
      ]),
      content: SizedBox(
        width: 280,
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (var m = 1; m <= 12; m++)
              SizedBox(
                width: 80,
                child: ChoiceChip(
                  label: Center(child: Text(_monthNames[m - 1])),
                  selected: _year == widget.initial.year && m == widget.initial.month,
                  onSelected: (_) => Navigator.pop(context, DateTime(_year, m)),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Edit one category's budget for the month being viewed: the amount (blank
/// or 0 = not set), whether it applies to just this month or from it
/// onwards, and Fixed/Variable.
class _EditBudgetSheet extends StatefulWidget {
  final Map<String, dynamic> row;
  final DateTime month;
  final bool isYearView;
  const _EditBudgetSheet({required this.row, required this.month, required this.isYearView});

  @override
  State<_EditBudgetSheet> createState() => _EditBudgetSheetState();
}

class _EditBudgetSheetState extends State<_EditBudgetSheet> {
  final _api = ApiService();
  late final TextEditingController _amountCtrl;
  late String? _type = widget.row['expense_type'] as String?;
  String _scope = 'onwards';
  bool _saving = false;
  String? _error;

  /// The budget in force for the month being edited (for the year view, the
  /// selected month's own entry from the per-month breakdown).
  double? get _current {
    if (!widget.isYearView) return (widget.row['budget'] as num?)?.toDouble();
    final key = _monthKey(widget.month);
    final m = (widget.row['monthly'] as List).cast<Map<String, dynamic>>().where((p) => p['month'] == key);
    return m.isEmpty ? null : (m.first['budget'] as num?)?.toDouble();
  }

  @override
  void initState() {
    super.initState();
    final c = _current;
    _amountCtrl = TextEditingController(text: c != null ? c.toStringAsFixed(2) : '');
  }

  @override
  void dispose() {
    _amountCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final text = _amountCtrl.text.trim();
    final amount = text.isEmpty ? null : double.tryParse(text);
    if (text.isNotEmpty && (amount == null || amount < 0)) {
      setState(() => _error = 'Enter an amount of 0 or more, or leave it blank.');
      return;
    }
    final normalized = (amount == null || amount == 0) ? null : amount;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final id = widget.row['id'] as int;
      if (normalized != _current) {
        await _api.setBudgetAmounts(id, [
          {'month': _monthKey(widget.month), 'amount': normalized, 'scope': _scope},
        ]);
      }
      if (_type != widget.row['expense_type']) {
        await _api.updateBudgetCategory(id, expenseType: _type, clearExpenseType: _type == null);
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'Could not save: ${errorText(e)}';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final monthLabel = '${_fullMonthNames[widget.month.month - 1]} ${widget.month.year}';
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + bottomInset),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.row['name'] as String, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            const SizedBox(height: 16),
            TextField(
              controller: _amountCtrl,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(labelText: 'Budget for $monthLabel', helperText: 'Blank or 0 = not set', prefixIcon: const Icon(Icons.attach_money_rounded)),
            ),
            const SizedBox(height: 12),
            Text('Apply to', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<String>(
                showSelectedIcon: false,
                segments: [
                  const ButtonSegment(value: 'this_month', label: Text('Only this month')),
                  ButtonSegment(value: 'onwards', label: Text('${_monthNames[widget.month.month - 1]} onwards')),
                ],
                selected: {_scope},
                onSelectionChanged: (s) => setState(() => _scope = s.first),
              ),
            ),
            const SizedBox(height: 16),
            Text('Type', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
            const SizedBox(height: 8),
            Wrap(spacing: 8, children: [
              for (final (value, label) in [(null as String?, 'Unclassified'), ('fixed', 'Fixed'), ('variable', 'Variable')])
                ChoiceChip(label: Text(label), selected: _type == value, onSelected: (_) => setState(() => _type = value)),
            ]),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: TextStyle(color: AppTheme.red, fontSize: 12)),
            ],
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: _saving ? null : _save,
                child: _saving
                    ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.onBrand))
                    : const Text('Save'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Enter budgets for the months a category has none — each month only (so
/// filling June never drags into a month that's still missing).
class _FillMissingSheet extends StatefulWidget {
  final Map<String, dynamic> row;
  const _FillMissingSheet({required this.row});

  @override
  State<_FillMissingSheet> createState() => _FillMissingSheetState();
}

class _FillMissingSheetState extends State<_FillMissingSheet> {
  final _api = ApiService();
  late final List<String> _months = (widget.row['missing_months'] as List).cast<String>();
  late final Map<String, TextEditingController> _ctrls = {for (final m in _months) m: TextEditingController()};
  final _allCtrl = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    for (final c in _ctrls.values) {
      c.dispose();
    }
    _allCtrl.dispose();
    super.dispose();
  }

  void _applyToAll(String v) {
    for (final c in _ctrls.values) {
      c.text = v;
    }
  }

  Future<void> _save() async {
    final entries = <Map<String, dynamic>>[];
    for (final m in _months) {
      final t = _ctrls[m]!.text.trim();
      if (t.isEmpty) continue;
      final v = double.tryParse(t);
      if (v == null || v < 0) {
        setState(() => _error = 'Check ${_keyLabel(m)} — enter an amount of 0 or more.');
        return;
      }
      if (v > 0) entries.add({'month': m, 'amount': v, 'scope': 'this_month'});
    }
    if (entries.isEmpty) {
      setState(() => _error = 'Enter at least one amount.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await _api.setBudgetAmounts(widget.row['id'] as int, entries);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'Could not save: ${errorText(e)}';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + bottomInset),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${widget.row['name']} — missing months', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Text('Enter what you budgeted for each month. Leave a month blank to skip it.', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
            const SizedBox(height: 12),
            TextField(
              controller: _allCtrl,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              onChanged: _applyToAll,
              decoration: const InputDecoration(labelText: 'Same amount for every month below', prefixIcon: Icon(Icons.auto_fix_high_rounded)),
            ),
            const SizedBox(height: 8),
            for (final m in _months)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: TextField(
                  controller: _ctrls[m],
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(labelText: _keyLabel(m), prefixIcon: const Icon(Icons.attach_money_rounded)),
                ),
              ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: TextStyle(color: AppTheme.red, fontSize: 12)),
            ],
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: _saving ? null : _save,
                child: _saving
                    ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.onBrand))
                    : const Text('Save budgets'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The active ledger's budget-year start month, and who shares it. Members are managed by the instance admin
/// (Ledgers screen), so this sheet only shows them.
class _LedgerSettingsSheet extends StatefulWidget {
  const _LedgerSettingsSheet();

  @override
  State<_LedgerSettingsSheet> createState() => _LedgerSettingsSheetState();
}

class _LedgerSettingsSheetState extends State<_LedgerSettingsSheet> {
  final _api = ApiService();
  Map<String, dynamic>? _ledger;
  bool _busy = false;
  bool _changed = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    try {
      final l = await _api.getLedger();
      if (mounted) setState(() => _ledger = l);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not load the ledger.');
    }
  }

  Future<void> _setStartMonth(int month) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final l = await _api.updateLedger(budgetYearStartMonth: month);
      if (mounted) {
        setState(() {
          _ledger = l;
          _changed = true;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not change the budget year.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final l = _ledger;
    final members = (l?['members'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final startMonth = l?['budget_year_start_month'] as int? ?? 1;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.pop(context, _changed);
      },
      child: SafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + bottomInset),
          child: l == null && _error == null
              ? const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(l?['name'] as String? ?? 'Ledger', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 16),
                    if (l != null) ...[
                      DropdownButtonFormField<int>(
                        initialValue: startMonth,
                        decoration: const InputDecoration(labelText: 'Budget year starts in', helperText: 'January = Jan–Dec, July = Jul–Jun, and so on'),
                        items: [for (var m = 1; m <= 12; m++) DropdownMenuItem(value: m, child: Text(_fullMonthNames[m - 1]))],
                        onChanged: _busy ? null : (v) => v == null ? null : _setStartMonth(v),
                      ),
                      const SizedBox(height: 20),
                      Text('Shared with', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
                      const SizedBox(height: 4),
                      Text(
                        'Everyone in this ledger sees and edits the same budgets. Your admin adds and removes people.',
                        style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                      ),
                      const SizedBox(height: 8),
                      for (final m in members)
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.person_outline_rounded),
                          title: Text('${m['username']}${m['is_me'] == true ? ' (you)' : ''}'),
                        ),
                    ],
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      Text(_error!, style: TextStyle(color: AppTheme.red, fontSize: 12)),
                    ],
                  ],
                ),
        ),
      ),
    );
  }
}


/// Link a bucket (e.g. "Travel") so every trip expense is deducted from it —
/// or unlink it. Shows exactly what will change before anything does.
class _TripBucketSheet extends StatefulWidget {
  const _TripBucketSheet();

  @override
  State<_TripBucketSheet> createState() => _TripBucketSheetState();
}

class _TripBucketSheetState extends State<_TripBucketSheet> {
  final _api = ApiService();
  Map<String, dynamic>? _view;
  int? _selected;
  Map<String, dynamic>? _preview;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final v = await _api.getTripBucket();
      if (!mounted) return;
      final linked = v['linked'] as Map<String, dynamic>?;
      setState(() {
        _view = v;
        _selected = linked?['id'] as int?;
      });
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not load goals.');
    }
  }

  Future<void> _select(int? id) async {
    setState(() {
      _selected = id;
      _preview = null;
      _error = null;
    });
    if (id == null) return;
    try {
      final p = await _api.previewTripBucket(bucketId: id);
      if (mounted && _selected == id) setState(() => _preview = p);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not preview that change.');
    }
  }

  Future<void> _apply(int? bucketId) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _api.setTripBucket(bucketId);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Could not save: ${errorText(e)}';
        });
      }
    }
  }

  Future<void> _unlink() async {
    setState(() => _busy = true);
    try {
      final p = await _api.previewTripBucket();
      if (!mounted) return;
      setState(() => _busy = false);
      final amount = (p['amount'] as num).toDouble();
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Unlink this goal?'),
          content: Text(amount > 0
              ? '${fmtMoney(amount)} of trip spend that was deducted goes back into the bucket, and future trip expenses stop being deducted.'
              : 'Future trip expenses will stop being deducted.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Unlink')),
          ],
        ),
      );
      if (ok == true) await _apply(null);
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Could not preview unlinking.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final v = _view;
    final linked = v?['linked'] as Map<String, dynamic>?;
    final buckets = (v?['linkable_buckets'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final changing = _selected != null && _selected != linked?['id'];
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + bottomInset),
        child: v == null && _error == null
            ? const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Trips ↔ goal', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 8),
                  Text(
                    'Every expense added to a trip is deducted from the goal you pick, so it shows what\'s left to spend on travel. '
                    'Only the goal changes — account balances don\'t. Don\'t also record a goal payment for a trip expense; that would deduct twice.',
                    style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                  ),
                  const SizedBox(height: 12),
                  if (linked != null)
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(color: AppTheme.surfaceHigh, borderRadius: BorderRadius.circular(12)),
                      child: Row(children: [
                        Icon(Icons.link_rounded, size: 18, color: AppTheme.brandLight),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text('${linked['name']} · ${fmtMoney(linked['balance'] as num)} left after ${fmtMoney(linked['deducted_total'] as num)} of trip spend',
                              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
                        ),
                      ]),
                    ),
                  const SizedBox(height: 12),
                  if (buckets.isEmpty)
                    Text('No goals to link yet — create one (e.g. "Travel") on the Goals tab first.',
                        style: TextStyle(fontSize: 12, color: AppTheme.textMuted))
                  else
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      for (final b in buckets)
                        ChoiceChip(
                          label: Text('${b['name']} · ${fmtMoney(b['balance'] as num)}'),
                          selected: _selected == b['id'],
                          onSelected: _busy ? null : (_) => _select(b['id'] as int),
                        ),
                    ]),
                  if (changing && _preview != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(color: AppTheme.tinted(AppTheme.amber), borderRadius: BorderRadius.circular(12), border: Border.all(color: AppTheme.amber.withValues(alpha: 0.3))),
                      child: Text(
                        'Linking deducts ${fmtMoney((_preview!['amount'] as num))} now (${_preview!['transactions']} existing trip expense${_preview!['transactions'] == 1 ? '' : 's'}): '
                        '${fmtMoney(_preview!['balance_before'] as num)} → ${fmtMoney(_preview!['balance_after'] as num)}. '
                        'New trip expenses are deducted as they\'re recorded.',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(_error!, style: TextStyle(color: AppTheme.red, fontSize: 12)),
                  ],
                  const SizedBox(height: 16),
                  if (changing)
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        onPressed: _busy || _preview == null ? null : () => _apply(_selected),
                        child: _busy
                            ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.onBrand))
                            : Text(linked == null ? 'Link and deduct' : 'Switch to this goal'),
                      ),
                    ),
                  if (linked != null)
                    SizedBox(
                      width: double.infinity,
                      child: TextButton.icon(
                        onPressed: _busy ? null : _unlink,
                        icon: const Icon(Icons.link_off_rounded, size: 18),
                        label: const Text('Unlink'),
                      ),
                    ),
                ],
              ),
      ),
    );
  }
}
