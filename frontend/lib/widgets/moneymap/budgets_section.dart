import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/budget_categories_screen.dart';
import 'package:frontend/screens/budget_snapshot_screen.dart';
import 'package:frontend/screens/investments_screen.dart' show fmtMoney;
import 'package:frontend/services/api_service.dart';
import 'package:frontend/core/error_text.dart';
import 'package:frontend/widgets/skeleton.dart';

/// The MoneyMap tab's Budgets section: the overall budget, an amount for each budget category (fixed or flexible), what each one covers, and
/// the expense categories that are in no budget yet. An amount you change applies from this month onward; earlier months keep theirs.
/// Creating, renaming and regrouping budget categories, and the month-by-month table, open the existing screens from here.
class BudgetsSection extends StatefulWidget {
  final ApiService? api;
  final DateTime Function()? clock;
  /// Called after anything that changes a budget, so the Overview behind it reloads.
  final VoidCallback? onChanged;
  const BudgetsSection({super.key, this.api, this.clock, this.onChanged});

  @override
  State<BudgetsSection> createState() => _BudgetsSectionState();
}

class _BudgetsSectionState extends State<BudgetsSection> {
  late final ApiService _api = widget.api ?? ApiService();
  bool _loading = true;
  String? _error;
  Map<String, dynamic>? _data;
  final Map<int, TextEditingController> _controllers = {};

