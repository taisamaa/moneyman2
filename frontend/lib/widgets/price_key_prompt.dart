import 'package:flutter/material.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';

/// Ensures a market-price API key is configured, prompting for one *in context*
/// the first time live prices are needed (the way professional apps do it,
/// rather than a config-file step). Returns true if a working key is in place.
///
/// - If already configured, returns true immediately.
/// - Otherwise shows a sheet explaining what the key is for, with a link hint,
///   validates the entered key against the backend, and only resolves true when
///   the key actually returns a live quote.
Future<bool> ensurePriceApiKey(BuildContext context, {bool force = false}) async {
  final api = ApiService();
  if (!force) {
    try {
      final settings = await api.getPriceSettings();
      if (settings['configured'] == true) return true;
    } catch (_) {
      // fall through to prompt
    }
  }
  if (!context.mounted) return false;
  final ok = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => const _PriceKeySheet(),
  );
  return ok ?? false;
}

class _PriceKeySheet extends StatefulWidget {
  const _PriceKeySheet();

  @override
  State<_PriceKeySheet> createState() => _PriceKeySheetState();
}

class _PriceKeySheetState extends State<_PriceKeySheet> {
  final _keyCtrl = TextEditingController();
  String _provider = 'finnhub';
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _keyCtrl.dispose();
    super.dispose();
  }


  Future<void> _save() async {
    final key = _keyCtrl.text.trim();
    if (key.isEmpty) {
      setState(() => _error = 'Enter your API key.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final res =
          await ApiService().savePriceSettings(provider: _provider, apiKey: key);
      if (res['valid'] == true) {
        if (mounted) Navigator.pop(context, true);
      } else {
        if (!mounted) return;
        setState(() {
          _saving = false;
          _error = 'That key didn\'t return a live quote. Double-check it and try again.';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'Couldn\'t reach the backend to validate the key.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.of(context).viewInsets.bottom;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(20, 8, 20, 20 + bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 40,
            height: 4,
            margin: const EdgeInsets.only(bottom: 20),
            decoration: BoxDecoration(
              color: AppTheme.fg.withValues(alpha: 0.24),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppTheme.brand.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(Icons.show_chart_rounded, color: AppTheme.brandLight),
              ),
              const SizedBox(width: 12),
              const Expanded(
                child: Text(
                  'Connect live prices',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            'To value your holdings and gains automatically, the app needs a free '
            'Finnhub market-data key. Its free tier allows 60 requests/minute and '
            'covers US stocks and ETFs, so your whole portfolio prices in one go.',
            style: TextStyle(color: AppTheme.textMuted, height: 1.4),
          ),
          const SizedBox(height: 12),
          Text(
            'Create a free key at finnhub.io → Dashboard, then paste it below.',
            style: TextStyle(color: AppTheme.brandLight, fontSize: 12),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _keyCtrl,
            autofocus: true,
            obscureText: true,
            decoration: InputDecoration(
              labelText: 'API key',
              hintText: 'Paste your key',
              errorText: _error,
              prefixIcon: const Icon(Icons.key_rounded),
            ),
          ),
          const SizedBox(height: 20),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(
                      height: 20,
                      width: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Save & connect'),
            ),
          ),
          const SizedBox(height: 8),
          Center(
            child: TextButton(
              onPressed: _saving ? null : () => Navigator.pop(context, false),
              child: const Text('Not now'),
            ),
          ),
        ],
      ),
    );
  }
}
