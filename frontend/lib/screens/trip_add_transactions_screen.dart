import 'dart:async';

import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/app_badge.dart';
import 'package:frontend/widgets/app_card.dart';
import 'package:frontend/widgets/skeleton.dart';

/// The trip detail screen's "+ Add transaction" picker.
///
/// * By default it lists untagged transactions on the trip's own cards from
///   3 days before the trip starts to 3 days after it ends.
/// * The search box looks across ALL dates on those cards — for a flight or
///   hotel booked a month or two before the trip.
/// * "A week earlier" / "A week later" widen the window from its current
///   edges, and stay put so they can be pressed as often as needed until
///   everything is found.
/// * Ticks persist across searches and window changes; "Add (n)" tags every
///   ticked transaction at once.
///
/// Bulk-tagging loops the existing per-transaction
/// `updateTransaction(tripId: ...)` call rather than a new bulk endpoint —
/// see trip_service.list_candidate_transactions' docstring for why.
class TripAddTransactionsScreen extends StatefulWidget {
  final int tripId;
  final String tripName;
  final DateTime tripStart;
  final DateTime tripEnd;
  // The trip's own cards — what the card chips offer.
  final List<int> tripAccountIds;

  const TripAddTransactionsScreen({
    super.key,
    required this.tripId,
    required this.tripName,
    required this.tripStart,
    required this.tripEnd,
    this.tripAccountIds = const [],
  });

  @override
  State<TripAddTransactionsScreen> createState() => _TripAddTransactionsScreenState();
}

const _kDefaultMarginDays = 3;
const _kStepDays = 7;
const _kMonths = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

