import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/accounts_sync_screen.dart';
import 'package:frontend/widgets/appearance_card.dart';
import 'package:frontend/screens/admin_ops_screen.dart';
import 'package:frontend/screens/admin_user_management_screen.dart';
import 'package:frontend/screens/change_password_screen.dart';
import 'package:frontend/widgets/version_rows.dart';
import 'package:frontend/widgets/server_clock_rows.dart';
import 'package:frontend/widgets/update_sheet.dart';
import 'package:frontend/services/app_updater.dart';
import 'package:frontend/screens/category_rules_screen.dart';
import 'package:frontend/screens/change_pin_screen.dart';
import 'package:frontend/screens/export_screen.dart';
import 'package:frontend/screens/mfa_enroll_screen.dart';
import 'package:frontend/screens/plaid_link_screen.dart';
import 'package:frontend/screens/verify_pin_screen.dart';
import 'package:frontend/core/bank_health.dart';
import 'package:frontend/core/error_text.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/services/ledger_controller.dart';
import 'package:frontend/widgets/bank/bank_card.dart';
import 'package:frontend/widgets/bank/bank_repair_sheet.dart';
import 'package:frontend/widgets/bank/bank_timeline_sheet.dart';
import 'package:frontend/services/backend_config.dart';
import 'package:frontend/services/lock_service.dart';
import 'package:frontend/widgets/app_lock.dart';
import 'package:frontend/widgets/backend_connect_panel.dart';
import 'package:frontend/widgets/price_key_prompt.dart';
import 'package:frontend/widgets/skeleton.dart';

