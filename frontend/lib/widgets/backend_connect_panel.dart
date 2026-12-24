import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:frontend/core/data_refresh.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/services/backend_config.dart';

/// Reusable URL entry + compatibility probe used by both the first-launch
/// setup screen and the settings switch screen. On a successful connect it
/// persists the URL, points [ApiService] at it, and calls [onConnected].
class BackendConnectPanel extends StatefulWidget {
  /// Pre-filled value (current backend on settings, suggested default on first
  /// launch).
  final String? initialUrl;

  /// Label for the primary action button, e.g. "Connect" or "Switch backend".
  final String actionLabel;

  /// Invoked after the URL has been saved and [ApiService] reconfigured.
  final void Function(BackendProbe probe) onConnected;

  const BackendConnectPanel({
    super.key,
    this.initialUrl,
    required this.actionLabel,
    required this.onConnected,
  });

  @override
  State<BackendConnectPanel> createState() => _BackendConnectPanelState();
}

class _BackendConnectPanelState extends State<BackendConnectPanel> {
  late final TextEditingController _ctrl;
  bool _busy = false;
  BackendProbe? _lastProbe;
  String? _statusOverride;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.initialUrl ?? '');
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _commit(String url, BackendProbe probe) async {
    await BackendConfig.setBaseUrl(url);
    ApiService().configure(url);
    // Any tabs already on screen still hold the old backend's data.
    DataRefresh.bump();
    if (!mounted) return;
    widget.onConnected(probe);
  }

  Future<void> _attempt() async {
    final raw = _ctrl.text.trim();
    if (raw.isEmpty) {
      setState(() => _statusOverride = 'Enter a backend address first.');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _statusOverride = null;
      _lastProbe = null;
    });

    final probe = await ApiService().probeVersion(raw);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _lastProbe = probe;
    });

    switch (decideSwitch(probe)) {
      case SwitchDecision.allow:
        await _commit(raw, probe);
        break;
      case SwitchDecision.block:
        // Status panel already shows the reason; nothing else to do.
        break;
      case SwitchDecision.warn:
        final proceed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Compatibility warning'),
            content: Text(
              '${probe.summary}\n\nThis is a debug build, so you can connect '
              'anyway for dev work. The app may misbehave against an '
              'incompatible backend.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Connect anyway'),
              ),
            ],
          ),
        );
        if (proceed == true) await _commit(raw, probe);
        break;
    }
  }

  Color _statusColor(BackendProbe p) {
    if (p.compatible) return AppTheme.green;
    if (!p.reachable) return AppTheme.red;
    return AppTheme.amber; // reachable but incompatible / unknown
  }

  @override
  Widget build(BuildContext context) {
    final probe = _lastProbe;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: _ctrl,
          autocorrect: false,
          enabled: !_busy,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(
            labelText: 'Backend address',
            hintText: 'http://192.168.1.10:2222',
            prefixIcon: Icon(Icons.dns_outlined),
          ),
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _attempt(),
        ),
        if (BackendConfig.isInsecureOverInternet(_ctrl.text)) ...[
          const SizedBox(height: 12),
          _StatusCard(
            key: const Key('insecure-address-warning'),
            color: AppTheme.amber,
            text: 'This address uses plain http on the internet, so your password and bank data would travel unencrypted. '
                'Put the server behind https (see the install guide), or use it only on your home network or VPN.',
          ),
        ],
        const SizedBox(height: 16),
        FilledButton(
          onPressed: _busy ? null : _attempt,
          child: _busy
              ? SizedBox(
                  height: 20,
                  width: 20,
                  child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.onBrand),
                )
              : Text(widget.actionLabel),
        ),
        if (_statusOverride != null) ...[
          const SizedBox(height: 16),
          _StatusCard(color: AppTheme.red, text: _statusOverride!),
        ],
        if (probe != null) ...[
          const SizedBox(height: 16),
          _StatusCard(
            color: _statusColor(probe),
            text: probe.summary,
            blocked: decideSwitch(probe) == SwitchDecision.block,
          ),
        ],
        if (kDebugMode) ...[
          const SizedBox(height: 12),
          Text(
            'Debug build: incompatible non-production backends can be used '
            'after a warning. Release builds block them.',
            style: TextStyle(color: AppTheme.textFaint, fontSize: 12, height: 1.4),
          ),
        ],
      ],
    );
  }
}

class _StatusCard extends StatelessWidget {
  final Color color;
  final String text;
  final bool blocked;
  const _StatusCard({super.key, required this.color, required this.text, this.blocked = false});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            blocked
                ? Icons.block_rounded
                : color == AppTheme.green
                    ? Icons.check_circle_rounded
                    : Icons.warning_amber_rounded,
            color: color,
            size: 18,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              blocked ? 'Switch blocked. $text' : text,
              style: TextStyle(color: color, fontSize: 14, height: 1.4),
            ),
          ),
        ],
      ),
    );
  }
}
