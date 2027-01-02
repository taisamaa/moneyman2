import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:frontend/core/category_icons.dart';
import 'package:frontend/widgets/carefree_tag.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/add_credit_card_screen.dart';
import 'package:frontend/screens/add_transaction_screen.dart';
import 'package:frontend/screens/add_trip_screen.dart';
import 'package:frontend/screens/category_details_screen.dart';
import 'package:frontend/screens/plaid_categories_screen.dart';
import 'package:frontend/screens/investments_screen.dart' show fmtMoney;
import 'package:frontend/core/spend_total.dart';
import 'package:frontend/widgets/shared_expense_section.dart';
import 'package:frontend/widgets/spread_section.dart';
import 'package:frontend/core/data_signal.dart';
import 'package:frontend/core/shell_nav.dart';
import 'package:frontend/screens/accounts_sync_screen.dart';
import 'package:frontend/screens/transaction_search_screen.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/add_row_button.dart';
import 'package:frontend/widgets/kind_tabs.dart';
import 'package:frontend/widgets/card_payments_section.dart';
import 'package:frontend/widgets/rename_rule_sheet.dart';
import 'package:frontend/widgets/app_badge.dart';
import 'package:frontend/widgets/app_notice.dart';
import 'package:frontend/widgets/app_card.dart';
import 'package:frontend/widgets/empty_state.dart';
import 'package:frontend/widgets/nav_drawer.dart';
import 'package:frontend/widgets/section_header.dart';
import 'package:frontend/widgets/skeleton.dart';
import 'package:frontend/core/error_text.dart';

Color _hexColor(String? hex, {Color? fallback}) {
  fallback ??= AppTheme.brand;
  if (hex == null || hex.isEmpty) return fallback;
  var h = hex.replaceFirst('#', '');
  if (h.length == 6) h = 'FF$h';
  final v = int.tryParse(h, radix: 16);
  return v == null ? fallback : Color(v);
}

const _kRanges = ['month', 'year', 'all'];
const _kRangeLabels = {
  'month': 'Month',
  'year': 'Year',
  'all': 'All',
};

// The earliest month selectable in the "Month" range — user's explicit
// floor, no need to page back further than the app's real usage history.
final kEarliestSelectableMonth = DateTime(2026, 1, 1);

const _kBookingTypeLabels = {
  'flight': 'Flight',
  'train': 'Train',
  'car_rental': 'Car rental',
  'lodging': 'Hotel',
};

const _kDismissedBookingsPrefsKey = 'dismissed_trip_booking_txn_ids';

const _kMonthNames = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December',
];

(DateTime?, DateTime?) _rangeDates(String range, {DateTime? month}) {
  final now = DateTime.now();
  switch (range) {
    case 'month':
      final m = month ?? DateTime(now.year, now.month, 1);
      return (m, DateTime(m.year, m.month + 1, 0));
    case 'year':
      return (DateTime(now.year, 1, 1), null);
    default:
      return (null, null);
  }
}

String _iso(DateTime dt) =>
    '${dt.year.toString().padLeft(4, '0')}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';

/// Portfolio-style expense/income dashboard: a net cash-flow strip reconciles
/// the two, but Spending and Income are otherwise fully separate views (own
/// hero, own category breakdown, own list) per explicit design — see
/// [[expense_income_tracking_feature]] memory for why.
class ExpensesScreen extends StatefulWidget {
  const ExpensesScreen({super.key});

  @override
  State<ExpensesScreen> createState() => _ExpensesScreenState();
}

class _ExpensesScreenState extends State<ExpensesScreen> {
  // The Add transaction button slides away while the list is scrolled down, so it never sits over the row you are reading, and returns on scrolling up.
  final _api = ApiService();

  // Since v0.13.0 there is no Manual/Auto mode on this screen. Every spending account is listed together (the account chips filter them);
  // each bank-linked account is switched between Synced and By hand in Settings -> Accounts & syncing. These come from the accounts on each load.
  bool _hasSynced = false; // a linked account is syncing right now (shows Sync now and Auto-categorize)
  List<dynamic> _pausedAccounts = []; // linked accounts switched to By hand (a banner says syncing is off for them)
  String _kind = 'expense'; // 'expense' (Spending) | 'income' | 'credit' | 'hysa'
  // Inside the HYSA tab: 'from' (HYSA -> checking) or 'to' (checking -> HYSA).
  String _hysaDir = 'from';

  /// The transaction kind the backend filters on for the active tab.
  // Inside the Uncategorized tab: 'review' (lines the app couldn't place) or 'hidden' (card payments hidden by design).
  String _uncatView = 'review';

  String get _apiKind => switch (_kind) {
        'hysa' => 'hysa_$_hysaDir',
        'uncategorized' => _uncatView == 'hidden' ? 'billpay' : 'uncategorized',
        _ => _kind,
      };
  String _range = 'month';
  DateTime _selectedMonth = () {
    final now = DateTime.now();
    final thisMonth = DateTime(now.year, now.month, 1);
    return thisMonth.isBefore(kEarliestSelectableMonth) ? kEarliestSelectableMonth : thisMonth;
  }();
  bool _loading = true;
  String? _error;

  void _shiftMonth(int delta) {
    final next = DateTime(_selectedMonth.year, _selectedMonth.month + delta, 1);
    if (next.isBefore(kEarliestSelectableMonth)) return;
    setState(() => _selectedMonth = next);
    _load();
  }

  List<dynamic> _categories = [];
  List<dynamic> _creditCards = [];
  List<dynamic> _plaidAccounts = [];
  List<dynamic> _trips = [];
  List<dynamic> _carefreeFunds = []; // the ledger's Carefree funds
  Map<String, dynamic>? _summary;
  List<dynamic> _transactions = [];
  bool _syncing = false;

  // Booking-detected-a-trip prompt (see core/trip_detection.py). Dismissals
  // are local-only, UI state — no backend column, same rationale as
  // LockService's use of local storage for lock-only preferences.
  Set<int> _dismissedBookingIds = {};

  // Category multi-select filter, kept separately per kind (matches the
  // `_AccountPillRow` pattern on Investments: null = every category counts).
  Set<int>? _selectedExpenseCategoryIds;
  Set<int>? _selectedIncomeCategoryIds;

  // Card/account filter: chips to include or exclude each account from every
  // figure and list on this tab (Auto or Manual — whichever accounts are in
  // scope). Kept as the EXCLUDED set, persisted per mode on this device, so a
  // newly connected card is included by default rather than silently hidden.
  List<dynamic> _scopeAccounts = [];
  Set<int> _excludedAccountIds = {};
  bool _excludedLoaded = false;

  static const _excludedKey = 'expenses_excluded_accounts_v2';

  Future<void> _loadExcludedAccounts() async {
    if (_excludedLoaded) return;
    final prefs = await SharedPreferences.getInstance();
    _excludedAccountIds = (prefs.getStringList(_excludedKey) ?? [])
        .map(int.tryParse)
        .whereType<int>()
        .toSet();
    _excludedLoaded = true;
  }

