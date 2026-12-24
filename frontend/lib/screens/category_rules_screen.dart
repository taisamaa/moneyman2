import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/rename_rule_sheet.dart';
import 'package:frontend/widgets/tidy_names_card.dart';
import 'package:frontend/widgets/skeleton.dart';
import 'package:frontend/core/error_text.dart';

/// View, edit and delete the merchant-pattern rules core.categorize already
/// checks — both the ones seeded with the account and every one learned from
/// a category correction (including the delivery-platform-wide ones). Before
/// this screen, the only way to fix a wrong rule was to trigger another
/// correction and hope it generalized the same way; this edits it directly.
class CategoryRulesScreen extends StatefulWidget {
  const CategoryRulesScreen({super.key});

  @override
  State<CategoryRulesScreen> createState() => _CategoryRulesScreenState();
}

class _CategoryRulesScreenState extends State<CategoryRulesScreen> {
  final _api = ApiService();
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _rules = [];
  // Rename rules ("COT*HTL" -> "Capital One Travel - Hotel"), a separate list from the category rules below.
  List<Map<String, dynamic>> _renameRules = [];
  List<Map<String, dynamic>> _categories = [];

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
      final results = await Future.wait([_api.getCategoryRules(), _api.getCategories(), _api.getDescriptionRules()]);
      if (!mounted) return;
      setState(() {
        _rules = results[0].cast<Map<String, dynamic>>();
        _categories = results[1].cast<Map<String, dynamic>>();
        _renameRules = results[2].cast<Map<String, dynamic>>();
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load your category rules.';
      });
    }
  }

  Future<void> _delete(Map<String, dynamic> rule) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete this rule?'),
        content: Text(
          '"${rule['pattern']}" → ${rule['category_name']} will stop matching future transactions. '
          'Anything it already categorized keeps its category.',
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
      await _api.deleteCategoryRule(rule['id'] as int);
      if (mounted) await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not delete: ${errorText(e)}')));
      }
    }
  }

  Future<void> _editOrCreate({Map<String, dynamic>? rule}) async {
    final changed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _RuleEditSheet(rule: rule, categories: _categories),
    );
    if (changed == true) _load();
  }

  Future<void> _editRename({Map<String, dynamic>? rule}) async {
    final changed = await RenameRuleSheet.show(
      context,
      existingRule: rule,
      // A rename may also file under an expense category; income lines can still be renamed without one.
      categories: _categories.where((c) => c['kind'] == 'expense').toList(),
    );
    if (changed == true) _load();
  }

  Widget _renameCard(Map<String, dynamic> r) {
    return InkWell(
      onTap: () => _editRename(rule: r),
      borderRadius: BorderRadius.circular(12),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          color: AppTheme.surfaceHigh,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07)),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('“${r['match_text']}”', style: const TextStyle(fontSize: 12, fontFamily: 'monospace', fontWeight: FontWeight.w500)),
                  const SizedBox(height: 4),
                  Text('→ ${r['new_name']}${r['category_name'] != null ? '  ·  ${r['category_name']}' : ''}',
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                ],
              ),
            ),
            Icon(Icons.edit_outlined, size: 16, color: AppTheme.textFaint),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final expense = _rules.where((r) => r['kind'] == 'expense').toList();
    final income = _rules.where((r) => r['kind'] == 'income').toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Category rules'),
        actions: [
          IconButton(
            tooltip: 'Add a rule',
            icon: const Icon(Icons.add_rounded),
            onPressed: _loading ? null : () => _editOrCreate(),
          ),
        ],
      ),
      body: _loading
          ? const Padding(padding: EdgeInsets.all(16), child: SkeletonListGroup(count: 6, padding: EdgeInsets.zero))
          : _error != null
              ? Center(child: Text(_error!, style: TextStyle(color: AppTheme.red)))
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
                    children: [
                      Text(
                        'What files a transaction automatically, checked top to bottom — the first match wins. '
                        'Delete one you don\'t want; edit a pattern or its category directly.',
                        style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.45),
                      ),
                      const SizedBox(height: 16),
                      TidyNamesCard(onChanged: _load),
                      _sectionLabel('Rename rules'),
                      Text(
                        'Turn cryptic bank text into a name you recognise, e.g. COT*HTL → Capital One Travel - Hotel. '
                        'Tap one to edit or delete it; you can also make one from any transaction.',
                        style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.4),
                      ),
                      const SizedBox(height: 8),
                      for (final r in _renameRules) _renameCard(r),
                      OutlinedButton.icon(
                        onPressed: () => _editRename(),
                        icon: const Icon(Icons.rule_rounded, size: 18),
                        label: const Text('New rename rule'),
                      ),
                      const SizedBox(height: 20),
                      _sectionLabel('Category rules'),
                      if (_rules.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 32),
                          child: Text('No rules yet.', style: TextStyle(color: AppTheme.textFaint)),
                        ),
                      if (expense.isNotEmpty) ...[
                        _sectionLabel('Expense'),
                        for (final r in expense) _ruleCard(r),
                      ],
                      if (income.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        _sectionLabel('Income'),
                        for (final r in income) _ruleCard(r),
                      ],
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: () => _editOrCreate(),
                        icon: const Icon(Icons.add_rounded, size: 18),
                        label: const Text('Add a rule'),
                      ),
                    ],
                  ),
                ),
    );
  }

  Widget _sectionLabel(String t) => Padding(
        padding: const EdgeInsets.only(left: 4, top: 8, bottom: 8),
        child: Text(
          t,
          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textMuted),
        ),
      );

  Widget _ruleCard(Map<String, dynamic> r) {
    final userDefined = r['is_user_defined'] == true;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: AppTheme.surfaceHigh,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: userDefined ? AppTheme.brandLight.withValues(alpha: 0.35) : AppTheme.fg.withValues(alpha: 0.07)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(color: AppTheme.fg.withValues(alpha: 0.06), borderRadius: BorderRadius.circular(8)),
                        child: Text(
                          r['pattern'] as String,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12, fontFamily: 'monospace', fontWeight: FontWeight.w500),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Icon(Icons.arrow_forward_rounded, size: 13, color: AppTheme.textFaint),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 8, height: 8,
                            decoration: BoxDecoration(color: _hex(r['color'] as String?), shape: BoxShape.circle),
                          ),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              r['category_name'] as String? ?? 'Unknown',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  userDefined ? 'Yours' : 'Built in',
                  style: TextStyle(fontSize: 11, color: AppTheme.textFaint),
                ),
              ],
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: () => _editOrCreate(rule: r),
            icon: Icon(Icons.edit_outlined, size: 17, color: AppTheme.textFaint),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: () => _delete(r),
            icon: Icon(Icons.delete_outline_rounded, size: 17, color: AppTheme.red),
          ),
        ],
      ),
    );
  }
}

