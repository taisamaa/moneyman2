import 'dart:async';

import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/investments_screen.dart' show fmtMoney;
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/skeleton.dart';

const _kSearchMonthNames = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December',
];

Color get _kCreditColor => AppTheme.p.goalCyan;

/// Free-text search across every kind (including billpay, which is
/// otherwise never shown anywhere) with a long-press-to-select flow for
/// bulk deletion. One search box matches both the transaction's own
/// description and its category's name (explicit user preference — no
/// separate category picker). Scoped to Manual or Plaid accounts using the
/// same automatic rule as the Expenses tab (see _loadScope) — never both.
class TransactionSearchScreen extends StatefulWidget {
  const TransactionSearchScreen({super.key});

  @override
  State<TransactionSearchScreen> createState() => _TransactionSearchScreenState();
}

class _TransactionSearchScreenState extends State<TransactionSearchScreen> {
  final _api = ApiService();
  final _controller = TextEditingController();
  Timer? _debounce;

  List<dynamic> _results = [];
  bool _loading = false;
  bool _searched = false;
  bool _deleting = false;

  // Same automatic scoping as the Expenses tab: Plaid accounts if the
  // "Show Plaid in Expenses" setting is on and one exists, manual accounts
  // otherwise — never both. Loaded once per screen visit; a query typed
  // before this resolves just waits (see _pendingQuery). null = not yet
  // loaded; an empty (but loaded) list is a real "no accounts in this
  // scope" result, deliberately NOT treated the same as "no filter" — the
  // backend's account_id filter treats an empty list as "unfiltered" (a
  // footgun already hit once building the Expenses tab), so an empty scope
  // is handled client-side as "show nothing" rather than ever being sent.
  List<int>? _scopedAccountIds;
  bool _scopeLoadFailed = false;
  String? _pendingQuery;

  bool _selecting = false;
  final Set<int> _selectedIds = {};
  // Whether any change was made (deletion) that the previous screen should
  // reload for — mirrors the `changed`-return-value pattern used elsewhere.
  bool _changed = false;

  @override
  void initState() {
    super.initState();
    _loadScope();
  }

  Future<void> _loadScope() async {
    try {
      final accounts = await _api.getAccounts();
      // Every spending account, hand-kept or bank-linked (investment accounts and synced brokerage cash never hold expenses).
      final ids = accounts
          .where((a) => a['is_investment'] != true && (a['is_plaid_linked'] == true || a['is_plaid_synced'] != true))
          .map((a) => a['id'] as int)
          .toList();
      if (!mounted) return;
      setState(() {
        _scopedAccountIds = ids;
      });
      if (_pendingQuery != null) _runSearch(_pendingQuery!);
    } catch (_) {
      // Scope failed to load — fall back to searching everything rather
      // than blocking search entirely.
      if (mounted) setState(() => _scopeLoadFailed = true);
      if (_pendingQuery != null) _runSearch(_pendingQuery!);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () => _runSearch(value));
  }

  Future<void> _runSearch(String query) async {
    final q = query.trim();
    if (q.isEmpty) {
      setState(() {
        _results = [];
        _searched = false;
        _selecting = false;
        _selectedIds.clear();
      });
      return;
    }
    if (_scopedAccountIds == null && !_scopeLoadFailed) {
      // Still loading which accounts to scope to — run this query once
      // that resolves instead of racing it with an unscoped search.
      _pendingQuery = q;
      setState(() => _loading = true);
      return;
    }
    if (_scopedAccountIds != null && _scopedAccountIds!.isEmpty) {
      // Scope loaded successfully and is genuinely empty (e.g. Plaid
      // display is off and there are no manual accounts either) — show
      // nothing rather than calling the API, since an empty account_id
      // filter would be silently treated as "no filter" server-side.
      setState(() {
        _results = [];
        _loading = false;
        _searched = true;
      });
      return;
    }
    setState(() => _loading = true);
    try {
      final rows = await _api.getTransactions(
        search: q,
        limit: 300,
        accountIds: _scopeLoadFailed ? null : _scopedAccountIds,
      );
      if (!mounted) return;
      setState(() {
        _results = rows;
        _loading = false;
        _searched = true;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _searched = true;
        _results = [];
      });
    }
  }