  Future<void> _saveExcludedAccounts() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_excludedKey, _excludedAccountIds.map((i) => '$i').toList());
  }

  /// Toggle one account in/out. Refuses to drop the last included one —
  /// there's always at least one account feeding the screen.
  void _toggleAccount(int id) {
    final included = _scopeAccounts.map((a) => a['id'] as int).where((i) => !_excludedAccountIds.contains(i)).toSet();
    if (included.contains(id) && included.length == 1) return;
    setState(() {
      if (!_excludedAccountIds.remove(id)) _excludedAccountIds.add(id);
    });
    _saveExcludedAccounts();
    _load();
  }

  void _selectAllAccounts() {
    if (_excludedAccountIds.isEmpty) return;
    setState(() => _excludedAccountIds = {});
    _saveExcludedAccounts();
    _load();
  }

  Set<int>? get _selectedCategoryIds =>
      _kind == 'expense' ? _selectedExpenseCategoryIds : _selectedIncomeCategoryIds;

  set _selectedCategoryIds(Set<int>? v) {
    if (_kind == 'expense') {
      _selectedExpenseCategoryIds = v;
    } else {
      _selectedIncomeCategoryIds = v;
    }
  }

  /// Spending, plus each other view the ledger has ever had a line for. An older server says nothing, so it gets them all.
  List<KindTabSpec> get _tabs {
    final present = (_summary?['kinds_present'] as List<dynamic>?)?.toSet();
    final unknown = _summary != null && present == null;
    bool has(String view, List<String> kinds) => unknown || _kind == view || (present != null && kinds.any(present.contains));
    return [
      KindTabSpec(value: 'expense', label: 'Spending', accent: AppTheme.text),
      if (has('income', ['income'])) KindTabSpec(value: 'income', label: 'Income', accent: AppTheme.green),
      if (has('credit', ['credit'])) KindTabSpec(value: 'credit', label: 'Credits', accent: _kCreditColor),
      if (has('hysa', ['hysa_from', 'hysa_to'])) KindTabSpec(value: 'hysa', label: 'HYSA', accent: _kHysaColor),
      if (has('uncategorized', ['uncategorized', 'billpay']))
        KindTabSpec(
          value: 'uncategorized',
          label: 'Uncategorized',
          accent: _kUncategorizedColor,
          badge: (_summary?['uncategorized_count'] as num?)?.toInt() ?? 0,
        ),
    ];
  }

  List<dynamic> get _kindCategories => _categories.where((c) => c['kind'] == _kind).toList();

  // Lookup used to attach a category's icon/color to rows that only carry a
  // `category_id` (e.g. transactions, breakdown rows) — those endpoints
  // don't echo icon/color back per-row, so it's resolved client-side against
  // the already-fetched category list.
  Map<int, dynamic> get _categoriesById => {
        for (final c in _categories)
          if (c['id'] != null) c['id'] as int: c,
      };

  @override
  void initState() {
    super.initState();
    _loadDismissedBookingIds();
    _takeReviewRequest();
    _load();
    DataSignal.transactions.addListener(_onTransactionsChanged);
    ShellNav.reviewUncategorized.addListener(_onReviewRequest);
  }

  /// The Dashboard counts undecided lines from all time, so the list it opens does too.
  bool _takeReviewRequest() {
    if (!ShellNav.reviewUncategorized.value) return false;
    _kind = 'uncategorized';
    _uncatView = 'review';
    _range = 'all';
    ShellNav.reviewUncategorized.value = false;
    return true;
  }

  void _onReviewRequest() {
    if (mounted && _takeReviewRequest()) _load();
  }

  @override
  void dispose() {
    DataSignal.transactions.removeListener(_onTransactionsChanged);
    ShellNav.reviewUncategorized.removeListener(_onReviewRequest);
    super.dispose();
  }

  /// Transactions changed (a saved edit, tidied names, an import): refresh in place, keeping the member's place in the list.
  void _onTransactionsChanged() {
    if (mounted) _load(quiet: true);
  }

  Future<void> _loadDismissedBookingIds() async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getStringList(_kDismissedBookingsPrefsKey) ?? [];
    if (!mounted) return;
    setState(() => _dismissedBookingIds = stored.map(int.parse).toSet());
  }

  Future<void> _dismissBooking(int transactionId) async {
    setState(() => _dismissedBookingIds = {..._dismissedBookingIds, transactionId});
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      _kDismissedBookingsPrefsKey,
      _dismissedBookingIds.map((id) => id.toString()).toList(),
    );
  }

  // First untagged transaction with a detected booking type, if any —
  // powers a single dismissible banner rather than one per match.
  Map<String, dynamic>? get _bookingPrompt {
    for (final t in _transactions) {
      if (t['trip_id'] != null) continue;
      if (t['booking_hint'] == null) continue;
      if (_dismissedBookingIds.contains(t['id'] as int)) continue;
      return t as Map<String, dynamic>;
    }
    return null;
  }

  Future<void> _createTripFromBooking(Map<String, dynamic> txn) async {
    final hint = txn['booking_hint'] as String;
    final created = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => AddTripScreen(
          prefillName: '${_kBookingTypeLabels[hint] ?? 'Trip'} — ${txn['description']}',
          prefillStartDate: DateTime.parse(txn['date'] as String),
        ),
      ),
    );
    if (created == true) _load();
  }

  /// Drill in from the BY CATEGORY / BY SOURCE card into a focused, page-able
  /// view for the currently active range — Month keeps its own page (this
  /// exact month); Year and All both open on the current year, since a
  /// swipeable single-year-at-a-time view is what "page by year" means (All
  /// has no single period of its own to start from).
  Future<void> _openDetails() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => CategoryDetailsScreen(
          periodType: _range == 'month' ? 'month' : 'year',
          initialDate: _range == 'month' ? _selectedMonth : DateTime.now(),
          kind: _kind,
          categories: _kindCategories,
          initialSelectedCategoryIds: _selectedCategoryIds,
        ),
      ),
    );
  }

  int _loads = 0;
  // Keeps the card payments section's figures when a line above it appears or disappears.
  final _cardPaymentsKey = GlobalKey();

  /// [quiet] keeps the list on screen while it refreshes. The spinner replaces the list and so sends the member back to the top,
  /// wrong for something they did far down it.
  Future<void> _load({bool quiet = false}) async {
    setState(() {
      _loads++;
      _loading = !quiet;
      _error = null;
    });
    try {
      final (start, end) = _rangeDates(_range, month: _selectedMonth);
      // Credits and HYSA moves are never categorized, so a category filter must not apply to them.
      final selected = (_kind == 'expense' || _kind == 'income') ? _selectedCategoryIds : null;
      final accounts = await _api.getAccounts();
      final plaidAccounts = accounts.where((a) => a['is_plaid_linked'] == true).toList();
      // Spending accounts: hand-kept ones and bank-linked ones, together. Investment accounts and synced brokerage cash never hold expenses.
      final scopedIds = accounts
          .where((a) => a['is_investment'] != true && (a['is_plaid_linked'] == true || a['is_plaid_synced'] != true))
          .map((a) => a['id'] as int)
          .toList();
      final hasSynced = plaidAccounts.any((a) => a['is_actively_synced'] == true);
      final paused = plaidAccounts.where((a) => a['sync_enabled'] == false).toList();
      await _loadExcludedAccounts();
      // The accounts the filter chips list.
      final scopeAccounts = accounts.where((a) => scopedIds.contains(a['id'] as int)).toList();
      final effectiveIds = scopedIds.where((id) => !_excludedAccountIds.contains(id)).toList();

      // No accounts at all — skip the network round trip and just show empty, rather than relying on the backend's "empty list = no
      // filter" semantics, which would wrongly show everything.
      if (effectiveIds.isEmpty) {
        if (!mounted) return;
        setState(() {
          _scopeAccounts = scopeAccounts;
          _categories = [];
          _summary = null;
          _transactions = [];
          _creditCards = accounts.where((a) => a['is_liability'] == true).toList();
          _plaidAccounts = plaidAccounts;
          _hasSynced = hasSynced;
          _pausedAccounts = paused;
          _loading = false;
        });
        return;
      }

      final results = await Future.wait([
        _api.getCategories(),
        _api.getExpenseSummary(
          start: start == null ? null : _iso(start),
          end: end == null ? null : _iso(end),
          categoryIds: selected?.toList(),
          accountIds: effectiveIds,
        ),
        _api.getTransactions(
          kind: _apiKind,
          start: start == null ? null : _iso(start),
          end: end == null ? null : _iso(end),
          categoryIds: selected?.toList(),
          accountIds: effectiveIds,
        ),
        _api.getTrips(),
      ]);
      List<dynamic> carefree = [];
      try {
        carefree = await _api.getCarefreeFunds();
      } catch (_) {} // an extra: the list still loads without it
      if (!mounted) return;
      setState(() {
        _scopeAccounts = scopeAccounts;
        _categories = results[0] as List<dynamic>;
        _summary = results[1] as Map<String, dynamic>;
        _transactions = results[2] as List<dynamic>;
        _trips = results[3] as List<dynamic>;
        _carefreeFunds = carefree;
        _creditCards = accounts.where((a) => a['is_liability'] == true).toList();
        _plaidAccounts = plaidAccounts;
        _hasSynced = hasSynced;
        _pausedAccounts = paused;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load expenses.';
      });
    }
  }

  Future<void> _syncAllPlaid() async {
    if (_syncing) return;
    setState(() => _syncing = true);
    try {
      final items = await _api.getPlaidItems();
      var totalAdded = 0;
      for (final item in items) {
        if (item['status'] != 'active') continue;
        final result = await _api.syncPlaidItem(item['id'] as int);
        totalAdded += (result['added'] as int? ?? 0);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Synced: $totalAdded new transaction${totalAdded == 1 ? '' : 's'}.')),
      );
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Sync failed: ${errorText(e)}')),
        );
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _deletePlaidAccount(Map<String, dynamic> account) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Delete account?'),
        content: Text(
          'This permanently removes "${account['name']}" and all its synced '
          'transactions. Disconnecting the bank instead keeps this history — '
          'see Settings → Connected accounts.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await _api.deleteAccount(account['id'] as int);
      _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not delete: ${errorText(e)}')),
        );
      }
    }
  }

  // Credits have no server-side breakdown (they're never categorized, same
  // as billpay) — only expense/income have a category_by breakdown key.
  List<dynamic> get _breakdown => (_kind != 'expense' && _kind != 'income')
      ? const []
      : (_summary?[_kind == 'expense' ? 'expense_by_category' : 'income_by_category'] as List?) ?? [];

  // Summed from the already-fetched (and already category-filtered)
  // transaction list rather than the breakdown, so it's correct for every
  // kind including 'credit', which has no breakdown to sum.
  double get _heroTotal => heroTotalFor(_apiKind, _summary, _transactions);

  int get _uncategorizedCount =>
      _transactions.where((t) => t['category_id'] == null).length;

  void _toggleCategory(int id) {
    final allIds = _kindCategories.map((c) => c['id'] as int).toSet();
    final current = {...(_selectedCategoryIds ?? allIds)};
    if (current.contains(id)) {
      if (current.length == 1) return;
      current.remove(id);
    } else {
      current.add(id);
    }
    final normalized =
        current.length >= allIds.length && allIds.every(current.contains) ? null : current;
    setState(() => _selectedCategoryIds = normalized);
    _load();
  }

  void _selectAllCategories() {
    if (_selectedCategoryIds == null) return;
    setState(() => _selectedCategoryIds = null);
    _load();
  }

  Future<void> _openAddTransaction() async {
    // Manual entry only ever creates an expense or income — "credit" is an
    // import-only classification (an ambiguous card credit), never
    // something logged by hand — so default to expense from that tab.
    final initialKind = (_kind == 'expense' || _kind == 'income') ? _kind : 'expense';
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => AddTransactionScreen(initialKind: initialKind)),
    );
    if (changed == true) _load();
  }

  Future<void> _openAddCreditCard() async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => const AddCreditCardScreen()),
    );
    if (changed == true) _load();
  }

  Future<void> _openAccountsSync() async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => const AccountsSyncScreen()));
    if (mounted) _load();
  }

  Future<void> _openAutoCategorize() async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => const PlaidCategoriesScreen()),
    );
    if (changed == true) _load();
  }

  Future<void> _openSearch() async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => const TransactionSearchScreen()),
    );
    if (changed == true) _load();
  }

  Future<void> _openCorrection(Map<String, dynamic> txn) async {
    var sharedTouched = false;
    final changed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true, // a full-height sheet stops below the status bar
      builder: (_) => _CategorySheet(
        transaction: txn,
        categories: _categories,
        trips: _trips,
        carefreeFunds: _carefreeFunds,
        onCarefree: (fundId) async {
          await _api.updateTransaction(txn['id'] as int, carefreeFundId: fundId, clearCarefree: fundId == null);
          // Taking it out of a fund may tip the fund below zero: say so right away.
          if (fundId != null && mounted) await warnIfCarefreeOver(context, _api, fundId);
        },
        onSharedChanged: () => sharedTouched = true,
        onSave: (kind, categoryId, description, tripId, clearTrip, clearCategory) async {
          await _api.updateTransaction(
            txn['id'] as int,
            kind: kind,
            categoryId: categoryId,
            description: description,
            tripId: tripId,
            clearTrip: clearTrip,
            clearCategory: clearCategory,
          );
        },
        onDelete: () async {
          await _api.deleteTransactions([txn['id'] as int]);
        },
      ),
    );
    if (changed == true || sharedTouched) _load(quiet: true); // the member stays where they were in the list
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        // Opens the shell's drawer (Trips, Recurring, Budgets, Import
        // statement, and the rest) — a wide browser window has no drawer, it reaches the same
        // destinations from the top bar's account menu instead.
        leading: NavDrawerScope.maybeOf(context) == null
            ? null
            : IconButton(
                tooltip: 'Menu',
                icon: const Icon(Icons.menu_rounded),
                onPressed: () => NavDrawerScope.maybeOf(context)?.call(),
              ),
        title: const Text('Expenses'),
        actions: [
          IconButton(
            key: const ValueKey('add-transaction'),
            tooltip: 'Add transaction',
            onPressed: _openAddTransaction,
            icon: const Icon(Icons.add_rounded),
          ),
          IconButton(
            tooltip: 'Search transactions',
            onPressed: _openSearch,
            icon: const Icon(Icons.search_rounded),
          ),
          // Sync now only when a linked account is syncing.
          if (_hasSynced)
            IconButton(
              tooltip: 'Sync now',
              onPressed: _syncing ? null : _syncAllPlaid,
              icon: _syncing
                  ? const SizedBox(
                      width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.sync_rounded),
            ),
        ],
      ),
      body: _loading
          ? const _ExpensesSkeleton()
          : _error != null
              ? ErrorStateView(message: _error!, onRetry: _load)
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
                    children: [
                      for (final a in _pausedAccounts) _PausedAccountBanner(name: a['name'] as String, onOpen: _openAccountsSync),
                      if (_bookingPrompt != null) ...[
                        const SizedBox(height: 16),
                        _BookingBanner(
                          txn: _bookingPrompt!,
                          onCreateTrip: () => _createTripFromBooking(_bookingPrompt!),
                          onDismiss: () => _dismissBooking(_bookingPrompt!['id'] as int),
                        ),
                      ],
                      if (_scopeAccounts.length > 1) ...[
                        const SizedBox(height: 16),
                        _AccountFilterRow(
                          accounts: _scopeAccounts,
                          excluded: _excludedAccountIds,
                          onToggle: _toggleAccount,
                          onSelectAll: _selectAllAccounts,
                        ),
                      ],
                      const SizedBox(height: 16),
                      _NetStrip(summary: _summary),
                      if (_tabs.length > 1) ...[
                        const SizedBox(height: 16),
                        KindTabs(
                          // A new set of tabs needs a new controller.
                          key: ValueKey(_tabs.map((t) => t.value).join(',')),
                          kind: _kind,
                          tabs: _tabs,
                          onChanged: (k) {
                            setState(() => _kind = k);
                            _load();
                          },
                        ),
                      ],
                      // The Uncategorized tab can sit off the edge of a phone-width tab bar, so lines waiting for a decision
                      // are also flagged right here, with a way straight in.
                      if (_kind != 'uncategorized' && ((_summary?['uncategorized_count'] as num?)?.toInt() ?? 0) > 0) ...[
                        const SizedBox(height: 8),
                        _NeedsDecisionBanner(
                          count: (_summary?['uncategorized_count'] as num).toInt(),
                          onReview: () {
                            setState(() {
                              _kind = 'uncategorized';
                              _uncatView = 'review';
                            });
                            _load();
                          },
                        ),
                      ],
                      if (_kind == 'hysa') ...[
                        const SizedBox(height: 8),
                        SubSegments(
                          leftLabel: 'From HYSA',
                          leftValue: fmtMoney((_summary?['hysa_from'] as num?)?.toDouble() ?? 0),
                          rightLabel: 'To HYSA',
                          rightValue: fmtMoney((_summary?['hysa_to'] as num?)?.toDouble() ?? 0),
                          rightSelected: _hysaDir == 'to',
                          onChanged: (right) {
                            setState(() => _hysaDir = right ? 'to' : 'from');
                            _load();
                          },
                        ),
                      ],
                      if (_kind == 'uncategorized') ...[
                        const SizedBox(height: 8),
                        SubSegments(
                          leftLabel: 'To sort',
                          leftValue: '${(_summary?['uncategorized_count'] as num?)?.toInt() ?? 0} lines',
                          rightLabel: 'Hidden payments',
                          rightValue: '${(_summary?['hidden_payments_count'] as num?)?.toInt() ?? 0} lines',
                          rightSelected: _uncatView == 'hidden',
                          onChanged: (right) {
                            setState(() => _uncatView = right ? 'hidden' : 'review');
                            _load();
                          },
                        ),
                        Padding(
                          padding: const EdgeInsets.only(top: 8, left: 4, right: 4),
                          child: Text(
                            _uncatView == 'hidden'
                                ? 'Card payments are hidden from spending and income on purpose. Tap one to treat it as something else.'
                                : "Lines the app couldn't place (ATM withdrawals, unrecognised transfers). They're not in any total until you tap one and choose what it is.",
                            style: TextStyle(fontSize: 12, height: 1.35, color: AppTheme.textMuted),
                          ),
                        ),
                      ],
                      const SizedBox(height: 16),
                      _Hero(kind: _apiKind, total: _heroTotal),
                      const SizedBox(height: 16),
                      _RangeSelector(range: _range, onChanged: (r) {
                        setState(() => _range = r);
                        _load();
                      }),
                      if (_range == 'month') ...[
                        const SizedBox(height: 8),
                        _MonthPicker(
                          month: _selectedMonth,
                          canGoBack: _selectedMonth.isAfter(kEarliestSelectableMonth),
                          onShift: _shiftMonth,
                        ),
                      ],
                      if (_kindCategories.length > 1) ...[
                        const SizedBox(height: 16),
                        _CategoryPillRow(
                          categories: _kindCategories,
                          selected: _selectedCategoryIds,
                          onToggle: _toggleCategory,
                          onSelectAll: _selectAllCategories,
                        ),
                      ],
                      if (_kind == 'expense' && _uncategorizedCount > 0) ...[
                        const SizedBox(height: 16),
                        _UncategorizedBanner(
                          count: _uncategorizedCount,
                          // Plaid transactions: map Plaid's own categories onto
                          // yours in one go instead of one by one.
                          onAutoCategorize: _hasSynced ? _openAutoCategorize : null,
                        ),
                      ],
                      if (_breakdown.isNotEmpty) ...[
                        const SizedBox(height: 16),
                        _BreakdownCard(
                          kind: _kind,
                          breakdown: _breakdown,
                          categoriesById: _categoriesById,
                          onTap: _openDetails,
                        ),
                      ],
                      const SizedBox(height: 24),
                      ..._buildTransactionList(),
                      const SizedBox(height: 28),
                      _CreditCardsSection(cards: _creditCards.where((c) => c['is_plaid_linked'] != true).toList(), onAddCard: _openAddCreditCard),
                      // Rebuilt with every reload of the screen, so a change made above is reflected.
                      CardPaymentsSection(key: _cardPaymentsKey, revision: _loads, api: _api, onChanged: () => _load(quiet: true)),
                      if (_plaidAccounts.isNotEmpty) ...[
                        const SizedBox(height: 20),
                        _ConnectedAccountsSummary(
                          accounts: _plaidAccounts,
                          onDelete: _deletePlaidAccount,
                        ),
                      ],
                    ],
                  ),
                ),
    );
  }

  List<Widget> _buildTransactionList() {
    if (_transactions.isEmpty) {
      return [
        Padding(
          padding: EdgeInsets.symmetric(vertical: 40),
          child: Center(
            child: Text('No transactions in this range.',
                style: TextStyle(color: AppTheme.textFaint)),
          ),
        ),
      ];
    }
    final widgets = <Widget>[];
    String? lastDate;
    for (final t in _transactions) {
      final d = t['date'] as String?;
      if (d != lastDate) {
        widgets.add(Padding(
          padding: const EdgeInsets.only(left: 4, top: 12, bottom: 8),
          child: Text(
            d ?? '',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: AppTheme.textFaint,
            ),
          ),
        ));
        lastDate = d;
      }
      final map = t as Map<String, dynamic>;
      final cat = _categoriesById[map['category_id'] as int?];
      widgets.add(Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: _TransactionRow(
          txn: map,
          categoryIconName: cat?['icon'] as String?,
          categoryColor: cat?['color'] as String?,
          onTap: () => _openCorrection(map),
        ),
      ));
    }
    return widgets;
  }
}