/// Lets the user view the current backend and switch to a different one. The
/// switch is gated by a compatibility check (warn in dev, block in prod).
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  String? _currentUrl;
  bool _biometricAvailable = false;
  bool _biometricEnabled = false;
  bool _biometricBusy = false;

  Map<String, dynamic>? _me;
  bool _loggingOut = false;


  @override
  void initState() {
    super.initState();
    _load();
    _loadSecurity();
    _loadMe();
  }

  Future<void> _loadMe() async {
    try {
      final me = await ApiService().getMe();
      if (mounted) setState(() => _me = me);
    } catch (_) {
      // Not fatal — sections that need it just stay hidden.
    }
  }

  Future<void> _logout() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Log out?'),
        content: const Text('You\'ll need to sign in again to use the app.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Log out')),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _loggingOut = true);
    await AppLock.logout();
    // AppLock listens for the isLoggedIn flip itself and routes to the login
    // screen — this screen doesn't need to navigate anywhere.
  }

  Future<void> _load() async {
    final url = await BackendConfig.getBaseUrl();
    if (mounted) setState(() => _currentUrl = url);
  }

  Future<void> _loadSecurity() async {
    final available = await LockService.biometricAvailable();
    final enabled = await LockService.isBiometricEnabled();
    if (mounted) {
      setState(() {
        _biometricAvailable = available;
        _biometricEnabled = enabled;
      });
    }
  }

  Future<void> _enrollMfa() async {
    final enabled = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => const MfaEnrollScreen()),
    );
    if (enabled == true) await _loadMe();
  }

  Future<void> _disableMfa() async {
    final passwordCtrl = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Disable two-factor authentication?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Enter your password to confirm.',
              style: TextStyle(color: AppTheme.textMuted, fontSize: 12),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: passwordCtrl,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Password'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Disable')),
        ],
      ),
    );
    if (confirmed != true || passwordCtrl.text.isEmpty) return;
    try {
      await ApiService().disableMfa(passwordCtrl.text);
      await _loadMe();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Two-factor authentication disabled.')),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not disable: wrong password?')),
        );
      }
    }
  }

  Future<void> _changePin() async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => const ChangePinScreen()),
    );
    if (changed == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('PIN updated.')),
      );
    }
  }

  Future<void> _changePassword() async {
    await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => const ChangePasswordScreen()),
    );
  }

  Future<void> _toggleBiometric(bool enable) async {
    if (_biometricBusy) return;
    setState(() => _biometricBusy = true);
    try {
      // Changing the biometric setting (either direction) requires the PIN.
      final verified = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => VerifyPinScreen(
            prompt: enable
                ? 'Enter your PIN to enable biometric unlock'
                : 'Enter your PIN to disable biometric unlock',
          ),
        ),
      );
      if (verified != true) return; // cancelled or failed
      await LockService.setBiometricEnabled(enable);
      if (mounted) setState(() => _biometricEnabled = enable);
    } finally {
      if (mounted) setState(() => _biometricBusy = false);
    }
  }

  Widget _biometricTile() {
    if (!LockService.biometricPlatform) {
      // Desktop: PIN-only, no biometrics to offer.
      return const SizedBox.shrink();
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      decoration: BoxDecoration(
        color: AppTheme.surfaceHigh,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.06)),
      ),
      child: SwitchListTile(
        contentPadding: EdgeInsets.zero,
        secondary: Icon(
          Icons.fingerprint_rounded,
          color: _biometricAvailable ? AppTheme.brand : AppTheme.fg.withValues(alpha: 0.24),
        ),
        title: Text(
          'Biometric unlock',
          style: TextStyle(color: AppTheme.text, fontSize: 14, fontWeight: FontWeight.w500),
        ),
        subtitle: Text(
          _biometricAvailable
              ? 'Use fingerprint or face to unlock'
              : 'No fingerprint or face enrolled on this device',
          style: TextStyle(color: AppTheme.textMuted, fontSize: 12),
        ),
        value: _biometricEnabled && _biometricAvailable,
        onChanged: (_biometricAvailable && !_biometricBusy) ? _toggleBiometric : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SectionLabel('Appearance'),
              const SizedBox(height: 8),
              const AppearanceCard(),
              const SizedBox(height: 28),
              _SectionLabel('Current backend'),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: AppTheme.surfaceHigh,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppTheme.fg.withValues(alpha: 0.08)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.dns_rounded, color: AppTheme.brandLight, size: 20),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        _currentUrl ?? 'Not connected',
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
              const SizedBox(height: 28),
              _SectionLabel('Switch backend'),
              const SizedBox(height: 8),
              Text(
                'The app verifies the target is compatible before switching.',
                style: TextStyle(color: AppTheme.textMuted, fontSize: 14, height: 1.5),
              ),
              const SizedBox(height: 16),
              BackendConnectPanel(
                // Re-create once the stored URL loads so the field pre-fills,
                // and again after a successful switch to show the new current.
                key: ValueKey(_currentUrl),
                initialUrl: _currentUrl,
                actionLabel: 'Switch backend',
                onConnected: (probe) {
                  _load();
                  // The ledgers (and their ids) belong to the old backend: reload them; a changed active ledger re-keys the app.
                  LedgerController.instance.refresh();
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        'Connected to ${probe.name ?? 'backend'}'
                        '${probe.env != null ? ' (${probe.env})' : ''}.',
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(height: 28),
              _SectionLabel('Market data'),
              const SizedBox(height: 8),
              const _MarketDataSection(),
              const SizedBox(height: 28),
              _SectionLabel('Accounts & syncing'),
              const SizedBox(height: 8),
              _SettingsTile(
                icon: Icons.sync_rounded,
                title: 'Accounts & syncing',
                subtitle: 'Choose which accounts sync from your bank and which you keep by hand',
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const AccountsSyncScreen())),
              ),
              const SizedBox(height: 28),
              _SectionLabel('Expense accounts (Plaid)'),
              const SizedBox(height: 8),
              Text(
                'Checking and credit cards — Chase, Capital One, Amex, Discover… '
                'Feeds the Expenses tab. Switch any account to By hand under Accounts & syncing.',
                style: TextStyle(color: AppTheme.textMuted, fontSize: 14, height: 1.5),
              ),
              const SizedBox(height: 12),
              const _ConnectedAccountsSection(purpose: 'expenses'),
              const SizedBox(height: 28),
              _SectionLabel('Investment accounts (Plaid)'),
              const SizedBox(height: 8),
              Text(
                'Brokerage, 401k and IRA — Fidelity, Robinhood, E*TRADE… '
                'Feeds the Invest tab. Switch any account to By hand under Accounts & syncing.',
                style: TextStyle(color: AppTheme.textMuted, fontSize: 14, height: 1.5),
              ),
              const SizedBox(height: 12),
              const _ConnectedAccountsSection(purpose: 'investments'),
              const SizedBox(height: 28),
              _SectionLabel('Plaid keys'),
              const SizedBox(height: 8),
              Text(
                'Your admin manages the Plaid keys each ledger links banks with.',
                style: TextStyle(color: AppTheme.textMuted, fontSize: 14, height: 1.5),
              ),
              const SizedBox(height: 16),
              const _PlaidCredentialsSection(),
              const SizedBox(height: 28),
              _SectionLabel('Categorization'),
              const SizedBox(height: 8),
              _SettingsTile(
                icon: Icons.rule_rounded,
                title: 'Category rules',
                subtitle: 'View, edit or delete what auto-files a transaction',
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const CategoryRulesScreen()),
                ),
              ),
              const SizedBox(height: 8),
              _SettingsTile(
                icon: Icons.file_download_outlined,
                title: 'Export transactions',
                subtitle: 'Download your transactions as a CSV file',
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const ExportScreen()),
                ),
              ),
              const SizedBox(height: 28),
              _SectionLabel('Security'),
              const SizedBox(height: 8),
              _SettingsTile(
                icon: Icons.key_rounded,
                title: 'Change password',
                subtitle: 'Works the same whether you\'re an admin or a regular member',
                onTap: _changePassword,
              ),
              const SizedBox(height: 8),
              // PIN/biometric unlock only exist on the native app — the web
              // build signs in with a password alone (see AppLock's kIsWeb
              // branch), so there's no PIN to change or lock with here.
              if (!kIsWeb) ...[
                _SettingsTile(
                  icon: Icons.password_rounded,
                  title: 'Change PIN',
                  subtitle: 'Requires your current PIN',
                  onTap: _changePin,
                ),
                const SizedBox(height: 8),
              ],
              _biometricTile(),
              const SizedBox(height: 8),
              _SettingsTile(
                icon: Icons.security_rounded,
                title: 'Two-factor authentication',
                subtitle: _me == null
                    ? 'Loading…'
                    : (_me!['mfa_enabled'] == true
                        ? 'Enabled — used at sign-in'
                        : 'Add an authenticator app for sign-in'),
                onTap: _me?['mfa_enabled'] == true ? _disableMfa : _enrollMfa,
              ),
              const SizedBox(height: 8),
              _SettingsTile(
                icon: Icons.logout_rounded,
                title: _loggingOut ? 'Logging out…' : 'Log out',
                subtitle: 'Ends your session on this device',
                onTap: _loggingOut ? () {} : _logout,
              ),
              if (_me?['is_admin'] == true) ...[
                const SizedBox(height: 28),
                _SectionLabel('Administration'),
                const SizedBox(height: 8),
                _SettingsTile(
                  icon: Icons.group_rounded,
                  title: 'Manage users',
                  subtitle: 'Create accounts, reset passwords, hand over admin',
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const AdminUserManagementScreen()),
                  ),
                ),
                const SizedBox(height: 8),
                _SettingsTile(
                  icon: Icons.storage_rounded,
                  title: 'Instance',
                  subtitle: 'Health, backups, logs, restart the backend',
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const AdminOpsScreen()),
                  ),
                ),
              ],
              const SizedBox(height: 28),
              _SectionLabel('About'),
              const SizedBox(height: 8),
              const VersionRows(),
              const ServerClockRows(),
              if (AppUpdater().supported) ...[
                const SizedBox(height: 8),
                _SettingsTile(
                  icon: Icons.system_update_rounded,
                  title: 'Update the app',
                  subtitle: 'Install the newest MoneyMan from your server. You stay signed in.',
                  onTap: () => UpdateSheet.show(context),
                ),
                const SizedBox(height: 8),
              ],
              _InfoRow(label: 'App API version', value: kAppApiVersion),
              _InfoRow(label: 'Active endpoint', value: ApiService().baseUrl),
            ],
          ),
        ),
      ),
    );
  }
}

