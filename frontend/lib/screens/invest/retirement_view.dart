import 'package:flutter/material.dart';

import 'package:frontend/core/error_text.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/invest/contribution_limits_section.dart';
import 'package:frontend/screens/investments_screen.dart' show fmtMoney;
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/skeleton.dart';

/// Retirement (v0.14.0): each retirement account (401k, IRA, Roth IRA, ...) with what you put in and how much it has grown. Growth is what
/// the account did on its own: end - start - put in - converted in + converted out (dividends and fees are part of it); the percentage is
/// simple, on the money in. A Roth conversion is not a contribution. What Plaid cannot know you type once (the balance at the start of the
/// year, and for a year Plaid did not see in full, what you put in); nothing is guessed, and where Plaid's data starts is always shown.
class RetirementView extends StatefulWidget {
  final ApiService? api;
  const RetirementView({super.key, this.api});

  @override
  State<RetirementView> createState() => _RetirementViewState();
}

class _RetirementViewState extends State<RetirementView> {
  late final ApiService _api = widget.api ?? ApiService();
  bool _loading = true;
  String? _error;
  String? _period; // null = the server's default (this year)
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
      final d = await _api.getRetirement(period: _period);
      if (!mounted) return;
      setState(() {
        _data = d;
        _period = d['period'] as String?;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = errorText(e, fallback: 'Could not load your retirement accounts.');
      });
    }
  }

  void _pick(String period) {
    setState(() => _period = period);
    _load();
  }

  List<Map<String, dynamic>> get _accounts => ((_data['accounts'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();

  Future<void> _type(Map<String, dynamic> account) async {
    final year = int.tryParse((_period ?? '').replaceFirst('y', ''));
    if (year == null) return;
    final thisYear = (_data['years'] as List).map((e) => e as int).reduce((a, b) => a > b ? a : b);
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
        child: SafeArea(child: SingleChildScrollView(child: _AnchorSheet(api: _api, account: account, year: year, thisYear: thisYear))),
      ),
    );
    if (saved == true && mounted) _load();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Padding(padding: EdgeInsets.all(16), child: SkeletonListGroup(count: 4, padding: EdgeInsets.zero));
    if (_error != null) {
      return Center(child: Padding(padding: const EdgeInsets.all(24), child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(_error!, key: const ValueKey('ret-error'), textAlign: TextAlign.center, style: TextStyle(color: AppTheme.red)),
        const SizedBox(height: 12),
        OutlinedButton(onPressed: _load, child: const Text('Try again')),
      ])));
    }
    final years = ((_data['years'] as List?) ?? const []).map((e) => e as int).toList();
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 100), children: [
        ContributionLimitsSection(api: _api),
        Wrap(spacing: 8, children: [
          for (final y in years) ChoiceChip(key: ValueKey('period-y$y'), label: Text('$y'), selected: _period == 'y$y', onSelected: (_) => _pick('y$y')),
          ChoiceChip(key: const ValueKey('period-l'), label: const Text('Since linking'), selected: _period == 'l', onSelected: (_) => _pick('l')),
        ]),
        const SizedBox(height: 12),
        _totals(),
        const SizedBox(height: 12),
        if (_accounts.isEmpty)
          Padding(
            key: const ValueKey('ret-empty'),
            padding: const EdgeInsets.symmetric(vertical: 32),
            child: Text('No retirement accounts yet. A linked 401k, IRA or Roth IRA appears here by itself. Any account can be moved here from Sort accounts.', textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textFaint)),
          ),
        for (final a in _accounts) _account(a),
      ]),
    );
  }

  Widget _totals() {
    final t = Map<String, dynamic>.from((_data['totals'] as Map?) ?? const {});
    final pct = t['growth_pct'] as num?;
    final growth = (t['growth'] as num?) ?? 0;
    final incomplete = (_data['incomplete'] as num?)?.toInt() ?? 0;
    // No account has its figures yet: the sums would be zero, which reads as "nothing put in, nothing gained".
    final unknown = _accounts.isNotEmpty && incomplete >= _accounts.length;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), color: AppTheme.surfaceHigh),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Retirement balance', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textFaint)),
        const SizedBox(height: 4),
        Text(fmtMoney((_data['total_balance'] as num?) ?? 0), key: const ValueKey('ret-balance'), style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w600)),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: _stat('You put in', unknown ? '—' : fmtMoney((t['put_in'] as num?) ?? 0), const ValueKey('ret-put'))),
          Expanded(
              child: _stat('Growth', unknown ? '—' : '${growth >= 0 ? '+' : ''}${fmtMoney(growth)}${pct != null ? ' (${pct.toStringAsFixed(1)}%)' : ''}',
                  const ValueKey('ret-growth'),
                  color: unknown ? null : (growth >= 0 ? AppTheme.green : AppTheme.red))),
        ]),
        if (incomplete > 0)
          Padding(padding: const EdgeInsets.only(top: 8), child: Text('$incomplete ${incomplete == 1 ? 'account needs' : 'accounts need'} a number from you before it counts here.', key: const ValueKey('ret-incomplete'), style: TextStyle(fontSize: 12, color: AppTheme.amber))),
      ]),
    );
  }

  Widget _stat(String label, String value, Key key, {Color? color, double size = 16}) => Padding(
      padding: const EdgeInsets.only(right: 8), // keeps two shrunk amounts apart
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
        // An amount is one word: shrink it in a narrow column, never break it.
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(value, key: key, softWrap: false, style: TextStyle(fontSize: size, fontWeight: FontWeight.w600, color: color)),
        ),
      ]));

  Widget _account(Map<String, dynamic> a) {
    final needs = ((a['needs'] as List?) ?? const []).map((e) => e as String).toList();
    final growth = (a['growth'] as num?);
    final pct = a['growth_pct'] as num?;
    final converted = (a['converted'] as num?)?.toDouble() ?? 0;
    final id = a['account_id'];
    final dataFrom = a['data_from'] as String?;
    final isYear = (_period ?? '').startsWith('y');
    return Container(
      key: ValueKey('ret-account-$id'),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), color: AppTheme.surface, border: Border.all(color: AppTheme.fg.withValues(alpha: 0.08))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(a['name'] as String, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)), Text(a['type'] as String? ?? '', style: TextStyle(fontSize: 12, color: AppTheme.textMuted))])),
          Text(fmtMoney((a['balance'] as num?) ?? 0), style: const TextStyle(fontWeight: FontWeight.w600)),
        ]),
        const SizedBox(height: 8),
        if (growth == null)
          Container(
            key: ValueKey('ret-needs-$id'),
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), color: AppTheme.tinted(AppTheme.amber)),
            child: Row(children: [
              Expanded(child: Text(_needsText(needs), style: const TextStyle(fontSize: 12))),
              if (isYear) TextButton(key: ValueKey('ret-type-$id'), onPressed: () => _type(a), child: const Text('Enter')),
            ]),
          )
        else ...[
          Row(children: [
            Expanded(child: _stat('Started', fmtMoney((a['started'] as num?) ?? 0), ValueKey('ret-started-$id'), size: 15)),
            Expanded(child: _stat('You put in', fmtMoney((a['put_in'] as num?) ?? 0), ValueKey('ret-putin-$id'), size: 15)),
            if (converted != 0) Expanded(child: _stat('Converted', '${converted > 0 ? '+' : ''}${fmtMoney(converted)}', ValueKey('ret-conv-$id'), size: 15)),
          ]),
          const SizedBox(height: 8),
          Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Expanded(child: _stat('Growth', '${growth >= 0 ? '+' : ''}${fmtMoney(growth)}', ValueKey('ret-growth-$id'), color: growth >= 0 ? AppTheme.green : AppTheme.red, size: 20)),
            if (pct != null) Text('${pct.toStringAsFixed(1)}% on money in', key: ValueKey('ret-pct-$id'), style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
          ]),
        ],
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          child: Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, spacing: 12, runSpacing: 4, children: [
            Text(dataFrom == null ? 'No Plaid activity yet' : 'Plaid data from $dataFrom', key: ValueKey('ret-from-$id'), style: TextStyle(fontSize: 12, color: AppTheme.textFaint)),
            if (a['partial'] == true) Text('Partial year', key: ValueKey('ret-partial-$id'), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.amber)),
            if (growth != null && isYear) TextButton(key: ValueKey('ret-edit-$id'), onPressed: () => _type(a), child: const Text('Edit numbers')),
          ]),
        ),
      ]),
    );
  }

  String _needsText(List<String> needs) {
    if (needs.contains('history')) return 'No balance history yet. Sync the account once and this fills in.';
    final parts = [
      if (needs.contains('start_balance')) 'your balance at the start of the year',
      if (needs.contains('end_balance')) 'your balance at the end of the year',
      if (needs.contains('contributions')) 'what you put in that year',
    ];
    return 'Plaid cannot know ${parts.isEmpty ? 'a number' : parts.join(' and ')}. Type it from a statement.';
  }
}