// ---------------------------------------------------------------------------
// Net-flow strip
// ---------------------------------------------------------------------------

class _NetStrip extends StatelessWidget {
  final Map<String, dynamic>? summary;
  const _NetStrip({required this.summary});

  @override
  Widget build(BuildContext context) {
    final income = (summary?['total_income'] as num?)?.toDouble() ?? 0;
    final expense = (summary?['total_expense'] as num?)?.toDouble() ?? 0;
    final credits = (summary?['total_credits'] as num?)?.toDouble() ?? 0;
    final net = (summary?['net'] as num?)?.toDouble() ?? 0;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 14),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.fg.withValues(alpha: AppTheme.isDark ? 0.08 : 0.09)),
        boxShadow: AppTheme.lift,
      ),
      child: Row(
        children: [
          Expanded(child: _NetCol(label: 'Income', value: fmtMoney(income), color: AppTheme.green)),
          _divider(),
          Expanded(child: _NetCol(label: 'Credits', value: fmtMoney(credits), color: _kCreditColor)),
          _divider(),
          Expanded(child: _NetCol(label: 'Expenses', value: fmtMoney(expense), color: AppTheme.text)),
          _divider(),
          Expanded(child: _NetCol(label: 'Net', value: fmtMoney(net, sign: true), color: net < 0 ? AppTheme.red : AppTheme.green)),
        ],
      ),
    );
  }

  Widget _divider() => Container(width: 1, height: 30, color: AppTheme.fg.withValues(alpha: 0.08));
}

