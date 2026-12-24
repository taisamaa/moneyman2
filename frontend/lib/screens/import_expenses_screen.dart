import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:frontend/core/account_type.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/investments_screen.dart' show fmtMoney;
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/import_preview_widgets.dart';
import 'package:frontend/widgets/skeleton.dart';
import 'package:frontend/core/error_text.dart';

/// Pick → preview → confirm flow for importing a CSV/OFX/PDF statement (any
/// bank, credit card or checking) into categorized transactions. Same shape
/// as [ImportStatementScreen] (which only updates a balance) — this one
/// shows each row's inferred kind + category before you commit.
class ImportExpensesScreen extends StatefulWidget {
  const ImportExpensesScreen({super.key});

  @override
  State<ImportExpensesScreen> createState() => _ImportExpensesScreenState();
}

class _ImportExpensesScreenState extends State<ImportExpensesScreen> {
  final ApiService _api = ApiService();

  List<Map<String, dynamic>> _accounts = [];
  int? _accountId;
  bool _loadingAccounts = true;

  // The month this import counts toward — not necessarily the statement's
  // own billing cycle, which rarely lines up with the calendar (e.g. a
  // 16th-15th cycle spans two months). Transactions outside this range are
  // left out of the import rather than silently included.
  DateTime _month = DateTime(DateTime.now().year, DateTime.now().month, 1);

  String? _fileName;
  List<int>? _fileBytes;
  Map<String, dynamic>? _preview;
  bool _loading = false;
  bool _applying = false;
  // Set when the person has checked a statement whose rows do not add up to its own balances and wants it anyway.
  bool _acceptUnverified = false;
  // Which account of a combined statement (several accounts in one PDF) to read; null until the person picks one.
  int? _section;
  String? _error;

  static const _monthNames = [
    'January', 'February', 'March', 'April', 'May', 'June',
    'July', 'August', 'September', 'October', 'November', 'December',
  ];

  DateTime get _monthEnd => DateTime(_month.year, _month.month + 1, 0);

