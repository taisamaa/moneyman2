import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:frontend/core/app_version.dart';
import 'package:frontend/services/app_updater.dart';
import 'package:frontend/widgets/update_sheet.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/admin_ledgers_screen.dart';
import 'package:frontend/screens/admin_ops_screen.dart';
import 'package:frontend/services/ledger_controller.dart';
import 'package:frontend/widgets/ledger_switcher.dart';
import 'package:frontend/screens/admin_user_management_screen.dart';
import 'package:frontend/core/data_refresh.dart';
import 'package:frontend/core/shell_nav.dart';
import 'package:frontend/screens/money_map_screen.dart';
import 'package:frontend/screens/category_rules_screen.dart';
import 'package:frontend/screens/dashboard_screen.dart';
import 'package:frontend/screens/home_planner_screen.dart';
import 'package:frontend/screens/goals_screen.dart';
import 'package:frontend/screens/export_screen.dart';
import 'package:frontend/screens/import_expenses_screen.dart';
import 'package:frontend/screens/invest_hub_screen.dart';
import 'package:frontend/screens/expenses_screen.dart';
import 'package:frontend/screens/recurring_spread_screen.dart';
import 'package:frontend/screens/settings_screen.dart';
import 'package:frontend/screens/trips_screen.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/app_lock.dart';
import 'package:frontend/widgets/moneyman_logo.dart';
import 'package:frontend/widgets/nav_drawer.dart';

class NavigationShell extends StatefulWidget {
  /// The five tab bodies, in tab order. Tests pass light stand-ins; the app uses the real screens.
  final List<Widget>? screens;
  const NavigationShell({super.key, this.screens});

  @override
  State<NavigationShell> createState() => _NavigationShellState();
}

class _NavigationShellState extends State<NavigationShell> {
  int _selectedIndex = 0;

  // Native only (narrow bottom-tab and wide-rail layouts) — web reaches the
  // same destinations through the top bar's account menu instead, so it
  // never sets this key on a Scaffold with a drawer.
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  void _openDrawer() => _scaffoldKey.currentState?.openDrawer();

  // Only fetched on web, to drive the top bar's account menu (whether to
  // show the admin-only entries, and what initials/name to show). Native
  // platforms reach Settings/Administration a different way (see
  // dashboard_screen.dart's gear icon + settings_screen.dart) and don't need
  // this extra call.
  Map<String, dynamic>? _me;

  static const List<Widget> _screens = [
    DashboardScreen(),
    InvestHubScreen(),
    ExpensesScreen(),
    MoneyMapScreen(),
    GoalsScreen(),
  ];

  @override
  void initState() {
    super.initState();
    ShellNav.request.addListener(_onShellRequest);
    DataRefresh.epoch.addListener(_onDataRefresh);
    if (kIsWeb) _loadMe();
    _checkForUpdate();
    _tidyOldDownloads();
  }

  /// Right after an upgrade, the previous APKs this app downloaded are no longer needed: free the space (keeps the latest).
  Future<void> _tidyOldDownloads() async {
    final updater = AppUpdater();
    if (updater.supported) await updater.cleanOldDownloads(kAppVersion);
  }

