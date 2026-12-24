import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';

/// Create or edit a rename rule: "when the bank says (match text), call it (new name)" (optionally with a category),
/// for every future transaction and — if ticked — the ones that already exist. Overlapping rules that would name
/// things differently are never resolved silently: the user is asked to replace the old rule or cancel.
///
/// Returns true from the sheet when a rule was saved or deleted.
class RenameRuleSheet extends StatefulWidget {
  /// Null = a new rule.
  final Map<String, dynamic>? existingRule;
  final String initialMatch;
  final String initialName;

  /// Categories the rule may also assign (those of the transaction's kind).
  final List<dynamic> categories;

  const RenameRuleSheet({
    super.key,
    this.existingRule,
    this.initialMatch = '',
    this.initialName = '',
    this.categories = const [],
  });

  /// A good default match for a bank descriptor: the text before the first digits (store numbers, phone numbers,
  /// reference codes), e.g. "COT*HTL844-422-6922MA" -> "COT*HTL". Falls back to the whole text if that leaves too little.
  static String suggestMatch(String original) {
    final m = RegExp(r'^(.*?)[\s#]*\d').firstMatch(original.trim());
    final head = (m?.group(1) ?? '').trim();
    return head.length >= 3 ? head : original.trim();
  }

  static Future<bool?> show(
    BuildContext context, {
    Map<String, dynamic>? existingRule,
    String initialMatch = '',
    String initialName = '',
    List<dynamic> categories = const [],
  }) {
    return showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (_) => RenameRuleSheet(
        existingRule: existingRule,
        initialMatch: initialMatch,
        initialName: initialName,
        categories: categories,
      ),
    );
  }

  @override
  State<RenameRuleSheet> createState() => _RenameRuleSheetState();
}

class _RenameRuleSheetState extends State<RenameRuleSheet> {
  final _api = ApiService();
  late final TextEditingController _matchCtrl;
  late final TextEditingController _nameCtrl;
  int? _categoryId;
  bool _applyExisting = false;
  bool _busy = false;
  String? _error;
  int _matchCount = 0;
  Timer? _debounce;

  bool get _editing => widget.existingRule != null;

  @override
  void initState() {
    super.initState();
    final r = widget.existingRule;
    _matchCtrl = TextEditingController(text: r?['match_text'] as String? ?? widget.initialMatch);
    _nameCtrl = TextEditingController(text: r?['new_name'] as String? ?? widget.initialName);
    _categoryId = r?['category_id'] as int?;
    _refreshCount();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _matchCtrl.dispose();
    _nameCtrl.dispose();
    super.dispose();
  }

