
import 'package:flutter/material.dart';
import 'package:frontend/core/account_type.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/account_analysis_screen.dart';
import 'package:frontend/screens/add_account_screen.dart';
import 'package:frontend/screens/import_statement_screen.dart';
import 'package:frontend/screens/update_balances_screen.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/dashboard_tab_label.dart';
import 'package:frontend/widgets/add_row_button.dart';
import 'package:frontend/widgets/app_badge.dart';
import 'package:frontend/widgets/app_card.dart';
import 'package:frontend/widgets/empty_state.dart';
import 'package:frontend/widgets/nav_drawer.dart';
import 'package:frontend/widgets/skeleton.dart';
import 'package:frontend/widgets/goal/income_source_chips.dart';
import 'package:frontend/screens/bucket_detail_screen.dart';
import 'package:frontend/screens/dashboard_overview.dart';
import 'package:frontend/core/shell_nav.dart';
import 'package:frontend/screens/recurring_spread_screen.dart';
import 'package:frontend/screens/trips_screen.dart';
import 'package:frontend/screens/settings_screen.dart';
import 'package:frontend/screens/plaid_link_screen.dart';
import 'package:frontend/widgets/bank/bank_repair_sheet.dart';
import 'package:frontend/core/error_text.dart';

export 'package:frontend/widgets/net_worth_widgets.dart' show filterNetWorthPoints;

// ─────────────────────────────────────────────────────────────────────────────
// Staggered fade-slide entry animation for list items
// ─────────────────────────────────────────────────────────────────────────────

class _FadeIn extends StatefulWidget {
  final Widget child;
  final int delayMs;

  const _FadeIn({super.key, required this.child, this.delayMs = 0});

  @override
  State<_FadeIn> createState() => _FadeInState();
}

class _FadeInState extends State<_FadeIn> with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _opacity;
  late final Animation<Offset> _slide;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 380),
    );
    _opacity = CurvedAnimation(parent: _ctrl, curve: Curves.easeOut);
    _slide = Tween<Offset>(begin: const Offset(0, 0.07), end: Offset.zero)
        .animate(CurvedAnimation(parent: _ctrl, curve: Curves.easeOutCubic));

    if (widget.delayMs == 0) {
      _ctrl.forward();
    } else {
      Future.delayed(Duration(milliseconds: widget.delayMs), () {
        if (mounted) _ctrl.forward();
      });
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
        opacity: _opacity,
        child: SlideTransition(position: _slide, child: widget.child),
      );
}