/// Market-data (price API) status, key management, and a live connection test.
class _MarketDataSection extends StatefulWidget {
  const _MarketDataSection();

  @override
  State<_MarketDataSection> createState() => _MarketDataSectionState();
}

class _MarketDataSectionState extends State<_MarketDataSection> {
  final _api = ApiService();
  bool _loading = true;
  bool _configured = false;
  String _provider = 'twelvedata';

  bool _testing = false;
  Map<String, dynamic>? _testResult;

  @override
  void initState() {
    super.initState();
    _loadStatus();
  }

  Future<void> _loadStatus() async {
    try {
      final s = await _api.getPriceSettings();
      if (!mounted) return;
      setState(() {
        _configured = s['configured'] == true;
        _provider = (s['provider'] as String?) ?? 'twelvedata';
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _updateKey() async {
    // force:true always shows the sheet, even when a key already exists.
    final ok = await ensurePriceApiKey(context, force: true);
    if (ok && mounted) {
      setState(() => _testResult = null);
      await _loadStatus();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Market-data key saved and verified.')),
        );
      }
    }
  }

  Future<void> _test() async {
    setState(() {
      _testing = true;
      _testResult = null;
    });
    try {
      final r = await _api.testPriceSettings();
      if (mounted) setState(() => _testResult = r);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not reach the backend to test.')),
        );
      }
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  String _providerLabel(String p) => switch (p) {
        'finnhub' => 'Finnhub',
        'alphavantage' => 'Alpha Vantage',
        'twelvedata' => 'Twelve Data',
        _ => p.isEmpty ? 'Finnhub' : p,
      };

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Shimmer(
        child: SkeletonBlock(height: 90, radius: 14),
      );
    }
    final color = _configured ? AppTheme.green : AppTheme.amber;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.surfaceHigh,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.08)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(_configured ? Icons.check_circle_rounded : Icons.error_outline_rounded,
                  color: color, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _configured
                      ? 'Connected · ${_providerLabel(_provider)}'
                      : 'No price key set',
                  style: TextStyle(color: AppTheme.text, fontSize: 14, fontWeight: FontWeight.w500),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            _configured
                ? 'Holdings are valued off the previous close, fetched once a day.'
                : 'Add a free key to value holdings and see gains.',
            style: TextStyle(color: AppTheme.textMuted, fontSize: 12, height: 1.4),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _updateKey,
                  icon: const Icon(Icons.key_rounded, size: 18),
                  label: Text(_configured ? 'Change key' : 'Add key'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  onPressed: (_testing || !_configured) ? null : _test,
                  icon: _testing
                      ? const SizedBox(
                          width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.wifi_tethering_rounded, size: 18),
                  label: const Text('Test'),
                ),
              ),
            ],
          ),
          if (_testResult != null) ...[
            const SizedBox(height: 12),
            _buildTestResult(_testResult!),
          ],
        ],
      ),
    );
  }

  Widget _buildTestResult(Map<String, dynamic> r) {
    final valid = r['valid'] == true;
    final sample = r['sample_price'];
    final quoted = (r['quoted'] as num?)?.toInt() ?? 0;
    final total = (r['total'] as num?)?.toInt() ?? 0;
    final results = ((r['results'] as List?) ?? []).cast<Map<String, dynamic>>();
    final failed = results.where((e) => e['price'] == null).toList();

    final headColor = valid ? AppTheme.green : AppTheme.red;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: headColor.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: headColor.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(valid ? Icons.check_circle_rounded : Icons.cancel_rounded,
                  size: 16, color: headColor),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  valid
                      ? 'Key works — AAPL test quote \$${(sample as num).toStringAsFixed(2)}'
                      : 'The key did not return a quote. Double-check it under "Change key".',
                  style: TextStyle(color: headColor, fontWeight: FontWeight.w600, fontSize: 12),
                ),
              ),
            ],
          ),
          if (total > 0) ...[
            const SizedBox(height: 8),
            Text('$quoted of $total holdings priced',
                style: TextStyle(color: AppTheme.textMuted, fontSize: 12, fontWeight: FontWeight.w500)),
            if (failed.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                'No quote for: ${failed.map((e) => e['ticker']).join(', ')}. '
                'These may be mutual funds or symbols the free tier doesn\'t cover — '
                'set a manual price on each in its holding.',
                style: TextStyle(color: AppTheme.textMuted, fontSize: 12, height: 1.35),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

/// Whether the ACTIVE ledger can link banks with Plaid right now. Plaid keys are managed by the instance admin
/// per ledger (Ledgers -> Plaid keys), not entered by each user — this just says where things stand.
class _PlaidCredentialsSection extends StatefulWidget {
  const _PlaidCredentialsSection();

  @override
  State<_PlaidCredentialsSection> createState() => _PlaidCredentialsSectionState();
}

class _PlaidCredentialsSectionState extends State<_PlaidCredentialsSection> {
  final _api = ApiService();
  bool _loading = true;
  bool _configured = false;
  bool _locked = false;
  String _env = 'sandbox';

  @override
  void initState() {
    super.initState();
    _loadStatus();
  }

  Future<void> _loadStatus() async {
    try {
      final s = await _api.getPlaidCredentialsStatus();
      if (!mounted) return;
      setState(() {
        _configured = s['configured'] == true;
        _env = (s['env'] as String?) ?? 'sandbox';
        _locked = s['instance_locked'] == true;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Shimmer(
        child: SkeletonBlock(height: 90, radius: 14),
      );
    }
    final color = _configured ? AppTheme.green : AppTheme.amber;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.surfaceHigh,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.08)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(_configured ? Icons.check_circle_rounded : Icons.error_outline_rounded, color: color, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _configured ? 'Plaid is set up for this ledger · $_env' : 'Plaid isn\'t set up for this ledger',
                  style: TextStyle(color: AppTheme.text, fontSize: 14, fontWeight: FontWeight.w500),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            _configured
                ? 'Banks you link here use the Plaid keys your admin chose for this ledger.'
                : _locked
                    ? 'The server\'s Plaid key is locked after a restart. Ask your admin to unlock it (Administration, Plaid keys).'
                    : 'Ask your admin to add Plaid keys for this ledger before you connect a bank.',
            style: TextStyle(color: AppTheme.textMuted, fontSize: 12, height: 1.4),
          ),
        ],
      ),
    );
  }
}