class _NetCol extends StatelessWidget {
  final String label;
  final String value;
  final Color color;
  const _NetCol({required this.label, required this.value, required this.color});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: AppTheme.textMuted)),
        const SizedBox(height: 4),
        // four figures share one row: let a long one shrink instead of touching its neighbour's divider
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: FittedBox(fit: BoxFit.scaleDown, child: Text(value, maxLines: 1, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: color))),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Manual / Plaid mode indicator — read-only display of the master toggle
// (see _mode on _ExpensesScreenState, driven by the backend's authoritative
// expense_mode). "Change in Settings" is a real link to the toggle's home,
// Settings -> Expense tracking mode.
// ---------------------------------------------------------------------------
// Spending / Income toggle
// ---------------------------------------------------------------------------

Color get _kCreditColor => AppTheme.p.goalCyan; // cyan: distinct from income (green) and spend (text colour)
Color get _kHysaColor => AppTheme.p.goalViolet; // violet: savings moves, distinct from the other three
Color get _kUncategorizedColor => AppTheme.amber; // amber: needs a decision

// ---------------------------------------------------------------------------
// Hero
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// Loading skeleton — mirrors the hero + transaction-row shape while the
// first fetch is in flight.
// ---------------------------------------------------------------------------

class _ExpensesSkeleton extends StatelessWidget {
  const _ExpensesSkeleton();

  @override
  Widget build(BuildContext context) {
    return Shimmer(
      child: ListView(
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
        children: const [
          SkeletonHero(),
          SizedBox(height: 16),
          SkeletonListRow(),
          SizedBox(height: 8),
          SkeletonListRow(),
          SizedBox(height: 8),
          SkeletonListRow(),
        ],
      ),
    );
  }
}