class _AnchorSheet extends StatefulWidget {
  final ApiService api;
  final Map<String, dynamic> account;
  final int year;
  final int thisYear;
  const _AnchorSheet({required this.api, required this.account, required this.year, required this.thisYear});

  @override
  State<_AnchorSheet> createState() => _AnchorSheetState();
}

class _AnchorSheetState extends State<_AnchorSheet> {
  late final Map<String, dynamic> _typed = Map<String, dynamic>.from((widget.account['typed'] as Map?) ?? const {});
  late final TextEditingController _start = TextEditingController(text: _fmt(_typed['start_balance']));
  late final TextEditingController _put = TextEditingController(text: _fmt(_typed['contributions']));
  late final TextEditingController _end = TextEditingController(text: _fmt(_typed['end_balance']));
  bool _busy = false;
  String? _error;

  bool get _past => widget.year < widget.thisYear;

  static String _fmt(Object? v) => v is num ? (v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(2)) : '';

  double? _num(TextEditingController c) {
    final raw = c.text.replaceAll(RegExp(r'[^0-9.]'), '');
    return raw.isEmpty ? null : double.tryParse(raw);
  }

  @override
  void dispose() {
    _start.dispose();
    _put.dispose();
    _end.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final id = widget.account['account_id'] as int;
    try {
      final start = _num(_start), put = _num(_put), end = _num(_end);
      final clearYear = <String>[
        if (start == null && _typed.containsKey('start_balance')) 'start_balance',
        if (put == null && _typed.containsKey('contributions')) 'contributions',
      ];
      await widget.api.setRetirementAnchor(accountId: id, year: widget.year, startBalance: start, contributions: put, clear: clearYear);
      if (_past) {
        await widget.api.setRetirementAnchor(accountId: id, year: widget.year + 1, startBalance: end, clear: end == null && _typed.containsKey('end_balance') ? ['start_balance'] : const []);
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => _error = errorText(e, fallback: 'Could not save those numbers.'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final y = widget.year;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Text('${widget.account['name']} · $y', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        Text('Numbers from your statement. They stay on your server and only feed this screen.', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
        const SizedBox(height: 12),
        TextField(key: const ValueKey('anchor-start'), controller: _start, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: 'Balance on Dec 31, ${y - 1}', prefixText: r'$ ')),
        const SizedBox(height: 8),
        TextField(key: const ValueKey('anchor-put'), controller: _put, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: 'Total you put in during $y (optional)', helperText: 'Leave empty to use what Plaid saw.', prefixText: r'$ ')),
        if (_past) ...[
          const SizedBox(height: 8),
          TextField(key: const ValueKey('anchor-end'), controller: _end, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: 'Balance on Dec 31, $y', prefixText: r'$ ')),
        ],
        if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, key: const ValueKey('anchor-error'), style: TextStyle(color: AppTheme.red, fontSize: 12))),
        const SizedBox(height: 16),
        Row(children: [
          Expanded(child: OutlinedButton(onPressed: _busy ? null : () => Navigator.pop(context, false), child: const Text('Cancel'))),
          const SizedBox(width: 12),
          Expanded(child: FilledButton(key: const ValueKey('anchor-save'), onPressed: _busy ? null : _save, child: const Text('Save'))),
        ]),
      ]),
    );
  }
}