  void _toggleSelecting() {
    setState(() {
      _selecting = !_selecting;
      if (!_selecting) _selectedIds.clear();
    });
  }

  // Select every result currently shown (or, if they're all already
  // selected, clear the selection) — for wiping a batch of bogus rows found
  // by one search without tapping each.
  void _toggleSelectAll() {
    final allIds = _results.map((t) => (t as Map<String, dynamic>)['id'] as int).toSet();
    setState(() {
      if (_selectedIds.length == allIds.length && _selectedIds.containsAll(allIds)) {
        _selectedIds.clear();
      } else {
        _selecting = true;
        _selectedIds
          ..clear()
          ..addAll(allIds);
      }
    });
  }

  void _toggleSelected(int id) {
    setState(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
      } else {
        _selectedIds.add(id);
      }
    });
  }

  Future<void> _confirmDelete() async {
    final count = _selectedIds.length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppTheme.surfaceHigh,
        title: const Text('Delete transactions?'),
        content: Text(
          'Are you sure you want to delete ${count == 1 ? 'this transaction' : 'these $count transactions'}? '
          'This removes ${count == 1 ? 'it' : 'them'} from the database and cannot be undone.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.red),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    final ids = _selectedIds.toList();
    setState(() => _deleting = true);
    try {
      await _api.deleteTransactions(ids);
      if (!mounted) return;
      setState(() {
        _results = _results.where((t) => !ids.contains(t['id'] as int)).toList();
        _selectedIds.clear();
        _selecting = false;
        _deleting = false;
        _changed = true;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Deleted ${ids.length} transaction${ids.length == 1 ? '' : 's'}.')),
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _deleting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not delete — please try again.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, result) {},
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_rounded),
            onPressed: () => Navigator.pop(context, _changed),
          ),
          title: TextField(
            controller: _controller,
            autofocus: true,
            onChanged: _onChanged,
            style: TextStyle(fontSize: 16, color: AppTheme.text),
            decoration: InputDecoration(
              hintText: 'Search description or category…',
              border: InputBorder.none,
              hintStyle: TextStyle(color: AppTheme.textFaint),
            ),
          ),
          actions: [
            if (_controller.text.isNotEmpty)
              IconButton(
                icon: const Icon(Icons.clear_rounded),
                onPressed: () {
                  _controller.clear();
                  _onChanged('');
                },
              ),
            if (_results.isNotEmpty && _selecting)
              IconButton(
                tooltip: 'Select all ${_results.length}',
                icon: const Icon(Icons.select_all_rounded),
                onPressed: _toggleSelectAll,
              ),
            if (_results.isNotEmpty)
              IconButton(
                tooltip: _selecting ? 'Cancel selection' : 'Select',
                icon: Icon(_selecting ? Icons.close_rounded : Icons.checklist_rounded),
                onPressed: _toggleSelecting,
              ),
          ],
        ),
        body: _buildBody(),
        bottomNavigationBar: _selecting && _selectedIds.isNotEmpty
            ? SafeArea(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: AppTheme.red),
                    onPressed: _deleting ? null : _confirmDelete,
                    icon: _deleting
                        ? SizedBox(
                            width: 16, height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.onBrand),
                          )
                        : const Icon(Icons.delete_outline_rounded),
                    label: Text('Delete ${_selectedIds.length} selected'),
                  ),
                ),
              )
            : null,
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const SkeletonListGroup(
        count: 5,
        padding: EdgeInsets.fromLTRB(16, 12, 16, 16),
      );
    }
    if (!_searched) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 40),
          child: Text(
            'Matches a transaction\'s description or its category.',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppTheme.textFaint),
          ),
        ),
      );
    }
    if (_results.isEmpty) {
      return Center(
        child: Text('No transactions found.', style: TextStyle(color: AppTheme.textFaint)),
      );
    }

    final widgets = <Widget>[];
    if (_results.length >= 300) {
      widgets.add(Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        child: Text(
          'Showing the first 300 matches — narrow the search to see the rest.',
          style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
        ),
      ));
    }
    String? lastMonthKey;
    for (final t in _results) {
      final map = t as Map<String, dynamic>;
      final dateStr = map['date'] as String? ?? '';
      final monthKey = dateStr.length >= 7 ? dateStr.substring(0, 7) : dateStr;
      if (monthKey != lastMonthKey) {
        widgets.add(Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Text(
            _monthHeaderLabel(dateStr),
            style: TextStyle(
              fontSize: 12, fontWeight: FontWeight.w600,
              color: AppTheme.textMuted,
            ),
          ),
        ));
        lastMonthKey = monthKey;
      }
      final id = map['id'] as int;
      widgets.add(Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        child: _SearchResultRow(
          txn: map,
          selecting: _selecting,
          selected: _selectedIds.contains(id),
          onTap: () {
            if (_selecting) {
              _toggleSelected(id);
            } else {
              setState(() {
                _selecting = true;
                _selectedIds.add(id);
              });
            }
          },
        ),
      ));
    }
    return ListView(padding: const EdgeInsets.only(bottom: 24), children: widgets);
  }

  String _monthHeaderLabel(String isoDate) {
    if (isoDate.length < 7) return isoDate;
    final year = int.tryParse(isoDate.substring(0, 4));
    final month = int.tryParse(isoDate.substring(5, 7));
    if (year == null || month == null || month < 1 || month > 12) return isoDate;
    return '${_kSearchMonthNames[month - 1]} $year';
  }
}