/// "N lines need a decision" — a tonal Material 3 banner with a Review action that opens the Uncategorized view.
class _NeedsDecisionBanner extends StatelessWidget {
  final int count;
  final VoidCallback onReview;
  const _NeedsDecisionBanner({required this.count, required this.onReview});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: noticeDecoration(),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          onTap: onReview,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
            child: Row(
              children: [
                NoticeIcon(icon: Icons.help_outline_rounded, color: _kUncategorizedColor),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    '$count line${count == 1 ? '' : 's'} need${count == 1 ? 's' : ''} a decision',
                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
                  ),
                ),
                TextButton(
                  onPressed: onReview,
                  style: TextButton.styleFrom(foregroundColor: _kUncategorizedColor, minimumSize: const Size(0, 40)),
                  child: const Text('Review'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Hero extends StatelessWidget {
  final String kind;
  final double total;
  const _Hero({required this.kind, required this.total});

  @override
  Widget build(BuildContext context) {
    final label = switch (kind) {
      'income' => 'Income',
      'credit' => 'Credits',
      'hysa_from' => 'From HYSA',
      'hysa_to' => 'To HYSA',
      'uncategorized' => 'Uncategorized',
      'billpay' => 'Hidden payments',
      _ => 'Spent',
    };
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
          Text(
            label,
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.textMuted),
          ),
          const SizedBox(height: 8),
          Text(
            fmtMoney(total),
            style: const TextStyle(fontSize: 36, fontWeight: FontWeight.w600),
          ),
          if (kind == 'credit') ...[
            const SizedBox(height: 8),
            Text(
              'Refunds and marketplace credits — real money, but not counted as income.',
              style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.35),
            ),
          ],
        ],
      ),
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
      segments: _kRanges.map((r) => ButtonSegment(value: r, label: Text(_kRangeLabels[r]!))).toList(),
      selected: {range},
      onSelectionChanged: (s) => onChanged(s.first),
    );
  }
}

class _MonthPicker extends StatelessWidget {
  final DateTime month;
  final bool canGoBack;
  final ValueChanged<int> onShift;
  const _MonthPicker({required this.month, required this.canGoBack, required this.onShift});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: AppTheme.surfaceHigh,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.08)),
      ),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.chevron_left_rounded),
            onPressed: canGoBack ? () => onShift(-1) : null,
          ),
          Expanded(
            child: Center(
              child: Text(
                '${_kMonthNames[month.month - 1]} ${month.year}',
                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.chevron_right_rounded),
            onPressed: () => onShift(1),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Category multi-select pill row (ported from Investments' account filter)
// ---------------------------------------------------------------------------

/// Include/exclude each card or account from everything on the Expenses tab.
class _AccountFilterRow extends StatelessWidget {
  final List<dynamic> accounts;
  final Set<int> excluded;
  final ValueChanged<int> onToggle;
  final VoidCallback onSelectAll;
  const _AccountFilterRow({
    required this.accounts,
    required this.excluded,
    required this.onToggle,
    required this.onSelectAll,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 2, bottom: 8),
          child: Text(
            'Cards & accounts',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: AppTheme.textMuted,
            ),
          ),
        ),
        // One row that scrolls sideways: with a dozen linked accounts a wrapping block would push the totals off the screen.
        // "All" comes first so it stays in reach however many accounts there are.
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              AppChip.plain(label: 'All', active: excluded.isEmpty, onTap: onSelectAll),
              for (final a in accounts) ...[
                const SizedBox(width: 8),
                AppChip(
                  label: a['name'] as String,
                  icon: Icons.credit_card_rounded,
                  active: !excluded.contains(a['id'] as int),
                  onTap: () => onToggle(a['id'] as int),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _CategoryPillRow extends StatelessWidget {
  final List<dynamic> categories;
  final Set<int>? selected;
  final ValueChanged<int> onToggle;
  final VoidCallback onSelectAll;
  const _CategoryPillRow({
    required this.categories,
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
        for (final c in categories)
          AppChip(
            label: c['name'] as String,
            dot: _hexColor(c['color'] as String?),
            icon: categoryIcon(c['icon'] as String?),
            active: allSelected || selected!.contains(c['id'] as int),
            onTap: () => onToggle(c['id'] as int),
          ),
        AppChip.plain(label: 'All', active: allSelected, onTap: onSelectAll),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Uncategorized banner
// ---------------------------------------------------------------------------

class _BookingBanner extends StatelessWidget {
  final Map<String, dynamic> txn;
  final VoidCallback onCreateTrip;
  final VoidCallback onDismiss;
  const _BookingBanner({required this.txn, required this.onCreateTrip, required this.onDismiss});

  @override
  Widget build(BuildContext context) {
    final label = _kBookingTypeLabels[txn['booking_hint']] ?? 'Booking';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      decoration: noticeDecoration(),
      child: Row(
        children: [
          NoticeIcon(icon: Icons.card_travel_rounded, color: AppTheme.brandLight),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              '$label booking detected on ${txn['date']} — create a trip?',
              style: TextStyle(fontSize: 13, color: AppTheme.text),
            ),
          ),
          TextButton(onPressed: onCreateTrip, child: const Text('Create')),
          IconButton(
            tooltip: 'Dismiss',
            onPressed: onDismiss,
            icon: Icon(Icons.close_rounded, size: 16, color: AppTheme.textFaint),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
          ),
        ],
      ),
    );
  }
}

class _UncategorizedBanner extends StatelessWidget {
  final int count;
  final VoidCallback? onAutoCategorize;
  const _UncategorizedBanner({required this.count, this.onAutoCategorize});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      decoration: noticeDecoration(),
      child: Row(
        children: [
          NoticeIcon(icon: Icons.priority_high_rounded, color: AppTheme.amber),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              '$count transaction${count == 1 ? '' : 's'} need${count == 1 ? 's' : ''} a category',
              style: TextStyle(fontSize: 13, color: AppTheme.text),
            ),
          ),
          if (onAutoCategorize != null)
            TextButton(
              onPressed: onAutoCategorize,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              child: const Text('Auto-categorize'),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Credit cards — name + amount owed, plus a friction-free "add card" entry
// point (no full Add Account form: see add_credit_card_screen.dart).
// ---------------------------------------------------------------------------

class _CreditCardsSection extends StatelessWidget {
  final List<dynamic> cards;
  final VoidCallback onAddCard;
  const _CreditCardsSection({required this.cards, required this.onAddCard});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(title: 'Credit cards'),
        const SizedBox(height: 8),
        for (final c in cards)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              decoration: BoxDecoration(
                color: AppTheme.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07)),
              ),
              child: Row(
                children: [
                  Icon(Icons.credit_card_rounded, size: 18, color: AppTheme.textMuted),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(c['name'] as String? ?? '', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
                  ),
                  Text(
                    'Owed ${fmtMoney((c['balance'] as num?)?.toDouble() ?? 0)}',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppTheme.amber),
                  ),
                ],
              ),
            ),
          ),
        AddRowButton(label: 'Add credit card', onTap: onAddCard),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Connected (Plaid) accounts — read-only balance/name (Plaid owns both, see
// account_service.update_account), the only place individual Plaid accounts
// are listed anywhere in the app. Delete is the one action available here —
// permanent removal, distinct from disconnecting the bank in Settings.
// ---------------------------------------------------------------------------

class _ConnectedAccountsSummary extends StatelessWidget {
  final List<dynamic> accounts;
  final void Function(Map<String, dynamic> account) onDelete;
  const _ConnectedAccountsSummary({required this.accounts, required this.onDelete});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(title: 'Connected accounts'),
        const SizedBox(height: 8),
        if (accounts.isEmpty)
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppTheme.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07)),
            ),
            child: Text(
              'No banks connected yet — add one from Settings → Connected accounts.',
              style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
            ),
          )
        else
          for (final a in accounts)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                decoration: BoxDecoration(
                  color: AppTheme.surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.account_balance_rounded, size: 18, color: AppTheme.textMuted),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(a['name'] as String? ?? '',
                          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
                    ),
                    Text(
                      fmtMoney((a['balance'] as num?)?.toDouble() ?? 0),
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppTheme.textMuted),
                    ),
                    IconButton(
                      tooltip: 'Delete account',
                      icon: Icon(Icons.delete_outline_rounded, size: 19, color: AppTheme.textFaint),
                      onPressed: () => onDelete(a as Map<String, dynamic>),
                    ),
                  ],
                ),
              ),
            ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Category breakdown (donut + legend)
