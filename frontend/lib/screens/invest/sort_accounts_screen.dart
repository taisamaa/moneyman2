import 'package:flutter/material.dart';

import 'package:frontend/core/error_text.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/investments_screen.dart' show fmtMoney;
import 'package:frontend/services/api_service.dart';

const List<String> kCashKinds = ['Money market fund', 'HYSA account', 'T-bills', 'CDs', 'Bonds'];

/// Sort accounts (v0.14.0): put each account or position in HYSA & cash, Investments or Hidden. A position's choice beats its account's. The
/// kind (money market fund, HYSA account, T-bills, CDs, bonds) is only a label. The rule at the bottom decides what happens to a new
/// money-market-like holding: wait to be asked, or go to HYSA & cash by itself. Every tap saves at once.
class SortAccountsScreen extends StatefulWidget {
  final ApiService? api;
  const SortAccountsScreen({super.key, this.api});

  @override
  State<SortAccountsScreen> createState() => _SortAccountsScreenState();
}

class _SortAccountsScreenState extends State<SortAccountsScreen> {
  late final ApiService _api = widget.api ?? ApiService();
  bool _loading = true;
  String? _error;
  String? _actionError;
  Map<String, dynamic> _data = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await _api.getSavings();
      if (!mounted) return;
      setState(() {
        _data = d;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = errorText(e, fallback: 'Could not load your accounts.');
      });
    }
  }

  List<Map<String, dynamic>> get _all => [
        for (final g in ['cash', 'invest'])
          for (final i in ((_data[g] as Map?)?['items'] as List? ?? const [])) Map<String, dynamic>.from(i as Map),
        for (final i in (_data['hidden'] as List? ?? const [])) Map<String, dynamic>.from(i as Map),
      ];

  Future<void> _tag(Map<String, dynamic> item, String? group, {String? kind}) async {
    setState(() => _actionError = null);
    try {
      await _api.setInvestTag(accountId: item['account_id'] as int, ticker: item['ticker'] as String?, group: group, kind: kind);
      await _load();
    } catch (e) {
      if (mounted) setState(() => _actionError = errorText(e, fallback: 'That did not save. Please try again.'));
    }
  }

  Future<void> _rule(String rule) async {
    setState(() => _actionError = null);
    try {
      await _api.setInvestRule(rule);
      await _load();
    } catch (e) {
      if (mounted) setState(() => _actionError = errorText(e, fallback: 'That did not save. Please try again.'));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Sort accounts')),
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
                ? Center(child: Text(_error!, key: const ValueKey('sort-error'), style: TextStyle(color: AppTheme.red)))
                : ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 40), children: [
                    Text('Choose where each account or holding belongs. Tag a whole account, or one holding inside it: the holding wins.', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
                    const SizedBox(height: 12),
                    if (_actionError != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(_actionError!, key: const ValueKey('sort-action-error'), style: TextStyle(color: AppTheme.red, fontSize: 12))),
                    for (final i in _all) _row(i),
                    const SizedBox(height: 16),
                    _ruleCard(),
                  ]),
      ),
    );
  }

  Widget _row(Map<String, dynamic> i) {
    final group = i['group'] as String;
    final tagged = i['source'] == 'tag';
    final suggestion = i['suggestion'] as Map?;
    final id = i['key'] as String;
    Widget chip(String label, String g, Key key) => ChoiceChip(key: key, label: Text(label), selected: group == g, onSelected: (_) => _tag(i, g, kind: g == 'cash' ? (i['kind'] as String?) : null));
    return Container(
      key: ValueKey('sort-$id'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), color: AppTheme.surfaceHigh),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(i['ticker'] != null ? '${i['ticker']} · ${i['name']}' : '${i['name']}', style: const TextStyle(fontWeight: FontWeight.w600)),
              Text(i['ticker'] != null ? i['account_name'] as String : 'Whole account', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
            ]),
          ),
          Text(fmtMoney((i['value'] as num?) ?? 0), style: const TextStyle(fontWeight: FontWeight.w600)),
        ]),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          chip('HYSA & cash', 'cash', ValueKey('tag-cash-$id')),
          chip('Investments', 'invest', ValueKey('tag-invest-$id')),
          chip('Hide', 'hidden', ValueKey('tag-hidden-$id')),
          if (tagged) ActionChip(key: ValueKey('tag-clear-$id'), label: const Text('Reset'), onPressed: () => _tag(i, null)),
        ]),
        if (group == 'cash') ...[
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final k in kCashKinds)
              ChoiceChip(key: ValueKey('kind-$k-$id'), label: Text(k, style: const TextStyle(fontSize: 12)), selected: i['kind'] == k, onSelected: (_) => _tag(i, 'cash', kind: k)),
          ]),
        ],
        if (suggestion != null && group != 'cash')
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(children: [
              Icon(Icons.lightbulb_outline_rounded, size: 16, color: AppTheme.amber),
              const SizedBox(width: 8),
              Expanded(child: Text('${suggestion['reason']}', style: TextStyle(fontSize: 12, color: AppTheme.textMuted))),
              TextButton(key: ValueKey('accept-$id'), onPressed: () => _tag(i, suggestion['group'] as String, kind: suggestion['kind'] as String?), child: const Text('Move to HYSA & cash')),
            ]),
          ),
      ]),
    );
  }

  Widget _ruleCard() {
    final rule = _data['rule'] as String? ?? 'ask';
    Widget option(String value, String title, String sub) => InkWell(
          key: ValueKey('rule-$value'),
          onTap: () => _rule(value),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(rule == value ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded, color: rule == value ? AppTheme.brand : AppTheme.textFaint, size: 20),
              const SizedBox(width: 8),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(title, style: const TextStyle(fontWeight: FontWeight.w500)), Text(sub, style: TextStyle(fontSize: 12, color: AppTheme.textMuted))])),
            ]),
          ),
        );
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), color: AppTheme.surface, border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('When something new shows up', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textFaint)),
        option('ask', 'Ask me', 'A money-market-like holding waits in Investments with a suggestion.'),
        option('cash', 'Money market funds go to HYSA & cash', 'Placed there by themselves. T-bills, CDs and bonds are always your call.'),
      ]),
    );
  }
}
