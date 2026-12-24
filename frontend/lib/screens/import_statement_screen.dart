import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/investments_screen.dart' show fmtMoney;
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/import_preview_widgets.dart';
import 'package:frontend/widgets/skeleton.dart';
import 'package:frontend/core/error_text.dart';

/// Pick → preview → confirm flow for importing an OFX/QFX or CSV statement
/// into a specific account. Pops `true` when an import is applied so the caller
/// can refresh.
class ImportStatementScreen extends StatefulWidget {
  final Map<String, dynamic> account;

  const ImportStatementScreen({super.key, required this.account});

  @override
  State<ImportStatementScreen> createState() => _ImportStatementScreenState();
}

class _ImportStatementScreenState extends State<ImportStatementScreen> {
  final ApiService _api = ApiService();

  String? _fileName;
  List<int>? _fileBytes;
  Map<String, dynamic>? _preview; // ImportSummary from apply=false
  bool _loading = false;
  bool _applying = false;
  String? _error;

  String _extractError(Object e) => errorText(e);

  Future<void> _pickFile() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['ofx', 'qfx', 'csv'],
      withData: true, // need bytes (works on mobile + desktop)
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
      _error = null;
    });
    await _runPreview();
  }

  Future<void> _runPreview() async {
    if (_fileBytes == null || _fileName == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final summary = await _api.importStatement(
        accountId: widget.account['id'],
        filename: _fileName!,
        bytes: _fileBytes!,
        apply: false,
      );
      setState(() => _preview = summary);
    } catch (e) {
      setState(() => _error = _extractError(e));
    } finally {
      setState(() => _loading = false);
    }
  }

  Future<void> _apply() async {
    if (_fileBytes == null || _fileName == null) return;
    setState(() {
      _applying = true;
      _error = null;
    });
    try {
      await _api.importStatement(
        accountId: widget.account['id'],
        filename: _fileName!,
        bytes: _fileBytes!,
        apply: true,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Statement imported.')),
        );
        Navigator.pop(context, true);
      }
    } catch (e) {
      setState(() => _error = _extractError(e));
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final currentBalance = (widget.account['balance'] as num).toDouble();
    return Scaffold(
      appBar: AppBar(title: const Text('Import Statement')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
        children: [
          // Account context
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppTheme.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(widget.account['name'].toString(),
                        style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w500,
                            color: AppTheme.text)),
                    const SizedBox(height: 2),
                    Text('Current balance',
                        style: TextStyle(fontSize: 12, color: AppTheme.textFaint)),
                  ],
                ),
                Text(fmtMoney(currentBalance),
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.text)),
              ],
            ),
          ),
          const SizedBox(height: 20),

          // File picker
          ImportFileDropTarget(
            fileName: _fileName,
            onTap: _pickFile,
            hint: 'OFX · QFX · CSV',
          ),
          const SizedBox(height: 8),
          Text(
            'Download an OFX, QFX, or CSV export from your bank, then select it here.',
            style: TextStyle(fontSize: 12, color: AppTheme.textFaint),
          ),

          if (_loading) ...[
            const SizedBox(height: 24),
            const Shimmer(child: SkeletonBlock(height: 140)),
          ],

          if (_error != null) ...[
            const SizedBox(height: 20),
            ImportBanner(
              color: AppTheme.red,
              icon: Icons.error_outline_rounded,
              text: _error!,
            ),
          ],

          if (_preview != null && !_loading) ...[
            const SizedBox(height: 24),
            _PreviewCard(summary: _preview!, fmt: fmtMoney),
          ],
        ],
      ),
      bottomNavigationBar: _preview != null && !_loading
          ? SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                child: ElevatedButton(
                  onPressed: _applying ? null : _apply,
                  style: ElevatedButton.styleFrom(
                    disabledBackgroundColor: AppTheme.fg.withValues(alpha: 0.04),
                  ),
                  child: _applying
                      ? SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: AppTheme.onBrand))
                      : Text(_preview!['statement_balance'] != null
                          ? 'Apply — set balance to ${fmtMoney(_preview!['statement_balance'])}'
                          : 'Apply import'),
                ),
              ),
            )
          : null,
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────

class _PreviewCard extends StatelessWidget {
  final Map<String, dynamic> summary;
  final String Function(num) fmt;

  const _PreviewCard({required this.summary, required this.fmt});

