import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/investments_screen.dart' show fmtMoney;
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/skeleton.dart';
import 'package:frontend/core/error_text.dart';

const Map<String, String> _kFrequencyLabels = {
  'weekly': 'Weekly',
  'biweekly': 'Biweekly',
  'monthly': 'Monthly',
  'quarterly': 'Quarterly',
  'yearly': 'Yearly',
};

const Map<String, double> _kOccurrencesPerYear = {
  'weekly': 52.18,
  'biweekly': 26.09,
  'monthly': 12.0,
  'quarterly': 4.0,
  'yearly': 1.0,
};

/// Subscriptions and bills detected from the user's own transactions — a
/// pure read, nothing here changes what's in the ledger except a dismissal
/// (which only hides a false match, it doesn't touch any transaction).
class RecurringScreen extends StatefulWidget {
  const RecurringScreen({super.key});

  @override
  State<RecurringScreen> createState() => _RecurringScreenState();
}

class _RecurringScreenState extends State<RecurringScreen> {
  final _api = ApiService();
  bool _loading = true;
  String? _error;
  String _kind = 'expense';
  List<Map<String, dynamic>> _rows = [];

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
      final rows = await _api.getRecurring(kind: _kind);
      if (!mounted) return;
      setState(() {
        _rows = rows.cast<Map<String, dynamic>>();
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load recurring charges.';
      });
    }
  }

  Future<void> _dismiss(Map<String, dynamic> row) async {
    setState(() => _rows.removeWhere((r) => r['merchant_normalized'] == row['merchant_normalized']));
    try {
      await _api.dismissRecurring(row['merchant_normalized'] as String, kind: _kind);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not dismiss: ${errorText(e)}')));
        _load();
      }
    }
  }

  double get _perMonth {
    double total = 0;
    for (final r in _rows) {
      final perYear = _kOccurrencesPerYear[r['frequency']] ?? 12.0;
      total += (r['average_amount'] as num).toDouble() * perYear / 12.0;
    }
    return total;
  }

  double get _perYear => _perMonth * 12.0;

  List<Map<String, dynamic>> get _dueSoon {
    final cutoff = DateTime.now().add(const Duration(days: 14));
    return _rows.where((r) {
      final next = DateTime.tryParse(r['next_expected'] as String? ?? '');
      return next != null && next.isBefore(cutoff);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Recurring')),
      body: SafeArea(
        child: _loading
            ? const Padding(padding: EdgeInsets.all(16), child: SkeletonListGroup(count: 5, padding: EdgeInsets.zero))
            : _error != null
                ? Center(child: Text(_error!, style: TextStyle(color: AppTheme.red)))
                : RefreshIndicator(
                    onRefresh: _load,
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
                      children: [
                        _kindToggle(),
                        const SizedBox(height: 16),
                        if (_rows.isNotEmpty) ...[
                          _summaryCard(),
                          const SizedBox(height: 20),
                        ],
                        if (_rows.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 40),
                            child: Center(
                              child: Text(
                                'Nothing recurring found yet — it appears once the same '
                                'merchant shows up at least twice with a consistent amount and timing.',
                                textAlign: TextAlign.center,
                                style: TextStyle(color: AppTheme.textFaint),
                              ),
                            ),
                          ),
                        if (_dueSoon.isNotEmpty) ...[
                          _sectionLabel('Due soon'),
                          for (final r in _dueSoon) _row(r),
                          const SizedBox(height: 12),
                        ],
                        if (_rows.isNotEmpty) ...[
                          _sectionLabel('All recurring'),
                          for (final r in _rows) _row(r),
                        ],
                      ],
                    ),
                  ),
      ),
    );
  }

  Widget _kindToggle() {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(border: Border.all(color: AppTheme.trackBorder), borderRadius: BorderRadius.circular(12)),
      child: Row(
        children: [
          Expanded(child: _kindSeg('Expense', 'expense')),
          Expanded(child: _kindSeg('Income', 'income')),
        ],
      ),
    );
  }

  Widget _kindSeg(String label, String value) {
    final selected = _kind == value;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () {
        if (_kind == value) return;
        setState(() => _kind = value);
        _load();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8),
        decoration: BoxDecoration(
          color: selected ? AppTheme.selectedFill : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(label, textAlign: TextAlign.center, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: selected ? AppTheme.text : AppTheme.textMuted)),
      ),
    );
  }

  Widget _summaryCard() {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: AppTheme.surfaceHigh,
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.08)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Per month', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
                const SizedBox(height: 4),
                Text(fmtMoney(_perMonth), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
              ],
            ),
          ),
          Container(width: 1, height: 34, color: AppTheme.fg.withValues(alpha: 0.12)),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Per year', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
                const SizedBox(height: 4),
                Text(fmtMoney(_perYear), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionLabel(String t) => Padding(
        padding: const EdgeInsets.only(left: 4, top: 4, bottom: 8),
        child: Text(t, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
      );

  Widget _row(Map<String, dynamic> r) {
    final color = _hex(r['category_color'] as String?);
    final merchant = r['merchant'] as String? ?? r['merchant_normalized'] as String;
    final categoryName = r['category_name'] as String?;
    final freqLabel = _kFrequencyLabels[r['frequency']] ?? (r['frequency'] as String).toUpperCase();
    final occurrences = r['occurrences'] as int;
    final next = DateTime.tryParse(r['next_expected'] as String? ?? '');

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: AppTheme.surfaceHigh,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07)),
      ),
      child: Row(
        children: [
          Container(
            width: 34, height: 34,
            decoration: BoxDecoration(color: color.withValues(alpha: 0.18), shape: BoxShape.circle),
            alignment: Alignment.center,
            child: Text(merchant.isNotEmpty ? merchant[0].toUpperCase() : '?', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: color)),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(merchant, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text(
                  '${categoryName ?? 'Uncategorized'} · $occurrences seen${next != null ? ' · next ${_fmtDate(next)}' : ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                ),
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(fmtMoney((r['average_amount'] as num).toDouble()), style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
              Container(
                margin: const EdgeInsets.only(top: 2),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
                decoration: BoxDecoration(color: AppTheme.fg.withValues(alpha: 0.06), borderRadius: BorderRadius.circular(99)),
                child: Text(freqLabel, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
              ),
            ],
          ),
          IconButton(
            tooltip: 'Not recurring',
            visualDensity: VisualDensity.compact,
            onPressed: () => _dismiss(r),
            icon: Icon(Icons.close_rounded, size: 17, color: AppTheme.textFaint),
          ),
        ],
      ),
    );
  }
}

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
String _fmtDate(DateTime d) => '${_months[d.month - 1]} ${d.day}';

Color _hex(String? hex) {
  if (hex == null || hex.isEmpty) return AppTheme.brandLight;
  final h = hex.replaceFirst('#', '');
  return Color(int.parse('FF$h', radix: 16));
}
