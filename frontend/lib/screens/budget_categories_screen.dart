import 'package:flutter/material.dart';

import 'package:frontend/core/category_icons.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/investments_screen.dart' show fmtMoney;
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/skeleton.dart';
import 'package:frontend/core/error_text.dart';

/// Create and manage budget categories (e.g. "Food") and which of the
/// user's real expense categories (Groceries, Eating Out, Food Delivery)
/// roll up into each one. Separate from the Budgets progress screen
/// (reached from the Expenses tab), which shows the resulting spend/limit
/// progress; this is where the grouping itself is set up — a category
/// belongs to at most one budget category at a time.
class BudgetCategoriesScreen extends StatefulWidget {
  /// When set, opens straight into editing this budget category (e.g.
  /// reached by tapping a row on the Budgets progress screen).
  final int? openBudgetCategoryId;
  const BudgetCategoriesScreen({super.key, this.openBudgetCategoryId});

  @override
  State<BudgetCategoriesScreen> createState() => _BudgetCategoriesScreenState();
}

class _BudgetCategoriesScreenState extends State<BudgetCategoriesScreen> {
  final _api = ApiService();
  bool _loading = true;
  String? _error;
  Map<String, dynamic>? _data;
  bool _openedDeepLink = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final d = await _api.getBudgets();
      if (!mounted) return;
      setState(() {
        _data = d;
        _loading = false;
      });
      if (!_openedDeepLink && widget.openBudgetCategoryId != null) {
        _openedDeepLink = true;
        final row = (d['budget_categories'] as List).cast<Map<String, dynamic>>().firstWhere(
              (r) => r['id'] == widget.openBudgetCategoryId,
              orElse: () => const {},
            );
        if (row.isNotEmpty) {
          WidgetsBinding.instance.addPostFrameCallback((_) => _editOrCreate(budgetCategory: row));
        }
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'Could not load budget categories.';
        });
      }
    }
  }

  Future<void> _editOrCreate({Map<String, dynamic>? budgetCategory}) async {
    final data = _data;
    if (data == null) return;
    final changed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _BudgetCategoryEditSheet(budgetCategory: budgetCategory, data: data),
    );
    if (changed == true) await _load();
  }

  Future<void> _delete(Map<String, dynamic> bc) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete "${bc['name']}"?'),
        content: const Text(
          'Its member categories go back to unassigned — nothing is deleted about the transactions or '
          'categories themselves, just this grouping.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await _api.deleteBudgetCategory(bc['id'] as int);
      if (mounted) await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not delete: ${errorText(e)}')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final budgetCategories = (_data?['budget_categories'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final unassigned = (_data?['unassigned_categories'] as List?)?.cast<Map<String, dynamic>>() ?? [];

    return Scaffold(
      appBar: AppBar(
        title: const Text('Budget categories'),
        actions: [
          IconButton(
            tooltip: 'Add a budget category',
            icon: const Icon(Icons.add_rounded),
            onPressed: _loading ? null : () => _editOrCreate(),
          ),
        ],
      ),
      body: _loading
          ? const Padding(padding: EdgeInsets.all(16), child: SkeletonListGroup(count: 5, padding: EdgeInsets.zero))
          : _error != null
              ? Center(child: Text(_error!, style: TextStyle(color: AppTheme.red)))
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
                    children: [
                      Text(
                        'Group your real expense categories into spending groups — e.g. "Food" covering '
                        'Groceries, Eating Out and Food Delivery — each with its own monthly limit. A category '
                        'belongs to at most one budget category at a time.',
                        style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.45),
                      ),
                      const SizedBox(height: 16),
                      if (budgetCategories.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 20),
                          child: Text('No budget categories yet.', style: TextStyle(color: AppTheme.textFaint)),
                        ),
                      for (final bc in budgetCategories) _budgetCategoryCard(bc),
                      const SizedBox(height: 4),
                      OutlinedButton.icon(
                        onPressed: () => _editOrCreate(),
                        icon: const Icon(Icons.add_rounded, size: 18),
                        label: const Text('Add a budget category'),
                      ),
                      if (unassigned.isNotEmpty) ...[
                        const SizedBox(height: 24),
                        Padding(
                          padding: const EdgeInsets.only(left: 4, bottom: 8),
                          child: Text(
                            'Not yet grouped',
                            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textMuted),
                          ),
                        ),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final c in unassigned)
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                                decoration: BoxDecoration(
                                  color: AppTheme.surfaceHigh,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(color: AppTheme.fg.withValues(alpha: 0.08)),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(categoryIcon(c['icon'] as String?), size: 13, color: _hex(c['color'] as String?)),
                                    const SizedBox(width: 8),
                                    Text(c['name'] as String, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
    );
  }

  Widget _budgetCategoryCard(Map<String, dynamic> bc) {
    final members = (bc['member_categories'] as List).cast<Map<String, dynamic>>();
    final limit = (bc['monthly_limit'] as num?)?.toDouble();
    final spent = (bc['spent'] as num).toDouble();
    final color = _hex(bc['color'] as String?);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.surfaceHigh,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => _editOrCreate(budgetCategory: bc),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 30, height: 30,
                  decoration: BoxDecoration(color: color.withValues(alpha: 0.18), shape: BoxShape.circle),
                  alignment: Alignment.center,
                  child: Icon(categoryIcon(bc['icon'] as String?), size: 15, color: color),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(bc['name'] as String, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                ),
                Text(
                  limit != null ? '${fmtMoney(spent)} / ${fmtMoney(limit)}' : fmtMoney(spent),
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppTheme.textMuted),
                ),
                const SizedBox(width: 8),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _delete(bc),
                  icon: Icon(Icons.delete_outline_rounded, size: 17, color: AppTheme.red),
                ),
              ],
            ),
            if (members.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8, left: 40),
                child: Text('No categories mapped yet — tap to add some.', style: TextStyle(fontSize: 12, color: AppTheme.textFaint)),
              )
            else
              Padding(
                padding: const EdgeInsets.only(top: 8, left: 40),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final m in members)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(color: AppTheme.fg.withValues(alpha: 0.06), borderRadius: BorderRadius.circular(8)),
                        child: Text(m['name'] as String, style: TextStyle(fontSize: 11, color: AppTheme.textMuted)),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

