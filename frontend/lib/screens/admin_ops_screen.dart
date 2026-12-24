import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/skeleton.dart';
import 'package:frontend/core/error_text.dart';

/// Admin-only: instance health, backup create/list/restore, log viewing, and
/// a restart button. Talks to the /api/admin/* endpoints added alongside
/// this screen (routers/admin_ops_router.py).
class AdminOpsScreen extends StatefulWidget {
  const AdminOpsScreen({super.key});

  @override
  State<AdminOpsScreen> createState() => _AdminOpsScreenState();
}

class _AdminOpsScreenState extends State<AdminOpsScreen> {
  final _api = ApiService();
  Map<String, dynamic>? _health;
  List<Map<String, dynamic>> _backups = [];
  List<String> _logLines = [];
  String? _logLevelFilter;
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _loadAll();
  }

  Future<void> _loadAll() async {
    setState(() => _loading = true);
    await Future.wait([_loadHealth(), _loadBackups(), _loadLogs()]);
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _loadHealth() async {
    try {
      final health = await _api.adminGetHealth();
      if (mounted) setState(() => _health = health);
    } catch (_) {
      // Surfaced via the health card itself showing no data.
    }
  }

  Future<void> _loadBackups() async {
    try {
      final backups = await _api.adminGetBackups();
      if (mounted) setState(() => _backups = backups.cast<Map<String, dynamic>>());
    } catch (_) {}
  }

  Future<void> _loadLogs() async {
    try {
      final lines = await _api.adminGetLogs(lines: 200, level: _logLevelFilter);
      if (mounted) setState(() => _logLines = lines);
    } catch (_) {}
  }

  Future<void> _createBackup() async {
    setState(() => _busy = true);
    try {
      await _api.adminCreateBackup();
      await _loadBackups();
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Backup created.')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Backup failed: ${errorText(e)}')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmRestore(String filename) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Restore this backup?'),
        content: Text(
          'This overwrites the live database with "$filename". A safety '
          'snapshot of the current database is taken first, so this can be '
          'undone by restoring that snapshot. The backend restarts '
          'automatically afterward.',
          style: const TextStyle(fontSize: 14),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.red),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Restore'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() => _busy = true);
    try {
      await _api.adminRestoreBackup(filename);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Restored. The backend is restarting…')),
        );
      }
    } catch (e) {
      // A restart-triggering call very often surfaces as a network error
      // even on success, since the process exits mid-response — don't treat
      // this as a hard failure.
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Restore sent. The backend is restarting…')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmRestart() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Restart the backend?'),
        content: const Text(
          'The server process exits and docker-compose\'s restart policy '
          'brings it back up. This takes a few seconds; anyone using the app '
          'will briefly lose connection.',
          style: TextStyle(fontSize: 14),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.red),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Restart'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      await _api.adminRestartBackend();
    } catch (_) {
      // Expected — the process exits before the response finishes.
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Restart sent. Reconnecting in a few seconds…')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Instance'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            tooltip: 'Refresh',
            onPressed: _loading ? null : _loadAll,
          ),
        ],
      ),
      body: SafeArea(
        child: _loading
            ? Shimmer(
                child: ListView(
                  physics: const NeverScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
                  children: const [
                    SkeletonBlock(height: 100),
                    SizedBox(height: 24),
                    SkeletonBlock(height: 140),
                    SizedBox(height: 24),
                    SkeletonBlock(height: 160),
                  ],
                ),
              )
            : RefreshIndicator(
                onRefresh: _loadAll,
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
                  children: [
                    _sectionLabel('Health'),
                    _healthCard(),
                    const SizedBox(height: 24),
                    _sectionLabel('Backups'),
                    _backupsCard(),
                    const SizedBox(height: 24),
                    _sectionLabel('Logs'),
                    _logsCard(),
                    const SizedBox(height: 24),
                    _sectionLabel('Email (SMTP)'),
                    const _EmailSettingsSection(),
                    const SizedBox(height: 24),
                    _sectionLabel('Danger zone'),
                    _restartCard(),
                  ],
                ),
              ),
      ),
    );
  }

  Widget _sectionLabel(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(
          text,
          style: TextStyle(
            color: AppTheme.textFaint,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      );

  Widget _card({required Widget child}) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppTheme.surfaceHigh,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppTheme.fg.withValues(alpha: 0.08)),
        ),
        child: child,
      );

  Widget _healthCard() {
    final h = _health;
    if (h == null) {
      return _card(
        child: Text('Could not reach the backend.',
            style: TextStyle(color: AppTheme.red, fontSize: 14)),
      );
    }
    final dbOk = h['db_ok'] == true;
    final uptime = Duration(seconds: (h['uptime_seconds'] as num).toInt());
    final freeGb = (h['disk_free_bytes'] as num) / (1024 * 1024 * 1024);
    final totalGb = (h['disk_total_bytes'] as num) / (1024 * 1024 * 1024);
    final plaidUsed = (h['plaid_production_items_used'] as num?)?.toInt();
    final plaidLimit = (h['plaid_production_item_limit'] as num?)?.toInt();
    final plaidNearLimit = plaidUsed != null && plaidLimit != null && plaidUsed >= plaidLimit - 2;
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                dbOk ? Icons.check_circle_rounded : Icons.error_rounded,
                color: dbOk ? AppTheme.green : AppTheme.red,
                size: 18,
              ),
              const SizedBox(width: 8),
              Text(dbOk ? 'Database reachable' : 'Database unreachable',
                  style: TextStyle(color: AppTheme.text, fontWeight: FontWeight.w500)),
            ],
          ),
          const SizedBox(height: 8),
          Text('Uptime: ${_formatDuration(uptime)}',
              style: TextStyle(color: AppTheme.textMuted, fontSize: 12)),
          const SizedBox(height: 4),
          Text(
            'Disk free: ${freeGb.toStringAsFixed(1)} GB / ${totalGb.toStringAsFixed(1)} GB',
            style: TextStyle(color: AppTheme.textMuted, fontSize: 12),
          ),
          if (plaidUsed != null && plaidLimit != null) ...[
            const SizedBox(height: 4),
            Row(
              children: [
                if (plaidNearLimit) ...[
                  Icon(Icons.warning_amber_rounded, color: AppTheme.amber, size: 14),
                  const SizedBox(width: 8),
                ],
                Text(
                  'Plaid production connections: $plaidUsed / $plaidLimit',
                  style: TextStyle(
                    color: plaidNearLimit ? AppTheme.amber : AppTheme.textMuted,
                    fontSize: 12,
                    fontWeight: plaidNearLimit ? FontWeight.w500 : FontWeight.normal,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  String _formatDuration(Duration d) {
    if (d.inDays > 0) return '${d.inDays}d ${d.inHours % 24}h';
    if (d.inHours > 0) return '${d.inHours}h ${d.inMinutes % 60}m';
    return '${d.inMinutes}m';
  }

  Widget _backupsCard() {
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('${_backups.length} backup(s) on disk',
                    style: TextStyle(color: AppTheme.textMuted, fontSize: 12)),
              ),
              OutlinedButton.icon(
                onPressed: _busy ? null : _createBackup,
                icon: const Icon(Icons.add_rounded, size: 16),
                label: const Text('Back up now'),
              ),
            ],
          ),
          if (_backups.isNotEmpty) ...[
            const SizedBox(height: 12),
            ...(_backups.take(10).map((b) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Icon(Icons.description_outlined, size: 15, color: AppTheme.textFaint),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          b['filename'] as String,
                          style: TextStyle(
                              color: AppTheme.text, fontSize: 12, fontFamily: 'monospace'),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Text(
                        '${((b['size_bytes'] as num) / 1024).toStringAsFixed(0)} KB',
                        style: TextStyle(color: AppTheme.textFaint, fontSize: 12),
                      ),
                      const SizedBox(width: 8),
                      TextButton(
                        onPressed: _busy ? null : () => _confirmRestore(b['filename'] as String),
                        child: const Text('Restore', style: TextStyle(fontSize: 12)),
                      ),
                    ],
                  ),
                ))),
          ],
        ],
      ),
    );
  }

  Widget _logsCard() {
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('Recent log lines',
                    style: TextStyle(color: AppTheme.textMuted, fontSize: 12)),
              ),
              DropdownButton<String?>(
                value: _logLevelFilter,
                hint: const Text('All levels', style: TextStyle(fontSize: 12)),
                underline: const SizedBox.shrink(),
                dropdownColor: AppTheme.surfaceHigh,
                items: const [
                  DropdownMenuItem(value: null, child: Text('All levels')),
                  DropdownMenuItem(value: 'ERROR', child: Text('Errors only')),
                  DropdownMenuItem(value: 'WARNING', child: Text('Warnings+')),
                  DropdownMenuItem(value: 'INFO', child: Text('Info+')),
                ],
                onChanged: (v) {
                  setState(() => _logLevelFilter = v);
                  _loadLogs();
                },
              ),
            ],
          ),
          const SizedBox(height: 8),
          // The newest lines, laid out in the page itself: a scroll area nested in the page swallows the swipes meant for the page.
          // The full list opens on its own screen.
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: AppTheme.surfaceHigh,
              borderRadius: BorderRadius.circular(8),
            ),
            child: _logLines.isEmpty
                ? Padding(
                    padding: const EdgeInsets.symmetric(vertical: 24),
                    child: Center(
                      child: Text('No log lines.',
                          style: TextStyle(color: AppTheme.textFaint, fontSize: 12)),
                    ),
                  )
                : _LogLinesView(lines: _logLines.length > _kLogPreviewLines
                    ? _logLines.sublist(_logLines.length - _kLogPreviewLines)
                    : _logLines),
          ),
          if (_logLines.length > _kLogPreviewLines) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => _LogViewerScreen(lines: _logLines)),
                ),
                icon: const Icon(Icons.open_in_full_rounded, size: 16),
                label: Text('View all ${_logLines.length} lines'),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _restartCard() {
    return _card(
      child: Row(
        children: [
          Expanded(
            child: Text(
              'Restart the backend process. Brief downtime while it comes back up.',
              style: TextStyle(color: AppTheme.textMuted, fontSize: 12),
            ),
          ),
          const SizedBox(width: 12),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(foregroundColor: AppTheme.red),
            onPressed: _confirmRestart,
            icon: const Icon(Icons.restart_alt_rounded, size: 16),
            label: const Text('Restart'),
          ),
        ],
      ),
    );
  }
}