  void _onMatchChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), _refreshCount);
  }

  Future<void> _refreshCount() async {
    final text = _matchCtrl.text.trim();
    if (text.isEmpty) {
      if (mounted) setState(() => _matchCount = 0);
      return;
    }
    try {
      final r = await _api.previewDescriptionRule(text);
      if (mounted) setState(() => _matchCount = (r['count'] as num?)?.toInt() ?? 0);
    } catch (_) {
      // The count is a convenience; saving still works without it.
    }
  }

  Future<void> _save({bool replaceConflicts = false}) async {
    final match = _matchCtrl.text.trim();
    final name = _nameCtrl.text.trim();
    if (match.isEmpty || name.isEmpty) {
      setState(() => _error = 'Enter both the text to match and the new name.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final existing = widget.existingRule;
      final result = existing == null
          ? await _api.createDescriptionRule(
              matchText: match, newName: name, categoryId: _categoryId,
              applyToExisting: _applyExisting, replaceConflicts: replaceConflicts)
          : await _api.updateDescriptionRule(
              existing['id'] as int, matchText: match, newName: name, categoryId: _categoryId,
              clearCategory: _categoryId == null && existing['category_id'] != null,
              applyToExisting: _applyExisting, replaceConflicts: replaceConflicts);
      if (!mounted) return;
      final n = (result['updated_count'] as num?)?.toInt() ?? 0;
      Navigator.pop(context, true);
      if (n > 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Renamed $n existing transaction${n == 1 ? '' : 's'}.')),
        );
      }
    } on DioException catch (e) {
      if (!mounted) return;
      final detail = e.response?.data is Map ? (e.response!.data as Map)['detail'] : null;
      if (e.response?.statusCode == 409 && detail is Map && detail['code'] == 'rule_conflict') {
        setState(() => _busy = false);
        await _askAboutConflicts((detail['conflicts'] as List).cast<Map<String, dynamic>>());
        return;
      }
      setState(() {
        _busy = false;
        _error = detail is String ? detail : 'Could not save the rule. Try again.';
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Could not save the rule. Try again.';
        });
      }
    }
  }

  Future<void> _askAboutConflicts(List<Map<String, dynamic>> conflicts) async {
    final replace = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surfaceHigh,
        title: const Text('This overlaps another rule'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text("Both rules would match some of the same transactions but name them differently, so you need to choose:"),
            const SizedBox(height: 12),
            for (final c in conflicts)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text('“${c['match_text']}”  →  ${c['new_name']}', style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
            const SizedBox(height: 8),
            Text('Replace deletes the old rule (names it already gave stay). Cancel lets you change this rule or edit the old one.',
                style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(conflicts.length == 1 ? 'Replace it' : 'Replace them')),
        ],
      ),
    );
    if (replace == true && mounted) await _save(replaceConflicts: true);
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surfaceHigh,
        title: const Text('Delete this rule?'),
        content: const Text('Transactions already renamed keep their new name. New ones will no longer be renamed.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete rule'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await _api.deleteDescriptionRule(widget.existingRule!['id'] as int);
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Could not delete the rule. Try again.';
        });
      }
    }
  }

  Widget _label(String text) => Text(text,
      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textFaint));

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 16, 20, 20 + bottomInset),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_editing ? 'Edit rename rule' : 'New rename rule', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            Text(
              'When a transaction\'s original text contains the match text (any capitals; a * is just a character), '
              'show it as the new name. Applies to every future transaction.',
              style: TextStyle(fontSize: 12, height: 1.35, color: AppTheme.textMuted),
            ),
            const SizedBox(height: 16),
            _label('When it contains'),
            const SizedBox(height: 8),
            TextField(
              controller: _matchCtrl,
              onChanged: _onMatchChanged,
              decoration: const InputDecoration(hintText: 'e.g. COT*HTL'),
            ),
            const SizedBox(height: 12),
            _label('Show it as'),
            const SizedBox(height: 8),
            TextField(
              controller: _nameCtrl,
              decoration: const InputDecoration(hintText: 'e.g. Capital One Travel - Hotel'),
            ),
            if (widget.categories.isNotEmpty) ...[
              const SizedBox(height: 12),
              _label('Also file under (optional)'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(label: const Text('No category'), selected: _categoryId == null, onSelected: (_) => setState(() => _categoryId = null)),
                  for (final c in widget.categories)
                    ChoiceChip(
                      label: Text(c['name'] as String),
                      selected: _categoryId == c['id'],
                      onSelected: (_) => setState(() => _categoryId = c['id'] as int),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _applyExisting,
              onChanged: (v) => setState(() => _applyExisting = v ?? false),
              title: Text(
                'Also rename the $_matchCount existing transaction${_matchCount == 1 ? '' : 's'} that match',
                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
              ),
              subtitle: Text('Past and current. Leave off to change only future ones.',
                  style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!, style: TextStyle(color: AppTheme.red, fontSize: 14)),
            ],
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: _busy ? null : () => _save(),
                child: _busy
                    ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.onBrand))
                    : Text(_editing ? 'Save rule' : 'Create rule'),
              ),
            ),
            if (_editing)
              SizedBox(
                width: double.infinity,
                child: TextButton.icon(
                  onPressed: _busy ? null : _delete,
                  icon: const Icon(Icons.delete_outline_rounded, size: 18),
                  label: const Text('Delete rule'),
                  style: TextButton.styleFrom(foregroundColor: AppTheme.red),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