// ---------------------------------------------------------------------------

class _BreakdownCard extends StatelessWidget {
  final String kind;
  final List<dynamic> breakdown;
  final Map<int, dynamic> categoriesById;
  final VoidCallback? onTap;
  const _BreakdownCard({required this.kind, required this.breakdown, required this.categoriesById, this.onTap});

  @override
  Widget build(BuildContext context) {
    final total = breakdown.fold(0.0, (s, r) => s + ((r['amount'] as num?)?.toDouble() ?? 0));
    return AppCard(
      radius: 20,
      padding: const EdgeInsets.all(16),
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  kind == 'expense' ? 'By category' : 'By source',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.textMuted),
                ),
              ),
              if (onTap != null)
                Icon(Icons.chevron_right_rounded, size: 18, color: AppTheme.textFaint),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              SizedBox(
                width: 108,
                height: 108,
                child: PieChart(
                  PieChartData(
                    sectionsSpace: 2,
                    centerSpaceRadius: 34,
                    sections: [
                      for (final r in breakdown)
                        PieChartSectionData(
                          value: (r['amount'] as num?)?.toDouble() ?? 0,
                          color: _hexColor(r['color'] as String?),
                          title: '',
                          radius: 20,
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final r in breakdown.take(6))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Row(
                          children: [
                            Container(
                              width: 18,
                              height: 18,
                              decoration: BoxDecoration(
                                color: _hexColor(r['color'] as String?).withValues(alpha: 0.22),
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                categoryIcon(categoriesById[r['category_id'] as int?]?['icon'] as String?),
                                size: 11,
                                color: _hexColor(r['color'] as String?),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                (r['category_name'] as String?) ?? 'Uncategorized',
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                              ),
                            ),
                            Text(
                              total > 0 ? '${(((r['amount'] as num?)?.toDouble() ?? 0) / total * 100).toStringAsFixed(0)}%' : '0%',
                              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textFaint),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Transaction row
// ---------------------------------------------------------------------------

class _TransactionRow extends StatelessWidget {
  final Map<String, dynamic> txn;
  final VoidCallback onTap;
  final String? categoryIconName;
  final String? categoryColor;
  const _TransactionRow({required this.txn, required this.onTap, this.categoryIconName, this.categoryColor});

  @override
  Widget build(BuildContext context) {
    final amount = (txn['amount'] as num).toDouble();
    final categoryName = txn['category_name'] as String?;
    final kind = txn['kind'] as String?;
    final isHysa = kind == 'hysa_from' || kind == 'hysa_to';
    final isUndecided = kind == 'uncategorized' || kind == 'billpay';
    final isCredit = kind == 'credit' || isHysa || isUndecided;
    final badgeColor = isHysa
        ? _kHysaColor
        : isUndecided
            ? (kind == 'billpay' ? AppTheme.textMuted : _kUncategorizedColor)
            : (isCredit ? _kCreditColor : _hexColor(categoryColor));
    final badgeIcon = kind == 'uncategorized'
        ? Icons.help_outline_rounded
        : isCredit
            ? Icons.swap_horiz_rounded
            : categoryIcon(categoryIconName);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: AppTheme.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppTheme.fg.withValues(alpha: 0.06)),
          ),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(color: badgeColor.withValues(alpha: 0.16), shape: BoxShape.circle),
                child: Icon(badgeIcon, size: 17, color: badgeColor),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      txn['description'] as String? ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: AppTheme.text),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                    if (isCredit)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: badgeColor.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: Text(
                          switch (kind) {
                            'hysa_from' => 'From HYSA',
                            'hysa_to' => 'To HYSA',
                            'uncategorized' => 'Needs a decision',
                            'billpay' => 'Hidden payment',
                            _ => 'Credit',
                          },
                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: badgeColor),
                        ),
                      )
                    else if (categoryName == null)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(99),
                          border: Border.all(color: AppTheme.fg.withValues(alpha: 0.22), style: BorderStyle.solid),
                        ),
                        child: Text('Uncategorized', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textFaint)),
                      )
                    else
                      Text(categoryName, style: TextStyle(fontSize: 11, color: AppTheme.textMuted)),
                    // Which card/account the purchase was made on, right beside
                    // the category.
                    if ((txn['account_name'] as String?)?.isNotEmpty == true)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.credit_card_rounded, size: 11, color: AppTheme.textFaint),
                          const SizedBox(width: 4),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 150),
                            child: Text(
                              txn['account_name'] as String,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
                            ),
                          ),
                        ],
                      ),
                    // Shared expenses and the payments matched to them (v0.12.0), visible without opening the line.
                    if (shareBadge(txn) != null) shareBadge(txn)!,
                    if (spreadBadge(txn) != null) spreadBadge(txn)!,
                      ],
                    ),
                    if (txn['trip_name'] != null) ...[
                      const SizedBox(height: 4),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.card_travel_rounded, size: 10, color: AppTheme.brandLight),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              txn['trip_name'] as String,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: AppTheme.brandLight),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                fmtMoney(amount, sign: true),
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: amount >= 0 ? AppTheme.green : AppTheme.text),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Category correction bottom sheet
// ---------------------------------------------------------------------------

class _CategorySheet extends StatefulWidget {
  final Map<String, dynamic> transaction;
  final List<dynamic> categories;
  final List<dynamic> trips;
  /// The ledger's Carefree funds (the picker shows when there are any), and what to call when the choice changed (null = no fund).
  final List<dynamic> carefreeFunds;
  final Future<void> Function(int? fundId)? onCarefree;
  // tripId/categoryId are the chosen trip/category (null = untag/
  // uncategorize); clearTrip/clearCategory tell the caller this is an
  // explicit unset (see TransactionUpdate.clear_trip/clear_category —
  // Optional fields alone can't distinguish "unchanged" from "cleared").
  // kind is non-null only when the user changed what the line is (spending / income / credit / HYSA / hidden).
  final Future<void> Function(String? kind, int? categoryId, String? description, int? tripId, bool clearTrip, bool clearCategory) onSave;
  final Future<void> Function() onDelete;
  /// Called when something about sharing changed (flagged shared, a payment matched), which saves on its own.
  final VoidCallback? onSharedChanged;
  const _CategorySheet({
    required this.transaction,
    required this.categories,
    required this.trips,
    this.carefreeFunds = const [],
    this.onCarefree,
    required this.onSave,
    required this.onDelete,
    this.onSharedChanged,
  });

  @override
  State<_CategorySheet> createState() => _CategorySheetState();
}

const _kNewCategoryColors = [
  '#F59E0B', '#F97316', '#10B981', '#06B6D4', '#EC4899',
  '#8B5CF6', '#818CF8', '#14B8A6', '#EF4444', '#F43F5E',
];

class _CategorySheetState extends State<_CategorySheet> {
  final _api = ApiService();
  int? _selected;
  int? _selectedTripId;
  late int? _carefreeFundId = widget.transaction['carefree_fund_id'] as int?;
  bool _saving = false;
  bool _deleting = false;
  bool _creating = false;
  // Every category of the ledger; the ones shown are those of the kind currently chosen.
  late List<dynamic> _allCategories;
  late String _kind;
  late final TextEditingController _descriptionCtrl;
  List<dynamic> get _categories => _allCategories.where((c) => c['kind'] == _kind).toList();
  bool get _categorizable => _kind == 'expense' || _kind == 'income';

  // What a line can be, by direction: money out vs money in.
  static const _kOutKinds = [('expense', 'Spending'), ('hysa_to', 'To HYSA'), ('billpay', 'Hidden payment'), ('uncategorized', 'Uncategorized')];
  static const _kInKinds = [('income', 'Income'), ('credit', 'Credit'), ('hysa_from', 'From HYSA'), ('billpay', 'Hidden payment'), ('uncategorized', 'Uncategorized')];

