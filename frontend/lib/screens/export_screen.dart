import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/services/file_download.dart';
import 'package:frontend/core/error_text.dart';

/// Your own transactions as a CSV file — self-hosted, so getting your data
/// back out is part of the deal. Narrowed by date, account, and category —
/// the backend has always supported account/category narrowing
/// (`_exportParams` in api_service.dart); this screen just exposes it now.
class ExportScreen extends StatefulWidget {
  const ExportScreen({super.key});

  @override
  State<ExportScreen> createState() => _ExportScreenState();
}

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

String _fmtDay(DateTime d) => '${_months[d.month - 1]} ${d.day}, ${d.year}';
String _iso(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

class _ExportScreenState extends State<ExportScreen> {
  final _api = ApiService();
  DateTime? _start;
  DateTime _end = DateTime.now();
  int? _count;
  bool _loadingCount = true;
  bool _exporting = false;
  String? _error;

  List<dynamic> _accounts = [];
  List<dynamic> _categories = [];
  // null = every account/category the user has access to (the old,
  // unnarrowed behavior) — only becomes a real filter once something's
  // deselected.
  Set<int>? _selectedAccountIds;
  Set<int>? _selectedCategoryIds;

  @override
  void initState() {
    super.initState();
    _start = DateTime(DateTime.now().year, 1, 1);
    _loadFilters();
    _refreshCount();
  }

  Future<void> _loadFilters() async {
    try {
      final results = await Future.wait([_api.getAccounts(), _api.getCategories()]);
      if (mounted) {
        setState(() {
          _accounts = results[0];
          _categories = results[1];
        });
      }
    } catch (_) {
      // Not fatal — the export still works unfiltered (every account/
      // category), just without the picker chips populated.
    }
  }

  Future<void> _refreshCount() async {
    setState(() => _loadingCount = true);
    try {
      final n = await _api.getExportCount(
        start: _start == null ? null : _iso(_start!),
        end: _iso(_end),
        accountIds: _selectedAccountIds?.toList(),
        categoryIds: _selectedCategoryIds?.toList(),
      );
      if (mounted) setState(() => _count = n);
    } catch (_) {
      if (mounted) setState(() => _count = null);
    } finally {
      if (mounted) setState(() => _loadingCount = false);
    }
  }

  void _toggleAccount(int id) {
    final all = _accounts.map((a) => a['id'] as int).toSet();
    final current = {...(_selectedAccountIds ?? all)};
    if (current.contains(id)) {
      current.remove(id);
    } else {
      current.add(id);
    }
    setState(() => _selectedAccountIds = current.length >= all.length ? null : current);
    _refreshCount();
  }

  void _toggleCategory(int id) {
    final all = _categories.map((c) => c['id'] as int).toSet();
    final current = {...(_selectedCategoryIds ?? all)};
    if (current.contains(id)) {
      current.remove(id);
    } else {
      current.add(id);
    }
    setState(() => _selectedCategoryIds = current.length >= all.length ? null : current);
    _refreshCount();
  }

  Future<void> _pickDate({required bool isStart}) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: (isStart ? _start : _end) ?? DateTime.now(),
      firstDate: DateTime(2015),
      lastDate: DateTime.now(),
    );
    if (picked == null) return;
    setState(() {
      if (isStart) {
        _start = picked;
      } else {
        _end = picked;
      }
    });
    _refreshCount();
  }

  Future<void> _export() async {
    setState(() {
      _exporting = true;
      _error = null;
    });
    try {
      final csv = await _api.exportTransactionsCsv(
        start: _start == null ? null : _iso(_start!),
        end: _iso(_end),
        accountIds: _selectedAccountIds?.toList(),
        categoryIds: _selectedCategoryIds?.toList(),
      );
      final filename = 'moneyman-transactions-${_iso(DateTime.now())}.csv';
      await saveTextFile(filename, csv);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Exported ${_count ?? ''} transaction${_count == 1 ? '' : 's'}.')),
        );
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not export: ${errorText(e)}');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Export')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Your transactions, as a CSV file — narrowed by date, account, and category below.',
                style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.5),
              ),
              const SizedBox(height: 20),
              Text('Date range', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(child: _dateField(_start == null ? 'Earliest' : _fmtDay(_start!), () => _pickDate(isStart: true))),
                  Padding(padding: EdgeInsets.symmetric(horizontal: 8), child: Text('–', style: TextStyle(color: AppTheme.textFaint))),
                  Expanded(child: _dateField(_fmtDay(_end), () => _pickDate(isStart: false))),
                ],
              ),
              if (_accounts.isNotEmpty) ...[
                const SizedBox(height: 20),
                Text('Accounts', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final a in _accounts)
                      FilterChip(
                        label: Text(a['name'] as String),
                        selected: _selectedAccountIds?.contains(a['id']) ?? true,
                        onSelected: (_) => _toggleAccount(a['id'] as int),
                      ),
                  ],
                ),
              ],
              if (_categories.isNotEmpty) ...[
                const SizedBox(height: 20),
                Text('Categories', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final c in _categories)
                      FilterChip(
                        label: Text(c['name'] as String),
                        selected: _selectedCategoryIds?.contains(c['id']) ?? true,
                        onSelected: (_) => _toggleCategory(c['id'] as int),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 24),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: AppTheme.surfaceHigh,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.description_outlined, color: AppTheme.textMuted),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _loadingCount
                          ? const Text('Counting…', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500))
                          : Text(
                              _count == null ? 'Could not count transactions.' : '$_count transaction${_count == 1 ? '' : 's'}',
                              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                            ),
                    ),
                  ],
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(_error!, style: TextStyle(color: AppTheme.red, fontSize: 12)),
              ],
              const SizedBox(height: 16),
              FilledButton(
                onPressed: (_exporting || _count == 0) ? null : _export,
                child: _exporting
                    ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.onBrand))
                    : const Text('Export CSV'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _dateField(String label, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          color: AppTheme.surfaceHigh,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppTheme.fg.withValues(alpha: 0.08)),
        ),
        child: Text(label, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
      ),
    );
  }
}