  String _iso(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  void _shiftMonth(int delta) {
    setState(() => _month = DateTime(_month.year, _month.month + delta, 1));
    if (_fileBytes != null) _runPreview();
  }

  @override
  void initState() {
    super.initState();
    _loadAccounts();
  }

  Future<void> _loadAccounts() async {
    try {
      final accounts = await _api.getAccounts();
      final nonInvestment = accounts
          .where((a) => a['is_investment'] != true && a['is_plaid_linked'] != true && a['is_plaid_synced'] != true)
          .cast<Map<String, dynamic>>()
          .toList();
      setState(() {
        _accounts = nonInvestment;
        _accountId = nonInvestment.isNotEmpty ? nonInvestment.first['id'] as int : null;
        _loadingAccounts = false;
      });
    } catch (_) {
      setState(() => _loadingAccounts = false);
    }
  }

  String _extractError(Object e) => errorText(e);

  Future<void> _pickFile() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf', 'ofx', 'qfx', 'csv'],
      withData: true,
    );
    if (result == null || result.files.isEmpty) return;
    final picked = result.files.single;
    final bytes = picked.bytes;
    if (bytes == null) {
      setState(() => _error = 'Could not read the selected file.');
      return;
    }
    setState(() {
      _fileName = picked.name;
      _fileBytes = bytes;
      _preview = null;
      _section = null;
      _error = null;
    });
    await _runPreview();
  }

  // Each preview gets a number; only the newest one may show its answer. Stepping the month quickly starts several requests, and an older
  // (slower) one finishing last used to overwrite the month the person had settled on.
  int _previewSeq = 0;

  Future<void> _runPreview() async {
    if (_fileBytes == null || _fileName == null || _accountId == null) return;
    final seq = ++_previewSeq;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final summary = await _api.importExpenseStatement(
        accountId: _accountId!,
        filename: _fileName!,
        bytes: _fileBytes!,
        apply: false,
        section: _section,
        monthStart: _iso(_month),
        monthEnd: _iso(_monthEnd),
      );
      if (!mounted || seq != _previewSeq) return;
      setState(() {
        _preview = summary;
        _acceptUnverified = false;
      });
    } catch (e) {
      if (!mounted || seq != _previewSeq) return;
      setState(() => _error = _extractError(e));
    } finally {
      if (mounted && seq == _previewSeq) setState(() => _loading = false);
    }
  }

  Future<void> _ignoreDescription(String description) async {
    try {
      await _api.ignoreDescription(description);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Won\'t show this again.')),
        );
      }
      await _runPreview();
    } catch (e) {
      if (mounted) setState(() => _error = _extractError(e));
    }
  }

  Future<void> _apply() async {
    if (_fileBytes == null || _fileName == null || _accountId == null) return;
    setState(() {
      _applying = true;
      _error = null;
    });
    try {
      await _api.importExpenseStatement(
        accountId: _accountId!,
        filename: _fileName!,
        bytes: _fileBytes!,
        apply: true,
        acceptUnverified: _acceptUnverified,
        section: _section,
        monthStart: _iso(_month),
        monthEnd: _iso(_monthEnd),
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Statement imported.')),
        );
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (mounted) setState(() => _error = _extractError(e));
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loadingAccounts) {
      return const Scaffold(
        body: SkeletonFormRows(count: 3, padding: EdgeInsets.all(20)),
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Import statement')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
        children: [
          Text('Account', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
          const SizedBox(height: 8),
          _accounts.isEmpty
              ? Text('No account to import into. Accounts linked through Plaid get their transactions from the bank; add an account by hand to import a statement into it.', style: TextStyle(color: AppTheme.textFaint, height: 1.4))
              : DropdownButtonFormField<int>(
                  initialValue: _accountId,
                  isExpanded: true,
                  items: _accounts
                      .map((a) => DropdownMenuItem<int>(value: a['id'] as int, child: Text('${a['name']}  ·  ${accountTypeLabel(a['type'] as String?)}')))
                      .toList(),
                  onChanged: (v) {
                    setState(() {
                      _accountId = v;
                      _preview = null;
                    });
                    if (_fileBytes != null) _runPreview();
                  },
                ),
          const SizedBox(height: 20),
          Text('Importing for', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: AppTheme.surfaceHigh,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppTheme.fg.withValues(alpha: 0.08)),
            ),
            child: Row(
              children: [
                IconButton(
                  icon: const Icon(Icons.chevron_left_rounded),
                  onPressed: () => _shiftMonth(-1),
                ),
                Expanded(
                  child: Center(
                    child: Text(
                      '${_monthNames[_month.month - 1]} ${_month.year}',
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.chevron_right_rounded),
                  onPressed: () => _shiftMonth(1),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Transactions dated ${_monthNames[_month.month - 1]} 1–${_monthEnd.day} are imported; '
            'anything outside that range on the statement is left out. If your billing cycle '
            'spans two months, import each statement for its own month.',
            style: TextStyle(fontSize: 12, color: AppTheme.textFaint, height: 1.4),
          ),
          const SizedBox(height: 20),
          ImportFileDropTarget(
            fileName: _fileName,
            onTap: _pickFile,
            hint: 'PDF · OFX · QFX · CSV',
          ),
          const SizedBox(height: 8),
          Text(
            'Reads PDF statements from many banks and cards, and any bank\'s CSV or OFX/QFX export. A PDF is checked against the statement\'s own balances, and you are told when it does not add up.',
            style: TextStyle(fontSize: 12, color: AppTheme.textFaint),
          ),
          if (_loading) ...[
            const SizedBox(height: 24),
            const Shimmer(child: SkeletonBlock(height: 140)),
          ],
          if (_error != null) ...[
            const SizedBox(height: 20),
            ImportBanner(color: AppTheme.red, icon: Icons.error_outline_rounded, text: _error!),
          ],
          if (_preview != null && !_loading) ...[
            const SizedBox(height: 24),
            _PreviewSection(
              summary: _preview!,
              onIgnore: _ignoreDescription,
              acceptUnverified: _acceptUnverified,
              onAcceptChanged: (v) => setState(() => _acceptUnverified = v),
              onPickSection: (i) {
                setState(() => _section = i);
                _runPreview();
              },
            ),
          ],
        ],
      ),
      bottomNavigationBar: _preview != null && !_loading
          ? SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                child: ElevatedButton(
                  onPressed: _applying || _preview!['needs_section'] == true || (_preview!['needs_review'] == true && !_acceptUnverified) ? null : _apply,
                  child: _applying
                      ? SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.onBrand))
                      : Text('Import ${_preview!['transaction_count']} transaction${_preview!['transaction_count'] == 1 ? '' : 's'}'),
                ),
              ),
            )
          : null,
    );
  }
}