/// Instance-wide SMTP relay used for invite emails, self-service password
/// reset, and the annual password-change reminder. Bring-your-own SMTP —
/// there's no built-in mail sending. The password field is always shown
/// blank (the backend never echoes a stored password back); leaving it
/// blank on save keeps whatever password is already stored
/// (instance_settings_service.set_smtp_settings).
class _EmailSettingsSection extends StatefulWidget {
  const _EmailSettingsSection();

  @override
  State<_EmailSettingsSection> createState() => _EmailSettingsSectionState();
}

class _EmailSettingsSectionState extends State<_EmailSettingsSection> {
  final _api = ApiService();
  final _formKey = GlobalKey<FormState>();
  final _hostCtrl = TextEditingController();
  final _portCtrl = TextEditingController(text: '587');
  final _usernameCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _fromCtrl = TextEditingController();
  final _testToCtrl = TextEditingController();
  String _encryption = 'starttls';

  bool _loading = true;
  bool _configured = false;
  bool _saving = false;
  bool _testing = false;
  String? _testResult;
  bool _testOk = false;

  @override
  void initState() {
    super.initState();
    _loadStatus();
  }

  @override
  void dispose() {
    _hostCtrl.dispose();
    _portCtrl.dispose();
    _usernameCtrl.dispose();
    _passwordCtrl.dispose();
    _fromCtrl.dispose();
    _testToCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadStatus() async {
    try {
      final s = await _api.getEmailSettings();
      if (!mounted) return;
      setState(() {
        _configured = s['configured'] == true;
        _hostCtrl.text = (s['smtp_host'] as String?) ?? '';
        _portCtrl.text = ((s['smtp_port'] as num?)?.toInt() ?? 587).toString();
        _usernameCtrl.text = (s['smtp_username'] as String?) ?? '';
        _fromCtrl.text = (s['smtp_from_address'] as String?) ?? '';
        _encryption = (s['smtp_encryption'] as String?) ?? 'starttls';
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() {
      _saving = true;
      _testResult = null;
    });
    try {
      await _api.updateEmailSettings(
        smtpHost: _hostCtrl.text.trim(),
        smtpPort: int.tryParse(_portCtrl.text.trim()) ?? 587,
        smtpUsername: _usernameCtrl.text.trim(),
        smtpPassword: _passwordCtrl.text,
        smtpFromAddress: _fromCtrl.text.trim(),
        smtpEncryption: _encryption,
      );
      _passwordCtrl.clear();
      await _loadStatus();
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Email settings saved.')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Could not save: ${errorText(e)}')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _sendTest() async {
    if (_testToCtrl.text.trim().isEmpty) return;
    setState(() {
      _testing = true;
      _testResult = null;
    });
    try {
      await _api.testEmailSettings(_testToCtrl.text.trim());
      if (mounted) {
        setState(() {
          _testOk = true;
          _testResult = 'Test email sent to ${_testToCtrl.text.trim()}.';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _testOk = false;
          _testResult = 'Could not send a test email. Double-check the settings above.';
        });
      }
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Shimmer(child: SkeletonBlock(height: 90, radius: 14));
    }
    final color = _configured ? AppTheme.green : AppTheme.amber;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.surfaceHigh,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.08)),
      ),
      child: Form(
        key: _formKey,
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
                    _configured ? 'Email configured' : 'Email not configured',
                    style: TextStyle(color: AppTheme.text, fontSize: 14, fontWeight: FontWeight.w500),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Powers invite emails, self-service "forgot password", and an annual '
              'password-change reminder. Bring your own SMTP relay.',
              style: TextStyle(color: AppTheme.textMuted, fontSize: 12, height: 1.4),
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _hostCtrl,
              decoration: const InputDecoration(labelText: 'SMTP host', isDense: true),
              validator: (v) => (v == null || v.trim().isEmpty) ? 'Required' : null,
            ),
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _portCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Port', isDense: true),
                    validator: (v) => (int.tryParse(v?.trim() ?? '') == null) ? 'Invalid' : null,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 2,
                  child: DropdownButtonFormField<String>(
                    initialValue: _encryption,
                    decoration: const InputDecoration(labelText: 'Encryption', isDense: true),
                    dropdownColor: AppTheme.surfaceHigh,
                    items: const [
                      DropdownMenuItem(value: 'none', child: Text('None')),
                      DropdownMenuItem(value: 'starttls', child: Text('STARTTLS')),
                      DropdownMenuItem(value: 'ssl', child: Text('SSL/TLS')),
                    ],
                    onChanged: (v) => setState(() => _encryption = v ?? 'starttls'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _usernameCtrl,
              decoration: const InputDecoration(labelText: 'Username (optional)', isDense: true),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _passwordCtrl,
              obscureText: true,
              decoration: InputDecoration(
                labelText: 'Password',
                isDense: true,
                hintText: _configured ? 'Unchanged — leave blank to keep it' : null,
              ),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _fromCtrl,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(labelText: 'From address', isDense: true),
              validator: (v) => (v == null || !v.contains('@')) ? 'Enter a valid email' : null,
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _saving ? null : _save,
                icon: _saving
                    ? const SizedBox(
                        width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.save_outlined, size: 18),
                label: const Text('Save'),
              ),
            ),
            Divider(height: 32, color: AppTheme.fg.withValues(alpha: 0.12)),
            Text('Send a test email',
                style: TextStyle(color: AppTheme.textMuted, fontSize: 12, fontWeight: FontWeight.w500)),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _testToCtrl,
                    keyboardType: TextInputType.emailAddress,
                    decoration: const InputDecoration(labelText: 'Send test to', isDense: true),
                    enabled: _configured && !_testing,
                  ),
                ),
                const SizedBox(width: 12),
                OutlinedButton.icon(
                  onPressed: (!_configured || _testing) ? null : _sendTest,
                  icon: _testing
                      ? const SizedBox(
                          width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.send_outlined, size: 16),
                  label: const Text('Test'),
                ),
              ],
            ),
            if (_testResult != null) ...[
              const SizedBox(height: 8),
              Text(
                _testResult!,
                style: TextStyle(
                  color: _testOk ? AppTheme.green : AppTheme.red,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// How many of the newest log lines the Instance page shows in place; the rest are one tap away.
const int _kLogPreviewLines = 8;

/// Log lines, oldest first, errors red and warnings amber. Not scrollable itself: the caller decides what scrolls.
class _LogLinesView extends StatelessWidget {
  final List<String> lines;
  const _LogLinesView({required this.lines});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final line in lines)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 1.5),
            child: Text(
              line,
              style: TextStyle(
                color: line.contains(' ERROR ')
                    ? AppTheme.red
                    : line.contains(' WARNING ')
                        ? AppTheme.amber
                        : AppTheme.textMuted,
                fontSize: 11,
                fontFamily: 'monospace',
              ),
            ),
          ),
      ],
    );
  }
}

/// Every fetched log line on a screen of its own (newest at the bottom, opened scrolled to it).
class _LogViewerScreen extends StatefulWidget {
  final List<String> lines;
  const _LogViewerScreen({required this.lines});

  @override
  State<_LogViewerScreen> createState() => _LogViewerScreenState();
}

class _LogViewerScreenState extends State<_LogViewerScreen> {
  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Logs')),
      body: SafeArea(
        child: SingleChildScrollView(
          controller: _scroll,
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          child: _LogLinesView(lines: widget.lines),
        ),
      ),
    );
  }
}