  @override
  Widget build(BuildContext context) {
    final fmtName = (summary['source_format'] ?? '').toString().toUpperCase();
    final statementBalance = summary['statement_balance'] as num?;
    final prev = (summary['previous_balance'] as num).toDouble();
    final newBal = (summary['new_balance'] as num).toDouble();
    final txns = (summary['transactions'] as List?) ?? [];
    final txnCount = summary['transaction_count'] ?? txns.length;
    final warnings = (summary['warnings'] as List?) ?? [];
    final statementDate = summary['statement_date']?.toString();
    final acctId = summary['detected_account_id']?.toString();
    final truncated = summary['truncated'] == true;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('Preview',
                style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.textMuted,
                    )),
            const SizedBox(width: 8),
            ImportTag(label: fmtName),
            if (acctId != null) ...[
              const SizedBox(width: 8),
              ImportTag(label: '••${acctId.length > 4 ? acctId.substring(acctId.length - 4) : acctId}', color: AppTheme.fg.withValues(alpha: 0.24)),
            ],
          ],
        ),
        const SizedBox(height: 12),

        // Balance change
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppTheme.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07)),
          ),
          child: Column(
            children: [
              if (statementBalance != null) ...[
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: _BalanceCol(
                          label: 'Current', value: fmt(prev), dim: true),
                    ),
                    Icon(Icons.arrow_forward_rounded,
                        size: 18, color: AppTheme.fg.withValues(alpha: 0.24)),
                    Expanded(
                      child: _BalanceCol(
                        label: 'After import',
                        value: fmt(newBal),
                        highlight: newBal != prev,
                      ),
                    ),
                  ],
                ),
                if (statementDate != null) ...[
                  const SizedBox(height: 8),
                  Text('Statement dated $statementDate',
                      style: TextStyle(
                          fontSize: 12, color: AppTheme.textFaint)),
                ],
              ] else
                Row(
                  children: [
                    Icon(Icons.info_outline_rounded,
                        size: 18, color: AppTheme.textFaint),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'No balance found in file — balance stays at ${fmt(prev)}. Transactions shown for reference.',
                        style: TextStyle(
                            fontSize: 12, color: AppTheme.textMuted),
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ),

        // Warnings
        ...warnings.map((w) => Padding(
              padding: const EdgeInsets.only(top: 8),
              child: ImportBanner(
                color: AppTheme.amber,
                icon: Icons.warning_amber_rounded,
                text: w.toString(),
              ),
            )),

        const SizedBox(height: 20),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('Transactions  $txnCount',
                style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.textMuted,
                    )),
            if (truncated)
              Text('showing first 500',
                  style: TextStyle(fontSize: 11, color: AppTheme.textFaint)),
          ],
        ),
        const SizedBox(height: 8),
        if (txns.isEmpty)
          Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text('No transactions in this file.',
                style: TextStyle(fontSize: 14, color: AppTheme.textFaint)),
          )
        else
          ...txns.map((t) => _TxnRow(txn: t as Map<String, dynamic>, fmt: fmt)),
      ],
    );
  }
}

class _BalanceCol extends StatelessWidget {
  final String label;
  final String value;
  final bool dim;
  final bool highlight;
  const _BalanceCol({
    required this.label,
    required this.value,
    this.dim = false,
    this.highlight = false,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Text(label,
            style: TextStyle(fontSize: 11, color: AppTheme.textFaint)),
        const SizedBox(height: 4),
        Text(
          value,
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w600,
            color: highlight
                ? AppTheme.green
                : (dim ? AppTheme.textMuted : AppTheme.text),
          ),
        ),
      ],
    );
  }
}

class _TxnRow extends StatelessWidget {
  final Map<String, dynamic> txn;
  final String Function(num) fmt;
  const _TxnRow({required this.txn, required this.fmt});

  @override
  Widget build(BuildContext context) {
    final amount = (txn['amount'] as num).toDouble();
    final isCredit = amount >= 0;
    final date = txn['date']?.toString() ?? '';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: (isCredit ? AppTheme.green : AppTheme.red)
                  .withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(
              isCredit ? Icons.south_west_rounded : Icons.north_east_rounded,
              size: 15,
              color: isCredit ? AppTheme.green : AppTheme.red,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  txn['description']?.toString() ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 14,
                      color: AppTheme.text,
                      fontWeight: FontWeight.w500),
                ),
                if (date.isNotEmpty) ...[
                  const SizedBox(height: 1),
                  Text(date,
                      style: TextStyle(
                          fontSize: 12, color: AppTheme.textFaint)),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '${isCredit ? '+' : ''}${fmt(amount)}',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: isCredit ? AppTheme.green : AppTheme.text,
            ),
          ),
        ],
      ),
    );
  }
}

