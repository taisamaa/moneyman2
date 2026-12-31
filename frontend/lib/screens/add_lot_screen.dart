import 'package:flutter/material.dart';
import 'package:frontend/core/account_type.dart';
import 'package:flutter/services.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/investments_screen.dart' show fmtMoney;
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/skeleton.dart';

/// Manual lot-entry screen. Enter a stock's ticker, then add one or more
/// purchase lots (shares · price/share · date). The "Add entry for same stock"
/// button keeps the ticker and clears the row so you can log every lot quickly,
/// then Save writes them all.
///
/// Optionally pre-filled with [presetAccountId] / [presetTicker] when opened
/// from a holding's detail view.
class AddLotScreen extends StatefulWidget {
  final int? presetAccountId;
  final String? presetTicker;
  const AddLotScreen({super.key, this.presetAccountId, this.presetTicker});

  @override
  State<AddLotScreen> createState() => _AddLotScreenState();
}

class _PendingLot {
  final double shares;
  final double price;
  final DateTime? date;
  _PendingLot(this.shares, this.price, this.date);
}

class _AddLotScreenState extends State<AddLotScreen> {
  final _api = ApiService();

  List<Map<String, dynamic>> _investmentAccounts = [];
  int? _accountId;
  bool _loadingAccounts = true;

  final _tickerCtrl = TextEditingController();
  final _sharesCtrl = TextEditingController();
  final _priceCtrl = TextEditingController();
  DateTime? _date;

