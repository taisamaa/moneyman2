/// Add money to a Carefree fund from an income stream (v0.16.0): pick the stream, then a dollar amount or a percentage of what it
/// brought in. The income is this month's or, from v0.16.2, any earlier month's (the arrows step back); every income stream is listed.
/// The money is set aside for the fund and shows as a "Carefree" expense in this month's budget. Several funds can use the same
/// stream until it has nothing left. Pops true when something changed so the caller reloads.
library;

import 'package:flutter/material.dart';
import 'package:frontend/core/error_text.dart';
import 'package:frontend/core/money.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/carefree_card.dart';

double _n(Object? v) => (v as num?)?.toDouble() ?? 0;

class CarefreeAddMoneySheet extends StatefulWidget {
  final ApiService api;
  final Map<String, dynamic> fund;
  const CarefreeAddMoneySheet({super.key, required this.api, required this.fund});

  static Future<bool?> show(BuildContext context, {required ApiService api, required Map<String, dynamic> fund}) => showModalBottomSheet<bool>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (_) => CarefreeAddMoneySheet(api: api, fund: fund),
      );

  @override
  State<CarefreeAddMoneySheet> createState() => _CarefreeAddMoneySheetState();
}

class _CarefreeAddMoneySheetState extends State<CarefreeAddMoneySheet> {
  final _value = TextEditingController();
  final _note = TextEditingController();
  List<Map<String, dynamic>> _streams = [];
  DateTime? _thisMonth; // the server's current month (a 1st), learned from the first answer
  late DateTime _month; // the month whose income is being used
  List<Map<String, dynamic>> _added = [];
  String? _streamKey; // 'source:3' or 'category:15': an income source and an income category can share a number
  bool _percent = false;
  bool _loading = true;
  bool _busy = false;
  bool _changed = false;
  String? _error;
  String? _loadError;