class _PreviewSection extends StatelessWidget {
  final Map<String, dynamic> summary;
  final Future<void> Function(String description) onIgnore;
  final bool acceptUnverified;
  final ValueChanged<bool> onAcceptChanged;
  final ValueChanged<int> onPickSection;
  const _PreviewSection({
    required this.summary,
    required this.onIgnore,
    required this.acceptUnverified,
    required this.onAcceptChanged,
    required this.onPickSection,
  });

  static String _money(num? v) {
    if (v == null) return '';
    final neg = v < 0;
    final s = v.abs().toStringAsFixed(2).replaceAllMapped(RegExp(r'(\d)(?=(\d{3})+\.)'), (m) => '${m[1]},');
    return '${neg ? '-' : ''}\$$s';
  }

  /// A PDF that holds several accounts: pick the one this import is for.
  Widget _sectionPicker(BuildContext context) {
    final sections = ((summary['sections'] as List?) ?? []).cast<Map<String, dynamic>>();
    if (sections.isEmpty) return const SizedBox.shrink();
    final chosen = summary['section'] as int?;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ImportBanner(
          color: AppTheme.amber,
          icon: Icons.account_tree_outlined,
          text: chosen == null
              ? 'This PDF holds ${sections.length} accounts. Choose the one this import is for.'
              : 'This PDF holds ${sections.length} accounts. Showing the one you chose.',
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final s in sections)
              ChoiceChip(
                key: ValueKey('section-${s['index']}'),
                label: Text('${s['label']} · ${s['transaction_count']}'),
                selected: chosen == s['index'],
                selectedColor: AppTheme.selectedFill,
                onSelected: (_) => onPickSection(s['index'] as int),
              ),
          ],
        ),
        const SizedBox(height: 8),
      ],
    );
  }

  /// "Adds up" in green when the rows match the statement's own balances; red, with the gap, when they do not.
  Widget _verification(BuildContext context) {
    final rec = summary['reconciliation'] as Map<String, dynamic>?;
    final status = rec?['status'] as String?;
    if (status == 'ok') {
      return ImportBanner(
        color: AppTheme.green,
        icon: Icons.check_circle_outline_rounded,
        text: 'Adds up to the statement: ${_money(rec?['opening_balance'] as num?)} at the start, ${_money(rec?['closing_balance'] as num?)} at the end.',
      );
    }
    if (status == 'mismatch') {
      final skipped = ((summary['skipped_lines'] as List?) ?? []).map((e) => e.toString()).toList();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ImportBanner(
            color: AppTheme.red,
            icon: Icons.error_outline_rounded,
            text: (rec?['note'] as String?) ?? 'These transactions do not add up to the statement.',
          ),
          if (skipped.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Lines that could not be read:\n${skipped.take(5).join('\n')}',
                style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
              ),
            ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: acceptUnverified,
            onChanged: (v) => onAcceptChanged(v ?? false),
            title: Text("I've checked these against my statement and want to import them anyway", style: TextStyle(fontSize: 13, color: AppTheme.text)),
          ),
        ],
      );
    }
    return const SizedBox.shrink();
  }

  @override
  Widget build(BuildContext context) {
    final bank = summary['detected_bank'] as String?;
    final txns = (summary['transactions'] as List?) ?? [];
    final skipped = summary['skipped_duplicates'] as int? ?? 0;
    final outOfRange = summary['out_of_range'] as int? ?? 0;
    final ignoredCount = summary['ignored_count'] as int? ?? 0;
    final billpayCount = summary['billpay_count'] as int? ?? 0;
    final uncategorized = summary['uncategorized_count'] as int? ?? 0;
    final warnings = (summary['warnings'] as List?) ?? [];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('Preview', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
            if (bank != null) ...[
              const SizedBox(width: 8),
              ImportTag(label: bank.replaceAll('_', ' ').toUpperCase()),
            ],
          ],
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(color: AppTheme.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07))),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _StatCol(label: 'Transactions', value: '${summary['transaction_count']}'),
              if (outOfRange > 0) _StatCol(label: 'Other months', value: '$outOfRange'),
              if (skipped > 0) _StatCol(label: 'Already imported', value: '$skipped'),
              if (ignoredCount > 0) _StatCol(label: 'Ignored', value: '$ignoredCount'),
              if (billpayCount > 0) _StatCol(label: 'Bill payments', value: '$billpayCount'),
              _StatCol(label: 'Uncategorized', value: '$uncategorized', warn: uncategorized > 0),
            ],
          ),
        ),
        const SizedBox(height: 8),
        _sectionPicker(context),
        _verification(context),
        ...warnings.where((w) => !w.toString().contains('add up to')).map((w) => Padding(
              padding: const EdgeInsets.only(top: 8),
              child: ImportBanner(color: AppTheme.amber, icon: Icons.warning_amber_rounded, text: w.toString()),
            )),
        const SizedBox(height: 20),
        Text('Transactions', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.textFaint)),
        const SizedBox(height: 8),
        if (txns.isEmpty)
          Padding(padding: EdgeInsets.symmetric(vertical: 12), child: Text('No transactions in this file.', style: TextStyle(fontSize: 14, color: AppTheme.textFaint)))
        else
          ...txns.map((t) => _TxnRow(txn: t as Map<String, dynamic>, onIgnore: onIgnore)),
      ],
    );
  }
}