  final List<_PendingLot> _pending = [];
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _accountId = widget.presetAccountId;
    if (widget.presetTicker != null) _tickerCtrl.text = widget.presetTicker!;
    _loadAccounts();
  }

  @override
  void dispose() {
    _tickerCtrl.dispose();
    _sharesCtrl.dispose();
    _priceCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadAccounts() async {
    try {
      final accounts = await _api.getAccounts();
      final inv = accounts
          .where((a) => a['is_investment'] == true && a['is_plaid_synced'] != true)
          .cast<Map<String, dynamic>>()
          .toList();
      setState(() {
        _investmentAccounts = inv;
        _accountId ??= inv.isNotEmpty ? inv.first['id'] as int : null;
        _loadingAccounts = false;
      });
    } catch (_) {
      setState(() => _loadingAccounts = false);
    }
  }

  double? get _shares => double.tryParse(_sharesCtrl.text.trim());
  double? get _price => double.tryParse(_priceCtrl.text.trim());

  bool get _rowValid => (_shares ?? 0) > 0 && (_price ?? -1) >= 0;

  void _stageSameStock() {
    if (!_rowValid) {
      _toast('Enter shares and price first.');
      return;
    }
    setState(() {
      _pending.add(_PendingLot(_shares!, _price!, _date));
      _sharesCtrl.clear();
      _priceCtrl.clear();
      _date = null;
    });
    // Keep focus flowing: ticker stays, ready for the next lot's shares.
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date ?? DateTime.now(),
      firstDate: DateTime(1990),
      lastDate: DateTime.now(),
    );
    if (picked != null) setState(() => _date = picked);
  }

  Future<void> _save() async {
    final ticker = _tickerCtrl.text.trim().toUpperCase();
    if (_accountId == null) {
      _toast('Choose an account.');
      return;
    }
    if (ticker.isEmpty) {
      _toast('Enter a ticker.');
      return;
    }
    // Collect staged lots plus any in-progress row.
    final lots = List<_PendingLot>.from(_pending);
    if (_rowValid) lots.add(_PendingLot(_shares!, _price!, _date));
    if (lots.isEmpty) {
      _toast('Add at least one lot.');
      return;
    }
    // Catch typos like APPL vs AAPL before saving — non-blocking (the user can
    // still save a symbol the free data tier doesn't cover).
    if (!await _confirmTicker(ticker)) return;
    setState(() => _saving = true);
    try {
      for (final lot in lots) {
        await _api.addLot(
          _accountId!,
          ticker: ticker,
          shares: lot.shares,
          pricePerShare: lot.price,
          acquiredOn: lot.date?.toIso8601String().split('T').first,
        );
      }
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      _toast('Could not save. Check your connection.');
    }
  }

  /// Verify the ticker resolves to a price. Returns true to proceed with saving.
  /// Only stops the user when the symbol is confirmed unquotable *and* a price
  /// key is configured; otherwise it proceeds silently.
  Future<bool> _confirmTicker(String ticker) async {
    Map<String, dynamic> res;
    try {
      res = await _api.validateTicker(ticker);
    } catch (_) {
      return true; // validation unreachable → don't block saving
    }
    if (res['valid'] != false || res['configured'] != true) return true;
    if (!mounted) return false;
    final choice = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Check "$ticker"?'),
        content: Text(
          'We couldn\'t get a price for "$ticker". It may be a typo (e.g. APPL '
          'instead of AAPL) or a symbol your data provider doesn\'t cover.\n\n'
          'Fix the ticker, or save it anyway and set a manual price later.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Edit ticker')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save anyway')),
        ],
      ),
    );
    return choice == true;
  }

  void _toast(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    if (_loadingAccounts) {
      return const Scaffold(
        body: SkeletonFormRows(count: 4, padding: EdgeInsets.all(20)),
      );
    }
    if (_investmentAccounts.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: const Text('Add holding')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Text(
              'No investment account kept by hand.\nSynced accounts get their holdings from your brokerage. '
              'To enter holdings yourself, create an account and mark it as an investment.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppTheme.textMuted, height: 1.4),
            ),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Add holding')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
        children: [
          _label('Account'),
          const SizedBox(height: 8),
          DropdownButtonFormField<int>(
            initialValue: _accountId,
            items: _investmentAccounts
                .map((a) => DropdownMenuItem<int>(
                      value: a['id'] as int,
                      child: Text('${a['name']}  ·  ${accountTypeLabel(a['type'] as String?)}'),
                    ))
                .toList(),
            onChanged: widget.presetAccountId != null
                ? null
                : (v) => setState(() => _accountId = v),
          ),
          const SizedBox(height: 20),
          _label('Ticker'),
          const SizedBox(height: 8),
          TextField(
            controller: _tickerCtrl,
            enabled: widget.presetTicker == null,
            textCapitalization: TextCapitalization.characters,
            inputFormatters: [UpperCaseFormatter()],
            decoration: const InputDecoration(
              hintText: 'e.g. AAPL, VTI, FXAIX',
              prefixIcon: Icon(Icons.sell_rounded),
            ),
          ),
          const SizedBox(height: 20),
          _label('Lot'),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _sharesCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Shares'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _priceCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Price / share', prefixText: '\$'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: _pickDate,
            child: InputDecorator(
              decoration: const InputDecoration(
                labelText: 'Purchase date',
                prefixIcon: Icon(Icons.calendar_today_rounded, size: 18),
              ),
              child: Text(
                _date == null
                    ? 'Optional — needed for short/long-term'
                    : _date!.toIso8601String().split('T').first,
                style: TextStyle(
                  color: _date == null ? AppTheme.textFaint : AppTheme.text,
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: _stageSameStock,
            icon: const Icon(Icons.add_rounded, size: 18),
            label: const Text('Add entry for same stock'),
          ),
          if (_pending.isNotEmpty) ...[
            const SizedBox(height: 20),
            _label('${_pending.length} lot${_pending.length == 1 ? '' : 's'} staged'),
            const SizedBox(height: 8),
            ..._pending.asMap().entries.map((e) => _PendingRow(
                  lot: e.value,
                  onRemove: () => setState(() => _pending.removeAt(e.key)),
                )),
          ],
          const SizedBox(height: 28),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(
                      height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(_pending.isEmpty ? 'Save lot' : 'Save all lots'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _label(String t) => Text(
        t,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: AppTheme.textMuted,
        ),
      );
}

class _PendingRow extends StatelessWidget {
  final _PendingLot lot;
  final VoidCallback onRemove;
  const _PendingRow({required this.lot, required this.onRemove});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      decoration: BoxDecoration(
        color: AppTheme.surfaceHigh,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(Icons.layers_rounded, size: 18, color: AppTheme.textMuted),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              '${lot.shares} sh @ ${fmtMoney(lot.price)}'
              '${lot.date == null ? '' : '  ·  ${lot.date!.toIso8601String().split('T').first}'}',
              style: const TextStyle(fontWeight: FontWeight.w500),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: onRemove,
            icon: Icon(Icons.close_rounded, size: 18, color: AppTheme.textMuted),
          ),
        ],
      ),
    );
  }
}

/// Uppercases ticker input as the user types.
class UpperCaseFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldV, TextEditingValue newV) {
    return newV.copyWith(text: newV.text.toUpperCase());
  }
}