  List<(String, String)> get _kindChoices {
    final amount = (widget.transaction['amount'] as num).toDouble();
    final base = amount < 0 ? _kOutKinds : _kInKinds;
    final original = widget.transaction['kind'] as String? ?? 'expense';
    return base.any((k) => k.$1 == original) ? base : [(original, original), ...base];
  }
  // Rename rules matching this transaction's original wording (the "Edit rule" rows).
  List<dynamic> _matchingRules = [];

  @override
  void initState() {
    super.initState();
    _loadMatchingRules();
    _selected = widget.transaction['category_id'] as int?;
    _selectedTripId = widget.transaction['trip_id'] as int?;
    _allCategories = List<dynamic>.from(widget.categories);
    _kind = widget.transaction['kind'] as String? ?? 'expense';
    _descriptionCtrl = TextEditingController(text: widget.transaction['description'] as String? ?? '');
  }

  @override
  void dispose() {
    _descriptionCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadMatchingRules() async {
    try {
      final rules = await _api.getTransactionRules(widget.transaction['id'] as int);
      if (mounted) setState(() => _matchingRules = rules);
    } catch (_) {
      // Rules are an extra; the rest of the sheet works without them.
    }
  }

  /// New rule (existing == null) or edit one; closes this sheet when something changed so the list reloads.
  Future<void> _openRule({Map<String, dynamic>? existing}) async {
    final txn = widget.transaction;
    final original = (txn['original_description'] as String?) ?? (txn['description'] as String? ?? '');
    final changed = await RenameRuleSheet.show(
      context,
      existingRule: existing,
      initialMatch: RenameRuleSheet.suggestMatch(original),
      initialName: _descriptionCtrl.text.trim().isEmpty ? original : _descriptionCtrl.text.trim(),
      categories: _categories,
    );
    if (changed == true && mounted) Navigator.pop(context, true);
  }

  Future<void> _createCategory() async {
    final nameController = TextEditingController();
    String color = _kNewCategoryColors[0];
    final created = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          backgroundColor: AppTheme.surfaceHigh,
          title: const Text('New category'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: nameController,
                autofocus: true,
                decoration: const InputDecoration(hintText: 'Category name'),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final c in _kNewCategoryColors)
                    GestureDetector(
                      onTap: () => setDialogState(() => color = c),
                      child: Container(
                        width: 26,
                        height: 26,
                        decoration: BoxDecoration(
                          color: _hexColor(c),
                          shape: BoxShape.circle,
                          border: Border.all(color: AppTheme.text, width: color == c ? 2 : 0),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                final name = nameController.text.trim();
                if (name.isEmpty) return;
                Navigator.pop(dialogContext, {'name': name, 'color': color});
              },
              child: const Text('Create'),
            ),
          ],
        ),
      ),
    );
    if (created == null) return;

    setState(() => _creating = true);
    try {
      final newCat = await _api.createCategory(created['name'] as String, _kind, color: created['color'] as String);
      setState(() {
        _allCategories = [..._allCategories, newCat];
        _selected = newCat['id'] as int;
        _creating = false;
      });
    } catch (_) {
      if (mounted) setState(() => _creating = false);
    }
  }

  Future<void> _confirmAndDelete() async {
    final fromPlaid = widget.transaction['source'] == 'plaid';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppTheme.surfaceHigh,
        title: const Text('Delete transaction?'),
        content: Text(
          fromPlaid
              ? 'This removes it from MoneyMan for good. It was synced from your bank, '
                  'but it will NOT come back on the next sync.'
              : 'This removes it from MoneyMan and cannot be undone.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.red),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _deleting = true);
    try {
      await widget.onDelete();
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (!mounted) return;
      setState(() => _deleting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not delete — please try again.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final amount = (widget.transaction['amount'] as num).toDouble();
    // showModalBottomSheet content is pinned to the bottom edge — exactly
    // where the keyboard appears — and doesn't get pushed up automatically
    // the way a Scaffold body does. viewInsets.bottom is the keyboard's
    // height while it's open; adding it to the bottom padding keeps the
    // last field/button above the keyboard instead of hidden behind it
    // (reported bug: couldn't see the rename field while typing). Wrapped
    // in a SingleChildScrollView too, since the category grid can be tall
    // enough that content + keyboard no longer fit on shorter phones.
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 16, 20, 20 + bottomInset),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TextField(
                        controller: _descriptionCtrl,
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: AppTheme.text),
                        decoration: InputDecoration(
                          isDense: true,
                          contentPadding: EdgeInsets.zero,
                          // The app-wide theme fills every TextField with a
                          // rounded pill background/border (see theme.dart's
                          // inputDecorationTheme) — enabledBorder/focusedBorder
                          // there override the plain `border` property below,
                          // so each has to be explicitly cleared too, or this
                          // renders as a boxed pill instead of an inline,
                          // editable title (see rename-transaction bug report).
                          filled: false,
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          suffixIcon: Icon(Icons.edit_rounded, size: 14, color: AppTheme.textFaint),
                          suffixIconConstraints: const BoxConstraints(minWidth: 22, minHeight: 22),
                        ),
                      ),
                      Text(
                        // The day of the purchase; a bank-synced charge that settled on another day also says when it posted.
                        '${widget.transaction['date'] as String? ?? ''}'
                        '${widget.transaction['posted_date'] == null ? '' : ' · posted ${widget.transaction['posted_date']}'}',
                        key: const ValueKey('txn-sheet-date'),
                        style: TextStyle(fontSize: 12, color: AppTheme.textFaint),
                      ),
                    ],
                  ),
                ),
                Text(fmtMoney(amount, sign: true), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              ],
            ),
            const SizedBox(height: 16),
            Text('Treat this as', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textFaint)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final k in _kindChoices)
                  ChoiceChip(
                    label: Text(k.$2),
                    selected: _kind == k.$1,
                    onSelected: (_) => setState(() {
                      _kind = k.$1;
                      // A category only fits its own kind.
                      if (_selected != null && !_categories.any((c) => c['id'] == _selected)) _selected = null;
                    }),
                  ),
              ],
            ),
            if (_kind == 'uncategorized' || _kind == 'billpay')
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _kind == 'billpay'
                      ? 'Hidden payments are in no total (for card payments).'
                      : 'Stays out of every total until you choose what it is.',
                  style: TextStyle(fontSize: 11, color: AppTheme.textFaint),
                ),
              ),
            // Sharing and matching act on what the line is on the server, so only while the chosen kind is still the stored one.
            if (widget.transaction['kind'] == _kind && (_kind == 'expense' || _kind == 'credit'))
              SharedExpenseSection(
                key: ValueKey('shared-${widget.transaction['id']}-$_kind'),
                transaction: widget.transaction,
                onChanged: () => widget.onSharedChanged?.call(),
              ),
            // Spread over months (v0.14.0): an expense can be spread; a credit that looks like a refund of a spread charge offers to match it.
            if (widget.transaction['kind'] == _kind && (_kind == 'expense' || _kind == 'credit'))
              SpreadSection(
                key: ValueKey('spread-${widget.transaction['id']}-$_kind'),
                transaction: widget.transaction,
                onChanged: () => widget.onSharedChanged?.call(),
              ),
            if (_categorizable) ...[
            const SizedBox(height: 16),
            Text('Choose a category', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textFaint)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                GestureDetector(
                  onTap: () => setState(() => _selected = null),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: _selected == null ? AppTheme.surfaceHigher : AppTheme.surfaceHigh,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: _selected == null ? AppTheme.textFaint : AppTheme.fg.withValues(alpha: 0.08),
                      ),
                    ),
                    child: Text(
                      'Uncategorized',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: _selected == null ? AppTheme.text : AppTheme.textMuted),
                    ),
                  ),
                ),
                for (final c in _categories)
                  GestureDetector(
                    onTap: () => setState(() => _selected = c['id'] as int),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: _selected == c['id']
                            ? _hexColor(c['color'] as String?).withValues(alpha: 0.2)
                            : AppTheme.surfaceHigh,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: _selected == c['id'] ? _hexColor(c['color'] as String?) : AppTheme.fg.withValues(alpha: 0.08),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 18,
                            height: 18,
                            decoration: BoxDecoration(
                              color: _hexColor(c['color'] as String?).withValues(alpha: 0.22),
                              shape: BoxShape.circle,
                            ),
                            child: Icon(categoryIcon(c['icon'] as String?), size: 11, color: _hexColor(c['color'] as String?)),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            c['name'] as String,
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: _selected == c['id'] ? AppTheme.text : AppTheme.textMuted),
                          ),
                        ],
                      ),
                    ),
                  ),
                GestureDetector(
                  onTap: _creating ? null : _createCategory,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: AppTheme.surfaceHigh,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: AppTheme.fg.withValues(alpha: 0.08), style: BorderStyle.solid),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _creating
                            ? const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2))
                            : Icon(Icons.add_rounded, size: 14, color: AppTheme.textMuted),
                        const SizedBox(width: 4),
                        Text('New', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: AppTheme.textMuted)),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.lightbulb_outline_rounded, size: 14, color: AppTheme.textFaint),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Future transactions from this merchant will be categorized automatically.',
                      style: TextStyle(fontSize: 11, color: AppTheme.textFaint, height: 1.35),
                    ),
                  ),
                ],
              ),
            ),
            ],
            if (widget.trips.isNotEmpty) ...[
              const SizedBox(height: 16),
              Text('Tag a trip (optional)', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textFaint)),
              const SizedBox(height: 4),
              Text(
                "For a booking made ahead of the trip, or if auto-detection missed it — the transaction's own category stays untouched.",
                style: TextStyle(fontSize: 11, color: AppTheme.textFaint, height: 1.35),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  GestureDetector(
                    onTap: () => setState(() => _selectedTripId = null),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: _selectedTripId == null ? AppTheme.surfaceHigher : AppTheme.surfaceHigh,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: _selectedTripId == null ? AppTheme.textFaint : AppTheme.fg.withValues(alpha: 0.08),
                        ),
                      ),
                      child: Text(
                        'None',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: _selectedTripId == null ? AppTheme.text : AppTheme.textMuted),
                      ),
                    ),
                  ),
                  for (final trip in widget.trips)
                    GestureDetector(
                      onTap: () => setState(() => _selectedTripId = trip['id'] as int),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                          color: _selectedTripId == trip['id']
                              ? AppTheme.brand.withValues(alpha: 0.2)
                              : AppTheme.surfaceHigh,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: _selectedTripId == trip['id'] ? AppTheme.brand : AppTheme.fg.withValues(alpha: 0.08),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.card_travel_rounded, size: 13, color: _selectedTripId == trip['id'] ? AppTheme.text : AppTheme.textMuted),
                            const SizedBox(width: 8),
                            Text(
                              trip['name'] as String,
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: _selectedTripId == trip['id'] ? AppTheme.text : AppTheme.textMuted),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ],
            if (widget.carefreeFunds.isNotEmpty && _kind == 'expense') ...[
              const SizedBox(height: 16),
              CarefreeTagPicker(funds: widget.carefreeFunds, selectedId: _carefreeFundId, onChanged: (id) => setState(() => _carefreeFundId = id)),
            ],
            const SizedBox(height: 16),
            Text('Rename rule', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.textFaint)),
            const SizedBox(height: 4),
            if (widget.transaction['original_description'] != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text('Bank wording: ${widget.transaction['original_description']}',
                    style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
              ),
            for (final r in _matchingRules)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text('“${r['match_text']}”  →  ${r['new_name']}',
                          maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
                    ),
                    TextButton(onPressed: () => _openRule(existing: Map<String, dynamic>.from(r as Map)), child: const Text('Edit rule')),
                  ],
                ),
              ),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _openRule,
                icon: const Icon(Icons.rule_rounded, size: 18),
                label: const Text('New rename rule from this'),
              ),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: _saving
                    ? null
                    : () async {
                        setState(() => _saving = true);
                        final newDescription = _descriptionCtrl.text.trim();
                        final originalDescription = widget.transaction['description'] as String? ?? '';
                        final originalTripId = widget.transaction['trip_id'] as int?;
                        final originalCategoryId = widget.transaction['category_id'] as int?;
                        await widget.onSave(
                          _kind != (widget.transaction['kind'] as String?) ? _kind : null,
                          _categorizable ? _selected : null,
                          newDescription != originalDescription && newDescription.isNotEmpty
                              ? newDescription
                              : null,
                          _selectedTripId,
                          _selectedTripId == null && originalTripId != null,
                          _categorizable && _selected == null && originalCategoryId != null,
                        );
                        if (widget.onCarefree != null && _carefreeFundId != (widget.transaction['carefree_fund_id'] as int?)) {
                          await widget.onCarefree!(_carefreeFundId);
                        }
                        if (context.mounted) Navigator.pop(context, true);
                      },
                child: _saving
                    ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.onBrand))
                    : const Text('Save'),
              ),
            ),
            const SizedBox(height: 4),
            SizedBox(
              width: double.infinity,
              child: TextButton.icon(
                onPressed: (_saving || _deleting) ? null : _confirmAndDelete,
                icon: _deleting
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.delete_outline_rounded, size: 18),
                label: const Text('Delete transaction'),
                style: TextButton.styleFrom(foregroundColor: AppTheme.red),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The small tag on a list row for a spread expense ("Spread · $11.58 a month x 12"). Null for every other line.
@visibleForTesting
Widget? spreadBadge(Map<String, dynamic> txn) {
  final sp = txn['spread'];
  if (txn['kind'] != 'expense' || sp is! Map) return null;
  return Container(
    key: ValueKey('spread-badge-${txn['id']}'),
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    decoration: BoxDecoration(color: AppTheme.brand.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(99)),
    child: Text('Spread · ${fmtMoney((sp['monthly'] as num).toDouble())} × ${sp['months']}',
        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.brandLight)),
  );
}