class _SearchResultRow extends StatelessWidget {
  final Map<String, dynamic> txn;
  final bool selecting;
  final bool selected;
  final VoidCallback onTap;
  const _SearchResultRow({
    required this.txn,
    required this.selecting,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final amount = (txn['amount'] as num).toDouble();
    final kind = txn['kind'] as String?;
    final categoryName = txn['category_name'] as String?;
    final date = txn['date'] as String? ?? '';

    Widget statusChip;
    if (kind == 'billpay') {
      statusChip = _pill('Bill payment', AppTheme.textFaint, outlined: true);
    } else if (kind == 'credit') {
      statusChip = _pill('Credit', _kCreditColor);
    } else if (categoryName == null) {
      statusChip = _pill('Uncategorized', AppTheme.textFaint, outlined: true);
    } else {
      statusChip = Text(categoryName, style: TextStyle(fontSize: 11, color: AppTheme.textMuted));
    }

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? AppTheme.brand.withValues(alpha: 0.14) : AppTheme.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: selected ? AppTheme.brand : AppTheme.fg.withValues(alpha: 0.06)),
          ),
          child: Row(
            children: [
              if (selecting) ...[
                Icon(
                  selected ? Icons.check_circle_rounded : Icons.circle_outlined,
                  size: 20,
                  color: selected ? AppTheme.brandLight : AppTheme.textFaint,
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      txn['description'] as String? ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: AppTheme.text),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(date, style: TextStyle(fontSize: 11, color: AppTheme.textFaint)),
                        statusChip,
                        // The card/account the purchase was made on.
                        if ((txn['account_name'] as String?)?.isNotEmpty == true)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.credit_card_rounded, size: 11, color: AppTheme.textFaint),
                              const SizedBox(width: 4),
                              ConstrainedBox(
                                constraints: const BoxConstraints(maxWidth: 140),
                                child: Text(
                                  txn['account_name'] as String,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                fmtMoney(amount, sign: true),
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: amount >= 0 ? AppTheme.green : AppTheme.text),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _pill(String label, Color color, {bool outlined = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: outlined ? null : color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(99),
        border: outlined ? Border.all(color: color.withValues(alpha: 0.6)) : null,
      ),
      child: Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: color)),
    );
  }
}
