import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:frontend/core/data_signal.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/admin_ledgers_screen.dart';
import 'package:frontend/screens/admin_ops_screen.dart';
import 'package:frontend/widgets/ledger_switcher.dart';
import 'package:frontend/screens/admin_user_management_screen.dart';
import 'package:frontend/screens/category_rules_screen.dart';
import 'package:frontend/screens/export_screen.dart';
import 'package:frontend/screens/home_planner_screen.dart';
import 'package:frontend/core/app_version.dart';
import 'package:frontend/screens/import_expenses_screen.dart';
import 'package:frontend/screens/recurring_spread_screen.dart';
import 'package:frontend/screens/settings_screen.dart';
import 'package:frontend/screens/trips_screen.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/app_lock.dart';

/// Makes the [NavigationShell]'s drawer reachable from a hamburger button
/// nested inside a *different*, per-screen Scaffold (Dashboard/Expenses each
/// have their own) — `Scaffold.of(context)` from in there would only ever
/// find that inner Scaffold, never the shell's outer one, so the outer
/// Scaffold's `openDrawer` is handed down through this InheritedWidget
/// instead. Only provided on native narrow/wide layouts — web navigates via
/// the top bar's account menu, not a drawer, so a screen's hamburger button
/// checks `kIsWeb` itself before ever looking this up.
class NavDrawerScope extends InheritedWidget {
  final VoidCallback openDrawer;

  const NavDrawerScope({super.key, required this.openDrawer, required super.child});

  static VoidCallback? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<NavDrawerScope>()?.openDrawer;

  @override
  bool updateShouldNotify(NavDrawerScope oldWidget) => oldWidget.openDrawer != openDrawer;
}

/// The one navigation drawer shared by every native screen — reached by
/// tapping the hamburger button any screen exposes, or by swiping in from
/// the left edge (both come free from [Scaffold]'s `drawer` once it's set;
/// nothing extra is wired up for the swipe).
///
/// Holds exactly what the Ledger/Expenses app bars no longer do — see
/// `.claude/context/decisions.md`'s navigation-redesign entry for the full
/// per-screen reasoning. "Plaid credentials", "Backend & market data",
/// "Security" and "About" stay folded into the single Settings entry rather
/// than becoming their own drawer rows, since they're sections of one
/// screen (SettingsScreen), not separate destinations — splitting them out
/// would mean carving up that screen, which is its own follow-up, not part
/// of this navigation pass.
class AppNavDrawer extends StatefulWidget {
  const AppNavDrawer({super.key});

  @override
  State<AppNavDrawer> createState() => _AppNavDrawerState();
}

class _AppNavDrawerState extends State<AppNavDrawer> {
  Map<String, dynamic>? _me;

  @override
  void initState() {
    super.initState();
    _loadMe();
  }

  Future<void> _loadMe() async {
    try {
      final me = await ApiService().getMe();
      if (mounted) setState(() => _me = me);
    } catch (_) {
      // Not fatal — the header just shows without a name/admin section.
    }
  }

  String get _initials {
    final username = _me?['username'] as String?;
    if (username == null || username.isEmpty) return '?';
    return username.substring(0, username.length >= 2 ? 2 : 1).toUpperCase();
  }

  Future<void> _go(Widget screen) async {
    Navigator.pop(context); // close the drawer first
    final result = await Navigator.push<dynamic>(context, MaterialPageRoute(builder: (_) => screen));
    // The import screen answers true when it added transactions: tell the Expenses tab behind it to reload.
    if (result == true) DataSignal.transactionsChanged();
  }

  void _lock() {
    Navigator.pop(context);
    AppLock.lockNow();
  }