  /// Once a day (and only when switched on), ask the server whether it carries a newer app, and say so with a way in.
  Future<void> _checkForUpdate() async {
    final updater = AppUpdater();
    if (!updater.supported || !await updater.dueForAutoCheck()) return;
    try {
      final info = await ApiService().getAppUpdate();
      if (!mounted || info['available'] != true || compareVersions(info['version'] as String, kAppVersion) <= 0) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('MoneyMan ${info['version']} is available'),
        duration: const Duration(seconds: 10),
        action: SnackBarAction(label: 'Update', onPressed: () => UpdateSheet.show(context)),
      ));
    } catch (_) {} // a server that cannot answer is not worth an alert
  }

  @override
  void dispose() {
    ShellNav.request.removeListener(_onShellRequest);
    DataRefresh.epoch.removeListener(_onDataRefresh);
    super.dispose();
  }

  /// Server-side data changed behind the visible tab (see DataRefresh): rebuild it so it loads afresh.
  void _onDataRefresh() {
    if (mounted) setState(() {});
  }

  /// Another screen asked to land on a tab (see ShellNav): close whatever was pushed on top, then switch.
  void _onShellRequest() {
    final r = ShellNav.request.value;
    if (r == null || !mounted) return;
    ShellNav.request.value = null;
    Navigator.of(context).popUntil((route) => route.isFirst);
    setState(() => _selectedIndex = r.tab.index);
  }

  Future<void> _loadMe() async {
    try {
      final me = await ApiService().getMe();
      if (mounted) setState(() => _me = me);
    } catch (_) {
      // Not fatal — the account menu just shows without admin entries until
      // this succeeds (e.g. on retry after a transient network error).
    }
  }

  static const _destinations = [
    NavigationDestination(
      icon: Icon(Icons.space_dashboard_outlined),
      selectedIcon: Icon(Icons.space_dashboard_rounded),
      label: 'Dashboard',
    ),
    NavigationDestination(
      icon: Icon(Icons.trending_up_outlined),
      selectedIcon: Icon(Icons.trending_up_rounded),
      label: 'Invest',
    ),
    NavigationDestination(
      icon: Icon(Icons.receipt_long_outlined),
      selectedIcon: Icon(Icons.receipt_long_rounded),
      label: 'Expenses',
    ),
    NavigationDestination(
      icon: Icon(Icons.donut_large_outlined),
      selectedIcon: Icon(Icons.donut_large_rounded),
      label: 'MoneyMap',
    ),
    NavigationDestination(
      icon: Icon(Icons.flag_outlined),
      selectedIcon: Icon(Icons.flag_rounded),
      label: 'Goals',
    ),
  ];

  static const _railDestinations = [
    NavigationRailDestination(
      icon: Icon(Icons.space_dashboard_outlined),
      selectedIcon: Icon(Icons.space_dashboard_rounded),
      label: Text('Dashboard'),
    ),
    NavigationRailDestination(
      icon: Icon(Icons.trending_up_outlined),
      selectedIcon: Icon(Icons.trending_up_rounded),
      label: Text('Invest'),
    ),
    NavigationRailDestination(
      icon: Icon(Icons.receipt_long_outlined),
      selectedIcon: Icon(Icons.receipt_long_rounded),
      label: Text('Expenses'),
    ),
    NavigationRailDestination(
      icon: Icon(Icons.donut_large_outlined),
      selectedIcon: Icon(Icons.donut_large_rounded),
      label: Text('MoneyMap'),
    ),
    NavigationRailDestination(
      icon: Icon(Icons.flag_outlined),
      selectedIcon: Icon(Icons.flag_rounded),
      label: Text('Goals'),
    ),
  ];

  Widget _animatedBody() {
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 220),
      switchInCurve: Curves.easeOut,
      switchOutCurve: Curves.easeIn,
      transitionBuilder: (child, animation) {
        return FadeTransition(
          opacity: animation,
          child: child,
        );
      },
      child: KeyedSubtree(
        key: ValueKey('$_selectedIndex-${DataRefresh.epoch.value}'),
        child: (widget.screens ?? _screens)[_selectedIndex],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isWide = MediaQuery.sizeOf(context).width >= 768;

    if (kIsWeb && isWide) {
      // Persistent top bar replaces both the mobile bottom-tab bar and the
      // tablet-width NavigationRail on web — a browser has screen real
      // estate a phone doesn't, and top-of-window chrome (brand, nav links,
      // an account menu) is the browser-native pattern (Immich, Nextcloud,
      // etc.) rather than a bottom tab bar built for thumbs. Native
      // Android/iOS is entirely unaffected — this branch only fires when
      // kIsWeb is true. A narrow browser window (a phone) gets the same bottom tabs and drawer as the app: the
      // top bar does not fit in that width and its links ran off the screen.
      return Scaffold(
        body: Column(
          children: [
            _WebTopBar(
              selectedIndex: _selectedIndex,
              destinations: _destinations,
              onSelect: (i) => setState(() => _selectedIndex = i),
              me: _me,
            ),
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1080),
                  child: _animatedBody(),
                ),
              ),
            ),
          ],
        ),
      );
    }

    if (isWide) {
      return Scaffold(
        key: _scaffoldKey,
        drawer: const AppNavDrawer(),
        body: Row(
          children: [
            NavigationRail(
              selectedIndex: _selectedIndex,
              onDestinationSelected: (i) => setState(() => _selectedIndex = i),
              labelType: NavigationRailLabelType.all,
              destinations: _railDestinations,
            ),
            VerticalDivider(
              thickness: 1,
              width: 1,
              color: theme.colorScheme.outlineVariant,
            ),
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1000),
                  child: NavDrawerScope(openDrawer: _openDrawer, child: _animatedBody()),
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Scaffold(
      key: _scaffoldKey,
      drawer: const AppNavDrawer(),
      body: NavDrawerScope(openDrawer: _openDrawer, child: _animatedBody()),
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(
              color: theme.colorScheme.outlineVariant,
              width: 1,
            ),
          ),
        ),
        // Five labels share the width: much larger text breaks "MoneyMap" and "Dashboard" mid-word on a narrow phone.
        child: MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.1,
          child: NavigationBar(
            selectedIndex: _selectedIndex,
            onDestinationSelected: (i) => setState(() => _selectedIndex = i),
            destinations: _destinations,
            animationDuration: const Duration(milliseconds: 300),
          ),
        ),
      ),
    );
  }
}