DateTime _dayUtc(DateTime d) => DateTime.utc(d.year, d.month, d.day);
String _fmtDay(DateTime d) => '${_kMonths[d.month - 1]} ${d.day}, ${d.year}';
String _iso(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

class _TripAddTransactionsScreenState extends State<TripAddTransactionsScreen> {
  final _api = ApiService();
  final _searchCtrl = TextEditingController();
  Timer? _debounce;

  late DateTime _from;
  late DateTime _to;
  List<Map<String, dynamic>> _candidates = [];
  // The trip's cards (id + name) and which are currently EXCLUDED from the
  // list. Session-only: it only matters while picking.
  List<Map<String, dynamic>> _tripCards = [];
  final Set<int> _excludedCards = {};
  // Selection outlives any one list — a ticked flight stays ticked while you
  // search for the hotel, or widen the window.
  final Map<int, Map<String, dynamic>> _selected = {};
  bool _loading = true;
  bool _saving = false;
  String? _error;

  String get _query => _searchCtrl.text.trim();
  bool get _searching => _query.isNotEmpty;

  @override
  void initState() {
    super.initState();
    // Calendar-day arithmetic in UTC: adding/subtracting Durations on local
    // DateTimes drifts by an hour across a daylight-saving change and can land
    // on the wrong day.
    _loadCards();
    _from = _dayUtc(widget.tripStart).subtract(const Duration(days: _kDefaultMarginDays));
    _to = _dayUtc(widget.tripEnd).add(const Duration(days: _kDefaultMarginDays));
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadCards() async {
    try {
      final accounts = await _api.getAccounts();
      if (!mounted) return;
      setState(() {
        _tripCards = accounts
            .where((a) => widget.tripAccountIds.contains(a['id'] as int))
            .cast<Map<String, dynamic>>()
            .toList();
      });
    } catch (_) {
      // Chips are a convenience; the list works without them.
    }
  }

  /// null = every one of the trip's cards (the common case); otherwise just
  /// the included ones. Never empty — the last included card can't be dropped.
  List<int>? get _cardFilter {
    if (_excludedCards.isEmpty) return null;
    return _tripCards.map((c) => c['id'] as int).where((id) => !_excludedCards.contains(id)).toList();
  }

  void _toggleCard(int id) {
    final included = _tripCards.map((c) => c['id'] as int).where((i) => !_excludedCards.contains(i)).toSet();
    if (included.contains(id) && included.length == 1) return;
    setState(() {
      if (!_excludedCards.remove(id)) _excludedCards.add(id);
    });
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final cards = _cardFilter;
      final candidates = _searching
          ? await _api.getTripCandidateTransactions(widget.tripId, search: _query, accountIds: cards)
          : await _api.getTripCandidateTransactions(widget.tripId,
              start: _iso(_from), end: _iso(_to), accountIds: cards);
      if (!mounted) return;
      setState(() {
        _candidates = candidates.cast<Map<String, dynamic>>();
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'Could not load transactions. Check your connection.';
        _loading = false;
      });
    }
  }

  void _onSearchChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), _load);
    setState(() {}); // switches the header/buttons immediately
  }

  void _clearSearch() {
    _searchCtrl.clear();
    _load();
  }

  /// Widen the window by a week on one side, from its CURRENT edge — so
  /// repeated presses keep walking further out.
  void _extendEarlier() {
    setState(() => _from = _from.subtract(const Duration(days: _kStepDays)));
    _load();
  }

  void _extendLater() {
    setState(() => _to = _to.add(const Duration(days: _kStepDays)));
    _load();
  }

  void _toggle(Map<String, dynamic> txn) {
    final id = txn['id'] as int;
    setState(() {
      if (_selected.remove(id) == null) _selected[id] = txn;
    });
  }

  Future<void> _confirm() async {
    if (_selected.isEmpty || _saving) return;
    setState(() => _saving = true);
    try {
      await Future.wait(_selected.keys
          .map((id) => _api.updateTransaction(id, tripId: widget.tripId)));
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not add all transactions. Check your connection.')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('Add to ${widget.tripName}'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Center(
              child: FilledButton(
                onPressed: (_selected.isEmpty || _saving) ? null : _confirm,
                // The app's FilledButtonThemeData sets minimumSize:
                // Size.fromHeight(54) for full-width form buttons (Update
                // password, Create trip, etc. — each alone in a Column).
                // Size.fromHeight resolves to Size(double.infinity, 54), so
                // inheriting it unchanged here — inside an AppBar actions
                // Row instead of a Column — makes this button try to fill
                // all available width and squeeze the title out entirely.
                style: FilledButton.styleFrom(
                  minimumSize: const Size(64, 36),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                child: _saving
                    ? SizedBox(
                        height: 16,
                        width: 16,
                        child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.onBrand),
                      )
                    : Text('Add (${_selected.length})'),
              ),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: TextField(
                controller: _searchCtrl,
                onChanged: _onSearchChanged,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  hintText: 'Search a flight, hotel, merchant…',
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: _searching
                      ? IconButton(icon: const Icon(Icons.close_rounded), onPressed: _clearSearch)
                      : null,
                ),
              ),
            ),
            Expanded(child: _buildList()),
          ],
        ),
      ),
    );
  }

  Widget _buildList() {
    if (_loading) return const SkeletonListGroup(count: 5, padding: EdgeInsets.all(16));
    if (_error != null) {
      return Center(child: Text(_error!, style: TextStyle(color: AppTheme.red)));
    }
    final note = _searching
        ? 'Searching every date on this trip\'s cards for "$_query".'
        : 'Showing ${_fmtDay(_from)} – ${_fmtDay(_to)} — the trip dates ±$_kDefaultMarginDays days, '
            'widened as you add weeks. Untagged transactions on this trip\'s cards only.';
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        children: [
          Text(note, style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
          const SizedBox(height: 12),
          // Pick which of the trip's cards to browse. Applies to the window AND
          // to search, and to the week buttons below.
          if (_tripCards.length > 1) ...[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final c in _tripCards)
                  AppChip(
                    label: c['name'] as String,
                    icon: Icons.credit_card_rounded,
                    active: !_excludedCards.contains(c['id'] as int),
                    onTap: () => _toggleCard(c['id'] as int),
                  ),
              ],
            ),
            const SizedBox(height: 12),
          ],
          // Window controls: kept on screen (not one-shot) so they can be
          // pressed repeatedly to keep pulling in more of the surrounding weeks.
          if (!_searching) ...[
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _extendEarlier,
                    icon: const Icon(Icons.keyboard_double_arrow_left_rounded, size: 18),
                    label: Text('A week earlier\n(from ${_kMonths[_from.subtract(const Duration(days: _kStepDays)).month - 1]} '
                        '${_from.subtract(const Duration(days: _kStepDays)).day})',
                        textAlign: TextAlign.center, style: const TextStyle(fontSize: 12)),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _extendLater,
                    icon: const Icon(Icons.keyboard_double_arrow_right_rounded, size: 18),
                    label: Text('A week later\n(to ${_kMonths[_to.add(const Duration(days: _kStepDays)).month - 1]} '
                        '${_to.add(const Duration(days: _kStepDays)).day})',
                        textAlign: TextAlign.center, style: const TextStyle(fontSize: 12)),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
          ],
          if (_selected.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                '${_selected.length} selected — kept while you search or widen the window.',
                style: TextStyle(fontSize: 12, color: AppTheme.brandLight),
              ),
            ),
          if (_candidates.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Text(
                _searching
                    ? 'No untagged transactions on this trip\'s cards match "$_query".'
                    : 'No untagged transactions in this window. Try a week earlier or later, '
                        'or search for a specific one.',
                style: TextStyle(color: AppTheme.textFaint),
              ),
            )
          else
            for (final txn in _candidates)
              _CandidateRow(
                txn: txn,
                selected: _selected.containsKey(txn['id'] as int),
                onTap: () => _toggle(txn),
              ),
        ],
      ),
    );
  }
}

class _CandidateRow extends StatelessWidget {
  final Map<String, dynamic> txn;
  final bool selected;
  final VoidCallback onTap;

  const _CandidateRow({required this.txn, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final amount = (txn['amount'] as num).toDouble();
    final isExpense = txn['kind'] == 'expense';
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: AppCard(
        onTap: onTap,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        child: Row(
          children: [
            Checkbox(value: selected, onChanged: (_) => onTap()),
            const SizedBox(width: 4),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(txn['description'] as String,
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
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
          ],
        ),
      ),
    );
  }
}