  @override
  Widget build(BuildContext context) {
    final isAdmin = _me?['is_admin'] == true;
    final username = _me?['username'] as String?;

    return Drawer(
      backgroundColor: AppTheme.surfaceHigh,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.horizontal(right: Radius.circular(16)),
      ),
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 19,
                    backgroundColor: AppTheme.brand.withValues(alpha: 0.2),
                    child: Text(
                      _initials,
                      style: TextStyle(
                        color: AppTheme.brandLight,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      username ?? 'MoneyMan',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppTheme.text,
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            const LedgerSwitcherTile(),
            const Divider(height: 1),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(vertical: 4),
                children: [
                  const _DrawerSectionLabel('Money'),
                  _DrawerTile(
                    icon: Icons.autorenew_rounded,
                    label: 'Recurring & spread',
                    onTap: () => _go(const RecurringSpreadScreen()),
                  ),
                  _DrawerTile(
                    icon: Icons.card_travel_rounded,
                    label: 'Trips',
                    onTap: () => _go(const TripsScreen()),
                  ),
                  _DrawerTile(
                    icon: Icons.home_work_outlined,
                    label: 'Home planner',
                    onTap: () => _go(const HomePlannerScreen()),
                  ),
                  const _DrawerSectionLabel('Import & export'),
                  _DrawerTile(
                    icon: Icons.upload_file_rounded,
                    label: 'Import statement',
                    onTap: () => _go(const ImportExpensesScreen()),
                  ),
                  _DrawerTile(
                    icon: Icons.file_download_outlined,
                    label: 'Export transactions',
                    onTap: () => _go(const ExportScreen()),
                  ),
                  const _DrawerSectionLabel('Categorization'),
                  _DrawerTile(
                    icon: Icons.rule_rounded,
                    label: 'Category rules',
                    onTap: () => _go(const CategoryRulesScreen()),
                  ),
                  const Divider(height: 24, indent: 16, endIndent: 16),
                  _DrawerTile(
                    icon: Icons.settings_outlined,
                    label: 'Settings',
                    onTap: () => _go(const SettingsScreen()),
                  ),
                  if (isAdmin) ...[
                    const _DrawerSectionLabel('Administration'),
                    _DrawerTile(
                      icon: Icons.menu_book_outlined,
                      label: 'Ledgers',
                      onTap: () => _go(const AdminLedgersScreen()),
                    ),
                    _DrawerTile(
                      icon: Icons.group_rounded,
                      label: 'Manage users',
                      onTap: () => _go(const AdminUserManagementScreen()),
                    ),
                    _DrawerTile(
                      icon: Icons.storage_rounded,
                      label: 'Instance',
                      onTap: () => _go(const AdminOpsScreen()),
                    ),
                  ],
                ],
              ),
            ),
            const Divider(height: 1),
            if (!kIsWeb)
              _DrawerTile(
                icon: Icons.lock_outline_rounded,
                label: 'Lock now',
                iconColor: AppTheme.amber,
                labelColor: AppTheme.amber,
                onTap: _lock,
              )
            else
              // A browser has no PIN to lock behind; the way out is to log out (the wide layout has it in the account menu).
              _DrawerTile(
                icon: Icons.logout_rounded,
                label: 'Log out',
                onTap: () {
                  Navigator.pop(context);
                  AppLock.logout();
                },
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Text(
                'MoneyMan v$kAppVersion',
                style: TextStyle(color: AppTheme.textFaint, fontSize: 11),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DrawerSectionLabel extends StatelessWidget {
  final String label;
  const _DrawerSectionLabel(this.label);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Text(
        label,
        style: TextStyle(
          color: AppTheme.textFaint,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _DrawerTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color? iconColor;
  final Color? labelColor;

  const _DrawerTile({
    required this.icon,
    required this.label,
    required this.onTap,
    this.iconColor,
    this.labelColor,
  });

  @override
  Widget build(BuildContext context) {
    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.only(left: 16, right: 16),
      leading: Icon(icon, size: 20, color: iconColor ?? AppTheme.textMuted),
      title: Text(
        label,
        style: TextStyle(
          color: labelColor ?? AppTheme.text,
          fontSize: 14,
          fontWeight: labelColor != null ? FontWeight.w500 : FontWeight.w500,
        ),
      ),
      onTap: onTap,
    );
  }
}
