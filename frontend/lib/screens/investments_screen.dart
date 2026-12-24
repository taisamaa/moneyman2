import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:frontend/core/account_type.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/add_lot_screen.dart';
import 'package:frontend/screens/import_positions_screen.dart';
import 'package:frontend/screens/investment_detail_screen.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/investments/market_compare_card.dart';
import 'package:frontend/widgets/empty_state.dart';
import 'package:frontend/widgets/price_key_prompt.dart';
import 'package:frontend/widgets/skeleton.dart';
import 'package:frontend/widgets/update_investment_total_sheet.dart';
import 'package:frontend/core/error_text.dart';

const _kShowGraphPrefKey = 'investments_show_graph';

/// Portfolio-level investment dashboard: total value, invested, all-time and
/// period (YTD / 1Y / All) gains, an unrealized short- vs long-term breakdown,
/// a value-over-time chart, and per-account cards.
class InvestmentsScreen extends StatefulWidget {
  /// True inside the Invest hub (v0.14.0): no app bar of its own, its actions in a thin row on top.
  final bool embedded;
  const InvestmentsScreen({super.key, this.embedded = false});

  @override
  State<InvestmentsScreen> createState() => _InvestmentsScreenState();
}

class _InvestmentsScreenState extends State<InvestmentsScreen> {
  final _api = ApiService();

  List<dynamic> _accounts = [];
  List<dynamic> _history = [];
  String _range = 'ytd';
  // Manual (hand-entered) and Plaid-synced investment accounts always show
  // together now — no more household-wide mode choosing between them (see
  // account_scope_service.py). Each account carries its own
  // `is_plaid_synced` flag for the per-account "Synced" badge and to decide
  // what can be edited by hand; Auto insights (dividends/allocation/net
  // contributions, only derivable from Plaid) are fetched unconditionally
  // and simply come back empty/zeroed when nothing is synced.
  Map<String, dynamic>? _insights;
  bool get _haveSyncedAccounts => _accounts.any((a) => a['is_plaid_synced'] == true);
  bool get _haveManualAccounts => _accounts.any((a) => a['is_plaid_synced'] != true);

  bool _loading = true;
  bool _refreshing = false;
  String? _error;
  bool _showGraph = true;

  // 'year' range: portfolio-wide invested/value/gain grouped by purchase year,
  // plus which year is currently selected in the chip picker.
  Map<String, dynamic>? _portfolioByYear;
  int? _selectedYear;

  // Which investment accounts count toward every figure on this screen (hero,
  // range calculations, chart, ST/LT, by-year). `null` means "all of them" —
  // the common case — so a freshly added account is automatically included
  // until the user explicitly customizes the selection. Session-scoped only
  // (not persisted): resets to "all" each time the app is reopened.
  Set<int>? _selectedAccountIds;

  List<dynamic> get _filteredAccounts {
    final sel = _selectedAccountIds;
    if (sel == null) return _accounts;
    return _accounts.where((a) => sel.contains(a['id'])).toList();
  }

  @override
  void initState() {
    super.initState();
    _init();
  }

  /// Load the graph preference *before* the first `_load()` — that's what lets
  /// `_load()` skip fetching chart history entirely when the graph is hidden
  /// (see below), rather than only becoming aware of the preference after an
  /// already-wasted first fetch.
  Future<void> _init() async {
    await _loadGraphPref();
    await _load();
    _maybeAutoRefresh();
  }

  Future<void> _loadGraphPref() async {
    final prefs = await SharedPreferences.getInstance();
    final v = prefs.getBool(_kShowGraphPrefKey);
    if (mounted && v != null) setState(() => _showGraph = v);
  }

