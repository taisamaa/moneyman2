/// Update the app from inside the app (v0.13.1). Asks this server which app version it carries, and if that is newer downloads it,
/// checks the file's hash and hands it to Android's installer. Sign-in and PIN are kept: it is the same app, replaced in place.
library;

import 'package:flutter/material.dart';
import 'package:frontend/core/app_version.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/services/app_updater.dart';

enum _Step { checking, upToDate, available, needsPermission, downloading, handedOver, error }

class UpdateSheet extends StatefulWidget {
  final ApiService api;
  final AppUpdater updater;
  const UpdateSheet({super.key, required this.api, required this.updater});

  static Future<void> show(BuildContext context, {ApiService? api, AppUpdater? updater}) => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (_) => UpdateSheet(api: api ?? ApiService(), updater: updater ?? AppUpdater()),
      );

  @override
  State<UpdateSheet> createState() => _UpdateSheetState();
}

class _UpdateSheetState extends State<UpdateSheet> with WidgetsBindingObserver {
  _Step _step = _Step.checking;
  Map<String, dynamic>? _info;
  double _progress = 0;
  String? _error;
  bool _auto = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.updater.autoCheck().then((v) {
      if (mounted) setState(() => _auto = v);
    });
    _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Coming back from Android's "allow installs" screen: carry on without another tap.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _step == _Step.needsPermission) _install();
  }

  Future<void> _check() async {
    setState(() => _step = _Step.checking);
    try {
      final info = await widget.api.getAppUpdate();
      if (!mounted) return;
      final newer = info['available'] == true && compareVersions(info['version'] as String, kAppVersion) > 0;
      setState(() {
        _info = info;
        _step = newer ? _Step.available : _Step.upToDate;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _step = _Step.error;
        _error = 'Could not reach your server to look for an update. Check your connection and try again.';
      });
    }
  }

  Future<void> _install() async {
    final info = _info!;
    try {
      if (!await widget.updater.canInstall()) {
        setState(() => _step = _Step.needsPermission);
        return;
      }
      setState(() {
        _step = _Step.downloading;
        _progress = 0;
      });
      final path = await widget.updater.downloadPath(info['version'] as String);
      await widget.api.downloadAppUpdate(path, (p) {
        if (mounted) setState(() => _progress = p);
      });
      if (!await widget.updater.matches(path, info['sha256'] as String)) {
        await widget.updater.delete(path);
        if (!mounted) return;
        setState(() {
          _step = _Step.error;
          _error = 'The download was damaged, so it was not installed. Try again.';
        });
        return;
      }
      final verdict = await widget.updater.checkApk(path);
      if (verdict != 'ok') {
        await widget.updater.delete(path);
        if (!mounted) return;
        setState(() {
          _step = _Step.error;
          _error = switch (verdict) {
            'other_package' => 'This update is for a different MoneyMan install (for example the production app on a test app), so it was not installed.',
            'other_signature' =>
              'This update was signed with a different key than the app you have, so Android would refuse it. Nothing was changed. Ask whoever runs your server to build the update on the same machine.',
            _ => 'The downloaded file could not be read as an app, so it was not installed. Try again.',
          };
        });
        return;
      }
      await widget.updater.install(path);
      if (mounted) setState(() => _step = _Step.handedOver);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _step = _Step.error;
        _error = 'The update could not be downloaded or started. Check your connection and try again.';
      });
    }
  }

  static String _mb(num bytes) => '${(bytes / (1024 * 1024)).toStringAsFixed(0)} MB';

  @override
  Widget build(BuildContext context) {
    final info = _info;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 8, 20, 20 + MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          const Text('App update', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
          const SizedBox(height: 12),
          if (_step == _Step.checking)
            const Row(children: [SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)), SizedBox(width: 12), Text('Checking your server…')]),
          if (_step == _Step.upToDate) ...[
            Row(children: [
              Icon(Icons.check_circle_outline_rounded, color: AppTheme.green),
              const SizedBox(width: 8),
              Expanded(child: Text('MoneyMan $kAppVersion is the latest version your server has.', key: const ValueKey('up-to-date'))),
            ]),
            const SizedBox(height: 8),
            Text('New versions arrive here once your server is updated.', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
          ],
          if (_step == _Step.available && info != null) ...[
            Text('MoneyMan ${info['version']} is available', key: const ValueKey('update-title'), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Text('You have $kAppVersion · ${_mb(info['size'] as num)}', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
            if ((info['notes'] as String).isNotEmpty) ...[
              const SizedBox(height: 12),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 220),
                child: SingleChildScrollView(child: Text(info['notes'] as String, style: TextStyle(fontSize: 14, height: 1.4, color: AppTheme.textMuted))),
              ),
            ],
            const SizedBox(height: 12),
            Text('You stay signed in and your PIN is kept. Android asks you to confirm the install.', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
            const SizedBox(height: 12),
            SizedBox(width: double.infinity, child: FilledButton(key: const ValueKey('update-install'), onPressed: _install, child: const Text('Download and install'))),
          ],
          if (_step == _Step.needsPermission) ...[
            const Text('Allow MoneyMan to install updates', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            Text('Android needs your OK once before an app can install an update. Turn on "Allow from this source", then come back; the download starts by itself.',
                style: TextStyle(fontSize: 14, height: 1.4, color: AppTheme.textMuted)),
            const SizedBox(height: 12),
            SizedBox(width: double.infinity, child: FilledButton(key: const ValueKey('update-permission'), onPressed: widget.updater.openInstallSettings, child: const Text('Open settings'))),
          ],
          if (_step == _Step.downloading) ...[
            Text('Downloading ${info?['version'] ?? ''}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            const SizedBox(height: 12),
            LinearProgressIndicator(key: const ValueKey('update-progress'), value: _progress, minHeight: 8, borderRadius: BorderRadius.circular(4)),
            const SizedBox(height: 8),
            Text('${(_progress * 100).round()}%', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
          ],
          if (_step == _Step.handedOver) ...[
            Row(children: [
              Icon(Icons.check_circle_outline_rounded, color: AppTheme.green),
              const SizedBox(width: 8),
              const Expanded(child: Text('Downloaded and checked.', key: ValueKey('handed-over'), style: TextStyle(fontWeight: FontWeight.w500))),
            ]),
            const SizedBox(height: 8),
            Text('Tap Install when Android asks. MoneyMan closes, then open it again: you will still be signed in.', style: TextStyle(fontSize: 14, height: 1.4, color: AppTheme.textMuted)),
          ],
          if (_step == _Step.error) ...[
            Text(_error ?? 'Something went wrong.', key: const ValueKey('update-error'), style: TextStyle(color: AppTheme.red)),
            const SizedBox(height: 12),
            OutlinedButton(onPressed: _check, child: const Text('Try again')),
          ],
          const Divider(height: 28),
          SwitchListTile(
            key: const ValueKey('update-auto'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Check automatically', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
            subtitle: Text('Asks your server once a day when you open the app.', style: TextStyle(fontSize: 12, color: AppTheme.textFaint)),
            value: _auto,
            onChanged: (v) {
              setState(() => _auto = v);
              widget.updater.setAutoCheck(v);
            },
          ),
        ]),
      ),
    );
  }
}