/// The small tag on a list row for a shared expense ("Shared", "Shared · $45 back", "Shared · written off") or a credit that has been
/// matched to expenses ("Matched $45"). Null for every other line.
@visibleForTesting
Widget? shareBadge(Map<String, dynamic> txn) {
  final kind = txn['kind'] as String?;
  String? text;
  Color color = AppTheme.amber;
  if (kind == 'expense' && txn['is_shared'] == true) {
    final repaid = (txn['repaid'] as num?)?.toDouble() ?? 0;
    text = txn['share_written_off'] == true
        ? 'Shared · written off'
        : repaid > 0
            ? 'Shared · ${fmtMoney(repaid)} back'
            : 'Shared';
  } else if (kind == 'credit' && ((txn['allocated'] as num?)?.toDouble() ?? 0) > 0) {
    text = 'Matched ${fmtMoney((txn['allocated'] as num).toDouble())}';
    color = AppTheme.green;
  }
  if (text == null) return null;
  return Container(
    key: ValueKey('share-badge-${txn['id']}'),
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    decoration: BoxDecoration(color: color.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(99)),
    child: Text(text, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: color)),
  );
}


/// "Chase Checking is by hand": a linked account that is switched off says so on the list, with a way to the switch. Amber, not alarming:
/// it is the member's own choice, the banner just keeps it visible so a missing bank transaction is never a mystery.
class _PausedAccountBanner extends StatelessWidget {
  final String name;
  final VoidCallback onOpen;
  const _PausedAccountBanner({required this.name, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    return Container(
      key: ValueKey('paused-$name'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 4, 8, 4),
      decoration: noticeDecoration(),
      child: Row(children: [
        NoticeIcon(icon: Icons.sync_disabled_rounded, color: AppTheme.amber),
        const SizedBox(width: 12),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text.rich(TextSpan(children: [
              TextSpan(text: name, style: const TextStyle(fontWeight: FontWeight.w600)),
              TextSpan(text: ' is by hand. New bank transactions are not coming in.', style: TextStyle(color: AppTheme.textMuted)),
            ]), style: const TextStyle(fontSize: 14, height: 1.35)),
          ),
        ),
        TextButton(onPressed: onOpen, style: TextButton.styleFrom(minimumSize: const Size(0, 40)), child: const Text('Syncing')),
      ]),
    );
  }
}