class _StatCol extends StatelessWidget {
  final String label;
  final String value;
  final bool warn;
  const _StatCol({required this.label, required this.value, this.warn = false});

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(label, style: TextStyle(fontSize: 11, color: AppTheme.textFaint)),
        const SizedBox(height: 4),
        Text(value, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: warn ? AppTheme.amber : AppTheme.text)),
      ],
    );
  }
}

class _TxnRow extends StatelessWidget {
  final Map<String, dynamic> txn;
  final Future<void> Function(String description) onIgnore;
  const _TxnRow({required this.txn, required this.onIgnore});

  Future<void> _confirmIgnore(BuildContext context) async {
    final description = txn['description']?.toString() ?? '';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Not a transaction?'),
        content: Text(
          '"$description" will be left out of this import, and out of every '
          'future import too — useful for statement summary lines (like '
          '"Previous Balance" or "Available Credit") that got mis-parsed as '
          'a transaction.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Ignore it')),
        ],
      ),
    );
    if (confirmed == true) await onIgnore(description);
  }

  @override
  Widget build(BuildContext context) {
    final amount = (txn['amount'] as num).toDouble();
    final kind = txn['kind'] as String? ?? 'expense';
    final categoryName = txn['category_name'] as String?;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(color: (amount >= 0 ? AppTheme.green : AppTheme.red).withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
            child: Icon(amount >= 0 ? Icons.south_west_rounded : Icons.north_east_rounded, size: 15, color: amount >= 0 ? AppTheme.green : AppTheme.red),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(txn['description']?.toString() ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, color: AppTheme.text, fontWeight: FontWeight.w500)),
                const SizedBox(height: 1),
                Row(
                  children: [
                    if (kind == 'credit')
                      Text('Credit — not income', style: TextStyle(fontSize: 11, color: AppTheme.p.goalCyan))
                    else
                      Text(categoryName ?? 'Uncategorized', style: TextStyle(fontSize: 11, color: categoryName == null ? AppTheme.amber : AppTheme.textMuted)),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text('${amount >= 0 ? '+' : ''}${fmtMoney(amount)}', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: amount >= 0 ? AppTheme.green : AppTheme.text)),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: 'Not a transaction',
            icon: Icon(Icons.remove_circle_outline_rounded, size: 18, color: AppTheme.textFaint),
            onPressed: () => _confirmIgnore(context),
          ),
        ],
      ),
    );
  }
}