/// Web-only persistent top bar: brand mark, the same 5 tab destinations as
/// horizontal links, a Trips shortcut, and an account-avatar menu that
/// replaces the mobile-shaped "gear icon on one tab -> Settings -> two
/// Administration tiles" path with direct entries. Settings/Administration
/// themselves are unchanged, reusable screens (see settings_screen.dart,
/// admin_user_management_screen.dart, admin_ops_screen.dart) — this widget
/// only adds a faster way to reach them on web; nothing about those screens
/// changes, and nothing here runs on native platforms.
class _WebTopBar extends StatelessWidget {
  final int selectedIndex;
  final List<NavigationDestination> destinations;
  final ValueChanged<int> onSelect;
  final Map<String, dynamic>? me;

  const _WebTopBar({
    required this.selectedIndex,
    required this.destinations,
    required this.onSelect,
    required this.me,
  });

  String get _initials {
    final username = me?['username'] as String?;
    if (username == null || username.isEmpty) return '?';
    return username.substring(0, username.length >= 2 ? 2 : 1).toUpperCase();
  }

  void _openTrips(BuildContext context) {
    Navigator.push(context, MaterialPageRoute(builder: (_) => const TripsScreen()));
  }

  @override
  Widget build(BuildContext context) {
    final isAdmin = me?['is_admin'] == true;
    // Under 900px the links drop their icons and tighten, so all five still fit beside the ledger name and the account menu.
    final compact = MediaQuery.sizeOf(context).width < 900;
    return Container(
      height: 60,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        border: Border(bottom: BorderSide(color: AppTheme.fg.withValues(alpha: AppTheme.isDark ? 0.1 : 0.12))),
      ),
      child: Row(
        children: [
          const MoneyManLockup(height: 30),
          SizedBox(width: compact ? 16 : 28),
          // The links take the room the ledger name, Trips and the account menu leave, and scroll if there is not enough, so the
          // account menu (Settings, Log out) can never be pushed off the right edge of a narrow window.
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < destinations.length; i++)
                    _TopBarNavLink(
                      destination: destinations[i],
                      selected: i == selectedIndex,
                      compact: compact,
                      onTap: () => onSelect(i),
                    ),
                ],
              ),
            ),
          ),
          // Which ledger the app is working in — tap to switch when the user belongs to several.
          ListenableBuilder(
            listenable: LedgerController.instance,
            builder: (context, _) {
              final c = LedgerController.instance;
              if (c.ledgers.isEmpty) return const SizedBox.shrink();
              return TextButton.icon(
                onPressed: c.canSwitch ? () => showLedgerSwitcher(context) : null,
                icon: Icon(Icons.menu_book_outlined, size: 18, color: AppTheme.textMuted),
                label: Text(c.activeName, style: TextStyle(color: AppTheme.textMuted, fontSize: 14)),
              );
            },
          ),
          IconButton(
            tooltip: 'Trips',
            icon: Icon(Icons.card_travel_rounded, color: AppTheme.textMuted, size: 20),
            onPressed: () => _openTrips(context),
          ),
          PopupMenuButton<String>(
            tooltip: 'Account',
            // Same destinations as the native drawer (nav_drawer.dart) —
            // web has no drawer of its own (a slide-out panel is a
            // phone-space-constrained pattern; a browser already has room
            // for the persistent top bar above), so this menu is where
            // every screen that isn't one of the 5 tabs or Trips lives.
            itemBuilder: (_) => [
              const PopupMenuItem(enabled: false, child: _WebMenuSectionLabel('Money')),
              const PopupMenuItem(
                value: 'recurring',
                child: ListTile(
                  leading: Icon(Icons.autorenew_rounded),
                  title: Text('Recurring & spread'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              const PopupMenuItem(
                value: 'home_planner',
                child: ListTile(
                  leading: Icon(Icons.home_work_outlined),
                  title: Text('Home planner'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              const PopupMenuDivider(),
              const PopupMenuItem(enabled: false, child: _WebMenuSectionLabel('Import & export')),
              const PopupMenuItem(
                value: 'import',
                child: ListTile(
                  leading: Icon(Icons.upload_file_rounded),
                  title: Text('Import statement'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              const PopupMenuItem(
                value: 'export',
                child: ListTile(
                  leading: Icon(Icons.file_download_outlined),
                  title: Text('Export transactions'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              const PopupMenuDivider(),
              const PopupMenuItem(
                value: 'category_rules',
                child: ListTile(
                  leading: Icon(Icons.rule_rounded),
                  title: Text('Category rules'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              const PopupMenuDivider(),
              const PopupMenuItem(
                value: 'settings',
                child: ListTile(
                  leading: Icon(Icons.settings_outlined),
                  title: Text('Settings'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              if (isAdmin) ...const [
                PopupMenuItem(
                  value: 'ledgers',
                  child: ListTile(
                    leading: Icon(Icons.menu_book_outlined),
                    title: Text('Ledgers'),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
                PopupMenuItem(
                  value: 'users',
                  child: ListTile(
                    leading: Icon(Icons.group_rounded),
                    title: Text('Manage users'),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
                PopupMenuItem(
                  value: 'instance',
                  child: ListTile(
                    leading: Icon(Icons.storage_rounded),
                    title: Text('Instance'),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
              ],
              const PopupMenuDivider(),
              const PopupMenuItem(
                value: 'logout',
                child: ListTile(
                  leading: Icon(Icons.logout_rounded),
                  title: Text('Log out'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
            ],
            onSelected: (v) {
              switch (v) {
                case 'recurring':
                  Navigator.push(
                      context, MaterialPageRoute(builder: (_) => const RecurringSpreadScreen()));
                case 'home_planner':
                  Navigator.push(
                      context, MaterialPageRoute(builder: (_) => const HomePlannerScreen()));
                case 'import':
                  Navigator.push(
                      context, MaterialPageRoute(builder: (_) => const ImportExpensesScreen()));
                case 'export':
                  Navigator.push(context, MaterialPageRoute(builder: (_) => const ExportScreen()));
                case 'category_rules':
                  Navigator.push(
                      context, MaterialPageRoute(builder: (_) => const CategoryRulesScreen()));
                case 'settings':
                  Navigator.push(
                      context, MaterialPageRoute(builder: (_) => const SettingsScreen()));
                case 'ledgers':
                  Navigator.push(
                      context, MaterialPageRoute(builder: (_) => const AdminLedgersScreen()));
                case 'users':
                  Navigator.push(context,
                      MaterialPageRoute(builder: (_) => const AdminUserManagementScreen()));
                case 'instance':
                  Navigator.push(
                      context, MaterialPageRoute(builder: (_) => const AdminOpsScreen()));
                case 'logout':
                  AppLock.logout();
              }
            },
            child: Container(
              width: 32,
              height: 32,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: AppTheme.brand, shape: BoxShape.circle),
              child: Text(
                _initials,
                style: TextStyle(
                    color: AppTheme.onBrand, fontSize: 12, fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _WebMenuSectionLabel extends StatelessWidget {
  final String label;
  const _WebMenuSectionLabel(this.label);

  @override
  Widget build(BuildContext context) {
    return Text(
      label,
      style: TextStyle(
        color: AppTheme.textFaint,
        fontSize: 11,
        fontWeight: FontWeight.w600,
      ),
    );
  }
}

class _TopBarNavLink extends StatelessWidget {
  final NavigationDestination destination;
  final bool selected;
  final bool compact;
  final VoidCallback onTap;

  const _TopBarNavLink({
    required this.destination,
    required this.selected,
    required this.compact,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    // The selected link is marked by a 2px brand line on the bar's lower edge and by its weight and colour: one clear signal, no fill.
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        hoverColor: AppTheme.fg.withValues(alpha: 0.05),
        child: Container(
          height: 60,
          padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 12),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: selected ? AppTheme.brandLight : Colors.transparent, width: 2)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!compact) ...[
                IconTheme(
                  data: IconThemeData(
                    color: selected ? AppTheme.brandLight : AppTheme.textFaint,
                    size: 18,
                  ),
                  child: selected ? destination.selectedIcon ?? destination.icon : destination.icon,
                ),
                const SizedBox(width: 8),
              ],
              Text(
                destination.label,
                style: TextStyle(
                  color: selected ? AppTheme.text : AppTheme.textMuted,
                  fontSize: 14,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
