import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:frontend/core/error_text.dart';
import 'package:frontend/core/money_map.dart';
import 'package:frontend/core/shell_nav.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/moneymap/budgets_section.dart';
import 'package:frontend/widgets/moneymap/money_map_overview.dart';
import 'package:frontend/widgets/skeleton.dart';

/// The MoneyMap tab: where the money went and how each budget category is doing (Overview), and where the budgets are set (Budgets).
/// Overview has three views: Month (the default), Year to date and Year, with a year picker for every year the app has data for.
class MoneyMapScreen extends StatefulWidget {
  final ApiService? api;
  final DateTime Function()? clock;
  const MoneyMapScreen({super.key, this.api, this.clock});

  @override
  State<MoneyMapScreen> createState() => _MoneyMapScreenState();
}

class _MoneyMapScreenState extends State<MoneyMapScreen> {
  late final ApiService _api = widget.api ?? ApiService();
  MoneyMapPeriod _period = MoneyMapPeriod.month;
  int? _year;
  String? _month; // 'YYYY-MM' of the month being viewed; null = this month
  String? _layer;
  bool _loading = true;
  String? _error;
  Map<String, dynamic>? _data;
  late String _section = ShellNav.moneyMapSection.value;
  int _requestId = 0;

  @override
  void initState() {
    super.initState();
    ShellNav.moneyMapSection.addListener(_onSection);
    _load();
  }

  @override
  void dispose() {
    ShellNav.moneyMapSection.removeListener(_onSection);
    super.dispose();
  }

  void _onSection() {
    if (mounted && _section != ShellNav.moneyMapSection.value) setState(() => _section = ShellNav.moneyMapSection.value);
  }

  void _setSection(String s) {
    ShellNav.moneyMapSection.value = s;
    setState(() => _section = s);
    if (s == 'overview') _load(quiet: true); // budgets may have changed
  }

  /// What went wrong, in words: the connection or server reason when there is one, otherwise a plain line.
  String _failure(Object e) {
    const plain = 'Could not load the Money Map. Please try again.';
    return e is DioException ? errorText(e, fallback: plain) : plain;
  }

  /// [quiet] reloads in the background and keeps what is on screen if it fails; [announce] says so when it does (pull to refresh).
  Future<void> _load({bool quiet = false, bool announce = false}) async {
    final id = ++_requestId;
    if (!quiet) setState(() { _loading = true; _error = null; });
    try {
      final d = await _api.getMoneyMap(
        period: _period.apiValue,
        month: _period == MoneyMapPeriod.month ? _month : null,
        year: _period == MoneyMapPeriod.month ? null : _year,
      );
      if (!mounted || id != _requestId) return;
      setState(() { _data = d; _loading = false; _error = null; });
    } catch (e) {
      if (!mounted || id != _requestId) return;
      final message = _failure(e);
      setState(() { _loading = false; if (_data == null || !quiet) _error = message; });
      if (announce && _data != null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not refresh. Showing the last numbers. $message')));
      }
    }
  }

  void _pickPeriod(MoneyMapPeriod p) {
    if (p == _period) return;
    // Drop the old numbers: until the new ones arrive the screen must not show another period's figures under this period's name.
    setState(() { _period = p; _layer = null; _data = null; _month = null; if (p == MoneyMapPeriod.month) _year = null; });
    _load();
  }

  void _pickMonth(String m) {
    if (m == _month) return;
    setState(() { _month = m; _layer = null; _data = null; });
    _load();
  }