/// Linked banks (Plaid) of ONE kind — `purpose` is 'expenses' (checking and
/// cards: Chase, Capital One, Amex, Discover…, feeding the Expenses tab) or
/// 'investments' (brokerage/401k/IRA: Fidelity, Robinhood, E*TRADE…, feeding
/// the Invest tab). Each has its own connect button and status list; the
/// manual/auto switch for each lives on its own tab, not here.
class _ConnectedAccountsSection extends StatefulWidget {
  final String purpose;
  const _ConnectedAccountsSection({required this.purpose});

  bool get isInvestments => purpose == 'investments';

  @override
  State<_ConnectedAccountsSection> createState() => _ConnectedAccountsSectionState();
}

class _ConnectedAccountsSectionState extends State<_ConnectedAccountsSection> {
  final _api = ApiService();
  bool _loading = true;
  List<Map<String, dynamic>> _items = [];
  final Set<int> _busyItemIds = {};
  // Fail closed: assume NOT configured until a successful load says
  // otherwise. Defaulting to true meant a failed load (network hiccup,
  // anything) silently left "Connect a bank" showing as available even
  // when nothing had actually been confirmed.
  bool _plaidConfigured = false;
  // The server holds a passphrase-locked Plaid key that the admin has not unlocked since the last restart.
  bool _plaidLocked = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final results = await Future.wait([_api.getPlaidItems(), _api.getMe()]);
      var locked = false;
      if ((results[1] as Map<String, dynamic>)['plaid_configured'] != true) {
        try {
          locked = (await _api.getPlaidCredentialsStatus())['instance_locked'] == true;
        } catch (_) {} // only decides which words to show
      }
      if (!mounted) return;
      setState(() {
        _plaidLocked = locked;
        _items = (results[0] as List<dynamic>)
            .cast<Map<String, dynamic>>()
            .where((i) => (i['purpose'] as String? ?? 'expenses') == widget.purpose)
            .toList();
        _plaidConfigured = (results[1] as Map<String, dynamic>)['plaid_configured'] == true;
        _loading = false;
      });
    } catch (_) {
      // Fail closed here too — a failed load must not leave a stale "yes,
      // configured" from a previous successful call standing.
      if (mounted) {
        setState(() {
          _plaidConfigured = false;
          _loading = false;
        });
      }
    }
  }

  // Connecting only needs Plaid to be set up. Whether the synced accounts
  // are SHOWN is the Manual/Auto switch on the Expenses / Invest tab.
  bool get _canConnect => _plaidConfigured;

  Future<void> _connect() async {
    if (!_canConnect) return;
    final added = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => PlaidLinkScreen(purpose: widget.purpose)),
    );
    if (added == true && mounted) {
      setState(() => _loading = true);
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(widget.isInvestments
                ? 'Connected. Switch Invest to Auto to see it.'
                : 'Connected. Switch Expenses to Auto to see it.'),
          ),
        );
      }
    }
  }

  Future<void> _enableInvestments(Map<String, dynamic> item) async {
    final done = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => PlaidLinkScreen(
          updateItemId: item['id'] as int,
          updateInstitutionName: item['institution_name'] as String?,
        ),
      ),
    );
    if (done == true && mounted) {
      setState(() => _loading = true);
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Investments enabled and synced.')),
        );
      }
    }
  }

  Future<void> _rescanCategories(int itemId) async {
    setState(() => _busyItemIds.add(itemId));
    try {
      await _api.rescanPlaidCategories(itemId);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Re-categorized uncategorized transactions using Plaid\'s categories.')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Re-scan failed: ${errorText(e)}')));
      }
    } finally {
      if (mounted) setState(() => _busyItemIds.remove(itemId));
    }
  }

  /// "Ask bank to re-check": Plaid goes to the bank now. What it finds arrives a minute or so later, so the message says to wait; the
  /// server syncs the bank again by itself, and the list is refreshed here once in the meantime.
  Future<void> _recheck(int itemId) async {
    setState(() => _busyItemIds.add(itemId));
    try {
      final result = await _api.recheckPlaidItem(itemId);
      if (!mounted) return;
      final added = result['added'] as int? ?? 0;
      final asked = result['asked'] == true;
      final note = result['note'] as String?;
      final text = asked
          ? (added > 0
              ? 'Asked the bank to re-check. $added new so far; more can take a minute or two and will appear by themselves.'
              : 'Asked the bank to re-check. New transactions can take a minute or two and will appear by themselves.')
          : 'Plaid could not be asked just now${note == null ? '' : ' ($note)'}. Synced what it already has: $added new.';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text), duration: const Duration(seconds: 6)));
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(errorText(e, fallback: 'Could not ask the bank to re-check. Please try again.'))),
        );
        await _load();
      }
    } finally {
      if (mounted) setState(() => _busyItemIds.remove(itemId));
    }
  }

  Future<void> _sync(int itemId) async {
    setState(() => _busyItemIds.add(itemId));
    try {
      final result = await _api.syncPlaidItem(itemId);
      if (!mounted) return;
      final added = result['added'] as int? ?? 0;
      final modified = result['modified'] as int? ?? 0;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Synced: $added new, $modified updated.')),
      );
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(errorText(e, fallback: 'Sync failed. Please try again.'))),
        );
        await _load(); // the bank's state changed (retry time, what went wrong): show it
      }
    } finally {
      if (mounted) setState(() => _busyItemIds.remove(itemId));
    }
  }

  /// Plaid Link in update mode for one bank (the repair): returns the bank's new state, or null if the member backed out.
  Future<Map<String, dynamic>?> _runRepair(int itemId) {
    final name = _items.where((i) => i['id'] == itemId).map((i) => i['institution_name'] as String?).firstOrNull;
    return Navigator.push<Map<String, dynamic>>(
      context,
      MaterialPageRoute(builder: (_) => PlaidLinkScreen(repairItemId: itemId, updateInstitutionName: name)),
    );
  }

  /// A bank that is fine opens its history; one with a problem opens the sheet that explains it and fixes it.
  Future<void> _openBank(Map<String, dynamic> item) async {
    final s = BankStatus.fromItem(item);
    final id = item['id'] as int;
    final name = item['institution_name'] as String? ?? 'Bank';
    if (s.health == BankHealth.disconnected) {
      await _connect();
      return;
    }
    if (s.isHealthy && !s.attention) {
      await showBankTimelineSheet(context, itemId: id, bankName: name, api: _api);
      return;
    }
    final changed = await showBankRepairSheet(context, item: item, runRepair: _runRepair, onConnectAgain: _connect, api: _api);
    if (changed == true && mounted) await _load();
  }

  Future<void> _disconnect(int itemId, String? institutionName) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Disconnect bank?'),
        content: Text(
          'MoneyMan will stop syncing new transactions from '
          '${institutionName ?? 'this bank'}. Transactions already synced '
          'stay in the app.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Disconnect')),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() => _busyItemIds.add(itemId));
    try {
      await _api.disconnectPlaidItem(itemId);
      if (mounted) await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not disconnect: ${errorText(e)}')),
        );
      }
    } finally {
      if (mounted) setState(() => _busyItemIds.remove(itemId));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Shimmer(
        child: SkeletonBlock(height: 90, radius: 14),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final item in _items) ...[
          BankCard(
            item: item,
            busy: _busyItemIds.contains(item['id'] as int),
            now: DateTime.now().toUtc(),
            onOpen: () => _openBank(item),
            onSync: () => _sync(item['id'] as int),
            onFix: () => _openBank(item),
            onConnectAgain: _connect,
            onEnableInvestments: () => _enableInvestments(item),
            onRecheck: widget.isInvestments ? null : () => _recheck(item['id'] as int),
            onRescan: widget.isInvestments ? null : () => _rescanCategories(item['id'] as int),
            onDisconnect: () => _disconnect(item['id'] as int, item['institution_name'] as String?),
          ),
          const SizedBox(height: 8),
        ],
        if (_canConnect)
          OutlinedButton.icon(
            onPressed: _connect,
            icon: const Icon(Icons.add_link_rounded, size: 18),
            label: Text(widget.isInvestments ? 'Connect a brokerage' : 'Connect a bank'),
          )
        else
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppTheme.surfaceHigh,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppTheme.fg.withValues(alpha: 0.08)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline_rounded, color: AppTheme.textFaint, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _plaidLocked
                        ? 'The server\'s Plaid key is locked after a restart. The admin unlocks it under Administration, Ledgers, '
                          'Plaid keys. Until then, everything can be entered by hand or imported from a statement.'
                        : !_plaidConfigured
                            ? 'Plaid isn\'t set up on this server yet — add a Plaid client ID '
                              'and secret under Plaid keys below (or ask your admin to set one instance-wide) '
                              'to connect an account. Until then, everything can be entered '
                              'by hand or imported from a statement.'
                            : 'Connect an account to get started.',
                    style: TextStyle(color: AppTheme.textMuted, fontSize: 12, height: 1.4),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final String text;
  const _SectionLabel(this.text);
  @override
  Widget build(BuildContext context) => Text(
        text,
        style: TextStyle(
          color: AppTheme.textFaint,
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
      );
}

class _SettingsTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  const _SettingsTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppTheme.surfaceHigh,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppTheme.fg.withValues(alpha: 0.06)),
          ),
          child: Row(
            children: [
              Icon(icon, color: AppTheme.brandLight, size: 20),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        style: TextStyle(
                            color: AppTheme.text,
                            fontSize: 14,
                            fontWeight: FontWeight.w500)),
                    const SizedBox(height: 2),
                    Text(subtitle,
                        style: TextStyle(color: AppTheme.textMuted, fontSize: 12)),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: AppTheme.textFaint),
            ],
          ),
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  final String label;
  final String value;
  const _InfoRow({required this.label, required this.value});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: TextStyle(color: AppTheme.textMuted, fontSize: 14)),
            const SizedBox(width: 16),
            Expanded(
              child: Text(
                value,
                textAlign: TextAlign.right,
                style: TextStyle(color: AppTheme.text, fontSize: 14),
              ),
            ),
          ],
        ),
      );
}
