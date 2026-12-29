import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import 'package:frontend/core/error_text.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/investments_screen.dart' show fmtMoney;
import 'package:frontend/services/api_service.dart';

/// Room left to contribute this tax year (#10). The server returns a card only for a limit that applies to accounts the ledger has and
/// that money is going into, so this draws what it is given and nothing when there is nothing. An amount the bank says nothing about is
/// shown as unknown, never as zero.
class ContributionLimitsSection extends StatefulWidget {
  final ApiService api;
  const ContributionLimitsSection({super.key, required this.api});

  @override
  State<ContributionLimitsSection> createState() => _ContributionLimitsSectionState();
}

const _ageBands = {'under50': 'Under 50', '50-54': '50 to 54', '55-59': '55 to 59', '60-63': '60 to 63', '64plus': '64 or older'};

class _ContributionLimitsSectionState extends State<ContributionLimitsSection> with AutomaticKeepAliveClientMixin {
  // It sits in a scrolling list: without this, scrolling past it forgets the chosen tax year and closes the limits.
  @override
  bool get wantKeepAlive => true;

  Map<String, dynamic>? _data;
  String? _error;
  int? _year;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await widget.api.getContributionLimits(year: _year);
      if (!mounted) return;
      setState(() {
        _data = d;
        _year = d['year'] as int?;
        _error = null;
      });
    } catch (e) {
      // A server from before this feature has no such route: show nothing rather than an error.
      if (!mounted || (e is DioException && e.response?.statusCode == 404)) return;
      setState(() => _error = errorText(e, fallback: 'Could not load your contribution limits.'));
    }
  }

  Future<void> _change(Future<void> Function() call) async {
    try {
      await call();
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(errorText(e, fallback: 'Could not save that.'))));
    }
  }

  static List<Map<String, dynamic>> _maps(Object? v) => ((v as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();

  /// Returns null when cancelled; `(null,)` when the member chose to go back to the other figure.
  Future<(double?,)?> _askAmount({required String title, required String label, num? initial, required String resetLabel}) async {
    var text = initial == null ? '' : initial.toStringAsFixed(initial == initial.roundToDouble() ? 0 : 2);
    return showDialog<(double?,)>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextFormField(
          key: const ValueKey('limit-amount'),
          initialValue: text,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: label, prefixText: r'$ '),
          onChanged: (v) => text = v,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, (null,)), child: Text(resetLabel)),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            key: const ValueKey('limit-save'),
            onPressed: () {
              final v = double.tryParse(text.replaceAll(RegExp(r'[^0-9.]'), ''));
              if (v != null) Navigator.pop(ctx, (v,));
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  Future<void> _typeContribution(Map<String, dynamic> account) async {
    final answer = await _askAmount(
      title: account['name'] as String,
      label: 'Put in during $_year, from your paystub',
      initial: account['source'] == 'typed' ? account['contributed'] as num? : null,
      resetLabel: 'Use bank data',
    );
    if (answer == null) return;
    await _change(() => widget.api.setContribution(accountId: account['account_id'] as int, year: _year!, contributed: answer.$1));
  }

  Future<void> _correct(Map<String, dynamic> figure) async {
    final answer = await _askAmount(
        title: figure['label'] as String, label: 'Limit for $_year', initial: figure['amount'] as num?, resetLabel: 'Use the app figure');
    if (answer == null) return;
    await _change(() => widget.api.setContributionFigure(year: _year!, key: figure['key'] as String, amount: answer.$1));
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Row(children: [
          Expanded(child: Text(_error!, key: const ValueKey('limits-error'), style: TextStyle(fontSize: 12, color: AppTheme.red))),
          TextButton(onPressed: _load, child: const Text('Try again')),
        ]),
      );
    }
    final data = _data;
    if (data == null) return const SizedBox.shrink();
    final cards = _maps(data['cards']);
    final idle = _maps(data['idle']);
    if (cards.isEmpty && idle.isEmpty) return const SizedBox.shrink();
    final years = ((data['years'] as List?) ?? const []).cast<int>();
    return Column(key: const ValueKey('limits'), crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('Room left to contribute', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
      const SizedBox(height: 8),
      if (years.length > 1)
        Wrap(spacing: 8, children: [
          for (final y in years)
            ChoiceChip(
              key: ValueKey('limits-year-$y'),
              label: Text('Tax year $y'),
              selected: _year == y,
              onSelected: (_) {
                _year = y;
                _load();
              },
            ),
        ]),
      const SizedBox(height: 8),
      for (final c in cards) _card(data, c),
      for (final a in idle)
        Row(key: ValueKey('limits-idle-${a['account_id']}'), children: [
          Expanded(child: Text('${a['name']}: nothing added this year', style: TextStyle(fontSize: 13, color: AppTheme.textMuted))),
          TextButton(
            onPressed: () => _change(() => widget.api.showContributionLimit(accountId: a['account_id'] as int, year: _year!)),
            child: const Text('Show limit'),
          ),
        ]),
      if (cards.isNotEmpty) _figures(data),
      const SizedBox(height: 16),
    ]);
  }

  String _title(String group, List<Map<String, dynamic>> accounts) => switch (group) {
        'ira' => 'IRA',
        'hsa' => 'HSA',
        'sep' => 'SEP IRA',
        'simple' => 'SIMPLE IRA',
        '457b' => '457(b)',
        _ => accounts.map((a) => (a['type'] as String).replaceFirst('401k', '401(k)').replaceFirst('403b', '403(b)')).toSet().join(', '),
      };

  String _deadline(String group) => switch (group) {
        'ira' || 'hsa' => 'You can add until the tax filing deadline in April ${_year! + 1}',
        'sep' => 'The deadline is your $_year tax filing date',
        _ => 'Closes with your last paycheck of $_year',
      };

  Widget _card(Map<String, dynamic> data, Map<String, dynamic> c) {
    final group = c['group'] as String;
    final accounts = _maps(c['accounts']);
    final limit = c['limit'] as num;
    final done = c['contributed'] as num?;
    final left = c['left'] as num?;
    final small = TextStyle(fontSize: 12, color: AppTheme.textMuted);
    final over = done != null && done > limit ? done - limit : null;
    return Container(
      key: ValueKey('limit-$group'),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), color: AppTheme.surface, border: Border.all(color: AppTheme.fg.withValues(alpha: 0.08))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: Text(_title(group, accounts), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600))),
          Text(left == null ? 'Amount unknown' : over != null ? 'Over by ${fmtMoney(over)}' : '${fmtMoney(left)} left',
              key: ValueKey('limit-left-$group'), style: TextStyle(fontWeight: FontWeight.w600, color: over != null ? AppTheme.red : null)),
        ]),
        const SizedBox(height: 8),
        LinearProgressIndicator(value: done == null ? 0 : (done / limit).clamp(0, 1).toDouble(), color: over != null ? AppTheme.red : null, minHeight: 8, borderRadius: BorderRadius.circular(4)),
        const SizedBox(height: 8),
        Text('${done == null ? 'Unknown' : fmtMoney(done)} of ${fmtMoney(limit)}${accounts.length > 1 ? ', one shared limit' : ''}', style: small),
        Text(_deadline(group), style: small),
        if (over != null)
          Text(group == 'hsa' || group == 'ira' || group == 'sep' ? 'Check the figures below; a deposit may belong to another year' : 'Check against your paystub; an employer match may be counted here',
              style: TextStyle(fontSize: 12, color: AppTheme.amber)),
        if (group == 'sep') Text('Also capped at 25% of pay', style: small),
        if (group == 'hsa') Text('Employer money counts toward this limit', style: small),
        if (c['incomplete'] == true && done != null && over == null) Text('An account here has no figure yet, so the room shown may be too high', style: TextStyle(fontSize: 12, color: AppTheme.amber)),
        if (group == 'hsa') ...[
          const SizedBox(height: 8),
          SegmentedButton<bool>(
            key: const ValueKey('hsa-cover'),
            showSelectedIcon: false,
            segments: const [ButtonSegment(value: false, label: Text('Just me')), ButtonSegment(value: true, label: Text('Family'))],
            selected: {data['hsa_family'] == true},
            onSelectionChanged: (v) => _change(() => widget.api.setContributionProfile(hsaFamily: v.first)),
          ),
        ],
        for (final a in accounts)
          Row(children: [
            Expanded(child: Text('${a['name']}: ${a['contributed'] == null ? 'no bank data' : '${fmtMoney(a['contributed'] as num)}${a['source'] == 'typed' ? ', typed' : ''}'}', style: small)),
            TextButton(key: ValueKey('limit-edit-${a['account_id']}'), onPressed: () => _typeContribution(a), child: Text(a['contributed'] == null ? 'Enter' : 'Edit')),
          ]),
      ]),
    );
  }

  Widget _figures(Map<String, dynamic> data) => ExpansionTile(
        key: const ValueKey('limits-figures'),
        tilePadding: EdgeInsets.zero,
        shape: const Border(),
        title: const Text('IRS limits and your age', style: TextStyle(fontSize: 13)),
        children: [
          Row(children: [
            const Expanded(child: Text('Your age this year')),
            DropdownButton<String>(
              key: const ValueKey('limits-age'),
              value: data['age_band'] as String,
              items: [for (final e in _ageBands.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
              onChanged: (v) => _change(() => widget.api.setContributionProfile(ageBand: v)),
            ),
          ]),
          for (final f in _maps(data['figures']))
            ListTile(
              key: ValueKey('figure-${f['key']}'),
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text('${f['label']}${f['edited'] == true ? ' (your figure)' : ''}'),
              trailing: Text(fmtMoney(f['amount'] as num)),
              onTap: () => _correct(f),
            ),
          Text('Tap a limit to correct it. Roth IRA room can be lower at higher incomes; the app does not check your income.',
              style: TextStyle(fontSize: 12, color: AppTheme.textFaint)),
        ],
      );
}