Color _hex(String? hex) {
  if (hex == null || hex.isEmpty) return AppTheme.textFaint;
  final h = hex.replaceFirst('#', '');
  return Color(int.parse('FF$h', radix: 16));
}

class _RuleEditSheet extends StatefulWidget {
  final Map<String, dynamic>? rule; // null = creating
  final List<Map<String, dynamic>> categories;
  const _RuleEditSheet({required this.rule, required this.categories});

  @override
  State<_RuleEditSheet> createState() => _RuleEditSheetState();
}

class _RuleEditSheetState extends State<_RuleEditSheet> {
  final _api = ApiService();
  late final TextEditingController _patternCtrl;
  int? _categoryId;
  String _kind = 'expense';
  bool _saving = false;
  String? _error;

  bool get _isNew => widget.rule == null;

  @override
  void initState() {
    super.initState();
    _patternCtrl = TextEditingController(text: widget.rule?['pattern'] as String? ?? '');
    _categoryId = widget.rule?['category_id'] as int?;
    _kind = widget.rule?['kind'] as String? ?? 'expense';
  }

  @override
  void dispose() {
    _patternCtrl.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> get _kindCategories =>
      widget.categories.where((c) => c['kind'] == _kind).toList();

  Future<void> _save() async {
    final pattern = _patternCtrl.text.trim();
    if (pattern.isEmpty) {
      setState(() => _error = 'Enter a pattern.');
      return;
    }
    if (_categoryId == null) {
      setState(() => _error = 'Pick a category.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      if (_isNew) {
        await _api.createCategoryRule(pattern: pattern, categoryId: _categoryId!);
      } else {
        await _api.updateCategoryRule(widget.rule!['id'] as int, pattern: pattern, categoryId: _categoryId);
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
            Text(_isNew ? 'Add a rule' : 'Edit rule', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            const SizedBox(height: 16),
            TextField(
              controller: _patternCtrl,
              autofocus: _isNew,
              decoration: const InputDecoration(
                labelText: 'Pattern',
                helperText: 'Matched against the description — a plain word works, e.g. "costco"',
              ),
            ),
            const SizedBox(height: 16),
            if (_isNew) ...[
              Text('Kind', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
              const SizedBox(height: 8),
              SegmentedButton<String>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: 'expense', label: Text('Expense')),
                  ButtonSegment(value: 'income', label: Text('Income')),
                ],
                selected: {_kind},
                onSelectionChanged: (s) => setState(() {
                  _kind = s.first;
                  _categoryId = null;
                }),
              ),
              const SizedBox(height: 16),
            ],
            Text('Category', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final c in _kindCategories)
                  GestureDetector(
                    onTap: () => setState(() => _categoryId = c['id'] as int),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: _categoryId == c['id'] ? AppTheme.surfaceHigher : AppTheme.surfaceHigh,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: _categoryId == c['id'] ? AppTheme.brand : AppTheme.fg.withValues(alpha: 0.08)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(width: 8, height: 8, decoration: BoxDecoration(color: _hex(c['color'] as String?), shape: BoxShape.circle)),
                          const SizedBox(width: 8),
                          Text(c['name'] as String, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
                        ],
                      ),
                    ),
                  ),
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
                    : Text(_isNew ? 'Add rule' : 'Save'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