Color _hex(String? hex) {
  if (hex == null || hex.isEmpty) return AppTheme.brandLight;
  final h = hex.replaceFirst('#', '');
  return Color(int.parse('FF$h', radix: 16));
}

/// Create/edit a budget category: name, optional monthly limit, and which
/// expense categories map into it. The category picker offers every
/// category that's either unassigned or already a member of THIS budget
/// category; one claimed by a DIFFERENT budget category shows disabled with
/// a label naming it, rather than silently allowing a double-claim.
const _kBudgetCategoryColors = [
  '#F59E0B', '#F97316', '#10B981', '#06B6D4', '#EC4899',
  '#8B5CF6', '#818CF8', '#14B8A6', '#EF4444', '#F43F5E',
];

// A curated subset of the icon names core/category_icons.dart already knows
// how to render — reuses that mapping rather than introducing a second one.
const _kBudgetCategoryIcons = [
  'category', 'restaurant', 'shopping_cart', 'shopping_bag', 'local_gas_station',
  'receipt_long', 'autorenew', 'movie', 'flight', 'health_and_safety',
  'work', 'savings', 'attach_money', 'storefront', 'moped', 'swap_horiz',
];

class _BudgetCategoryEditSheet extends StatefulWidget {
  final Map<String, dynamic>? budgetCategory; // null = creating
  final Map<String, dynamic> data; // full GET /budgets response
  const _BudgetCategoryEditSheet({required this.budgetCategory, required this.data});

  @override
  State<_BudgetCategoryEditSheet> createState() => _BudgetCategoryEditSheetState();
}

class _BudgetCategoryEditSheetState extends State<_BudgetCategoryEditSheet> {
  final _api = ApiService();
  late final TextEditingController _nameCtrl;
  late final TextEditingController _limitCtrl;
  late Set<int> _selectedIds;
  late String _selectedIcon;
  late String _selectedColor;
  late String? _expenseType = widget.budgetCategory?['expense_type'] as String?;
  bool _saving = false;
  String? _error;

