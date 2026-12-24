import 'package:flutter/material.dart';
import 'package:frontend/core/app_version.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';

/// "App version" and "Server version" rows for Settings. The server version is read from the connected backend; if it differs from the
/// app's, a note says so, because the app and server are released together.
class VersionRows extends StatefulWidget {
  final ApiService? api;
  const VersionRows({super.key, this.api});

  @override
  State<VersionRows> createState() => _VersionRowsState();
}

class _VersionRowsState extends State<VersionRows> {
  late final ApiService _api = widget.api ?? ApiService();
  bool _loading = true;
  String? _server;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    String? v;
    try {
      v = await _api.getServerAppVersion();
    } catch (_) {
      v = null;
    }
    if (mounted) {
      setState(() {
        _server = v;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final mismatch = !_loading && _server != null && _server != kAppVersion;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _row('App version', kAppVersion, key: const ValueKey('app-version')),
        _row('Server version', _loading ? '…' : (_server ?? 'Not reported'), key: const ValueKey('server-version')),
        if (mismatch)
          Padding(
            key: ValueKey('version-mismatch'),
            padding: EdgeInsets.only(top: 4, bottom: 4),
            child: Text(
              'The app and the server are on different releases. Update both to the same version so every feature works.',
              style: TextStyle(color: AppTheme.amber, fontSize: 12, height: 1.4),
            ),
          ),
      ],
    );
  }

  Widget _row(String label, String value, {Key? key}) => Padding(
        key: key,
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: TextStyle(color: AppTheme.textMuted, fontSize: 14)),
            const SizedBox(width: 16),
            Expanded(child: Text(value, textAlign: TextAlign.right, style: TextStyle(color: AppTheme.text, fontSize: 14))),
          ],
        ),
      );
}