  int get _fundId => widget.fund['id'] as int;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _month = DateTime(now.year, now.month);
    _value.addListener(() => setState(() {}));
    _load(first: true);
  }

  @override
  void dispose() {
    _value.dispose();
    _note.dispose();
    super.dispose();
  }

  static String _ym(DateTime m) => '${m.year}-${m.month.toString().padLeft(2, '0')}';
  static const _monthNames = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

  bool get _isThisMonth => _thisMonth == null || (_month.year == _thisMonth!.year && _month.month == _thisMonth!.month);

  /// "this month" or "in November", for sentences.
  String get _inMonth => _isThisMonth ? 'this month' : 'in ${_monthNames[_month.month - 1]}';

  Future<void> _load({bool first = false}) async {
    try {
      // the first time, no month is sent: the server says which month is this one
      final streams = (await widget.api.getCarefreeStreams(month: first ? null : _ym(_month))).cast<Map<String, dynamic>>();
      final added = (await widget.api.getCarefreeAdditions(_fundId)).cast<Map<String, dynamic>>();
      if (!mounted) return;
      setState(() {
        if (first && streams.isNotEmpty) {
          final m = DateTime.tryParse(streams.first['month'] as String? ?? '');
          if (m != null) _thisMonth = _month = DateTime(m.year, m.month);
        }
        _thisMonth ??= _month;
        _streams = streams;
        _added = added;
        // keep a stream that is still there; otherwise the first one with money left
        if (!streams.any((s) => _key(s) == _streamKey)) {
          final withMoney = streams.where((s) => _n(s['available']) > 0).toList();
          _streamKey = withMoney.isNotEmpty ? _key(withMoney.first) : (streams.isNotEmpty ? _key(streams.first) : null);
        }
        _loading = false;
        _loadError = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = errorText(e, fallback: 'Could not load your income streams. Check your connection and try again.');
      });
    }
  }

  static String _key(Map<String, dynamic> s) => '${s['kind']}:${s['id']}';

  /// Step the income month back or forward (never past this month) and list the streams for it.
  Future<void> _step(int by) async {
    final next = DateTime(_month.year, _month.month + by);
    if (_thisMonth != null && next.isAfter(_thisMonth!)) return;
    setState(() {
      _month = next;
      _loading = true;
      _error = null;
    });
    await _load();
  }

  Map<String, dynamic>? get _stream => _streams.where((s) => _key(s) == _streamKey).firstOrNull;

  double? get _typed => double.tryParse(_value.text.trim().replaceAll(',', '').replaceAll(r'$', '').replaceAll('%', ''));

  /// The dollars this would set aside, or null when nothing valid is typed yet.
  double? get _dollars {
    final v = _typed, s = _stream;
    if (v == null || v <= 0 || s == null) return null;
    return _percent ? double.parse((_n(s['deposits']) * v / 100).toStringAsFixed(2)) : v;
  }

  /// What is wrong with what is typed, before the server is asked.
  String? get _problem {
    final s = _stream, d = _dollars;
    if (s == null || d == null) return null;
    if (_percent && _typed! > 100) return 'A percentage can be at most 100.';
    if (_n(s['deposits']) <= 0) return '${s['name']} has no deposits $_inMonth, so there is nothing to set aside.';
    if (d > _n(s['available']) + 0.005) return '${s['name']} has ${usd2(_n(s['available']))} left $_inMonth.';
    return null;
  }

  Future<void> _add() async {
    final s = _stream, v = _typed;
    if (s == null) return;
    if (v == null || v <= 0) {
      setState(() => _error = _percent ? 'Enter a percentage.' : 'Enter an amount.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.api.addCarefreeMoney(_fundId, streamKind: s['kind'] as String, streamId: s['id'] as int, amount: _percent ? null : v, percent: _percent ? v : null, note: _note.text, month: _ym(_month));
      _value.clear();
      _note.clear();
      _changed = true;
      await _load();
      if (mounted) setState(() => _busy = false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = errorText(e, fallback: 'Could not add the money. Check your connection and try again.');
      });
    }
  }

  Future<void> _remove(Map<String, dynamic> row) async {
    setState(() => _busy = true);
    try {
      await widget.api.deleteCarefreeAddition(_fundId, row['id'] as int);
      _changed = true;
      await _load();
      if (mounted) setState(() => _busy = false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = errorText(e, fallback: 'Could not remove it. Check your connection and try again.');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = _stream;
    final d = _dollars;
    final problem = _problem;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.pop(context, _changed);
      },
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 8, 20, 16 + MediaQuery.of(context).viewInsets.bottom),
        child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text('Add money to ${widget.fund['name']}', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            Text(
              'Take money from one of your income streams, from this month or an earlier month. It is set aside for this fund and shows as a Carefree expense in this month\'s budget. Spending you tag Carefree then comes out of it.',
              style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.4),
            ),
            const SizedBox(height: 12),
            Row(children: [
              IconButton(key: const ValueKey('add-money-month-prev'), tooltip: 'Earlier month', onPressed: _busy || _loading ? null : () => _step(-1), icon: const Icon(Icons.chevron_left_rounded)),
              Expanded(
                child: Column(children: [
                  Text('Income from', style: TextStyle(fontSize: 11, color: AppTheme.textFaint)),
                  Text('${_monthNames[_month.month - 1]} ${_month.year}', key: const ValueKey('add-money-month'), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                ]),
              ),
              IconButton(key: const ValueKey('add-money-month-next'), tooltip: 'Later month', onPressed: _busy || _loading || _isThisMonth ? null : () => _step(1), icon: const Icon(Icons.chevron_right_rounded)),
            ]),
            const SizedBox(height: 8),
            if (_loading)
              const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
            else if (_loadError != null)
              Text(_loadError!, style: TextStyle(color: AppTheme.red, fontSize: 12))
            else if (_streams.isEmpty)
              Text('You have no income streams yet. Add one under Goals, Income flow, or record a deposit in an income category, and it shows here.',
                  key: const ValueKey('add-money-no-streams'), style: TextStyle(fontSize: 13, color: AppTheme.textMuted, height: 1.4))
            else ...[
              Text('Income stream', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textFaint)),
              const SizedBox(height: 8),
              for (final st in _streams)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: ChoiceChip(
                    key: ValueKey('add-money-stream-${_key(st)}'),
                    selected: _key(st) == _streamKey,
                    onSelected: (_) => setState(() => _streamKey = _key(st)),
                    label: Text(
                      _n(st['deposits']) > 0 ? '${st['name']} · ${usd2(_n(st['available']))} left of ${usd2(_n(st['deposits']))}' : '${st['name']} · no deposits $_inMonth',
                      overflow: TextOverflow.ellipsis,
                      style: _n(st['deposits']) > 0 ? null : TextStyle(color: AppTheme.textFaint),
                    ),
                  ),
                ),
              const SizedBox(height: 8),
              SegmentedButton<bool>(
                key: const ValueKey('add-money-mode'),
                showSelectedIcon: false,
                segments: const [ButtonSegment(value: false, label: Text(r'Dollars ($)')), ButtonSegment(value: true, label: Text('Percent (%)'))],
                selected: {_percent},
                onSelectionChanged: (v) => setState(() {
                  _percent = v.first;
                  _value.clear();
                }),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('add-money-value'),
                controller: _value,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: _percent ? (_isThisMonth ? 'Share of this month\'s deposits' : 'Share of ${_monthNames[_month.month - 1]}\'s deposits') : 'Amount',
                  prefixText: _percent ? null : r'$ ',
                  suffixText: _percent ? '%' : null,
                ),
              ),
              if (s != null && d != null && problem == null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _percent
                        ? '${usd2(d)} of ${s['name']}\'s ${usd2(_n(s['deposits']))}. ${usd2(_n(s['available']) - d)} would be left.'
                        : '${usd2(_n(s['available']) - d)} would be left in ${s['name']}.',
                    key: const ValueKey('add-money-effect'),
                    style: TextStyle(fontSize: 12, color: AppTheme.brandLight, fontWeight: FontWeight.w500),
                  ),
                ),
              if (problem != null)
                Padding(padding: const EdgeInsets.only(top: 8), child: Text(problem, key: const ValueKey('add-money-problem'), style: TextStyle(fontSize: 12, color: AppTheme.red))),
              const SizedBox(height: 12),
              TextField(key: const ValueKey('add-money-note'), controller: _note, maxLength: 80, decoration: const InputDecoration(labelText: 'Note (optional)', hintText: 'e.g. Annual bonus', counterText: '')),
              if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: TextStyle(color: AppTheme.red, fontSize: 12))),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: FilledButton(key: const ValueKey('add-money-save'), onPressed: _busy || problem != null ? null : _add, child: const Text('Add money')),
              ),
            ],
            if (_added.isNotEmpty) ...[
              const SizedBox(height: 20),
              Text('Added from your income', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textFaint)),
              for (final a in _added)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Row(children: [
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('${a['source_name']}${a['percent'] != null ? ' · ${_n(a['percent']).toStringAsFixed(_n(a['percent']) == _n(a['percent']).roundToDouble() ? 0 : 1)}%' : ''}', style: const TextStyle(fontSize: 14)),
                        Text([
                          carefreeMonth(a['month'] as String?),
                          if (a['income_month'] != null && a['income_month'] != a['month']) 'from ${carefreeMonth(a['income_month'] as String?)} income',
                          if ((a['note'] as String?)?.isNotEmpty == true) a['note'] as String,
                        ].join(' · '),
                            style: TextStyle(fontSize: 12, color: AppTheme.textMuted), maxLines: 1, overflow: TextOverflow.ellipsis),
                      ]),
                    ),
                    Text('+${usd2(_n(a['amount']))}', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: AppTheme.green)),
                    IconButton(
                      key: ValueKey('add-money-remove-${a['id']}'),
                      tooltip: 'Remove',
                      onPressed: _busy ? null : () => _remove(a),
                      icon: Icon(Icons.delete_outline_rounded, size: 20, color: AppTheme.textMuted),
                    ),
                  ]),
                ),
            ],
            const SizedBox(height: 8),
            Align(alignment: Alignment.centerRight, child: TextButton(onPressed: () => Navigator.pop(context, _changed), child: const Text('Done'))),
          ]),
        ),
      ),
    );
  }
}