  bool get _isNew => widget.budgetCategory == null;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.budgetCategory?['name'] as String? ?? '');
    final limit = widget.budgetCategory?['monthly_limit'] as num?;
    _limitCtrl = TextEditingController(text: limit != null ? limit.toStringAsFixed(2) : '');
    _selectedIds = {
      for (final m in (widget.budgetCategory?['member_categories'] as List? ?? [])) m['category_id'] as int,
    };
    _selectedIcon = widget.budgetCategory?['icon'] as String? ?? _kBudgetCategoryIcons.first;
    _selectedColor = widget.budgetCategory?['color'] as String? ?? _kBudgetCategoryColors.first;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _limitCtrl.dispose();
    super.dispose();
  }

  /// Every expense category, tagged with which OTHER budget category (if
  /// any) already claims it — that one shows disabled, not hidden, so it's
  /// clear why it can't be picked here.
  List<(Map<String, dynamic> category, String? claimedBy)> get _pickerRows {
    final ownId = widget.budgetCategory?['id'];
    final claimedByOther = <int, String>{};
    for (final bc in (widget.data['budget_categories'] as List).cast<Map<String, dynamic>>()) {
      if (bc['id'] == ownId) continue;
      for (final m in (bc['member_categories'] as List).cast<Map<String, dynamic>>()) {
        claimedByOther[m['category_id'] as int] = bc['name'] as String;
      }
    }
    final unassigned = (widget.data['unassigned_categories'] as List).cast<Map<String, dynamic>>();
    final own = (widget.budgetCategory?['member_categories'] as List? ?? []).cast<Map<String, dynamic>>();
    final all = [...unassigned, ...own];
    all.sort((a, b) => (a['name'] as String).compareTo(b['name'] as String));
    return [for (final c in all) (c, claimedByOther[c['category_id'] as int])];
  }

  bool _limitChanged(double? newLimit) => newLimit != (widget.budgetCategory?['monthly_limit'] as num?)?.toDouble();

  bool _membersChanged() {
    final before = {
      for (final m in (widget.budgetCategory?['member_categories'] as List? ?? [])) m['category_id'] as int,
    };
    return before.length != _selectedIds.length || !before.containsAll(_selectedIds);
  }

  Future<String?> _askScope() {
    const months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
    final now = DateTime.now();
    final label = '${months[now.month - 1]} ${now.year}';
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Apply this change to…'),
        content: Text('Earlier months keep what they had. Is this change only for $label, or for $label and every month after?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          OutlinedButton(onPressed: () => Navigator.pop(ctx, 'this_month'), child: const Text('Only this month')),
          FilledButton(onPressed: () => Navigator.pop(ctx, 'onwards'), child: const Text('This month onwards')),
        ],
      ),
    );
  }

  Future<void> _save() async {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Enter a name.');
      return;
    }
    final limitText = _limitCtrl.text.trim();
    final limit = limitText.isEmpty ? null : double.tryParse(limitText);
    if (limitText.isNotEmpty && (limit == null || limit <= 0)) {
      setState(() => _error = 'Enter an amount greater than 0, or leave it blank.');
      return;
    }
    // Editing an existing budget category: a changed limit or member set is
    // effective-dated, so ask whether it's for this month only or from this
    // month on (past months keep what they had either way).
    String scope = 'onwards';
    if (!_isNew && (_limitChanged(limit) || _membersChanged())) {
      final picked = await _askScope();
      if (picked == null) return;
      scope = picked;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      if (_isNew) {
        await _api.createBudgetCategory(
          name: name,
          icon: _selectedIcon,
          color: _selectedColor,
          monthlyLimit: limit,
          categoryIds: _selectedIds.toList(),
          expenseType: _expenseType,
        );
      } else {
        final hadLimit = (widget.budgetCategory!['monthly_limit'] as num?) != null;
        await _api.updateBudgetCategory(
          widget.budgetCategory!['id'] as int,
          name: name,
          icon: _selectedIcon,
          color: _selectedColor,
          categoryIds: _membersChanged() ? _selectedIds.toList() : null,
          monthlyLimit: limit,
          clearLimit: limit == null && hadLimit,
          expenseType: _expenseType,
          clearExpenseType: _expenseType == null && widget.budgetCategory!['expense_type'] != null,
          scope: scope,
        );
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
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + bottomInset),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_isNew ? 'Add a budget category' : 'Edit budget category', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            const SizedBox(height: 16),
            TextField(
              controller: _nameCtrl,
              autofocus: _isNew,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'Name', hintText: 'e.g. Food'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _limitCtrl,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Monthly limit (optional)', prefixIcon: Icon(Icons.attach_money_rounded)),
            ),
            const SizedBox(height: 16),
            Text('Type', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
            const SizedBox(height: 8),
            Wrap(spacing: 8, children: [
              for (final (value, label) in [(null as String?, 'Unclassified'), ('fixed', 'Fixed'), ('variable', 'Variable')])
                ChoiceChip(label: Text(label), selected: _expenseType == value, onSelected: (_) => setState(() => _expenseType = value)),
            ]),
            const SizedBox(height: 16),
            Text('Icon', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final iconName in _kBudgetCategoryIcons)
                  GestureDetector(
                    onTap: () => setState(() => _selectedIcon = iconName),
                    child: Container(
                      width: 38,
                      height: 38,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: _selectedIcon == iconName ? _hex(_selectedColor).withValues(alpha: 0.22) : AppTheme.surfaceHigh,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: _selectedIcon == iconName ? _hex(_selectedColor) : AppTheme.fg.withValues(alpha: 0.08),
                        ),
                      ),
                      child: Icon(
                        categoryIcon(iconName),
                        size: 18,
                        color: _selectedIcon == iconName ? _hex(_selectedColor) : AppTheme.textMuted,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            Text('Color', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final c in _kBudgetCategoryColors)
                  GestureDetector(
                    onTap: () => setState(() => _selectedColor = c),
                    child: Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: _hex(c),
                        shape: BoxShape.circle,
                        border: Border.all(color: AppTheme.text, width: _selectedColor == c ? 2 : 0),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            Text('Categories in this budget', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (category, claimedBy) in _pickerRows)
                  _CategoryPickChip(
                    category: category,
                    selected: _selectedIds.contains(category['category_id']),
                    disabledReason: claimedBy != null ? 'In "$claimedBy"' : null,
                    onTap: claimedBy != null
                        ? null
                        : () => setState(() {
                              final id = category['category_id'] as int;
                              if (_selectedIds.contains(id)) {
                                _selectedIds.remove(id);
                              } else {
                                _selectedIds.add(id);
                              }
                            }),
                  ),
                if (_pickerRows.isEmpty)
                  Text('No expense categories available.', style: TextStyle(fontSize: 12, color: AppTheme.textFaint)),
              ],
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
                    : Text(_isNew ? 'Add budget category' : 'Save'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CategoryPickChip extends StatelessWidget {
  final Map<String, dynamic> category;
  final bool selected;
  final String? disabledReason;
  final VoidCallback? onTap;
  const _CategoryPickChip({required this.category, required this.selected, required this.disabledReason, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final disabled = onTap == null;
    return GestureDetector(
      onTap: onTap,
      child: Opacity(
        opacity: disabled ? 0.4 : 1.0,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? AppTheme.surfaceHigher : AppTheme.surfaceHigh,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: selected ? AppTheme.brand : AppTheme.fg.withValues(alpha: 0.08)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(categoryIcon(category['icon'] as String?), size: 14, color: _hex(category['color'] as String?)),
              const SizedBox(width: 8),
              Text(
                disabledReason != null ? '${category['name']} · $disabledReason' : category['name'] as String,
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
              ),
              if (selected) ...[
                const SizedBox(width: 4),
                Icon(Icons.check_rounded, size: 14, color: AppTheme.brandLight),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
