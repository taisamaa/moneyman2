import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:frontend/core/account_type.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/investments_screen.dart' show fmtMoney;
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/skeleton.dart';

/// Import investment holdings from a Fidelity export — a Positions CSV
/// (brokerage / Roth) or a NetBenefits 401k statement PDF. Two-phase like the
/// statement importer: pick a file → preview the parsed positions → confirm.
class ImportPositionsScreen extends StatefulWidget {
  const ImportPositionsScreen({super.key});

  @override
  State<ImportPositionsScreen> createState() => _ImportPositionsScreenState();
}

class _ImportPositionsScreenState extends State<ImportPositionsScreen> {
  final _api = ApiService();

  List<Map<String, dynamic>> _accounts = [];
  int? _accountId;
  bool _loading = true;

  String? _filename;
  List<int>? _bytes;
  Map<String, dynamic>? _preview;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadAccounts();
  }

  Future<void> _loadAccounts() async {
    try {
      final accounts = await _api.getAccounts();
      final inv =
          accounts.where((a) => a['is_investment'] == true && a['is_plaid_synced'] != true).cast<Map<String, dynamic>>().toList();
      setState(() {
        _accounts = inv;
        _accountId = inv.isNotEmpty ? inv.first['id'] as int : null;
        _loading = false;
      });
    } catch (_) {
      setState(() => _loading = false);
    }
  }

  Future<void> _pickAndPreview() async {
    if (_accountId == null) {
      _toast('Choose an account first.');
      return;
    }
    final result = await FilePicker.platform.pickFiles(
      withData: true,
      type: FileType.custom,
      allowedExtensions: ['csv', 'pdf'],
    );
    if (result == null || result.files.isEmpty) return;
    final f = result.files.first;
    if (f.bytes == null) {
      _toast('Could not read that file.');
      return;
    }
    setState(() {
      _filename = f.name;
      _bytes = f.bytes!;
      _busy = true;
      _error = null;
      _preview = null;
    });
    try {
      final prev = await _api.importPositions(
        accountId: _accountId!,
        filename: _filename!,
        bytes: _bytes!,
        apply: false,
      );
      if (!mounted) return;
      setState(() {
        _preview = prev;
        _busy = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'Could not parse that file. Make sure it\'s a Fidelity Positions CSV or NetBenefits PDF.';
      });
    }
  }

  Future<void> _confirm() async {
    if (_bytes == null || _accountId == null) return;
    setState(() => _busy = true);
    try {
      final res = await _api.importPositions(
        accountId: _accountId!,
        filename: _filename!,
        bytes: _bytes!,
        apply: true,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Imported ${res['created_lots']} holding lots into ${res['account_name']}.',
          ),
        ),
      );
      Navigator.pop(context, true);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'Import failed. Please try again.';
      });
    }
  }

  void _toast(String m) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Import from Fidelity')),
      body: _loading
          ? const SkeletonFormRows(count: 3, padding: EdgeInsets.fromLTRB(16, 12, 16, 40))
          : _accounts.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(
                      'Create an investment account first, then import into it.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: AppTheme.textMuted),
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
                  children: [
                    _label('Import into'),
                    const SizedBox(height: 8),
                    DropdownButtonFormField<int>(
                      initialValue: _accountId,
                      items: _accounts
                          .map((a) => DropdownMenuItem<int>(
                                value: a['id'] as int,
                                child: Text('${a['name']}  ·  ${accountTypeLabel(a['type'] as String?)}'),
                              ))
                          .toList(),
                      onChanged: (v) => setState(() {
                        _accountId = v;
                        _preview = null;
                      }),
                    ),
                    const SizedBox(height: 20),
                    _InfoCard(),
                    const SizedBox(height: 16),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _pickAndPreview,
                      icon: const Icon(Icons.upload_file_rounded),
                      label: Text(_filename == null ? 'Choose CSV or PDF' : _filename!),
                    ),
                    if (_busy) ...[
                      const SizedBox(height: 24),
                      const Shimmer(child: SkeletonBlock(height: 140)),
                    ],
                    if (_error != null) ...[
                      const SizedBox(height: 16),
                      Text(_error!, style: TextStyle(color: AppTheme.red)),
                    ],
                    if (_preview != null) ...[
                      const SizedBox(height: 20),
                      _PreviewCard(preview: _preview!),
                      const SizedBox(height: 20),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton(
                          onPressed: _busy || (_preview!['position_count'] as int) == 0
                              ? null
                              : _confirm,
                          child: Text('Import ${_preview!['position_count']} holdings'),
                        ),
                      ),
                    ],
                  ],
                ),
    );
  }

  Widget _label(String t) => Text(
        t,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: AppTheme.textMuted,
        ),
      );
}

class _InfoCard extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _row(Icons.table_chart_rounded, 'Brokerage / Roth',
              'Fidelity.com → Positions → Download (Positions CSV).'),
          const SizedBox(height: 12),
          _row(Icons.picture_as_pdf_rounded, '401k',
              'NetBenefits → Statements → download the account summary PDF.'),
        ],
      ),
    );
  }

  Widget _row(IconData icon, String title, String sub) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 20, color: AppTheme.brandLight),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              Text(sub,
                  style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.3)),
            ],
          ),
        ),
      ],
    );
  }
}

class _PreviewCard extends StatelessWidget {
  final Map<String, dynamic> preview;
  const _PreviewCard({required this.preview});

  @override
  Widget build(BuildContext context) {
    final positions = (preview['positions'] as List?) ?? [];
    final warnings = (preview['warnings'] as List?) ?? [];
    final fmt = preview['source_format'] == 'fidelity_401k_pdf' ? 'NetBenefits PDF' : 'Positions CSV';
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.surfaceHigh,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('Detected: $fmt',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              const Spacer(),
              Text(fmtMoney((preview['total_value'] as num?)?.toDouble() ?? 0),
                  style: const TextStyle(fontWeight: FontWeight.w600)),
            ],
          ),
          const Divider(height: 20),
          ...positions.map((p) {
            final m = p as Map<String, dynamic>;
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(m['ticker'] as String? ?? '',
                            style: const TextStyle(fontWeight: FontWeight.w600)),
                        if (m['name'] != null)
                          Text(m['name'] as String,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 11, color: AppTheme.textMuted)),
                      ],
                    ),
                  ),
                  Text(
                    '${m['shares']} sh',
                    style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                  ),
                  const SizedBox(width: 12),
                  Text(fmtMoney((m['market_value'] as num?)?.toDouble() ?? 0),
                      style: const TextStyle(fontWeight: FontWeight.w500)),
                ],
              ),
            );
          }),
          if (warnings.isNotEmpty) ...[
            const SizedBox(height: 12),
            ...warnings.map((w) => Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.info_outline_rounded, size: 15, color: AppTheme.amber),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(w as String,
                            style: TextStyle(
                                fontSize: 12, color: AppTheme.textMuted, height: 1.3)),
                      ),
                    ],
                  ),
                )),
          ],
        ],
      ),
    );
  }
}