// ─────────────────────────────────────────────────────────────────────────────
// Dashboard screen
// ─────────────────────────────────────────────────────────────────────────────

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen>
    with TickerProviderStateMixin {
  final ApiService _apiService = ApiService();

  List<dynamic> _buckets = [];
  List<dynamic> _accounts = [];
  List<dynamic> _incomeSources = [];

  /// Credit cards don't participate in bucket allocation or manual balance
  /// entry (their balance is derived from transactions) — this tab shows
  /// only the cash/investment accounts those features apply to. Cards live
  /// on the Expenses tab instead, where they're actually used.
  ///
  /// `ledger_visible` is decided by the backend (services/
  /// account_scope_service.py) from the two independent Manual/Auto switches:
  /// synced checking/savings show when Expenses is Auto, synced brokerage
  /// accounts and their cash (HYSA) show when Investments is Auto, the manual
  /// counterparts show when the matching switch is Manual, and synced credit
  /// cards never show. The same rule drives net worth below, so the list and
  /// the total always agree.
  List<dynamic> get _visibleAccounts => _accounts
      .where((a) => a['is_liability'] != true && a['ledger_visible'] != false)
      .toList();
  bool _isLoading = true;
  double _netAssetValue = 0.0;
  late final TabController _tabController;

  List<dynamic> _netWorthHistory = [];
  Map<String, dynamic>? _netWorthBreakdown;
  String _netWorthRange = '3M';

  static List<Color> get _palette => AppTheme.chartPalette;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this); // Overview, Accounts (goals moved to their own tab in v0.13.0)
    _fetchData();
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  String _fmt(double amount) {
    final isNegative = amount < 0;
    final abs = amount.abs();
    final parts = abs.toStringAsFixed(2).split('.');
    final intPart = parts[0];
    final decPart = parts.length > 1 ? parts[1] : '00';
    final buf = StringBuffer();
    for (int i = 0; i < intPart.length; i++) {
      if (i > 0 && (intPart.length - i) % 3 == 0) buf.write(',');
      buf.write(intPart[i]);
    }
    return '${isNegative ? '−' : ''}\$${buf.toString()}.$decPart';
  }

  Future<void> _fetchData() async {
    setState(() => _isLoading = true);
    try {
      final results = await Future.wait([
        _apiService.getAccounts(),
        _apiService.getBuckets(),
      ]);
      final accounts = results[0];
      final buckets = results[1];
      // Income sources are new in v0.11.0; a server without them just means no income question when recording a deposit.
      List<dynamic> sources = [];
      try {
        sources = await _apiService.getIncomeSources();
      } catch (_) {}
      double nav = 0;
      for (var a in accounts) {
        // Only accounts in scope for the current Manual/Auto switches count
        // (no double-counting a manual account next to its synced twin, and
        // synced credit cards are never part of net worth). Checked first so
        // an out-of-scope account can never fall through to the liability
        // branch below.
        if (a['ledger_visible'] == false) continue;
        final balance = (a['balance'] as num).toDouble();
        // A liability's balance is what's OWED, not held — it subtracts
        // from net worth instead of adding.
        nav += a['is_liability'] == true ? -balance : balance;
      }
      if (mounted) {
        setState(() {
          _accounts = accounts;
          _buckets = buckets;
          _incomeSources = sources;
          _netAssetValue = nav;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to load data: ${errorText(e)}')),
        );
      }
    }
    // Fetched independently with its own error handling — the trend chart
    // is a nice-to-have and a failure here must never break the rest of the
    // dashboard (buckets/accounts loading above).
    _fetchNetWorthHistory();
    _fetchNetWorthBreakdown();
  }

  Future<void> _fetchNetWorthBreakdown() async {
    try {
      final d = await _apiService.getNetWorthBreakdown();
      if (mounted) setState(() => _netWorthBreakdown = d);
    } catch (_) {
      // Same posture as the trend fetch below — a nice-to-have card, not
      // core dashboard data, so a failure here stays silent.
    }
  }

  Future<void> _fetchNetWorthHistory() async {
    try {
      final data = await _apiService.getNetWorthHistory();
      final points = data['points'] as List<dynamic>? ?? [];
      if (mounted) setState(() => _netWorthHistory = points);
    } catch (_) {
      // Silently leave the chart section empty/hidden — no snackbar, since
      // this isn't core dashboard data.
    }
  }

  // ── Operations ────────────────────────────────────────────────────────────

  /// Opens a goal's own screen. Anything done there (editing, recording a spend, completing it) is picked up by the refresh on return.
  Future<void> _openGoal(Map<String, dynamic> bucket) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => BucketDetailScreen(bucketId: bucket['id'] as int)));
    if (mounted) _fetchData();
  }

  void _showAccountOperations(Map<String, dynamic> account) {
    showModalBottomSheet(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (ctx) => _AccountOperationsSheet(
        account: account,
        fmt: _fmt,
        onMonthlyBalance: () {
          Navigator.pop(ctx);
          _showMonthlyBalanceDialog(account);
        },
        onImport: () {
          Navigator.pop(ctx);
          _openImportStatement(account);
        },
        onEditBalance: () {
          Navigator.pop(ctx);
          _showEditBalanceDialog(account);
        },
        onAnalysis: () {
          Navigator.pop(ctx);
          _openAccountAnalysis(account);
        },
        onEnableInvesting: () {
          Navigator.pop(ctx);
          _enableInvestmentTracking(account);
        },
        onDisableInvesting: () {
          Navigator.pop(ctx);
          _disableInvestmentTracking(account);
        },
        onDelete: () {
          Navigator.pop(ctx);
          _handleDeleteAccount(account);
        },
      ),
    );
  }

  void _openAccountAnalysis(Map<String, dynamic> account) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => AccountAnalysisScreen(account: account),
      ),
    );
  }

  Future<void> _enableInvestmentTracking(Map<String, dynamic> account) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Track "${account['name']}" as an investment?'),
        content: const Text(
          'This unlocks holdings, cost basis, and gains for this account, and '
          'lets you import from Fidelity.\n\n'
          'Your current balance stays exactly as-is. As you add holdings, the '
          'app tracks what you invested and how it has grown — but your total '
          'keeps coming from the balance you enter, until you mark the account '
          '"fully itemized" in the Investments tab.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Enable'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await _apiService.setAccountTracking(account['id'] as int, true);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Now tracked as an investment — open the Investments tab to add holdings.'),
          ),
        );
        _fetchData();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed: ${errorText(e)}')),
        );
      }
    }
  }

  Future<void> _disableInvestmentTracking(Map<String, dynamic> account) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Remove "${account['name']}" from Investments?'),
        content: const Text(
          'This account goes back to a plain balance you maintain by hand — it '
          'will no longer appear in the Investments tab.\n\n'
          'Any holdings or lots you\'ve already entered are kept, not deleted. '
          'If you re-enable investment tracking later, they\'ll still be there.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await _apiService.setAccountTracking(account['id'] as int, false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Removed from Investments — back to a manual balance.')),
        );
        _fetchData();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed: ${errorText(e)}')),
        );
      }
    }
  }

  /// Buckets that draw from [accountName] (used when a monthly balance drops and
  /// the user must record the withdrawal against a bucket).
  List<Map<String, dynamic>> _bucketsLinkedTo(String accountName) {
    return _buckets.where((b) {
      final allocs = b['allocations'] as List<dynamic>? ?? [];
      return allocs.any((a) => a['account_name'] == accountName);
    }).cast<Map<String, dynamic>>().toList();
  }

  void _showMonthlyBalanceDialog(Map<String, dynamic> account) {
    showDialog(
      context: context,
      builder: (_) => _MonthlyBalanceDialog(
        account: account,
        fmt: _fmt,
        linkedBuckets: _bucketsLinkedTo(account['name'] as String),
        incomeSources: _incomeSources.cast<Map<String, dynamic>>().where((x) => x['account_id'] == account['id']).toList(),
        onIncrease: (delta, incomeSourceId) async {
          await _apiService.recordAccountDeposit(account['id'], delta, incomeSourceId: incomeSourceId);
        },
        onDecrease: (bucketId, amount) async {
          await _apiService.recordBucketPayment(bucketId, amount, account['name']);
        },
        onSetBalance: (newBalance) async {
          // Market move: record the new total directly (writes balance history),
          // without routing the change through any bucket. Lets an investment /
          // brokerage balance go up OR down freely.
          await _apiService.updateAccountBalance(account['id'], newBalance);
        },
        onDone: (message) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
            _fetchData();
          }
        },
      ),
    );
  }

  Future<void> _openUpdateBalances() async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => UpdateBalancesScreen(
          // Plaid-synced accounts (e.g. a linked 401k) get their balance from
          // Plaid on every sync — a hand-entered value would just be overwritten.
          accounts: _visibleAccounts
              .where((a) => a['is_plaid_synced'] != true)
              .cast<Map<String, dynamic>>()
              .toList(),
          buckets: _buckets.cast<Map<String, dynamic>>(),
          incomeSources: _incomeSources.cast<Map<String, dynamic>>(),
        ),
      ),
    );
    if (changed == true) {
      _fetchData();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Balances updated.')),
        );
      }
    }
  }

  Future<void> _openAddAccount() async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => const AddAccountScreen()));
    if (mounted) _fetchData();
  }

  Future<void> _openImportStatement(Map<String, dynamic> account) async {
    final applied = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => ImportStatementScreen(account: account),
      ),
    );
    if (applied == true) _fetchData();
  }



  void _showEditBalanceDialog(Map<String, dynamic> account) {
    final originalName = account['name'] as String;
    final nameCtrl = TextEditingController(text: originalName);
    final ctrl = TextEditingController(
        text: (account['balance'] as num).toDouble().toStringAsFixed(2));
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Edit $originalName'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtrl,
              autofocus: true,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(
                labelText: 'Account Name',
                prefixIcon: Icon(Icons.badge_outlined),
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: ctrl,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                labelText: 'New Balance',
                prefixIcon: Icon(Icons.attach_money_rounded),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: Size.zero, padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8)),
            onPressed: () async {
              final v = double.tryParse(ctrl.text);
              if (v == null) return;
              final newName = nameCtrl.text.trim();
              if (newName.isEmpty) {
                ScaffoldMessenger.of(ctx).showSnackBar(
                  const SnackBar(content: Text('Account name cannot be empty.')),
                );
                return;
              }
              // Block a rename that collides with another existing account.
              final duplicate = _accounts.any((a) =>
                  a['id'] != account['id'] &&
                  (a['name'] as String).toLowerCase() == newName.toLowerCase());
              if (duplicate) {
                ScaffoldMessenger.of(ctx).showSnackBar(
                  SnackBar(content: Text('An account named "$newName" already exists.')),
                );
                return;
              }
              Navigator.pop(ctx);
              await _handleEditBalance(
                account['id'],
                v,
                name: newName == originalName ? null : newName,
              );
            },
            child: const Text('Save'),
          ),
        ],
      ),
    ).then((_) {
      // This dialog is a plain function (not a StatefulWidget), so nothing
      // else owns these controllers — dispose them once the route closes.
      nameCtrl.dispose();
      ctrl.dispose();
    });
  }


  Future<void> _handleEditBalance(int accountId, double newBalance, {String? name}) async {
    try {
      await _apiService.updateAccountBalance(accountId, newBalance, name: name);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(name != null ? 'Account updated.' : 'Balance updated.')),
        );
        _fetchData();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed: ${errorText(e)}')),
        );
      }
    }
  }


  Future<void> _handleDeleteAccount(Map<String, dynamic> account) async {
    try {
      await _apiService.deleteAccount(account['id']);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('"${account['name']}" removed.')),
        );
        _fetchData();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed: ${errorText(e)}')),
        );
      }
    }
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: NestedScrollView(
        headerSliverBuilder: (context, innerScrolled) => [
          SliverPersistentHeader(
            pinned: true,
            delegate: _DashboardHeaderDelegate(
              topPadding: MediaQuery.paddingOf(context).top,
              netWorth: _netAssetValue,
              accountCount: _visibleAccounts.length, // the same accounts the tab counts and lists
              // Measured on small text: Android scales large sizes less, so a large sample would read as unscaled.
              textScale: MediaQuery.textScalerOf(context).scale(12) / 12,
              bucketCount: _buckets.length,
              fmt: _fmt,
              tabBar: _buildTabBar(),
              onRefresh: _fetchData,
              onUpdateBalances: _openUpdateBalances,
            ),
          ),
        ],
        body: _isLoading
            ? const _DashboardListSkeleton()
            : TabBarView(
                controller: _tabController,
                children: [_buildOverview(), _buildAccountsList()],
              ),
      ),
    );
  }

  Widget _buildTabBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Container(
        height: 40,
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          border: Border.all(color: AppTheme.trackBorder),
          borderRadius: BorderRadius.circular(12),
        ),
        child: TabBar(
          controller: _tabController,
          indicator: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            color: AppTheme.selectedFill,
          ),
          indicatorSize: TabBarIndicatorSize.tab,
          dividerColor: Colors.transparent,
          splashBorderRadius: BorderRadius.circular(8),
          labelColor: AppTheme.text,
          unselectedLabelColor: AppTheme.textMuted,
          labelStyle: const TextStyle(fontWeight: FontWeight.w500, fontSize: 14),
          unselectedLabelStyle: const TextStyle(fontWeight: FontWeight.w500, fontSize: 14),
          tabs: [
            const Tab(child: DashboardTabLabel(icon: Icons.dashboard_rounded, text: 'Overview')),
            Tab(child: DashboardTabLabel(icon: Icons.account_balance_rounded, text: 'Accounts  ${_visibleAccounts.length}')),
          ],
        ),
      ),
    );
  }

  /// A bank on the Needs-attention card: open the sheet that explains the problem and fixes it, without a detour through Settings.
  Future<void> _fixBank(Map<String, dynamic> problem) async {
    final id = problem['item_id'] as int?;
    if (id == null) return;
    try {
      final items = await _apiService.getPlaidItems();
      final item = items.cast<Map<String, dynamic>>().where((i) => i['id'] == id).firstOrNull;
      if (item == null || !mounted) return;
      final changed = await showBankRepairSheet(
        context,
        item: item,
        api: _apiService,
        runRepair: (itemId) => Navigator.push<Map<String, dynamic>>(
          context,
          MaterialPageRoute(builder: (_) => PlaidLinkScreen(repairItemId: itemId, updateInstitutionName: item['institution_name'] as String?)),
        ),
        onConnectAgain: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsScreen())),
      );
      if (changed == true && mounted) await _fetchData();
    } catch (_) {
      if (mounted) Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsScreen()));
    }
  }

  Widget _buildOverview() {
    return DashboardOverview(
      buckets: _buckets,
      netWorthHistory: _netWorthHistory,
      netWorthBreakdown: _netWorthBreakdown,
      netWorthRange: _netWorthRange,
      onNetWorthRange: (r) => setState(() => _netWorthRange = r),
      onOpenGoal: _openGoal,
      onSeeGoals: () => ShellNav.open(ShellTab.goals),
      onOpenBudgets: () => ShellNav.open(ShellTab.moneyMap, moneyMapSection: 'overview'),
      onOpenRecurring: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const RecurringSpreadScreen())),
      onOpenTrips: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const TripsScreen())),
      onUpdateBalances: _openUpdateBalances,
      onFixBank: _fixBank,
      onOpenTransactions: () => ShellNav.open(ShellTab.expenses),
      onReviewUncategorized: () {
        ShellNav.reviewUncategorized.value = true;
        ShellNav.open(ShellTab.expenses);
      },
      onRefresh: _fetchData,
    );
  }

  Widget _buildAccountsList() {
    final visible = _visibleAccounts;
    if (visible.isEmpty) {
      return EmptyStateView(
        icon: Icons.account_balance_outlined,
        title: 'No accounts yet',
        subtitle: 'Add one to start tracking balances',
        addLabel: 'Add new account',
        onAdd: _openAddAccount,
      );
    }

    // Build map: accountName → list of {bucket_name, percentage, fixed_amount, color}
    final allocationMap = <String, List<Map<String, dynamic>>>{};
    for (int i = 0; i < _buckets.length; i++) {
      final bucket = _buckets[i];
      final color = _palette[i % _palette.length];
      for (var alloc in (bucket['allocations'] as List<dynamic>? ?? [])) {
        final accountName = alloc['account_name'] as String;
        allocationMap[accountName] ??= [];
        // Dedup by bucket name (multiple date-range rows for same bucket show once)
        final alreadyAdded = allocationMap[accountName]!.any((e) => e['bucket_name'] == bucket['name']);
        if (!alreadyAdded) {
          allocationMap[accountName]!.add({
            'bucket_name': bucket['name'],
            'percentage': alloc['percentage'],
            'fixed_amount': alloc['fixed_amount'],
            'color': color,
          });
        }
      }
    }

    return RefreshIndicator(
      color: AppTheme.brand,
      onRefresh: _fetchData,
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
        itemCount: visible.length + 1,
        itemBuilder: (context, i) {
          if (i == visible.length) {
            return Padding(
              padding: const EdgeInsets.only(top: 4),
              child: AddRowButton(label: 'Add new account', onTap: _openAddAccount),
            );
          }
          final account = visible[i];
          return _FadeIn(
            key: ValueKey('account_${account['id']}'),
            delayMs: i * 55,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _AccountCard(
                account: account,
                fmt: _fmt,
                bucketAllocations: allocationMap[account['name']] ?? [],
                onTap: () => _showAccountOperations(account),
              ),
            ),
          );
        },
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Collapsing dashboard header (hero + actions + tab bar)
//
// Explicit min/max extents guarantee each region gets reserved height, so the
// hero can never overlap the action row or the tab bar regardless of platform
// inset. As the user scrolls, the hero shrinks and fades while the tab bar and
// the action row (with a collapsed net-worth label) stay pinned.
// ─────────────────────────────────────────────────────────────────────────────

class _DashboardHeaderDelegate extends SliverPersistentHeaderDelegate {
  final double topPadding;
  final double netWorth;
  final int accountCount;
  final int bucketCount;
  final String Function(double) fmt;
  final Widget tabBar;
  final VoidCallback onRefresh;
  final VoidCallback onUpdateBalances;

  /// The theme this header was built for. A pinned header is rebuilt only when its delegate says so, so without this it would keep the
  /// old theme's colours after a switch (found on a phone: a light header with light text in dark mode).
  final Brightness brightness = AppTheme.brightness;

  _DashboardHeaderDelegate({
    required this.topPadding,
    required this.netWorth,
    required this.accountCount,
    required this.textScale,
    required this.bucketCount,
    required this.fmt,
    required this.tabBar,
    required this.onRefresh,
    required this.onUpdateBalances,
  });

  // Fixed region heights.
  static const double _actionRowHeight = 48;
  final double textScale;

  // Collapsible portion. It holds three lines of text, so it grows with the system font size.
  double get _heroHeight => 108 + (textScale > 1 ? (textScale - 1) * 80 : 0);
  static const double _tabBarHeight = 52;

  @override
  double get maxExtent =>
      topPadding + _actionRowHeight + _heroHeight + _tabBarHeight;

  @override
  double get minExtent => topPadding + _actionRowHeight + _tabBarHeight;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    // t: 0 fully expanded → 1 fully collapsed.
    final t = (shrinkOffset / _heroHeight).clamp(0.0, 1.0);
    final currentHeroHeight = _heroHeight * (1 - t);

    return Material(
      color: AppTheme.bg,
      elevation: overlapsContent ? 3 : 0,
      shadowColor: AppTheme.shadow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(height: topPadding),
          // Action row — always visible. Holds collapsed net-worth + buttons.
          SizedBox(
            height: _actionRowHeight,
            child: Row(
              children: [
                // Opens the shell's drawer (Budgets, Recurring, Trips,
                // Settings, Lock, …) — a wide browser window has no drawer, it reaches the
                // same destinations from the top bar's account menu instead.
                if (NavDrawerScope.maybeOf(context) != null)
                  IconButton(
                    icon: const Icon(Icons.menu_rounded),
                    tooltip: 'Menu',
                    onPressed: () => NavDrawerScope.maybeOf(context)?.call(),
                  )
                else
                  const SizedBox(width: 24),
                Expanded(
                  child: Opacity(
                    opacity: t,
                    child: Text(
                      fmt(netWorth),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.text,
                      ),
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.price_change_outlined),
                  tooltip: 'Update balances',
                  onPressed: onUpdateBalances,
                ),
                IconButton(
                  icon: const Icon(Icons.refresh_rounded),
                  tooltip: 'Refresh',
                  onPressed: onRefresh,
                ),
                const SizedBox(width: 4),
              ],
            ),
          ),
          // Hero — shrinks and fades as it collapses; clipped so it never bleeds.
          ClipRect(
            child: SizedBox(
              height: currentHeroHeight,
              child: OverflowBox(
                minHeight: _heroHeight,
                maxHeight: _heroHeight,
                alignment: Alignment.topLeft,
                child: Opacity(
                  opacity: 1 - t,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Net worth',
                          style: TextStyle(
                            color: AppTheme.textMuted,
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 4),
                        TweenAnimationBuilder<double>(
                          tween: Tween(begin: 0, end: netWorth),
                          duration: const Duration(milliseconds: 900),
                          curve: Curves.easeOutCubic,
                          builder: (_, v, __) => Text(
                            fmt(v),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 40,
                              fontWeight: FontWeight.w600,
                              letterSpacing: -0.8,
                              color: AppTheme.text,
                              height: 1.0,
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            _HeroStat(
                                label: '$accountCount',
                                sublabel: accountCount == 1 ? 'account' : 'accounts'),
                            const SizedBox(width: 16),
                            Container(width: 1, height: 14, color: AppTheme.fg.withValues(alpha: 0.12)),
                            const SizedBox(width: 16),
                            _HeroStat(
                                label: '$bucketCount',
                                sublabel: bucketCount == 1 ? 'goal' : 'goals'),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          // Tab bar — pinned at the bottom of the header.
          SizedBox(height: _tabBarHeight, child: tabBar),
        ],
      ),
    );
  }

  @override
  bool shouldRebuild(_DashboardHeaderDelegate old) =>
      old.netWorth != netWorth ||
      old.accountCount != accountCount ||
      old.textScale != textScale ||
      old.bucketCount != bucketCount ||
      old.brightness != brightness ||
      old.topPadding != topPadding;
}

// ─────────────────────────────────────────────────────────────────────────────
// Hero stat pill
// ─────────────────────────────────────────────────────────────────────────────

class _HeroStat extends StatelessWidget {
  final String label;
  final String sublabel;
  const _HeroStat({required this.label, required this.sublabel});

  @override
  Widget build(BuildContext context) {
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: label,
            style: TextStyle(
              color: AppTheme.textMuted,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
          TextSpan(
            text: ' $sublabel',
            style: TextStyle(color: AppTheme.textFaint, fontSize: 14),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Loading skeleton — stands in for the bucket/account card list while the
// dashboard's first fetch is in flight.
// ─────────────────────────────────────────────────────────────────────────────

class _DashboardListSkeleton extends StatelessWidget {
  const _DashboardListSkeleton();

  @override
  Widget build(BuildContext context) {
    return Shimmer(
      child: ListView(
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
        children: const [
          Padding(padding: EdgeInsets.only(bottom: 8), child: SkeletonCard()),
          Padding(padding: EdgeInsets.only(bottom: 8), child: SkeletonCard()),
          Padding(padding: EdgeInsets.only(bottom: 8), child: SkeletonCard()),
          SkeletonCard(showProgressBar: false),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Account card
// ─────────────────────────────────────────────────────────────────────────────

class _AccountCard extends StatelessWidget {
  final Map<String, dynamic> account;
  final String Function(double) fmt;
  final VoidCallback onTap;
  final List<Map<String, dynamic>> bucketAllocations;

  const _AccountCard({
    required this.account,
    required this.fmt,
    required this.onTap,
    this.bucketAllocations = const [],
  });

  IconData _typeIcon(String? type) {
    switch (type) {
      case '401k':
        return Icons.trending_up_rounded;
      case 'HYSA':
        return Icons.savings_rounded;
      case 'Stocks':
        return Icons.show_chart_rounded;
      case 'Roth IRA':
        return Icons.account_balance_rounded;
      case 'Checking Acc':
        return Icons.credit_card_rounded;
      case 'Health Savings':
        return Icons.health_and_safety_rounded;
      default:
        return Icons.wallet_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    final name = account['name'] as String;
    final type = account['type'] as String?;
    final balance = (account['balance'] as num).toDouble();
    final isNeg = balance < 0;

    return AppCard(
      onTap: onTap,
      radius: 18,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: AppTheme.brand.withValues(alpha: 0.11),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  _typeIcon(type),
                  color: AppTheme.brandLight,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      style: TextStyle(
                        fontWeight: FontWeight.w500,
                        fontSize: 16,
                        color: AppTheme.text,
                      ),
                    ),
                    if (type != null && type.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        accountTypeLabel(type),
                        style: TextStyle(
                            fontSize: 12, color: AppTheme.textFaint),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    fmt(balance),
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: isNeg ? AppTheme.red : AppTheme.text,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Icon(Icons.chevron_right_rounded,
                      size: 16, color: AppTheme.fg.withValues(alpha: 0.24)),
                ],
              ),
            ],
          ),
          if (bucketAllocations.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: bucketAllocations.map<Widget>((alloc) {
                final color = alloc['color'] as Color;
                final pct = alloc['percentage'];
                final fixed = alloc['fixed_amount'];
                final amtLabel = pct != null ? '$pct%' : '\$$fixed';
                return AppBadge.chip(
                  label: '${alloc['bucket_name']}  $amtLabel',
                  color: color,
                );
              }).toList(),
            ),
          ],
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Bottom sheet: account operations
// ─────────────────────────────────────────────────────────────────────────────

class _AccountOperationsSheet extends StatelessWidget {
  final Map<String, dynamic> account;
  final String Function(double) fmt;
  final VoidCallback onMonthlyBalance;
  final VoidCallback onImport;
  final VoidCallback onEditBalance;
  final VoidCallback onAnalysis;
  final VoidCallback onEnableInvesting;
  final VoidCallback onDisableInvesting;
  final VoidCallback onDelete;

  const _AccountOperationsSheet({
    required this.account,
    required this.fmt,
    required this.onMonthlyBalance,
    required this.onImport,
    required this.onEditBalance,
    required this.onAnalysis,
    required this.onEnableInvesting,
    required this.onDisableInvesting,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final balance = (account['balance'] as num).toDouble();
    final isInvestment = account['is_investment'] == true;
    // A Plaid-synced account (checking, brokerage, the HYSA carved out of a
    // brokerage's cash) has its balance owned by Plaid: nothing here can edit
    // it — only the trend/analysis is offered (plus removal, except for the
    // HYSA, which the next sync would simply recreate).
    final synced = account['is_plaid_synced'] == true;
    final isCarvedHysa = synced && account['type'] == 'HYSA';
    return SafeArea(
      child: SingleChildScrollView(
        child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    account['name'].toString(),
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.text,
                    ),
                  ),
                  Text(
                    fmt(balance),
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: balance < 0 ? AppTheme.red : AppTheme.green,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            if (synced)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                child: Text(
                  'Synced from your bank through Plaid — the balance updates automatically, '
                  'so it can\'t be edited here.',
                  style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.4),
                ),
              ),
            if (!synced)
            _SheetAction(
              icon: Icons.event_repeat_rounded,
              iconColor: AppTheme.green,
              label: 'Add new balance',
              subtitle: 'Enter the new total — the change routes into your goals',
              onTap: onMonthlyBalance,
            ),
            if (!synced)
            _SheetAction(
              icon: Icons.upload_file_rounded,
              iconColor: AppTheme.brandLight,
              label: 'Import statement',
              subtitle: 'Update balance from an OFX, QFX, or CSV file',
              onTap: onImport,
            ),
            _SheetAction(
              icon: Icons.show_chart_rounded,
              iconColor: AppTheme.amber,
              label: 'Graph & analysis',
              subtitle: 'Trend and % change — month, YTD, year, all-time',
              onTap: onAnalysis,
            ),
            if (synced)
              const SizedBox.shrink()
            else if (!isInvestment)
              _SheetAction(
                icon: Icons.trending_up_rounded,
                iconColor: AppTheme.green,
                label: 'Enable investment tracking',
                subtitle: 'Track holdings, cost basis & gains; import from Fidelity',
                onTap: onEnableInvesting,
              )
            else
              _SheetAction(
                icon: Icons.trending_down_rounded,
                iconColor: AppTheme.amber,
                label: 'Remove from Investments',
                subtitle: 'Back to a plain balance — holdings are kept, just hidden',
                onTap: onDisableInvesting,
              ),
            if (!synced)
              _SheetAction(
                icon: Icons.edit_rounded,
                iconColor: AppTheme.brandLight,
                label: 'Edit Account',
                subtitle: 'Rename or set the balance for this account',
                onTap: onEditBalance,
              ),
            if (!isCarvedHysa)
            _SheetAction(
              icon: Icons.delete_outline_rounded,
              iconColor: AppTheme.red,
              label: 'Delete account',
              subtitle: 'Remove account from your ledger',
              onTap: onDelete,
              isDestructive: true,
            ),
          ],
        ),
        ),
      ),
    );
  }
}

class _SheetAction extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String label;
  final String subtitle;
  final VoidCallback onTap;
  final bool isDestructive;

  const _SheetAction({
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.subtitle,
    required this.onTap,
    this.isDestructive = false,
  });

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: iconColor.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Icon(icon, color: iconColor, size: 20),
      ),
      title: Text(
        label,
        style: TextStyle(
          color: isDestructive ? AppTheme.red : AppTheme.text,
          fontWeight: FontWeight.w500,
        ),
      ),
      subtitle: Text(subtitle),
      onTap: onTap,
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Add next month's balance — computes the monthly change and routes it
// ─────────────────────────────────────────────────────────────────────────────

class _MonthlyBalanceDialog extends StatefulWidget {
  final Map<String, dynamic> account;
  final String Function(double) fmt;
  final List<Map<String, dynamic>> linkedBuckets;

  /// This account's income sources (v0.11.0); when there are any, an increase must say which income it was.
  final List<Map<String, dynamic>> incomeSources;
  final Future<void> Function(double delta, int? incomeSourceId) onIncrease;
  final Future<void> Function(int bucketId, double amount) onDecrease;
  final Future<void> Function(double newBalance) onSetBalance;
  final void Function(String message) onDone;

  const _MonthlyBalanceDialog({
    required this.account,
    required this.fmt,
    required this.linkedBuckets,
    this.incomeSources = const [],
    required this.onIncrease,
    required this.onDecrease,
    required this.onSetBalance,
    required this.onDone,
  });

  @override
  State<_MonthlyBalanceDialog> createState() => _MonthlyBalanceDialogState();
}

class _MonthlyBalanceDialogState extends State<_MonthlyBalanceDialog> {
  final _ctrl = TextEditingController();
  int? _selectedBucketId;
  int? _incomeChoice; // chosen income (kOtherIncome = another one) for an increase
  bool _isSaving = false;
  // When on, the new total is recorded as a market change (set balance directly)
  // instead of being routed through a bucket. Forced on when the account has no
  // linked buckets — so a stock/brokerage balance can move up or down freely.
  bool _marketChange = false;

  @override
  void initState() {
    super.initState();
    if (widget.linkedBuckets.isNotEmpty) {
      _selectedBucketId = widget.linkedBuckets.first['id'] as int;
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  double get _current => (widget.account['balance'] as num).toDouble();
  double? get _newBalance => double.tryParse(_ctrl.text.trim());
  double? get _delta => _newBalance == null ? null : _newBalance! - _current;

  bool get _hasBuckets => widget.linkedBuckets.isNotEmpty;

  /// Effective "just set the balance" mode: the user's toggle, or forced on
  /// when there's no bucket to route a change through.
  bool get _market => _marketChange || !_hasBuckets;

  bool get _canSubmit {
    final d = _delta;
    if (d == null || _isSaving) return false;
    if (d.abs() < 0.005) return false; // no meaningful change
    if (_market) return true; // direct set works in either direction
    if (d < 0 && _selectedBucketId == null) return false; // need a bucket to debit
    if (d > 0 && widget.incomeSources.isNotEmpty && _incomeChoice == null) return false; // say which income it was
    return true;
  }

  Future<void> _submit() async {
    final d = _delta;
    if (d == null) return;
    setState(() => _isSaving = true);
    try {
      if (_market) {
        await widget.onSetBalance(_newBalance!);
        final verb = d >= 0 ? 'up' : 'down';
        widget.onDone(
            'Balance set to ${widget.fmt(_newBalance!)} ($verb ${widget.fmt(d.abs())}).');
      } else if (d > 0) {
        await widget.onIncrease(d, incomeSourceIdFor(_incomeChoice));
        widget.onDone('Added ${widget.fmt(d)} this month — routed into your goals.');
      } else {
        final drop = -d;
        await widget.onDecrease(_selectedBucketId!, drop);
        final bucket =
            widget.linkedBuckets.firstWhere((b) => b['id'] == _selectedBucketId);
        widget.onDone('Recorded ${widget.fmt(drop)} out of ${bucket['name']}.');
      }
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() => _isSaving = false);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Failed: ${errorText(e)}')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final d = _delta;
    final hasBuckets = widget.linkedBuckets.isNotEmpty;

    return AlertDialog(
      title: Text("Next month · ${widget.account['name']}"),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Current balance: ${widget.fmt(_current)}',
              style: TextStyle(color: AppTheme.textMuted, fontSize: 14)),
          const SizedBox(height: 16),
          TextField(
            controller: _ctrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            autofocus: true,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              labelText: 'New total balance',
              prefixIcon: Icon(Icons.attach_money_rounded),
            ),
          ),
          // Offer the "market change" override only when routing is possible
          // (there are linked buckets). Without buckets it's forced on anyway.
          if (hasBuckets) ...[
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Market change (set balance, skip goals)',
                      style: TextStyle(
                          color: AppTheme.textMuted, fontSize: 12),
                    ),
                  ),
                  Switch(
                    value: _marketChange,
                    onChanged: _isSaving ? null : (v) => setState(() => _marketChange = v),
                  ),
                ],
              ),
            ),
          ],
          if (d != null && d.abs() > 0.005 && _market) ...[
            const SizedBox(height: 8),
            _MonthlyNote(
              color: d >= 0 ? AppTheme.green : AppTheme.red,
              icon: d >= 0 ? Icons.trending_up_rounded : Icons.trending_down_rounded,
              text: 'Recorded as a market change — balance set to '
                  '${widget.fmt(_newBalance!)} (${d >= 0 ? '+' : '-'}${widget.fmt(d.abs())}). '
                  'Buckets are left untouched.',
            ),
          ] else if (d != null && d > 0.005) ...[
            const SizedBox(height: 12),
            _MonthlyNote(
              color: AppTheme.green,
              icon: Icons.south_west_rounded,
              text: '+${widget.fmt(d)} added this month will be routed into '
                  'linked buckets by their allocation %.',
            ),
            if (widget.incomeSources.isNotEmpty) ...[
              const SizedBox(height: 12),
              IncomeSourceChips(
                sources: widget.incomeSources,
                selected: _incomeChoice,
                enabled: !_isSaving,
                onSelected: (v) => setState(() => _incomeChoice = v),
              ),
            ],
          ] else if (d != null && d < -0.005) ...[
            const SizedBox(height: 12),
            _MonthlyNote(
              color: AppTheme.amber,
              icon: Icons.north_east_rounded,
              text: '${widget.fmt(-d)} left this account. Choose the bucket it came out of:',
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<int>(
              value: _selectedBucketId,
              isExpanded: true,
              dropdownColor: theme.colorScheme.surfaceContainerHighest,
              decoration: const InputDecoration(
                labelText: 'Debit from goal',
                prefixIcon: Icon(Icons.savings_outlined),
              ),
              items: widget.linkedBuckets
                  .map((b) => DropdownMenuItem(
                        value: b['id'] as int,
                        child: Text(b['name'] as String,
                            overflow: TextOverflow.ellipsis),
                      ))
                  .toList(),
              onChanged: (v) => setState(() => _selectedBucketId = v),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _isSaving ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            minimumSize: Size.zero,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
          ),
          onPressed: _canSubmit ? _submit : null,
          child: _isSaving
              ? SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: AppTheme.onBrand))
              : const Text('Apply'),
        ),
      ],
    );
  }
}

class _MonthlyNote extends StatelessWidget {
  final Color color;
  final IconData icon;
  final String text;
  const _MonthlyNote(
      {required this.color, required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text,
                style: TextStyle(fontSize: 12, color: color, height: 1.3)),
          ),
        ],
      ),
    );
  }
}
