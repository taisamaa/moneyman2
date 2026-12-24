import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/investments_screen.dart' show fmtMoney;
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/skeleton.dart';
import 'package:frontend/core/error_text.dart';

/// "Auto-categorize": say, once per Plaid category, which of YOUR categories it
/// belongs in.
///
/// Plaid labels every synced transaction (Restaurant, Groceries, Taxis & Ride
/// Shares…), but everyone names their own categories, so the two can't be
/// matched by name. Each card here is one Plaid category found in your
/// transactions — pick where it goes (or create a category, or skip) and
/// Apply files the matching UNCATEGORIZED transactions right away and every
/// future sync too. Never changes a transaction that already has a category.
class PlaidCategoriesScreen extends StatefulWidget {
  const PlaidCategoriesScreen({super.key});

  @override
  State<PlaidCategoriesScreen> createState() => _PlaidCategoriesScreenState();
}

// Sentinels for the dropdown (real choices are category ids).
const int _kSkip = -1;
const int _kCreate = -2;

class _PlaidCategoriesScreenState extends State<PlaidCategoriesScreen> {
  final _api = ApiService();
  bool _loading = true;
  bool _applying = false;
  bool _rescanning = false;
  String? _error;

  List<Map<String, dynamic>> _groups = [];
  List<Map<String, dynamic>> _categories = [];
  int _withoutPlaidCategory = 0;
  // group key ("expense|FOOD_AND_DRINK_RESTAURANT") -> chosen category id / sentinel
  final Map<String, int> _choice = {};

