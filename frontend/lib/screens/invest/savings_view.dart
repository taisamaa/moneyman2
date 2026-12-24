import 'package:flutter/material.dart';

import 'package:frontend/core/error_text.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/investments_screen.dart' show fmtMoney;
import 'package:frontend/screens/invest/money_flow_screen.dart';
import 'package:frontend/screens/invest/sort_accounts_screen.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/skeleton.dart';

/// The two Savings groups' colours: blue for HYSA & cash, violet for Investments (Retirement is green, in its own tab).
Color get kCashColor => AppTheme.p.layerFixed;
Color get kInvestColor => AppTheme.p.layerFlex;

/// Savings (v0.14.0): everything the member is saving in two groups, HYSA & cash and Investments, where each account or position is put by
/// the member (Sort accounts), plus what moved in from checking and what the money earned.
class SavingsView extends StatefulWidget {
  final ApiService? api;
  const SavingsView({super.key, this.api});

  @override
  State<SavingsView> createState() => _SavingsViewState();
}

class _SavingsViewState extends State<SavingsView> {
  late final ApiService _api = widget.api ?? ApiService();
  bool _loading = true;
  String? _error;
  Map<String, dynamic> _data = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = _data.isEmpty;
      _error = null;
    });
    try {
      final d = await _api.getSavings();
      if (!mounted) return;
      setState(() {
        _data = d;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = errorText(e, fallback: 'Could not load your savings.');
      });
    }
  }

  List<Map<String, dynamic>> _items(String group) =>
      (((_data[group] as Map?)?['items'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();

  num _total(String group) => ((_data[group] as Map?)?['total'] as num?) ?? 0;

  Future<void> _sort() async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => SortAccountsScreen(api: _api)));
    if (mounted) _load();
  }

  Future<void> _flow() async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => MoneyFlowScreen(api: _api)));
    if (mounted) _load();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Padding(padding: EdgeInsets.all(16), child: SkeletonListGroup(count: 5, padding: EdgeInsets.zero));
    if (_error != null) {
      return Center(child: Padding(padding: const EdgeInsets.all(24), child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(_error!, key: const ValueKey('savings-error'), textAlign: TextAlign.center, style: TextStyle(color: AppTheme.red)),
        const SizedBox(height: 12),
        OutlinedButton(onPressed: _load, child: const Text('Try again')),
      ])));
    }
    final empty = _items('cash').isEmpty && _items('invest').isEmpty;
    final toDecide = (_data['to_decide'] as num?)?.toInt() ?? 0;
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 100), children: [
        _hero(),
        const SizedBox(height: 12),
        if (toDecide > 0) _decideBanner(toDecide),
        if (empty)
          Padding(
            key: const ValueKey('savings-empty'),
            padding: const EdgeInsets.symmetric(vertical: 32),
            child: Text('Nothing here yet. Link a bank or brokerage, or add an HYSA account, and it shows up here. You choose what counts as cash and what counts as investing.',
                textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textFaint)),
          )
        else ...[
          _group('cash', 'HYSA & cash', kCashColor),
          const SizedBox(height: 12),
          _group('invest', 'Investments', kInvestColor),
        ],
        const SizedBox(height: 12),
        _flowCard(),
        const SizedBox(height: 12),
        OutlinedButton.icon(key: const ValueKey('sort-accounts'), onPressed: _sort, icon: const Icon(Icons.tune_rounded), label: const Text('Sort accounts')),
      ]),
    );
  }

  Widget _hero() {
    final total = (_data['total'] as num?) ?? 0;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), color: AppTheme.surfaceHigh),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Total savings', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textFaint)),
        const SizedBox(height: 8),
        Text(fmtMoney(total), key: const ValueKey('savings-total'), style: const TextStyle(fontSize: 36, fontWeight: FontWeight.w600)),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: _heroStat('HYSA & cash', _total('cash'), kCashColor, const ValueKey('hero-cash'))),
          const SizedBox(width: 12),
          Expanded(child: _heroStat('Investments', _total('invest'), kInvestColor, const ValueKey('hero-invest'))),
        ]),
      ]),
    );
  }

  Widget _heroStat(String label, num value, Color color, Key key) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)), const SizedBox(width: 8), Text(label, style: TextStyle(fontSize: 12, color: AppTheme.textMuted))]),
        const SizedBox(height: 2),
        Text(fmtMoney(value), key: key, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
      ]);

  Widget _decideBanner(int n) => GestureDetector(
        key: const ValueKey('decide-banner'),
        onTap: _sort,
        child: Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), color: AppTheme.tinted(AppTheme.amber), border: Border.all(color: AppTheme.amber.withValues(alpha: 0.6))),
          child: Row(children: [
            Icon(Icons.help_outline_rounded, color: AppTheme.amber, size: 20),
            const SizedBox(width: 8),
            Expanded(child: Text('$n ${n == 1 ? 'holding looks' : 'holdings look'} like cash. Tell the app where ${n == 1 ? 'it belongs' : 'they belong'}.', style: const TextStyle(fontSize: 14))),
            const Icon(Icons.chevron_right_rounded),
          ]),
        ),
      );

  Widget _group(String group, String title, Color color) {
    final items = _items(group);
    return Container(
      key: ValueKey('group-$group'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), color: AppTheme.surface, border: Border.all(color: AppTheme.fg.withValues(alpha: 0.08))),
      child: Column(children: [
        Row(children: [
          Container(width: 10, height: 10, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: 8),
          Expanded(child: Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600))),
          Text(fmtMoney(_total(group)), style: const TextStyle(fontWeight: FontWeight.w600)),
        ]),
        const SizedBox(height: 8),
        if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Align(alignment: Alignment.centerLeft, child: Text(group == 'cash' ? 'Nothing tagged as cash yet. Sort accounts lets you pick.' : 'No investments yet.', style: TextStyle(fontSize: 12, color: AppTheme.textFaint))),
          ),
        for (final i in items) _itemRow(i),
      ]),
    );
  }

  Widget _itemRow(Map<String, dynamic> i) {
    final ticker = i['ticker'] as String?;
    final kind = i['kind'] as String?;
    final account = i['account_name'] as String? ?? '';
    final name = i['name'] as String? ?? '';
    return Padding(
      key: ValueKey('item-${i['key']}'),
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(ticker != null ? '$ticker · $name' : name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w500)),
            Text([if (ticker != null) account, if (kind != null) kind].join(' · '), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
          ]),
        ),
        const SizedBox(width: 12),
        Text(fmtMoney((i['value'] as num?) ?? 0), style: const TextStyle(fontWeight: FontWeight.w600)),
      ]),
    );
  }

  Widget _flowCard() {
    final moved = Map<String, dynamic>.from((_data['moved'] as Map?) ?? const {});
    final earned = Map<String, dynamic>.from((_data['earned'] as Map?) ?? const {});
    final count = (moved['count'] as num?)?.toInt() ?? 0;
    return GestureDetector(
      key: const ValueKey('flow-card'),
      onTap: _flow,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), color: AppTheme.surfaceHigh),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('MOVED FROM CHECKING ${moved['year'] ?? ''}', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textFaint)),
              const SizedBox(height: 4),
              Text(fmtMoney((moved['amount'] as num?) ?? 0), key: const ValueKey('moved-amount'), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
              Text(count == 0 ? 'No transfers confirmed yet' : '$count ${count == 1 ? 'transfer' : 'transfers'}', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
            ]),
          ),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text('Dividends & interest', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textFaint)),
            const SizedBox(height: 4),
            Text('+${fmtMoney((earned['amount'] as num?) ?? 0)}', key: const ValueKey('earned-amount'), style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: AppTheme.green)),
          ]),
          const SizedBox(width: 8),
          const Icon(Icons.chevron_right_rounded),
        ]),
      ),
    );
  }
}
