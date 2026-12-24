import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/add_trip_screen.dart';
import 'package:frontend/screens/trip_add_transactions_screen.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/app_card.dart';
import 'package:frontend/widgets/progress_bar_stat.dart';
import 'package:frontend/widgets/skeleton.dart';

/// Trip total spend + per-category breakdown + the transaction list scoped
/// to it, per the backlog item's "show total spend + per-category
/// breakdown" requirement. Each transaction row can be pulled off the trip
/// (updateTransaction(clearTrip: true)) — the "freely editable afterward"
/// half.
class TripDetailScreen extends StatefulWidget {
  final int tripId;
  const TripDetailScreen({super.key, required this.tripId});

  @override
  State<TripDetailScreen> createState() => _TripDetailScreenState();
}

class _TripDetailScreenState extends State<TripDetailScreen> {
  final _api = ApiService();
  Map<String, dynamic>? _trip;
  bool _loading = true;
  bool _changed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final trip = await _api.getTripDetail(widget.tripId);
      if (!mounted) return;
      setState(() {
        _trip = trip;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  Future<void> _edit() async {
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => AddTripScreen(tripId: widget.tripId)),
    );
    if (saved == true) {
      _changed = true;
      _load();
    }
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Delete trip?'),
        content: const Text('Transactions stay in your history — they just lose the trip tag.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await _api.deleteTrip(widget.tripId);
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not delete. Check your connection.')),
      );
    }
  }

  Future<void> _removeFromTrip(int transactionId) async {
    try {
      await _api.updateTransaction(transactionId, clearTrip: true);
      _changed = true;
      _load();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not update. Check your connection.')),
      );
    }
  }

  Future<void> _addTransactions() async {
    final trip = _trip;
    if (trip == null) return;
    final added = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => TripAddTransactionsScreen(
          tripId: widget.tripId,
          tripName: trip['name'] as String,
          tripStart: DateTime.parse(trip['start_date'] as String),
          tripEnd: DateTime.parse(trip['end_date'] as String),
          tripAccountIds: ((trip['account_ids'] as List?) ?? []).cast<int>(),
        ),
      ),
    );
    if (added == true) {
      _changed = true;
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: SkeletonListGroup(count: 5, padding: EdgeInsets.all(16)));
    }
    final trip = _trip;
    if (trip == null) {
      return Scaffold(body: Center(child: Text('Trip not found.', style: TextStyle(color: AppTheme.textFaint))));
    }

    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, _) {},
      child: Scaffold(
        appBar: AppBar(
          title: Text(trip['name'] as String),
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_rounded),
            onPressed: () => Navigator.pop(context, _changed),
          ),
          actions: [
            IconButton(tooltip: 'Edit trip', onPressed: _edit, icon: const Icon(Icons.edit_rounded)),
            IconButton(tooltip: 'Delete trip', onPressed: _delete, icon: const Icon(Icons.delete_outline_rounded)),
          ],
        ),
        body: RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
            children: [
              _Header(trip: trip),
              const SizedBox(height: 16),
              if ((trip['expense_by_category'] as List).isNotEmpty) ...[
                const _SectionLabel('Spend by category'),
                const SizedBox(height: 8),
                AppCard(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    children: [
                      for (final row in (trip['expense_by_category'] as List).cast<Map<String, dynamic>>())
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: _CategoryRow(row: row, total: (trip['total_spend'] as num).toDouble()),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
              ],
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const _SectionLabel('Transactions'),
                  TextButton.icon(
                    onPressed: _addTransactions,
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('Add transaction'),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              if ((trip['transactions'] as List).isEmpty)
                Padding(
                  padding: EdgeInsets.all(20),
                  child: Text('No transactions on this trip yet.', style: TextStyle(color: AppTheme.textFaint)),
                )
              else
                for (final t in (trip['transactions'] as List).cast<Map<String, dynamic>>())
                  _TransactionRow(txn: t, onRemove: () => _removeFromTrip(t['id'] as int)),
            ],
          ),
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final String text;
  const _SectionLabel(this.text);

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.textMuted),
    );
  }
}

class _Header extends StatelessWidget {
  final Map<String, dynamic> trip;
  const _Header({required this.trip});

  @override
  Widget build(BuildContext context) {
    final location = trip['location'] as String?;
    final totalSpend = (trip['total_spend'] as num).toDouble();
    final totalIncome = (trip['total_income'] as num).toDouble();
    return AppCard(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${trip['start_date']} – ${trip['end_date']}'
            '${location != null && location.isNotEmpty ? '  ·  $location' : ''}',
            style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Total spend', style: TextStyle(fontSize: 11, color: AppTheme.textFaint)),
                  const SizedBox(height: 4),
                  Text('\$${totalSpend.toStringAsFixed(2)}', style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w600)),
                ],
              ),
              if (totalIncome > 0)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text('Income', style: TextStyle(fontSize: 11, color: AppTheme.textFaint)),
                    const SizedBox(height: 4),
                    Text(
                      '\$${totalIncome.toStringAsFixed(2)}',
                      style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: AppTheme.green),
                    ),
                  ],
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _CategoryRow extends StatelessWidget {
  final Map<String, dynamic> row;
  final double total;
  const _CategoryRow({required this.row, required this.total});

  @override
  Widget build(BuildContext context) {
    final amount = (row['amount'] as num).toDouble();
    final colorHex = row['color'] as String?;
    final color = colorHex != null ? Color(int.parse(colorHex.replaceFirst('#', '0xFF'))) : AppTheme.brand;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(row['category_name'] as String, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
            Text('\$${amount.toStringAsFixed(2)}', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
          ],
        ),
        const SizedBox(height: 8),
        ProgressBarStat(
          progress: total > 0 ? (amount / total).clamp(0, 1) : 0,
          color: color,
          valueLabel: '${row['count']} transaction${(row['count'] as int) == 1 ? '' : 's'}',
        ),
      ],
    );
  }
}

class _TransactionRow extends StatelessWidget {
  final Map<String, dynamic> txn;
  final VoidCallback onRemove;
  const _TransactionRow({required this.txn, required this.onRemove});

  @override
  Widget build(BuildContext context) {
    final amount = (txn['amount'] as num).toDouble();
    final isExpense = txn['kind'] == 'expense';
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: AppCard(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(txn['description'] as String, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
                  const SizedBox(height: 4),
                  Text(
                    [
                      txn['date'],
                      if (txn['category_name'] != null) txn['category_name'],
                      if (txn['account_name'] != null) txn['account_name'],
                    ].join('  ·  '),
                    style: TextStyle(fontSize: 12, color: AppTheme.textFaint),
                  ),
                ],
              ),
            ),
            Text(
              '${isExpense ? '−' : '+'}\$${amount.abs().toStringAsFixed(2)}',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: isExpense ? AppTheme.text : AppTheme.green,
              ),
            ),
            IconButton(
              tooltip: 'Remove from trip',
              onPressed: onRemove,
              icon: Icon(Icons.close_rounded, size: 18, color: AppTheme.textFaint),
            ),
          ],
        ),
      ),
    );
  }
}