  String _key(Map<String, dynamic> g) => '${g['kind']}|${g['plaid_key']}';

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
      final results = await Future.wait([_api.getPlaidCategoryGroups(), _api.getCategories()]);
      final data = results[0] as Map<String, dynamic>;
      final cats = (results[1] as List<dynamic>).cast<Map<String, dynamic>>();
      final groups = (data['groups'] as List<dynamic>).cast<Map<String, dynamic>>();
      if (!mounted) return;
      setState(() {
        _groups = groups;
        _categories = cats;
        _withoutPlaidCategory = (data['without_plaid_category'] as num?)?.toInt() ?? 0;
        // Default each group to what's already chosen, else an existing category
        // whose name matches the suggestion, else Skip — never silently creates
        // categories; that's an explicit pick.
        for (final g in groups) {
          final k = _key(g);
          _choice.putIfAbsent(k, () {
            final mapped = g['mapped_category_id'] as int?;
            if (mapped != null) return mapped;
            final suggested = g['suggested_category_id'] as int?;
            return suggested ?? _kSkip;
          });
        }
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load your transactions\' Plaid categories.';
      });
    }
  }

  /// Fetch Plaid's category for transactions synced before it was stored, by
  /// re-syncing each expense bank once (never changes a category already set).
  Future<void> _rescan() async {
    setState(() => _rescanning = true);
    try {
      final items = await _api.getPlaidItems();
      for (final item in items) {
        if ((item['purpose'] ?? 'expenses') != 'expenses' || item['status'] == 'disconnected') continue;
        await _api.rescanPlaidCategories(item['id'] as int);
      }
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Re-scan failed: ${errorText(e)}')));
      }
      // Whatever finished is stored — refresh so the screen reflects it rather
      // than showing stale counts after a partial or interrupted scan.
      if (mounted) await _load();
    } finally {
      if (mounted) setState(() => _rescanning = false);
    }
  }

  int get _chosenCount => _groups.where((g) => (_choice[_key(g)] ?? _kSkip) != _kSkip).length;

  Future<void> _apply() async {
    final choices = <Map<String, dynamic>>[];
    for (final g in _groups) {
      final c = _choice[_key(g)] ?? _kSkip;
      if (c == _kSkip) continue;
      choices.add({
        'kind': g['kind'],
        'plaid_key': g['plaid_key'],
        if (c == _kCreate) 'new_category_name': g['suggested_name'] else 'category_id': c,
      });
    }
    if (choices.isEmpty || _applying) return;
    setState(() => _applying = true);
    try {
      final r = await _api.applyPlaidCategoryChoices(choices);
      if (!mounted) return;
      final n = (r['transactions_categorized'] as num?)?.toInt() ?? 0;
      final created = (r['categories_created'] as List?)?.length ?? 0;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Categorized $n transaction${n == 1 ? '' : 's'}'
            '${created > 0 ? ' · created $created categor${created == 1 ? 'y' : 'ies'}' : ''}.'),
      ));
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _applying = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not apply: ${errorText(e)}')));
    }
  }

  static String _humanize(String? code, {String? dropPrefix}) {
    if (code == null || code.isEmpty) return 'Other';
    var text = code;
    if (dropPrefix != null && text.startsWith('${dropPrefix}_')) text = text.substring(dropPrefix.length + 1);
    return text
        .split('_')
        .map((w) => w == 'AND' ? '&' : (w.isEmpty ? w : '${w[0]}${w.substring(1).toLowerCase()}'))
        .join(' ');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Auto-categorize')),
      bottomNavigationBar: _loading || _error != null
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: FilledButton(
                  onPressed: (_chosenCount == 0 || _applying) ? null : _apply,
                  child: _applying
                      ? SizedBox(
                          width: 16, height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.onBrand))
                      : Text(_chosenCount == 0
                          ? 'Choose a category for at least one group'
                          : 'Apply ($_chosenCount group${_chosenCount == 1 ? '' : 's'})'),
                ),
              ),
            ),
      body: _loading
          ? const Padding(padding: EdgeInsets.all(16), child: SkeletonListGroup(count: 5, padding: EdgeInsets.zero))
          : _error != null
              ? Center(child: Text(_error!, style: TextStyle(color: AppTheme.red)))
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  children: [
                    Text(
                      'Plaid already labels every transaction. Pick which of your categories each label '
                      'belongs in — matching transactions are filed now, and new ones automatically. '
                      'Anything you\'ve already categorized is left alone.',
                      style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.45),
                    ),
                    if (_withoutPlaidCategory > 0) ...[
                      const SizedBox(height: 12),
                      _rescanBanner(),
                    ],
                    const SizedBox(height: 12),
                    if (_groups.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 32),
                        child: Text(
                          _withoutPlaidCategory > 0
                              ? 'No Plaid categories stored yet — re-scan above to fetch them.'
                              : 'No synced transactions to categorize yet.',
                          style: TextStyle(color: AppTheme.textFaint),
                        ),
                      )
                    else
                      for (final g in _groups) _groupCard(g),
                  ],
                ),
    );
  }

  Widget _rescanBanner() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.tinted(AppTheme.amber),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.amber.withValues(alpha: 0.28)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '$_withoutPlaidCategory synced transaction${_withoutPlaidCategory == 1 ? '' : 's'} '
              'don\'t have Plaid\'s category stored yet. Re-scan your banks once to fetch it.',
              style: const TextStyle(fontSize: 12, height: 1.4),
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton(
            onPressed: _rescanning ? null : _rescan,
            style: OutlinedButton.styleFrom(minimumSize: const Size(0, 36)),
            child: _rescanning
                ? const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('Re-scan'),
          ),
        ],
      ),
    );
  }

  Widget _groupCard(Map<String, dynamic> g) {
    final kind = g['kind'] as String;
    final k = _key(g);
    final uncategorized = (g['uncategorized'] as num).toInt();
    final count = (g['count'] as num).toInt();
    final samples = (g['sample_merchants'] as List).cast<String>();
    final options = _categories.where((c) => c['kind'] == kind).toList();
    var value = _choice[k] ?? _kSkip;
    // A stale choice (category no longer exists) falls back to Skip.
    if (value >= 0 && !options.any((c) => c['id'] == value)) value = _kSkip;

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.surfaceHigh,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  g['label'] as String? ??
                      _humanize(g['plaid_key'] as String?, dropPrefix: g['plaid_primary'] as String?),
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
              ),
              Text(
                fmtMoney((g['total_amount'] as num).toDouble()),
                style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            '${g['subtitle'] as String? ?? _humanize(g['plaid_primary'] as String?)} · '
            '$count transaction${count == 1 ? '' : 's'}'
            '${uncategorized > 0 ? ' · $uncategorized need a category' : ' · all categorized'}'
            '${kind == 'income' ? ' · income' : ''}',
            style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
          ),
          if (samples.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              samples.join(', '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: AppTheme.textFaint),
            ),
          ],
          const SizedBox(height: 8),
          DropdownButtonFormField<int>(
            key: ValueKey('$k-$value'),
            initialValue: value,
            isExpanded: true,
            decoration: const InputDecoration(isDense: true, labelText: 'File under'),
            items: [
              const DropdownMenuItem(value: _kSkip, child: Text('Skip — leave as is')),
              for (final c in options) DropdownMenuItem(value: c['id'] as int, child: Text(c['name'] as String)),
              DropdownMenuItem(value: _kCreate, child: Text('+ Create "${g['suggested_name']}"')),
            ],
            onChanged: (v) => setState(() => _choice[k] = v ?? _kSkip),
          ),
        ],
      ),
    );
  }
}