  Future<void> _openMonthList(List<String> months, String current) async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.6),
          child: ListView(shrinkWrap: true, children: [
            for (final m in months.reversed)
              ListTile(
                key: ValueKey('month-$m'),
                title: Text(monthLabel(m)),
                trailing: m == current ? Icon(Icons.check_rounded, color: AppTheme.brandLight) : null,
                onTap: () => Navigator.pop(ctx, m),
              ),
          ]),
        ),
      ),
    );
    if (picked != null) _pickMonth(picked);
  }

  /// Previous / next arrows and the month's name (tap for the list of every month with data), like the year chips for the year views.
  Widget _monthBar(Map<String, dynamic> d) {
    final months = ((d['months'] as List?) ?? const []).cast<String>();
    final current = d['month'] as String?;
    if (months.length < 2 || current == null) return const SizedBox.shrink();
    final i = months.indexOf(current);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(children: [
        IconButton(
          key: const ValueKey('month-prev'),
          tooltip: 'Previous month',
          onPressed: i > 0 ? () => _pickMonth(months[i - 1]) : null,
          icon: const Icon(Icons.chevron_left_rounded),
        ),
        Expanded(
          child: TextButton(
            key: const ValueKey('month-list'),
            onPressed: () => _openMonthList(months, current),
            child: Row(mainAxisAlignment: MainAxisAlignment.center, mainAxisSize: MainAxisSize.min, children: [
              Text(monthLabel(current), style: const TextStyle(fontWeight: FontWeight.w600)),
              const Icon(Icons.arrow_drop_down_rounded),
            ]),
          ),
        ),
        IconButton(
          key: const ValueKey('month-next'),
          tooltip: 'Next month',
          onPressed: i >= 0 && i < months.length - 1 ? () => _pickMonth(months[i + 1]) : null,
          icon: const Icon(Icons.chevron_right_rounded),
        ),
      ]),
    );
  }

  void _pickYear(int y) {
    setState(() { _year = y; _layer = null; _data = null; });
    _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('MoneyMap')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: _Segment(
              keyPrefix: 'section',
              options: const [('overview', 'Overview'), ('budgets', 'Budgets')],
              value: _section,
              onChanged: _setSection,
            ),
          ),
          Expanded(child: _section == 'budgets' ? BudgetsSection(api: _api, clock: widget.clock, onChanged: () => _load(quiet: true)) : _overview()),
        ],
      ),
    );
  }

  /// The period switch, its label and (for Year / Year to date) the year picker. It scrolls with the page, so the donut is never pushed
  /// off-screen behind a fixed header.
  Widget _periodBar() {
    final d = _data;
    final years = ((d?['years'] as List?) ?? const []).map((e) => (e as num).toInt()).toList();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _Segment(
          keyPrefix: 'period',
          options: [for (final p in MoneyMapPeriod.values) (p.name, p.label)],
          value: _period.name,
          onChanged: (v) => _pickPeriod(MoneyMapPeriod.values.firstWhere((p) => p.name == v)),
          dense: true,
        ),
        if (d != null && _period == MoneyMapPeriod.month) _monthBar(d),
        if (d != null) ...[
          const SizedBox(height: 8),
          Text.rich(
            key: const ValueKey('period-label'),
            TextSpan(children: [
              // the month stepper above already names the month, so Month shows only what kind of month it is
              if (!(_period == MoneyMapPeriod.month && ((d['months'] as List?)?.length ?? 0) >= 2)) ...[
                TextSpan(text: d['label'] as String, style: TextStyle(fontWeight: FontWeight.w600, color: AppTheme.text)),
                TextSpan(text: '  ·  ', style: TextStyle(color: AppTheme.textMuted)),
              ],
              TextSpan(text: '${d['sub']}', style: TextStyle(color: AppTheme.textMuted)),
            ]),
            style: const TextStyle(fontSize: 12, height: 1.4),
          ),
          if (_period != MoneyMapPeriod.month && years.length > 1)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(spacing: 8, children: [
                for (final y in years)
                  ChoiceChip(
                    key: ValueKey('year-$y'),
                    label: Text('$y'),
                    selected: (d['year'] as num?)?.toInt() == y,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => _pickYear(y),
                  ),
              ]),
            ),
        ],
      ]),
    );
  }

  Widget _overview() {
    if (_loading && _data == null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
        child: Column(children: [_periodBar(), const Expanded(child: SkeletonListGroup(count: 6, padding: EdgeInsets.zero))]),
      );
    }
    if (_error != null) {
      return ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 40), children: [
        _periodBar(),
        const SizedBox(height: 24),
        Text(_error!, textAlign: TextAlign.center, style: TextStyle(color: AppTheme.red)),
        const SizedBox(height: 12),
        Center(child: OutlinedButton(onPressed: _load, child: const Text('Try again'))),
      ]);
    }
    final d = _data!;
    final nothing = (Map<String, dynamic>.from(d['money_in'] as Map))['total'] == 0 &&
        (d['bars']['groups'] as List).every((g) => (g['categories'] as List).isEmpty);
    return RefreshIndicator(
      onRefresh: () => _load(quiet: true, announce: true),
      child: ListView(
        // Always scrollable, so pulling down to refresh works even when the page is short (an empty period, a small budget).
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
        children: [
          _periodBar(),
          if (nothing)
            Padding(
              key: const ValueKey('moneymap-empty'),
              padding: const EdgeInsets.symmetric(vertical: 40),
              child: Text('Nothing recorded for this period yet. Import a statement, link a bank or add a transaction and your money will show up here.',
                  textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textMuted, height: 1.4)),
            )
          else
            MoneyMapOverview(data: d, selectedLayer: _layer, onSelectLayer: (id) => setState(() => _layer = id)),
        ],
      ),
    );
  }
}

/// A compact two-or-three way switch used for the section and the period.
class _Segment extends StatelessWidget {
  final String keyPrefix;
  final List<(String, String)> options;
  final String value;
  final ValueChanged<String> onChanged;
  final bool dense;
  const _Segment({required this.keyPrefix, required this.options, required this.value, required this.onChanged, this.dense = false});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(border: Border.all(color: AppTheme.trackBorder), borderRadius: BorderRadius.circular(12)),
        child: Row(children: [
          for (final o in options)
            Expanded(
              child: Semantics(
                button: true,
                selected: o.$1 == value,
                child: InkWell(
                  key: ValueKey('$keyPrefix-${o.$1}'),
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => onChanged(o.$1),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(borderRadius: BorderRadius.circular(8), color: o.$1 == value ? AppTheme.selectedFill : Colors.transparent),
                    child: Text(o.$2, style: TextStyle(fontSize: dense ? 12 : 14, fontWeight: FontWeight.w500, color: o.$1 == value ? AppTheme.text : AppTheme.textMuted)),
                  ),
                ),
              ),
            ),
        ]),
      );
}