  DateTime get _now => (widget.clock ?? DateTime.now)();
  String get _month => '${_now.year}-${_now.month.toString().padLeft(2, '0')}';
  String get _monthLabel => const ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'][_now.month - 1] + ' ${_now.year}';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load({bool quiet = false, bool announce = false}) async {
    if (!quiet) setState(() { _loading = true; _error = null; });
    try {
      final d = await _api.getBudgets();
      if (!mounted) return;
      setState(() {
        _data = d;
        _loading = false;
        _error = null;
        for (final r in _rows) {
          final id = r['id'] as int;
          final text = _amountText(r['monthly_limit'] as num?);
          final c = _controllers.putIfAbsent(id, () => TextEditingController(text: text));
          if (!(FocusManager.instance.primaryFocus?.hasFocus ?? false)) c.text = text;
        }
      });
    } catch (e) {
      if (!mounted) return;
      final reason = e is DioException ? errorText(e, fallback: 'Could not load budgets.') : 'Could not load budgets.';
      setState(() { _loading = false; if (_data == null || !quiet) _error = 'Could not load budgets. ${reason == 'Could not load budgets.' ? '' : reason}'.trim(); });
      if (announce && _data != null) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not refresh. Showing the last amounts. $reason')));
    }
  }

  List<Map<String, dynamic>> get _rows => ((_data?['budget_categories'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  List<Map<String, dynamic>> get _unassigned => ((_data?['unassigned_categories'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();

  String _amountText(num? v) => v == null ? '' : (v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(2));

  double get _overall => _rows.fold<double>(0, (a, r) => a + ((r['monthly_limit'] as num?)?.toDouble() ?? 0));

  Future<void> _saveAmount(Map<String, dynamic> row) async {
    final id = row['id'] as int;
    final raw = _controllers[id]!.text.replaceAll(RegExp(r'[^0-9.]'), '');
    final value = raw.isEmpty ? null : double.tryParse(raw);
    final current = (row['monthly_limit'] as num?)?.toDouble();
    if (value == current || (value == null && current == null)) return;
    try {
      await _api.setBudgetAmounts(id, [{'month': _month, 'amount': value, 'scope': 'onwards'}]);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(value == null ? '${row['name']}: budget cleared from $_monthLabel.' : '${row['name']}: ${fmtMoney(value)} a month from $_monthLabel.')));
      await _load(quiet: true);
      widget.onChanged?.call();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(errorText(e, fallback: 'Could not save that budget.'))));
    }
  }

  Future<void> _setType(Map<String, dynamic> row, String? type) async {
    try {
      await _api.updateBudgetCategory(row['id'] as int, expenseType: type, clearExpenseType: type == null, effectiveMonth: _month);
      if (!mounted) return;
      await _load(quiet: true);
      widget.onChanged?.call();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(errorText(e, fallback: 'Could not change that.'))));
    }
  }

  Future<void> _addToBudget(Map<String, dynamic> category) async {
    final rows = _rows;
    if (rows.isEmpty) {
      await _open(const BudgetCategoriesScreen());
      return;
    }
    final target = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 8), child: Text('Add ${category['name']} to which budget?', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600))),
          for (final r in rows) ListTile(key: ValueKey('pick-${r['id']}'), title: Text(r['name'] as String), subtitle: Text(r['monthly_limit'] == null ? 'No amount set' : '${fmtMoney(r['monthly_limit'] as num)} a month'), onTap: () => Navigator.pop(ctx, r)),
        ]),
      ),
    );
    if (target == null) return;
    final ids = [
      for (final m in (target['member_categories'] as List? ?? const [])) (m as Map)['category_id'] as int,
      category['category_id'] as int,
    ];
    try {
      await _api.updateBudgetCategory(target['id'] as int, categoryIds: ids, effectiveMonth: _month);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${category['name']} is now part of ${target['name']} from $_monthLabel.')));
      await _load(quiet: true);
      widget.onChanged?.call();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(errorText(e, fallback: 'Could not add it.'))));
    }
  }

  Future<void> _open(Widget screen) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => screen));
    if (!mounted) return;
    await _load(quiet: true);
    widget.onChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _data == null) return const Padding(padding: EdgeInsets.all(16), child: SkeletonListGroup(count: 6, padding: EdgeInsets.zero));
    if (_error != null) {
      return Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(_error!, style: TextStyle(color: AppTheme.red)),
        const SizedBox(height: 12),
        OutlinedButton(onPressed: _load, child: const Text('Try again')),
      ]));
    }
    final rows = _rows;
    final fixed = rows.where((r) => r['expense_type'] == 'fixed').toList();
    final flex = rows.where((r) => r['expense_type'] != 'fixed').toList();
    final unassigned = _unassigned; // the server lists those with spending first
    return RefreshIndicator(
      onRefresh: () => _load(quiet: true, announce: true),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        children: [
          Container(
            key: const ValueKey('overall-budget'),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), color: AppTheme.surfaceHigh),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Overall budget per month', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
              const SizedBox(height: 2),
              Text(fmtMoney(_overall), key: const ValueKey('overall-total'), style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              Text('The sum of your budget categories. Spending in no budget category still counts against it.', style: TextStyle(fontSize: 12, height: 1.35, color: AppTheme.textMuted)),
            ]),
          ),
          const SizedBox(height: 8),
          Text('A new amount applies from $_monthLabel onward. Earlier months keep what they had.', key: const ValueKey('apply-note'), style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
          if (rows.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 28),
              child: Text('No budget categories yet. A budget category groups expense categories (Groceries and Eating Out into "Food") and gives them one amount.',
                  key: const ValueKey('budgets-empty'), textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textMuted, height: 1.4)),
            ),
          if (fixed.isNotEmpty) _group('Fixed bills', fixed),
          if (flex.isNotEmpty) _group('Flexible spending', flex),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton.icon(key: const ValueKey('new-budget-category'), onPressed: () => _open(const BudgetCategoriesScreen()), icon: const Icon(Icons.add_rounded, size: 18), label: const Text('New budget category')),
            OutlinedButton.icon(key: const ValueKey('manage-budget-categories'), onPressed: () => _open(const BudgetCategoriesScreen()), icon: const Icon(Icons.tune_rounded, size: 18), label: const Text('Manage categories')),
            OutlinedButton.icon(key: const ValueKey('monthly-table'), onPressed: () => _open(const BudgetSnapshotScreen()), icon: const Icon(Icons.table_chart_outlined, size: 18), label: const Text('Month-by-month table')),
          ]),
          if (unassigned.isNotEmpty) ...[
            const SizedBox(height: 24),
            const Text('Not in any budget', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Text('These expense categories are in no budget. Any spending in them still counts against the overall budget.', style: TextStyle(fontSize: 12, height: 1.35, color: AppTheme.textMuted)),
            const SizedBox(height: 8),
            Container(
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), border: Border.all(color: AppTheme.fg.withValues(alpha: 0.14))),
              child: Column(children: [
                for (final u in unassigned)
                  ListTile(
                    key: ValueKey('unassigned-${u['category_id']}'),
                    title: Text(u['name'] as String, style: const TextStyle(fontWeight: FontWeight.w500)),
                    subtitle: Text((u['spent'] as num) > 0 ? '${fmtMoney(u['spent'] as num)} this month' : 'No spending this month'),
                    trailing: TextButton(key: ValueKey('add-${u['category_id']}'), onPressed: () => _addToBudget(u), child: const Text('Add to budget')),
                  ),
              ]),
            ),
          ],
        ],
      ),
    );
  }

  Widget _group(String title, List<Map<String, dynamic>> rows) {
    final sum = rows.fold<double>(0, (a, r) => a + ((r['monthly_limit'] as num?)?.toDouble() ?? 0));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.only(top: 16, bottom: 4),
        child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text(title, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
          Text(fmtMoney(sum), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
        ]),
      ),
      for (final r in rows) _row(r),
    ]);
  }

  Widget _row(Map<String, dynamic> r) {
    final id = r['id'] as int;
    final members = (r['member_categories'] as List? ?? const []).map((m) => (m as Map)['name'] as String).toList();
    final type = r['expense_type'] as String?;
    return Container(
      key: ValueKey('budget-row-$id'),
      padding: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: AppTheme.fg.withValues(alpha: 0.07)))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(r['name'] as String, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500), overflow: TextOverflow.ellipsis)),
          PopupMenuButton<String>(
            key: ValueKey('type-$id'),
            tooltip: 'Fixed or flexible',
            onSelected: (v) => _setType(r, v == 'none' ? null : v),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'fixed', child: Text('Fixed bill')),
              PopupMenuItem(value: 'variable', child: Text('Flexible spending')),
              PopupMenuItem(value: 'none', child: Text('No type')),
            ],
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(999), border: Border.all(color: AppTheme.fg.withValues(alpha: 0.2))),
              child: Text(type == 'fixed' ? 'Fixed' : type == 'variable' ? 'Flexible' : 'No type', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 100,
            child: TextField(
              key: ValueKey('amount-$id'),
              controller: _controllers[id],
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              textAlign: TextAlign.right,
              decoration: const InputDecoration(prefixText: r'$', isDense: true, hintText: '—', border: OutlineInputBorder()),
              onSubmitted: (_) => _saveAmount(r),
              onTapOutside: (_) { FocusManager.instance.primaryFocus?.unfocus(); _saveAmount(r); },
            ),
          ),
        ]),
        if (members.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Wrap(spacing: 8, runSpacing: 4, children: [
              for (final m in members)
                Container(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2), decoration: BoxDecoration(borderRadius: BorderRadius.circular(999), color: AppTheme.fg.withValues(alpha: 0.07)), child: Text(m, style: TextStyle(fontSize: 11, color: AppTheme.textMuted))),
            ]),
          ),
      ]),
    );
  }
}