  Future<void> _toggleGraph() async {
    final turningOn = !_showGraph;
    setState(() => _showGraph = turningOn);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kShowGraphPrefKey, _showGraph);
    // _load() skips fetching history while the graph is hidden, so turning it
    // back on needs a fresh load — otherwise the chart would stay empty until
    // some unrelated reload (range change, pull-to-refresh) happened to occur.
    if (turningOn) _load();
  }

  /// Toggle a single account's membership in the filter, starting from
  /// "all" if nothing has been customized yet. Refuses to drop the last
  /// remaining account — there's always at least one selected.
  void _toggleAccount(int id) {
    final allIds = _accounts.map((a) => a['id'] as int).toSet();
    final current = {...(_selectedAccountIds ?? allIds)};
    if (current.contains(id)) {
      if (current.length == 1) return;
      current.remove(id);
    } else {
      current.add(id);
    }
    // Selecting literally everyone is the same as not filtering at all — treat
    // it that way so a newly added account is auto-included next time, and so
    // _load() keeps using the cheaper unfiltered portfolio-wide endpoints.
    final normalized =
        current.length >= allIds.length && allIds.every(current.contains) ? null : current;
    setState(() => _selectedAccountIds = normalized);
    _load();
  }

  void _selectAllAccounts() {
    if (_selectedAccountIds == null) return; // already unfiltered
    setState(() => _selectedAccountIds = null);
    _load();
  }

  /// Check for fresh prices every time this screen is opened — but only if the
  /// user has already configured a price API key (never prompt from here).
  /// Safe to call this often: the backend only actually hits the provider when
  /// a new market session (open/midday/close) has started since the last
  /// fetch, so repeat visits within the same session are a no-op server-side.
  Future<void> _maybeAutoRefresh() async {
    try {
      final settings = await _api.getPriceSettings();
      if (settings['configured'] != true) return; // no key yet; stay silent
      await _api.refreshPrices();
      if (mounted) await _load();
    } catch (_) {
      // Silent — a failed auto-refresh shouldn't interrupt the user.
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      // Insights (allocation, dividends, contributions) only exist from
      // synced data — always fetched, comes back empty/zeroed with nothing
      // synced (see test_auto_insights_are_empty_not_an_error_with_
      // nothing_synced), so there's no mode to gate this on any more.
      final insightsFuture = _api.getInvestmentInsights();
      // 'year' isn't an anchor the backend's YTD-style period-gain machinery
      // understands (and doesn't need to be — portfolio value/holdings/ST-LT
      // are range-independent), so request 'all' underneath and drive the Year
      // tab's numbers from the dedicated by-year endpoint instead. A synced
      // (Plaid) holding has no purchase date either way, so its value simply
      // lands in the existing 'Undated' bucket rather than a real year —
      // same honest fallback the backend already uses for any dateless lot.
      final apiRange = _range == 'year' ? 'all' : _range;
      // Only when the user has explicitly excluded at least one account do we
      // pay for N per-account calls + a client-side merge — the common
      // (unfiltered) case keeps using the single cheap portfolio-wide calls,
      // so filtering costs nothing when it isn't being used.
      final selectedIds = _selectedAccountIds;

      // The chart is the only thing that uses history — skip fetching it
      // entirely while it's hidden (worth more now than before: filtering can
      // turn a single portfolio-wide call into N per-account calls + a merge).
      final futures = <Future<dynamic>>[
        _api.getInvestments(range: apiRange),
        if (!_showGraph)
          Future.value(const <dynamic>[])
        else if (selectedIds == null)
          _api.getInvestmentHistory()
        else
          _mergedHistoryForAccounts(selectedIds),
        if (_range == 'year')
          selectedIds == null
              ? _api.getPortfolioByYear()
              : _mergedByYearForAccounts(selectedIds),
      ];
      final results = await Future.wait(futures);
      final insights = await insightsFuture;
      if (!mounted) return;
      setState(() {
        _insights = insights;
        _accounts = results[0] as List<dynamic>;
        _history = results[1] as List<dynamic>;
        if (_range == 'year') {
          _portfolioByYear = results[2] as Map<String, dynamic>;
          // Only set a default the first time we enter Year mode — leave the
          // user's own pick alone on later reloads (pull-to-refresh, etc.).
          _selectedYear ??= _defaultYear;
        }
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load investments.';
      });
    }
  }

  /// Value-over-time for exactly the given accounts, merged the same way the
  /// backend does for the unfiltered portfolio view (services/
  /// investment_service.py:value_history): walk every account's snapshots in
  /// time order, keep each account's latest known value, and emit the running
  /// sum at every timestamp any account actually changed.
  Future<List<dynamic>> _mergedHistoryForAccounts(Set<int> ids) async {
    final perAccount = await Future.wait(ids.map((id) => _api.getInvestmentHistory(accountId: id)));
    final points = <MapEntry<int, Map<String, dynamic>>>[];
    var i = 0;
    for (final id in ids) {
      for (final p in perAccount[i]) {
        points.add(MapEntry(id, p as Map<String, dynamic>));
      }
      i++;
    }
    points.sort((a, b) => (a.value['date'] as String).compareTo(b.value['date'] as String));

    final latest = <int, double>{};
    final series = <Map<String, dynamic>>[];
    for (final entry in points) {
      latest[entry.key] = (entry.value['value'] as num).toDouble();
      final total = latest.values.fold(0.0, (s, v) => s + v);
      series.add({'date': entry.value['date'], 'value': double.parse(total.toStringAsFixed(2))});
    }
    return series;
  }

  /// By-purchase-year breakdown for exactly the given accounts, merged the
  /// same way the backend aggregates the unfiltered portfolio view
  /// (year_breakdown(db, None)): sum each year's invested/value across
  /// accounts, then derive gain/gain_pct from those totals.
  Future<Map<String, dynamic>> _mergedByYearForAccounts(Set<int> ids) async {
    final perAccount = await Future.wait(ids.map((id) => _api.getInvestmentByYear(id)));
    final byYear = <String, Map<String, double>>{};
    for (final resp in perAccount) {
      for (final y in (resp['years'] as List? ?? [])) {
        final row = y as Map<String, dynamic>;
        final key = row['year'] as String;
        final acc = byYear.putIfAbsent(key, () => {'invested': 0.0, 'value': 0.0});
        acc['invested'] = acc['invested']! + ((row['invested'] as num?)?.toDouble() ?? 0);
        acc['value'] = acc['value']! + ((row['value'] as num?)?.toDouble() ?? 0);
      }
    }
    final rows = byYear.entries.map((e) {
      final invested = e.value['invested']!;
      final value = e.value['value']!;
      final gain = value - invested;
      return {
        'year': e.key,
        'invested': double.parse(invested.toStringAsFixed(2)),
        'value': double.parse(value.toStringAsFixed(2)),
        'gain': double.parse(gain.toStringAsFixed(2)),
        'gain_pct': invested != 0 ? double.parse((gain / invested * 100).toStringAsFixed(2)) : 0.0,
      };
    }).toList();
    rows.sort((a, b) {
      final ay = a['year'] as String, by = b['year'] as String;
      if (ay == 'Undated') return 1;
      if (by == 'Undated') return -1;
      return by.compareTo(ay); // newest first
    });

    final totalInvested = rows.fold(0.0, (s, r) => s + (r['invested'] as num));
    final totalValue = rows.fold(0.0, (s, r) => s + (r['value'] as num));
    final totalGain = totalValue - totalInvested;
    return {
      'account_id': null,
      'name': 'Selected accounts',
      'total_invested': double.parse(totalInvested.toStringAsFixed(2)),
      'total_value': double.parse(totalValue.toStringAsFixed(2)),
      'total_gain': double.parse(totalGain.toStringAsFixed(2)),
      'total_gain_pct':
          totalInvested != 0 ? double.parse((totalGain / totalInvested * 100).toStringAsFixed(2)) : 0.0,
      'years': rows,
    };
  }

  /// Numeric calendar years with data, newest first ('Undated' excluded — it
  /// isn't a selectable year).
  List<int> get _availableYears {
    final years = (_portfolioByYear?['years'] as List?) ?? [];
    final out = <int>[];
    for (final y in years) {
      final ys = (y as Map<String, dynamic>)['year'] as String?;
      final parsed = ys == null || ys == 'Undated' ? null : int.tryParse(ys);
      if (parsed != null) out.add(parsed);
    }
    out.sort((a, b) => b.compareTo(a));
    return out;
  }

  /// Previous complete calendar year, unless it has no data yet (e.g. right
  /// now, when only the current year exists) — then the current year instead.
  int get _defaultYear {
    final prev = DateTime.now().year - 1;
    return _availableYears.contains(prev) ? prev : DateTime.now().year;
  }

  Map<String, dynamic>? get _selectedYearRow {
    if (_selectedYear == null) return null;
    final years = (_portfolioByYear?['years'] as List?) ?? [];
    for (final y in years) {
      final row = y as Map<String, dynamic>;
      if (row['year'] == _selectedYear.toString()) return row;
    }
    return null;
  }

  /// Sync every linked brokerage now (holdings + activity), then reload.
  /// Separate from "refresh prices" (manual holdings' quotes) — Plaid
  /// supplies its own prices, this just pulls the latest from Plaid itself.
  Future<void> _syncAuto() async {
    setState(() => _refreshing = true);
    try {
      final items = await _api.getPlaidItems();
      var synced = 0;
      for (final item in items) {
        if ((item['purpose'] ?? 'expenses') != 'investments' || item['status'] == 'disconnected') continue;
        await _api.syncPlaidItem(item['id'] as int);
        synced++;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(synced == 0
              ? 'No brokerage connected yet — add one in Settings.'
              : 'Synced $synced brokerage${synced == 1 ? '' : 's'}.'),
        ));
      }
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Sync failed: ${errorText(e)}')));
      }
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _refreshPrices() async {
    // Ask for the price API key in-context the first time it's needed.
    final ready = await ensurePriceApiKey(context);
    if (!ready || !mounted) return;
    setState(() => _refreshing = true);
    try {
      await _api.refreshPrices();
      await _load();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Price refresh failed.')),
        );
      }
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _addLot() async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => const AddLotScreen()),
    );
    if (changed == true) _load();
  }

  Future<void> _importFidelity() async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => const ImportPositionsScreen()),
    );
    if (changed == true) _load();
  }

  // ---- aggregates across all investment accounts (manual + synced, mixed) ----
  double get _totalValue => _sum('current_value');
  // Cost-basis-derived figures (invested $, gain $, gain %) only sum over
  // accounts whose institution actually reports a cost basis — a 401k with
  // none (common for some Plaid-synced retirement accounts) would otherwise
  // silently read as $0 invested, wildly overstating gain%. See
  // `_basisAccounts` below. `_totalValue`/ST-LT/undated have no such
  // problem (market value and unrealized-gain-if-sold are always known even
  // without a cost basis), so those stay unfiltered.
  double get _totalCost => _sumOver(_basisAccounts, 'cost_basis');
  double get _totalGain => _sumOver(_basisAccounts, 'gain');
  double get _totalShort => _sum('short_term_gain');
  double get _totalLong => _sum('long_term_gain');
  double get _periodGain {
    double t = 0;
    for (final a in _filteredAccounts) {
      final v = a['period_gain'];
      if (v is num) t += v.toDouble();
    }
    return t;
  }

  /// Capital at risk during the period = value at the period start + anything
  /// contributed since — the base for the period % return.
  double get _periodBase {
    double t = 0;
    for (final a in _filteredAccounts) {
      final sv = a['period_start_value'];
      final c = a['period_contributions'];
      if (sv is num) t += sv.toDouble();
      if (c is num) t += c.toDouble();
    }
    return t;
  }

  double? get _periodGainPct {
    final base = _periodBase;
    if (base <= 0) return null;
    return _periodGain / base * 100;
  }

  /// Most recent price fetch across every account — the single at-a-glance
  /// signal for "is the once-a-day auto-refresh actually running". Null when
  /// nothing has ever been priced (no key configured yet, or no holdings).
  DateTime? get _pricesLastUpdated {
    DateTime? latest;
    for (final a in _filteredAccounts) {
      final dt = parseUtc(a['prices_last_updated'] as String?);
      if (dt != null && (latest == null || dt.isAfter(latest))) latest = dt;
    }
    return latest;
  }

  /// Whether the YTD figure is exact, an estimate, or missing older holdings'
  /// movement entirely — worst case wins across accounts. Free price tiers
  /// (including Finnhub) don't offer historical closes, so this is usually
  /// 'approximate' or 'partial' until the app has been tracking a ticker since
  /// around Jan 1 of some year. Only YTD uses this anchor-based calculation —
  /// Year and All are always exact, so this only applies in YTD mode.
  String? get _periodBasisNote {
    if (_range != 'ytd') return null;
    var worst = 'full';
    for (final a in _filteredAccounts) {
      final b = a['period_gain_basis'] as String?;
      if (b == 'partial') worst = 'partial';
      if (b == 'approximate' && worst != 'partial') worst = 'approximate';
    }
    return switch (worst) {
      'partial' =>
        'YTD only reflects this year\'s purchases — price history for older '
            'holdings isn\'t available yet, so their movement isn\'t included.',
      'approximate' =>
        'YTD is an estimate — based on the earliest price the app has cached '
            'this year, not an exact Jan 1 close.',
      _ => null,
    };
  }

  double _sum(String key) {
    double t = 0;
    for (final a in _filteredAccounts) {
      final v = a[key];
      if (v is num) t += v.toDouble();
    }
    return t;
  }

  /// Money invested so far this calendar year (sum of each account's
  /// `period_contributions`, which the backend already computes with a Jan-1
  /// anchor for the default YTD range).
  double get _ytdInvested => _sum('period_contributions');

  /// The hero's "Invested" figure, resolved for whichever range is active.
  double get _heroInvested => switch (_range) {
        'ytd' => _ytdUnavailable ? _totalCost : _ytdInvested,
        'year' => (_selectedYearRow?['invested'] as num?)?.toDouble() ?? 0,
        _ => _totalCost,
      };

  String get _investedLabel => switch (_range) {
        'ytd' => _ytdUnavailable ? 'Invested' : 'Invested YTD',
        'year' => 'Invested in ${_selectedYear ?? ''}',
        _ => 'Invested',
      };

  /// The hero's headline gain $, resolved for whichever range is active.
  /// Synced (Plaid) positions carry no purchase dates, so a YTD figure can't
  /// be derived from them — it reads a fake $0 while the real gain sits in
  /// `undated_gain`. In that case fall back to the all-time figure, labelled
  /// as such, rather than show a confident zero.
  double get _totalUndated => _sum('undated_gain');

  // See _totalCost/_totalGain above for why this filter exists.
  List<dynamic> get _basisAccounts =>
      _filteredAccounts.where((a) => a['basis_unavailable'] != true).toList();
  double _sumOver(List<dynamic> accts, String key) => accts.fold(0.0, (t, a) {
        final v = a[key];
        return v is num ? t + v.toDouble() : t;
      });
  int get _noBasisCount => _filteredAccounts.length - _basisAccounts.length;
  bool get _ytdUnavailable => _range == 'ytd' && _periodGain == 0 && _totalUndated != 0;

  /// Caveat shown under the hero's "Invested" figure — combines whichever of
  /// the two independent reasons the numbers above might understate reality
  /// currently applies: some holdings' price history isn't fully cached
  /// (YTD-only), and/or some accounts don't report a cost basis at all
  /// (any range). Either, both, or neither can be true at once now that
  /// manual and synced accounts are mixed together.
  String? get _heroCaveat {
    final notes = <String>[
      if (_periodBasisNote != null) _periodBasisNote!,
      if (_noBasisCount > 0)
        'Invested/gain % exclude $_noBasisCount account${_noBasisCount == 1 ? '' : 's'} '
            'whose institution ${_noBasisCount == 1 ? "doesn't" : "don't"} report a cost basis '
            '— its value is still counted in the portfolio total above.',
    ];
    return notes.isEmpty ? null : notes.join(' ');
  }

  double get _heroGain => switch (_range) {
        'ytd' => _ytdUnavailable ? _totalGain : _periodGain,
        'year' => (_selectedYearRow?['gain'] as num?)?.toDouble() ?? 0,
        _ => _totalGain,
      };

  double? get _heroGainPct => switch (_range) {
        'ytd' => _ytdUnavailable
            ? (_totalCost != 0 ? (_totalGain / _totalCost * 100) : null)
            : _periodGainPct,
        'year' => (_selectedYearRow?['gain_pct'] as num?)?.toDouble(),
        _ => _totalCost != 0 ? (_totalGain / _totalCost * 100) : null,
      };

  String get _gainLabel => switch (_range) {
        'ytd' => _ytdUnavailable ? 'All-time (no purchase dates for YTD)' : 'YTD',
        'year' => '${_selectedYear ?? ''}',
        _ => 'All-time',
      };

  /// The refresh button and the menu: in the app bar on its own, or in a thin row on top when this screen sits inside the Invest hub.
  List<Widget> _actionButtons() => [
          // The empty page already has its own "Add your first holding", so no second button until there is something to add to.
          if (!_loading && _error == null && _accounts.isNotEmpty)
            IconButton(
              key: const ValueKey('add-holding'),
              tooltip: 'Add holding',
              onPressed: _addLot,
              icon: const Icon(Icons.add_rounded),
            ),
          IconButton(
            tooltip: 'Refresh prices',
            onPressed: _refreshing ? null : _refreshPrices,
            icon: _refreshing
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh_rounded),
          ),
          PopupMenuButton<String>(
            onSelected: (v) {
              if (v == 'sync') _syncAuto();
              if (v == 'import') _importFidelity();
              if (v == 'add') _addLot();
              if (v == 'graph') _toggleGraph();
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                value: 'graph',
                child: ListTile(
                  leading: Icon(_showGraph
                      ? Icons.visibility_off_rounded
                      : Icons.visibility_rounded),
                  title: Text(_showGraph ? 'Hide graph' : 'Show graph'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              // "Sync brokerages" always offered — even with nothing synced
              // yet, it's how a first brokerage connection gets pulled in
              // right after linking, and it no-ops harmlessly otherwise.
              const PopupMenuItem(
                value: 'sync',
                child: ListTile(
                  leading: Icon(Icons.sync_rounded),
                  title: Text('Sync brokerages'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              // Hand entry always available now — a manual account (e.g. a
              // 401k Plaid can't reach) can always be added or added to,
              // alongside any synced brokerage.
              const PopupMenuItem(
                value: 'import',
                child: ListTile(
                  leading: Icon(Icons.upload_file_rounded),
                  title: Text('Import from Fidelity'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              const PopupMenuItem(
                value: 'add',
                child: ListTile(
                  leading: Icon(Icons.add_rounded),
                  title: Text('Add holding manually'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
            ],
          ),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: widget.embedded ? null : AppBar(title: const Text('Investments'), actions: _actionButtons()),
      body: widget.embedded
          ? Column(children: [Align(alignment: Alignment.centerRight, child: Row(mainAxisSize: MainAxisSize.min, children: _actionButtons())), Expanded(child: _buildBody())])
          : _buildBody(),
    );
  }

  Widget _buildBody() {
    return _loading
          ? const _InvestmentsSkeleton()
          : _error != null
              ? ErrorStateView(message: _error!, onRetry: _load)
              : _accounts.isEmpty
                  ? _EmptyState(onAdd: _addLot, onImport: _importFidelity)
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
                        children: [
                          _HeroCard(
                            value: _totalValue,
                            invested: _heroInvested,
                            investedLabel: _investedLabel,
                            gain: _heroGain,
                            gainPct: _heroGainPct,
                            gainLabel: _gainLabel,
                            periodBasisNote: _heroCaveat,
                            pricesLastUpdated: _pricesLastUpdated,
                          ),
                          const SizedBox(height: 16),
                          _RangeSelector(
                            range: _range,
                            onChanged: (r) {
                              setState(() => _range = r);
                              _load();
                            },
                          ),
                          if (_range == 'year') ...[
                            const SizedBox(height: 12),
                            _YearChipPicker(
                              years: _availableYears,
                              selected: _selectedYear,
                              onPick: (y) => setState(() => _selectedYear = y),
                            ),
                          ],
                          if (_accounts.length > 1) ...[
                            const SizedBox(height: 16),
                            _AccountPillRow(
                              accounts: _accounts,
                              selected: _selectedAccountIds,
                              onToggle: _toggleAccount,
                              onSelectAll: _selectAllAccounts,
                            ),
                          ],
                          const SizedBox(height: 16),
                          if (_showGraph && _history.length >= 2) ...[
                            _GainChart(history: _history),
                            const SizedBox(height: 16),
                            // The portfolio against the S&P 500, Dow and Nasdaq; it fetches its own data and ignores the range above.
                            MarketCompareCard(api: _api),
                            const SizedBox(height: 16),
                          ],
                          // Both cards can be relevant at once now — a
                          // synced brokerage's Auto insights (dividends,
                          // allocation, net contributions) alongside the
                          // manual accounts' short/long-term breakdown.
                          if (_haveSyncedAccounts) ...[
                            _AutoInsightsCard(insights: _insights),
                            const SizedBox(height: 16),
                          ],
                          if (_haveManualAccounts || !_haveSyncedAccounts)
                            _TermBreakdown(
                              shortGain: _totalShort,
                              longGain: _totalLong,
                              undatedGain: _totalUndated,
                            ),
                          const SizedBox(height: 24),
                          Padding(
                            padding: const EdgeInsets.only(left: 4, bottom: 8),
                            child: Text(
                              'Accounts',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: AppTheme.textMuted,
                              ),
                            ),
                          ),
                          ...List.generate(_filteredAccounts.length, (i) {
                            final a = _filteredAccounts[i];
                            final accentIndex = _accounts.indexOf(a);
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: _AccountTile(
                                account: a,
                                accent: _palette[accentIndex % _palette.length],
                                onUpdated: _load,
                                onTap: () async {
                                  final changed = await Navigator.push<bool>(
                                    context,
                                    MaterialPageRoute(
                                      builder: (_) => InvestmentDetailScreen(
                                        accountId: a['id'] as int,
                                        accountName: a['name'] as String,
                                      ),
                                    ),
                                  );
                                  if (changed == true) _load();
                                },
                              ),
                            );
                          }),
                        ],
                      ),
                    );
  }
}

List<Color> get _palette => AppTheme.chartPalette;

// ---------------------------------------------------------------------------
// Formatting helpers
// ---------------------------------------------------------------------------

String fmtMoney(num? value, {bool sign = false, String orElse = '—'}) {
  if (value == null) return orElse;
  final neg = value < 0;
  final v = value.abs();
  final whole = v.floor();
  final cents = ((v - whole) * 100).round().toString().padLeft(2, '0');
  final s = whole.toString();
  final buf = StringBuffer();
  for (int i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
    buf.write(s[i]);
  }
  final prefix = neg ? '−' : (sign ? '+' : '');
  return '$prefix\$$buf.$cents';
}

Color gainColor(num v) => v > 0
    ? AppTheme.green
    : v < 0
        ? AppTheme.red
        : AppTheme.textMuted;

/// The backend serializes timestamps as naive UTC (e.g. "2026-08-04T15:28:35"
/// — no "Z"/offset suffix), since it always writes with `datetime.utcnow()`.
/// Dart's DateTime.parse treats a suffix-less string as local time, which
/// would silently skew every "updated ... ago" display by the device's UTC
/// offset — so this always forces UTC interpretation before converting local.
DateTime? parseUtc(String? iso) {
  if (iso == null || iso.isEmpty) return null;
  final withZ = iso.endsWith('Z') || iso.contains('+') ? iso : '${iso}Z';
  return DateTime.tryParse(withZ)?.toLocal();
}

/// Short relative-time label: "just now", "5m ago", "3h ago", "yesterday",
/// or a short date once it's more than a few days old.
String fmtRelativeTime(DateTime? dt) {
  if (dt == null) return 'never';
  final diff = DateTime.now().difference(dt);
  if (diff.inSeconds < 60) return 'just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
  if (diff.inHours < 24) return '${diff.inHours}h ago';
  if (diff.inDays == 1) return 'yesterday';
  if (diff.inDays < 7) return '${diff.inDays}d ago';
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
                   'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${months[dt.month - 1]} ${dt.day}';
}

// ---------------------------------------------------------------------------
// Hero summary
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// Loading skeleton — mirrors the portfolio hero + holdings-card list shape
// while the first fetch is in flight.
// ---------------------------------------------------------------------------

class _InvestmentsSkeleton extends StatelessWidget {
  const _InvestmentsSkeleton();

  @override
  Widget build(BuildContext context) {
    return Shimmer(
      child: ListView(
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
        children: const [
          SkeletonHero(),
          SizedBox(height: 16),
          SkeletonCard(showProgressBar: false),
          SizedBox(height: 8),
          SkeletonCard(showProgressBar: false),
          SizedBox(height: 8),
          SkeletonCard(showProgressBar: false),
        ],
      ),
    );
  }
}

class _HeroCard extends StatelessWidget {
  final double value;
  final double invested;
  final String investedLabel;
  final double gain;
  final double? gainPct;
  final String gainLabel;
  final String? periodBasisNote;
  final DateTime? pricesLastUpdated;

  const _HeroCard({
    required this.value,
    required this.invested,
    required this.investedLabel,
    required this.gain,
    required this.gainPct,
    required this.gainLabel,
    required this.periodBasisNote,
    required this.pricesLastUpdated,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: AppTheme.surfaceHigh,
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.08)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                'Portfolio value',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.textMuted,
                ),
              ),
              const Spacer(),
              if (pricesLastUpdated != null)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.schedule_rounded,
                        size: 12, color: AppTheme.textFaint),
                    const SizedBox(width: 4),
                    Text(
                      'Prices ${fmtRelativeTime(pricesLastUpdated)}',
                      style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
                    ),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 8),
          TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: value),
            duration: const Duration(milliseconds: 700),
            curve: Curves.easeOutCubic,
            builder: (_, v, _) => Text(
              fmtMoney(v),
              style: const TextStyle(
                fontSize: 36,
                fontWeight: FontWeight.w600,
                height: 1.0,
              ),
            ),
          ),
          const SizedBox(height: 12),
          // Wraps: the period label can be long ("All-time (no purchase dates for YTD)") and drops to its own line.
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    gain >= 0 ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
                    size: 18,
                    color: gainColor(gain),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    gainPct == null
                        ? fmtMoney(gain, sign: true)
                        : '${fmtMoney(gain, sign: true)}  (${gainPct! >= 0 ? '+' : ''}${gainPct!.toStringAsFixed(2)}%)',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: gainColor(gain),
                    ),
                  ),
                ],
              ),
              Text(
                gainLabel,
                style: TextStyle(color: AppTheme.textMuted, fontSize: 14),
              ),
            ],
          ),
          const SizedBox(height: 16),
          _HeroStat(label: investedLabel, value: fmtMoney(invested)),
          if (periodBasisNote != null) ...[
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline_rounded,
                    size: 14, color: AppTheme.textMuted),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    periodBasisNote!,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.35,
                      color: AppTheme.textMuted,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _HeroStat extends StatelessWidget {
  final String label;
  final String value;
  const _HeroStat({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: AppTheme.text,
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Range selector
// ---------------------------------------------------------------------------

class _RangeSelector extends StatelessWidget {
  final String range;
  final ValueChanged<String> onChanged;
  const _RangeSelector({required this.range, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return SegmentedButton<String>(
      showSelectedIcon: false,
      segments: const [
        ButtonSegment(value: 'ytd', label: Text('YTD')),
        ButtonSegment(value: 'year', label: Text('Year')),
        ButtonSegment(value: 'all', label: Text('All')),
      ],
      selected: {range},
      onSelectionChanged: (s) => onChanged(s.first),
    );
  }
}

class _YearChipPicker extends StatelessWidget {
  final List<int> years;
  final int? selected;
  final ValueChanged<int> onPick;
  const _YearChipPicker({required this.years, required this.selected, required this.onPick});

  @override
  Widget build(BuildContext context) {
    if (years.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: 40,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: years.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (_, i) {
          final y = years[i];
          final sel = y == selected;
          return GestureDetector(
            onTap: () => onPick(y),
            child: Container(
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              decoration: BoxDecoration(
                color: sel ? AppTheme.brand.withValues(alpha: 0.2) : AppTheme.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                    color: sel ? AppTheme.brand : AppTheme.fg.withValues(alpha: 0.08)),
              ),
              child: Text('$y',
                  style: TextStyle(
                      color: sel ? AppTheme.brandLight : AppTheme.textMuted,
                      fontWeight: FontWeight.w600)),
            ),
          );
        },
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Account filter — which investment accounts count toward every figure
// ---------------------------------------------------------------------------

/// Inline, always-visible pills — one per account plus an "All" pill — so
/// selection happens directly on the page instead of behind a menu/sheet.
/// `selected == null` means every account counts; tapping a pill toggles
/// just that account (implicitly starting from "all" the first time).
class _AccountPillRow extends StatelessWidget {
  final List<dynamic> accounts;
  final Set<int>? selected;
  final ValueChanged<int> onToggle;
  final VoidCallback onSelectAll;
  const _AccountPillRow({
    required this.accounts,
    required this.selected,
    required this.onToggle,
    required this.onSelectAll,
  });

  @override
  Widget build(BuildContext context) {
    final allSelected = selected == null;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (int i = 0; i < accounts.length; i++)
          _AccountPill(
            label: accounts[i]['name'] as String? ?? '',
            dot: _palette[i % _palette.length],
            active: allSelected || selected!.contains(accounts[i]['id'] as int),
            onTap: () => onToggle(accounts[i]['id'] as int),
          ),
        _AllPill(active: allSelected, onTap: onSelectAll),
      ],
    );
  }
}

class _AccountPill extends StatelessWidget {
  final String label;
  final Color dot;
  final bool active;
  final VoidCallback onTap;
  const _AccountPill({
    required this.label,
    required this.dot,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: active ? AppTheme.brand.withValues(alpha: 0.16) : AppTheme.surfaceHigh,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: active ? AppTheme.brand.withValues(alpha: 0.5) : AppTheme.fg.withValues(alpha: 0.08),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
            ),
            const SizedBox(width: 8),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: active ? AppTheme.text : AppTheme.textMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AllPill extends StatelessWidget {
  final bool active;
  final VoidCallback onTap;
  const _AllPill({required this.active, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: AppTheme.text.withValues(alpha: active ? 0.1 : 0.18),
            style: BorderStyle.solid,
          ),
        ),
        child: Text(
          'All',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: AppTheme.text.withValues(alpha: active ? 0.3 : 0.65),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Value-over-time chart
// ---------------------------------------------------------------------------

class _GainChart extends StatelessWidget {
  final List<dynamic> history;
  const _GainChart({required this.history});

  @override
  Widget build(BuildContext context) {
    final spots = <FlSpot>[];
    for (int i = 0; i < history.length; i++) {
      final v = history[i]['value'];
      if (v is num) spots.add(FlSpot(i.toDouble(), v.toDouble()));
    }
    if (spots.length < 2) return const SizedBox.shrink();

    final values = spots.map((s) => s.y).toList();
    final minV = values.reduce(math.min);
    final maxV = values.reduce(math.max);
    final pad = (maxV - minV) * 0.12 + 1;
    final rising = spots.last.y >= spots.first.y;
    final line = rising ? AppTheme.green : AppTheme.red;

    return Container(
      height: 180,
      padding: const EdgeInsets.fromLTRB(8, 20, 16, 12),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07)),
      ),
      child: LineChart(
        LineChartData(
          minY: minV - pad,
          maxY: maxV + pad,
          gridData: const FlGridData(show: false),
          titlesData: const FlTitlesData(show: false),
          borderData: FlBorderData(show: false),
          lineTouchData: LineTouchData(
            touchTooltipData: LineTouchTooltipData(
              getTooltipColor: (_) => AppTheme.surfaceHigher,
              getTooltipItems: (items) => items
                  .map((it) => LineTooltipItem(
                        fmtMoney(it.y),
                        TextStyle(
                          color: AppTheme.text,
                          fontWeight: FontWeight.w600,
                        ),
                      ))
                  .toList(),
            ),
          ),
          lineBarsData: [
            LineChartBarData(
              spots: spots,
              isCurved: true,
              curveSmoothness: 0.28,
              color: line,
              barWidth: 2.5,
              dotData: const FlDotData(show: false),
              belowBarData: BarAreaData(
                show: true,
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    line.withValues(alpha: 0.28),
                    line.withValues(alpha: 0.0),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Short/long-term breakdown
// ---------------------------------------------------------------------------

class _TermBreakdown extends StatelessWidget {
  final double shortGain;
  final double longGain;
  // Gain on positions with no purchase date (everything synced from Plaid):
  // it can't be classed short/long-term, but it must not vanish either.
  final double undatedGain;
  const _TermBreakdown({required this.shortGain, required this.longGain, this.undatedGain = 0});

  @override
  Widget build(BuildContext context) {
    final total = shortGain.abs() + longGain.abs() + undatedGain.abs();
    final longFrac = total == 0 ? 0.0 : longGain.abs() / total;
    final undatedFrac = total == 0 ? 0.0 : undatedGain.abs() / total;
    final shortFrac = total == 0 ? 0.0 : shortGain.abs() / total;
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
          Row(
            children: [
              Icon(Icons.balance_rounded, size: 18, color: AppTheme.textMuted),
              const SizedBox(width: 8),
              const Text(
                'Unrealized capital gains',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
              ),
              const Spacer(),
              Text(
                'if sold today',
                style: TextStyle(color: AppTheme.textFaint, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 16),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Row(
              children: [
                if (total == 0)
                  Expanded(child: Container(height: 10, color: AppTheme.fg.withValues(alpha: 0.08)))
                else ...[
                  if (longFrac > 0)
                    Expanded(
                      flex: math.max(1, (longFrac * 1000).round()),
                      child: Container(height: 10, color: AppTheme.green),
                    ),
                  if (shortFrac > 0)
                    Expanded(
                      flex: math.max(1, (shortFrac * 1000).round()),
                      child: Container(height: 10, color: AppTheme.amber),
                    ),
                  if (undatedFrac > 0)
                    Expanded(
                      flex: math.max(1, (undatedFrac * 1000).round()),
                      child: Container(height: 10, color: AppTheme.textFaint),
                    ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _TermStat(
                  color: AppTheme.green,
                  label: 'Long-term',
                  value: longGain,
                ),
              ),
              Expanded(
                child: _TermStat(
                  color: AppTheme.amber,
                  label: 'Short-term',
                  value: shortGain,
                ),
              ),
              if (undatedGain != 0)
                Expanded(
                  child: _TermStat(
                    color: AppTheme.textFaint,
                    label: 'No purchase date',
                    value: undatedGain,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _TermStat extends StatelessWidget {
  final Color color;
  final String label;
  final double value;
  const _TermStat({required this.color, required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(4)),
        ),
        const SizedBox(width: 8),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label,
                style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
            Text(
              fmtMoney(value, sign: true),
              style: TextStyle(fontWeight: FontWeight.w600, color: gainColor(value)),
            ),
          ],
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Account tile
// ---------------------------------------------------------------------------

class _AccountTile extends StatelessWidget {
  final Map<String, dynamic> account;
  final Color accent;
  final VoidCallback onTap;
  final VoidCallback? onUpdated;
  const _AccountTile({required this.account, required this.accent, required this.onTap, this.onUpdated});

  bool get _canQuickUpdate => account['is_plaid_synced'] != true && account['lot_driven'] != true;

  Future<void> _quickUpdate(BuildContext context) async {
    final saved = await showUpdateInvestmentTotalSheet(
      context,
      accountId: account['id'] as int,
      accountName: account['name'] as String? ?? '',
      currentTotal: (account['current_value'] as num?)?.toDouble() ?? 0,
    );
    if (saved == true) onUpdated?.call();
  }

  @override
  Widget build(BuildContext context) {
    final value = (account['current_value'] as num?)?.toDouble() ?? 0;
    final gain = (account['gain'] as num?)?.toDouble() ?? 0;
    final gainPct = (account['gain_pct'] as num?)?.toDouble() ?? 0;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Ink(
          decoration: BoxDecoration(
            color: AppTheme.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07)),
          ),
          child: Row(
            children: [
              Container(
                width: 4,
                height: 58,
                margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                decoration: BoxDecoration(
                  color: accent,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        account['name'] as String? ?? '',
                        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
                      ),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              accountTypeLabel(account['type'] as String?),
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: AppTheme.textMuted,
                              ),
                            ),
                          ),
                          if (account['is_plaid_synced'] == true) ...[
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
                              decoration: BoxDecoration(
                                color: AppTheme.green.withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                'Synced',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: AppTheme.green,
                                ),
                              ),
                            ),
                          ] else if (account['lot_driven'] != true) ...[
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
                              decoration: BoxDecoration(
                                color: AppTheme.brandLight.withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                'Itemizing',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: AppTheme.brandLight,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      fmtMoney(value),
                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
                    ),
                    const SizedBox(height: 2),
                    if (account['basis_unavailable'] == true)
                      Text(
                        'Cost basis not provided',
                        style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                      )
                    else
                      Text(
                        '${fmtMoney(gain, sign: true)} (${gainPct >= 0 ? '+' : ''}${gainPct.toStringAsFixed(1)}%)',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: gainColor(gain),
                        ),
                      ),
                  ],
                ),
              ),
              if (_canQuickUpdate)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: OutlinedButton(
                    onPressed: () => _quickUpdate(context),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      side: BorderSide(color: AppTheme.fg.withValues(alpha: 0.15)),
                    ),
                    child: const Text('Update', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: Icon(Icons.chevron_right_rounded, color: AppTheme.textFaint),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Empty / error states
// ---------------------------------------------------------------------------

class _EmptyState extends StatelessWidget {
  final VoidCallback onAdd;
  final VoidCallback onImport;
  const _EmptyState({required this.onAdd, required this.onImport});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: AppTheme.brand.withValues(alpha: 0.14),
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.trending_up_rounded, size: 40, color: AppTheme.brandLight),
            ),
            const SizedBox(height: 20),
            const Text(
              'Track your investments',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Text(
              'Add a holding by hand, import a Fidelity statement, or connect a brokerage '
              'under Settings and sync — to see cost basis, live value, and gains across '
              'your 401k, Roth, HSA and brokerage. Mix and match freely; a hand-tracked '
              '401k and a synced brokerage show side by side.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppTheme.textMuted, height: 1.4),
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: onAdd,
              icon: const Icon(Icons.add_rounded),
              label: const Text('Add your first holding'),
            ),
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: onImport,
              icon: const Icon(Icons.upload_file_rounded, size: 18),
              label: const Text('Import from Fidelity'),
            ),
          ],
        ),
      ),
    );
  }
}

/// What Plaid's data can honestly support for synced accounts: income
/// (dividends/interest), money moved in, and how the portfolio is allocated.
/// Replaces the short/long-term card, which needs purchase dates that
/// brokerages don't send.
class _AutoInsightsCard extends StatelessWidget {
  final Map<String, dynamic>? insights;
  const _AutoInsightsCard({required this.insights});

  static List<Color> get _allocColors => AppTheme.chartPalette.sublist(0, 6);

  @override
  Widget build(BuildContext context) {
    final d = insights;
    final allocation = ((d?['allocation'] as List?) ?? []).cast<Map<String, dynamic>>();
    final dividendsYtd = (d?['dividends_ytd'] as num?)?.toDouble() ?? 0;
    final dividends12m = (d?['dividends_12m'] as num?)?.toDouble() ?? 0;
    final netYtd = (d?['net_contributions_ytd'] as num?)?.toDouble() ?? 0;
    final net12m = (d?['net_contributions_12m'] as num?)?.toDouble() ?? 0;
    final haveTxns = d?['have_transactions'] == true;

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
          Row(
            children: [
              Expanded(
                child: _stat('Dividends & interest', dividendsYtd, 'YTD · ${fmtMoney(dividends12m)} last 12 mo'),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _stat('Net contributions', netYtd, 'YTD · ${fmtMoney(net12m, sign: true)} last 12 mo'),
              ),
            ],
          ),
          if (!haveTxns) ...[
            const SizedBox(height: 8),
            Text(
              'Activity history appears after the next sync.',
              style: TextStyle(fontSize: 12, color: AppTheme.textFaint),
            ),
          ],
          if (allocation.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text(
              'Allocation',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppTheme.textMuted,
              ),
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Row(
                children: [
                  for (var i = 0; i < allocation.length; i++)
                    Expanded(
                      flex: math.max(1, ((allocation[i]['pct'] as num).toDouble() * 10).round()),
                      child: Container(height: 10, color: _allocColors[i % _allocColors.length]),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            for (var i = 0; i < allocation.length; i++)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: _allocColors[i % _allocColors.length],
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(child: Text(allocation[i]['label'] as String, style: const TextStyle(fontSize: 14))),
                    Text(
                      '${fmtMoney(allocation[i]['value'] as num)}  ·  ${(allocation[i]['pct'] as num).toStringAsFixed(1)}%',
                      style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _stat(String label, double value, String sub) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
        const SizedBox(height: 4),
        Text(
          fmtMoney(value, sign: value != 0),
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: value == 0 ? AppTheme.text : gainColor(value)),
        ),
        const SizedBox(height: 2),
        Text(sub, style: TextStyle(fontSize: 11, color: AppTheme.textFaint)),
      ],
    );
  }
}
