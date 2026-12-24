import 'package:flutter/material.dart';

import 'package:frontend/core/data_signal.dart';
import 'package:frontend/core/error_text.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';

/// "Readable names" (v0.13.0), on the rename-rules screen. New transactions are named readably as they arrive; this is the
/// member's opt-in for the ones already stored: it shows how many would change, with before/after examples, and renames them
/// only after a confirmation. The bank's wording is kept on every line (it shows as "Bank wording"), a hand-typed or already
/// renamed line is never touched, and the member's own rename rules always come first.
class TidyNamesCard extends StatefulWidget {
  final ApiService? api;

  /// Called after names were changed, so the screen behind can refresh.
  final VoidCallback? onChanged;
  const TidyNamesCard({super.key, this.api, this.onChanged});

  @override
  State<TidyNamesCard> createState() => _TidyNamesCardState();
}

class _TidyNamesCardState extends State<TidyNamesCard> {
  late final ApiService _api = widget.api ?? ApiService();
  Map<String, dynamic>? _preview;
  bool _failed = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final p = await _api.previewTidyNames();
      if (!mounted) return;
      setState(() {
        _preview = p;
        _failed = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _failed = true);
    }
  }

  int get _count => (_preview?['count'] as num?)?.toInt() ?? 0;
  List<Map<String, dynamic>> get _examples => ((_preview?['examples'] as List<dynamic>?) ?? const []).cast<Map<String, dynamic>>();

  static String _names(int n) => n == 1 ? '1 transaction' : '$n transactions';

  Future<void> _tidy() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Tidy up ${_names(_count)}?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final e in _examples.take(4))
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text('${e['from']}\n→ ${e['to']}', style: const TextStyle(fontSize: 14, height: 1.35)),
              ),
            const SizedBox(height: 4),
            Text(
              'The bank\'s wording stays on each one, under "Bank wording". Transactions you typed or renamed, and ones a rename rule covers, are left alone.',
              style: TextStyle(fontSize: 12, height: 1.4, color: AppTheme.textMuted),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('tidy-names-confirm'), onPressed: () => Navigator.pop(ctx, true), child: const Text('Tidy up')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final n = await _api.tidyNames();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Tidied ${_names(n)}.')));
      DataSignal.transactionsChanged();
      widget.onChanged?.call();
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not tidy the names: ${errorText(e)} Nothing was changed.')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final muted = TextStyle(fontSize: 12, height: 1.45, color: AppTheme.textMuted);
    Widget body;
    if (_failed) {
      body = Row(children: [
        Expanded(child: Text('Could not check your existing names.', style: muted)),
        TextButton(onPressed: _load, child: const Text('Retry')),
      ]);
    } else if (_preview == null) {
      body = Text('Checking your transactions…', style: muted);
    } else if (_count == 0) {
      body = Row(children: [
        Icon(Icons.check_circle_outline_rounded, size: 18, color: AppTheme.green),
        const SizedBox(width: 8),
        Expanded(child: Text('Your existing transactions already have readable names.', style: muted)),
      ]);
    } else {
      body = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${_names(_count)} still show the bank\'s wording. For example:', style: muted),
        const SizedBox(height: 8),
        for (final e in _examples.take(3))
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text.rich(TextSpan(children: [
              TextSpan(text: '${e['from']}', style: TextStyle(color: AppTheme.textMuted, fontFamily: 'monospace', fontSize: 12)),
              TextSpan(text: '  →  ', style: TextStyle(color: AppTheme.textFaint)),
              TextSpan(text: '${e['to']}', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
            ])),
          ),
        const SizedBox(height: 8),
        FilledButton.tonal(
          key: const ValueKey('tidy-names-button'),
          onPressed: _busy ? null : _tidy,
          child: _busy
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : Text('Tidy up ${_names(_count)}'),
        ),
      ]);
    }
    return Container(
      key: const ValueKey('tidy-names-card'),
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.surfaceHigh,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Readable names', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        Text(
          'New transactions arrive with a readable name: your bank\'s own merchant name where it gives one, otherwise the bank text with the codes and capitals cleaned up. Your rename rules always come first.',
          style: muted,
        ),
        const SizedBox(height: 12),
        body,
      ]),
    );
  }
}
