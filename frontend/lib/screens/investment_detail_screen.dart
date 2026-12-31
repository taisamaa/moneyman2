import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/add_lot_screen.dart';
import 'package:frontend/screens/investments_screen.dart'
    show fmtMoney, gainColor, parseUtc, fmtRelativeTime;
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/skeleton.dart';
import 'package:frontend/widgets/update_investment_total_sheet.dart';
import 'package:frontend/core/error_text.dart';

/// Per-account holdings breakdown: each holding with its purchase lots, gain,
/// and short/long-term term chips. Supports adding lots, setting a manual price
/// for tickers the price API can't quote, and deleting lots.
class InvestmentDetailScreen extends StatefulWidget {
  final int accountId;
  final String accountName;
  const InvestmentDetailScreen({
    super.key,
    required this.accountId,
    required this.accountName,
  });

  @override
  State<InvestmentDetailScreen> createState() => _InvestmentDetailScreenState();
}

class _InvestmentDetailScreenState extends State<InvestmentDetailScreen> {
  final _api = ApiService();
  Map<String, dynamic>? _detail;
  Map<String, dynamic>? _byYear;
  bool _loading = true;
  bool _dirty = false; // whether we changed anything (to signal parent reload)

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final results = await Future.wait([
        _api.getInvestmentDetail(widget.accountId),
        _api.getInvestmentByYear(widget.accountId),
      ]);
      if (!mounted) return;
      setState(() {
        _detail = results[0];
        _byYear = results[1];
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _addLot({String? ticker}) async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => AddLotScreen(
          presetAccountId: widget.accountId,
          presetTicker: ticker,
        ),
      ),
    );
    if (changed == true) {
      _dirty = true;
      _load();
    }
  }

  Future<void> _deleteLot(int lotId) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Delete lot?'),
        content: const Text('This removes the purchase lot from your holding.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.red),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await _api.deleteLot(lotId);
      _dirty = true;
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Failed: ${errorText(e)}')));
      }
    }
  }

  Future<void> _setManualPrice(int holdingId, String ticker) async {
    final ctrl = TextEditingController();
    final price = await showDialog<double>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text('Set price for $ticker'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(labelText: 'Current price / share', prefixText: '\$'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(context, double.tryParse(ctrl.text.trim())),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (price == null) return;
    try {
      await _api.setHoldingManualPrice(holdingId, price);
      _dirty = true;
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Failed: ${errorText(e)}')));
      }
    }
  }

  Future<void> _editTicker(int holdingId, String currentTicker) async {
    final ctrl = TextEditingController(text: currentTicker);
    final newTicker = await showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Edit ticker symbol'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: ctrl,
              autofocus: true,
              textCapitalization: TextCapitalization.characters,
              inputFormatters: [UpperCaseFormatter()],
              decoration: const InputDecoration(
                labelText: 'Ticker',
                hintText: 'e.g. AAPL',
                prefixIcon: Icon(Icons.sell_rounded),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Fixes a typo (e.g. APPL → AAPL). If you already hold the corrected '
              'symbol, the lots are merged into it.',
              style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(context, ctrl.text.trim().toUpperCase()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (newTicker == null || newTicker.isEmpty || newTicker == currentTicker.toUpperCase()) return;
    try {
      final res = await _api.renameHoldingTicker(holdingId, newTicker);
      _dirty = true;
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(res['merged'] == true
              ? 'Renamed to $newTicker and merged with your existing holding.'
              : 'Ticker updated to $newTicker.')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Failed: ${errorText(e)}')));
      }
    }
  }

  Future<void> _setLotDriven(bool value) async {
    if (value) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Switch to holdings-driven balance?'),
          content: const Text(
            'From now on this account\'s balance will be the live value of the '
            'holdings you\'ve entered — not the total you type in each month.\n\n'
            'Only do this once you\'ve itemized (or imported) all the holdings, '
            'so the balance matches reality. You can switch back anytime.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Switch')),
          ],
        ),
      );
      if (ok != true) return;
    }
    try {
      await _api.setAccountLotDriven(widget.accountId, value);
      _dirty = true;
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(value
              ? 'Balance is now driven by your holdings.'
              : 'Balance is back to the total you enter.')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Failed: ${errorText(e)}')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, _) {},
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.accountName),
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_rounded),
            onPressed: () => Navigator.pop(context, _dirty),
          ),
          actions: [
            // A synced account's holdings come from the brokerage: there is nothing to add by hand.
            if (_detail != null && _detail!['is_plaid_synced'] != true)
              IconButton(
                onPressed: () => _addLot(),
                icon: const Icon(Icons.add_rounded),
                tooltip: 'Add lot',
              ),
          ],
        ),
        body: _loading
            ? const _InvestmentDetailSkeleton()
            : _detail == null
                ? const Center(child: Text('Could not load account.'))
                : RefreshIndicator(
                    onRefresh: _load,
                    child: _buildBody(),
                  ),
      ),
    );
  }

  Widget _buildBody() {
    final d = _detail!;
    final holdings = (d['holdings'] as List?) ?? [];
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
      children: [
        _summaryHeader(d),
        const SizedBox(height: 12),
        d['is_plaid_synced'] == true ? _plaidBanner() : _modeBanner(d),
        const SizedBox(height: 8),
        if (d['is_plaid_synced'] != true && _byYear != null && ((_byYear!['years'] as List?)?.isNotEmpty ?? false)) ...[
          _ByYearSection(byYear: _byYear!),
          const SizedBox(height: 12),
          _sectionLabel('Holdings'),
          const SizedBox(height: 4),
        ],
        if (holdings.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 40),
            child: Center(
              child: Column(
                children: [
                  Text(
                      d['is_plaid_synced'] == true
                          ? 'No holdings reported yet — sync this bank from Settings.'
                          : 'No holdings yet.',
                      style: TextStyle(color: AppTheme.textMuted)),
                  const SizedBox(height: 12),
                  if (d['is_plaid_synced'] != true)
                  FilledButton.icon(
                    onPressed: () => _addLot(),
                    icon: const Icon(Icons.add_rounded),
                    label: const Text('Add a holding'),
                  ),
                ],
              ),
            ),
          )
        else
          ...holdings.map((h) => _HoldingCard(
                holding: h as Map<String, dynamic>,
                readOnly: d['is_plaid_synced'] == true,
                onAddLot: () => _addLot(ticker: h['ticker'] as String),
                onSetPrice: () => _setManualPrice(h['id'] as int, h['ticker'] as String),
                onEditTicker: () => _editTicker(h['id'] as int, h['ticker'] as String),
                onDeleteLot: _deleteLot,
              )),
      ],
    );
  }

  Widget _sectionLabel(String t) => Padding(
        padding: const EdgeInsets.only(left: 4, top: 4),
        child: Text(
          t,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: AppTheme.textMuted,
          ),
        ),
      );

  Widget _summaryHeader(Map<String, dynamic> d) {
    final lotDriven = d['lot_driven'] == true;
    final trackedTotal = (d['tracked_total'] as num?)?.toDouble() ?? 0;
    final itemizedValue = (d['itemized_value'] as num?)?.toDouble() ?? 0;
    final invested = (d['cost_basis'] as num?)?.toDouble() ?? 0;
    final gain = (d['gain'] as num?)?.toDouble() ?? 0;
    final gainPct = (d['gain_pct'] as num?)?.toDouble() ?? 0;

    // Headline number: their tracked total while itemizing, else the holdings'
    // live value once the account is fully itemized.
    final synced = d['is_plaid_synced'] == true;
    final noBasis = d['basis_unavailable'] == true;
    final headline = lotDriven ? itemizedValue : trackedTotal;
    final headlineLabel = synced ? 'Account value' : (lotDriven ? 'Holdings value' : 'Your tracked total');

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: AppTheme.surfaceHigh,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(headlineLabel,
              style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.textMuted)),
          const SizedBox(height: 4),
          Text(fmtMoney(headline),
              style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          if (noBasis)
            Text(
              'Your brokerage doesn\'t report a cost basis for this account, so gain isn\'t available.',
              style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.4),
            )
          else
            Text(
              '${fmtMoney(gain, sign: true)}  (${gainPct >= 0 ? '+' : ''}${gainPct.toStringAsFixed(2)}%) on holdings',
              style: TextStyle(fontWeight: FontWeight.w600, color: gainColor(gain)),
            ),
          const Divider(height: 26),
          Row(
            children: [
              _mini(synced ? 'Cost basis' : 'Invested', noBasis ? 'n/a' : fmtMoney(invested)),
              _mini('Holdings value', fmtMoney(itemizedValue)),
              // Long/short-term needs per-lot purchase dates, which synced
              // accounts don't have — show the position count instead.
              if (synced)
                _mini('Positions', '${((d['holdings'] as List?) ?? []).length}')
              else
                _mini('Long-term', fmtMoney((d['long_term_gain'] as num?)?.toDouble() ?? 0, sign: true),
                    color: AppTheme.green),
            ],
          ),
        ],
      ),
    );
  }

  /// Shown instead of the itemizing banner for a Plaid-synced account —
  /// there's no manual/itemized choice, Plaid is the source of truth.
  Widget _plaidBanner() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.green.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.green.withValues(alpha: 0.30)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.sync_rounded, size: 18, color: AppTheme.green),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Synced from your brokerage through Plaid. Balance and holdings '
              'refresh automatically on every sync, so they\'re read-only here.',
              style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.35),
            ),
          ),
        ],
      ),
    );
  }

  /// Explains which mode the account is in and lets the user flip it.
  Widget _modeBanner(Map<String, dynamic> d) {
    final lotDriven = d['lot_driven'] == true;
    final trackedTotal = (d['tracked_total'] as num?)?.toDouble() ?? 0;
    final itemizedValue = (d['itemized_value'] as num?)?.toDouble() ?? 0;
    final color = lotDriven ? AppTheme.green : AppTheme.brandLight;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.30)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(lotDriven ? Icons.verified_rounded : Icons.construction_rounded,
                  size: 18, color: color),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  lotDriven ? 'Fully itemized' : 'Still itemizing',
                  style: TextStyle(fontWeight: FontWeight.w600, color: color),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            lotDriven
                ? 'Balance is driven by your holdings\' live value. Refreshing '
                    'prices updates it automatically.'
                : 'Balance stays the total you enter (${fmtMoney(trackedTotal)}). '
                    'Holdings you add are tracked for invested/gain '
                    '(${fmtMoney(itemizedValue)} itemized so far) but won\'t change '
                    'your total until you mark this account fully itemized.',
            style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.35),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: lotDriven
                ? [
                    OutlinedButton.icon(
                      onPressed: () => _setLotDriven(false),
                      icon: const Icon(Icons.undo_rounded, size: 16),
                      label: const Text('Back to manual total'),
                    ),
                  ]
                : [
                    FilledButton.icon(
                      onPressed: () => _updateTotal(trackedTotal),
                      icon: const Icon(Icons.edit_rounded, size: 16),
                      label: const Text('Update total'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _setLotDriven(true),
                      icon: const Icon(Icons.check_circle_outline_rounded, size: 18),
                      label: const Text('Mark fully itemized'),
                    ),
                  ],
          ),
        ],
      ),
    );
  }

  Future<void> _updateTotal(double currentTotal) async {
    final saved = await showUpdateInvestmentTotalSheet(
      context,
      accountId: widget.accountId,
      accountName: widget.accountName,
      currentTotal: currentTotal,
    );
    if (saved == true) {
      _dirty = true;
      await _load();
    }
  }

  Widget _mini(String label, String value, {Color? color}) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(fontSize: 11, color: AppTheme.textMuted)),
          const SizedBox(height: 2),
          Text(value, style: TextStyle(fontWeight: FontWeight.w600, color: color ?? AppTheme.text)),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Loading skeleton — mirrors the hero + chart + lot-row shape while the
// account detail fetch is in flight.
// ---------------------------------------------------------------------------

class _InvestmentDetailSkeleton extends StatelessWidget {
  const _InvestmentDetailSkeleton();

  @override
  Widget build(BuildContext context) {
    return Shimmer(
      child: ListView(
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        children: const [
          SkeletonHero(),
          SizedBox(height: 16),
          SkeletonBlock(height: 180),
          SizedBox(height: 16),
          SkeletonListRow(showLeading: false),
          SizedBox(height: 8),
          SkeletonListRow(showLeading: false),
        ],
      ),
    );
  }
}

class _HoldingCard extends StatelessWidget {
  final Map<String, dynamic> holding;
  final bool readOnly;
  final VoidCallback onAddLot;
  final VoidCallback onSetPrice;
  final VoidCallback onEditTicker;
  final void Function(int lotId) onDeleteLot;

  const _HoldingCard({
    required this.holding,
    this.readOnly = false,
    required this.onAddLot,
    required this.onSetPrice,
    required this.onEditTicker,
    required this.onDeleteLot,
  });

  @override
  Widget build(BuildContext context) {
    final ticker = holding['ticker'] as String? ?? '';
    final priced = holding['priced'] == true;
    final gain = (holding['gain'] as num?)?.toDouble() ?? 0;
    final gainPct = (holding['gain_pct'] as num?)?.toDouble() ?? 0;
    final value = (holding['market_value'] as num?)?.toDouble() ?? 0;
    final invested = (holding['cost_basis'] as num?)?.toDouble() ?? 0;
    final price = (holding['current_price'] as num?)?.toDouble();
    final shares = (holding['shares'] as num?)?.toDouble() ?? 0;
    final lots = (holding['lots'] as List?) ?? [];
    final updatedAt = parseUtc(holding['price_updated_at'] as String?);
    final priceSource = holding['price_source'] as String?;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07)),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          title: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(ticker, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
                    if ((holding['name'] as String?)?.isNotEmpty == true &&
                        (holding['name'] as String).toUpperCase() != ticker)
                      Text(
                        holding['name'] as String,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                      ),
                    Text(
                      '${_trimNum(shares)} sh${price != null ? '  ·  ${fmtMoney(price)}' : ''}',
                      style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                    ),
                    // With no cost basis the figure is only today's value, so it is not called "invested".
                    if (holding['basis_known'] != false)
                      Text(
                        'Invested ${fmtMoney(invested)}',
                        style: TextStyle(fontSize: 12, color: AppTheme.textFaint),
                      ),
                    if (updatedAt != null)
                      Text(
                        'Updated ${fmtRelativeTime(updatedAt)}'
                        '${priceSource == 'manual' ? ' (manual)' : ''}'
                        '${priceSource == 'plaid' ? ' (via Plaid)' : ''}',
                        style: TextStyle(
                          fontSize: 11,
                          color: priceSource == 'manual'
                              ? AppTheme.amber.withValues(alpha: 0.8)
                              : AppTheme.textFaint,
                        ),
                      ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(fmtMoney(value), style: const TextStyle(fontWeight: FontWeight.w600)),
                  if (holding['basis_known'] == false)
                    Text(
                      'Cost basis n/a',
                      style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                    )
                  else
                    Text(
                      '${fmtMoney(gain, sign: true)} (${gainPct >= 0 ? '+' : ''}${gainPct.toStringAsFixed(1)}%)',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: gainColor(gain)),
                    ),
                ],
              ),
            ],
          ),
          children: [
            if (!priced)
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: AppTheme.tinted(AppTheme.amber),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Icon(Icons.info_outline_rounded, size: 16, color: AppTheme.amber),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'No live price — valued at cost. Set a price to see gains.',
                        style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                      ),
                    ),
                    TextButton(onPressed: onSetPrice, child: const Text('Set')),
                  ],
                ),
              ),
            ...lots.map((l) => _LotRow(
                  lot: l as Map<String, dynamic>,
                  onDelete: readOnly ? null : () => onDeleteLot(l['id'] as int),
                )),
            if (!readOnly)
            Row(
              children: [
                TextButton.icon(
                  onPressed: onAddLot,
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('Add lot'),
                ),
                TextButton.icon(
                  onPressed: onEditTicker,
                  icon: const Icon(Icons.edit_rounded, size: 16),
                  label: const Text('Edit ticker'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _trimNum(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(4);
}

class _LotRow extends StatelessWidget {
  final Map<String, dynamic> lot;
  final VoidCallback? onDelete;
  const _LotRow({required this.lot, required this.onDelete});

  @override
  Widget build(BuildContext context) {
    final shares = (lot['shares'] as num?)?.toDouble() ?? 0;
    final price = (lot['price_per_share'] as num?)?.toDouble() ?? 0;
    final gain = (lot['gain'] as num?)?.toDouble() ?? 0;
    final date = lot['acquired_on'] as String?;
    final term = lot['term'] as String?;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${shares == shares.roundToDouble() ? shares.toStringAsFixed(0) : shares} sh @ ${fmtMoney(price)}',
                  style: const TextStyle(fontWeight: FontWeight.w500),
                ),
                const SizedBox(height: 2),
                Text(
                  date ?? 'No date',
                  style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
                ),
              ],
            ),
          ),
          if (term != null) _TermChip(term: term),
          const SizedBox(width: 8),
          Text(fmtMoney(gain, sign: true),
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: gainColor(gain))),
          if (onDelete != null)
            IconButton(
              visualDensity: VisualDensity.compact,
              onPressed: onDelete,
              icon: Icon(Icons.delete_outline_rounded, size: 18, color: AppTheme.textFaint),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// By purchase year — invested vs value bars + per-year (and per-ticker) list
// ---------------------------------------------------------------------------

class _ByYearSection extends StatelessWidget {
  final Map<String, dynamic> byYear;
  const _ByYearSection({required this.byYear});

  @override
  Widget build(BuildContext context) {
    final years = ((byYear['years'] as List?) ?? []).cast<Map<String, dynamic>>();
    final totalInvested = (byYear['total_invested'] as num?)?.toDouble() ?? 0;
    final totalValue = (byYear['total_value'] as num?)?.toDouble() ?? 0;
    final totalGain = (byYear['total_gain'] as num?)?.toDouble() ?? 0;
    final totalGainPct = (byYear['total_gain_pct'] as num?)?.toDouble() ?? 0;

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('By purchase year',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.textMuted)),
              const Spacer(),
              _legendDot(AppTheme.brandLight, 'Invested'),
              const SizedBox(width: 8),
              _legendDot(AppTheme.green, 'Value'),
            ],
          ),
          const SizedBox(height: 8),
          // Totals row
          Row(
            children: [
              _kv('Invested', fmtMoney(totalInvested)),
              _kv('Value', fmtMoney(totalValue)),
              _kv('Gain', '${fmtMoney(totalGain, sign: true)} (${totalGainPct >= 0 ? '+' : ''}${totalGainPct.toStringAsFixed(1)}%)',
                  color: gainColor(totalGain)),
            ],
          ),
          const SizedBox(height: 16),
          SizedBox(height: 150, child: _BarChart(years: years)),
          const SizedBox(height: 8),
          ...years.map((y) => _YearRow(year: y)),
        ],
      ),
    );
  }

  Widget _legendDot(Color c, String label) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(width: 9, height: 9, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(2))),
          const SizedBox(width: 4),
          Text(label, style: TextStyle(fontSize: 11, color: AppTheme.textMuted)),
        ],
      );

  Widget _kv(String k, String v, {Color? color}) => Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(k, style: TextStyle(fontSize: 11, color: AppTheme.textMuted)),
            const SizedBox(height: 2),
            Text(v, style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: color ?? AppTheme.text)),
          ],
        ),
      );
}

class _BarChart extends StatelessWidget {
  final List<Map<String, dynamic>> years;
  const _BarChart({required this.years});

  @override
  Widget build(BuildContext context) {
    if (years.isEmpty) return const SizedBox.shrink();
    // Oldest → newest left-to-right reads more naturally on a timeline.
    final data = years.reversed.toList();
    double maxV = 0;
    for (final y in data) {
      maxV = math.max(maxV, (y['invested'] as num?)?.toDouble() ?? 0);
      maxV = math.max(maxV, (y['value'] as num?)?.toDouble() ?? 0);
    }
    final top = maxV * 1.18 + 1;

    return BarChart(
      BarChartData(
        maxY: top,
        minY: 0,
        gridData: const FlGridData(show: false),
        borderData: FlBorderData(show: false),
        barTouchData: BarTouchData(
          touchTooltipData: BarTouchTooltipData(
            getTooltipColor: (_) => AppTheme.surfaceHigher,
            getTooltipItem: (group, _, rod, rodIndex) => BarTooltipItem(
              '${rodIndex == 0 ? 'Invested' : 'Value'}\n${fmtMoney(rod.toY)}',
              TextStyle(color: AppTheme.text, fontWeight: FontWeight.w600, fontSize: 11),
            ),
          ),
        ),
        titlesData: FlTitlesData(
          leftTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
          topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
          rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 20,
              getTitlesWidget: (value, _) {
                final i = value.toInt();
                if (i < 0 || i >= data.length) return const SizedBox.shrink();
                final label = data[i]['year'] as String;
                return Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(label == 'Undated' ? '—' : label,
                      style: TextStyle(color: AppTheme.textFaint, fontSize: 11)),
                );
              },
            ),
          ),
        ),
        barGroups: [
          for (int i = 0; i < data.length; i++)
            BarChartGroupData(
              x: i,
              barsSpace: 3,
              barRods: [
                BarChartRodData(
                  toY: (data[i]['invested'] as num?)?.toDouble() ?? 0,
                  width: 9,
                  color: AppTheme.brandLight,
                  borderRadius: const BorderRadius.vertical(top: Radius.circular(2)),
                ),
                BarChartRodData(
                  toY: (data[i]['value'] as num?)?.toDouble() ?? 0,
                  width: 9,
                  color: gainColor(((data[i]['gain'] as num?)?.toDouble() ?? 0)),
                  borderRadius: const BorderRadius.vertical(top: Radius.circular(2)),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

class _YearRow extends StatelessWidget {
  final Map<String, dynamic> year;
  const _YearRow({required this.year});

  @override
  Widget build(BuildContext context) {
    final label = year['year'] as String;
    final invested = (year['invested'] as num?)?.toDouble() ?? 0;
    final value = (year['value'] as num?)?.toDouble() ?? 0;
    final gain = (year['gain'] as num?)?.toDouble() ?? 0;
    final gainPct = (year['gain_pct'] as num?)?.toDouble() ?? 0;
    final tickers = ((year['tickers'] as List?) ?? []).cast<Map<String, dynamic>>();

    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(left: 8, bottom: 8),
        title: Row(
          children: [
            SizedBox(
              width: 62,
              child: Text(label == 'Undated' ? 'No date' : label,
                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
            ),
            Expanded(
              child: Text('Invested ${fmtMoney(invested)} · ${fmtMoney(value)}',
                  style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
            ),
            Text('${gainPct >= 0 ? '+' : ''}${gainPct.toStringAsFixed(1)}%',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: gainColor(gain))),
          ],
        ),
        children: tickers
            .map((t) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 62,
                        child: Text(t['ticker'] as String? ?? '',
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: AppTheme.textMuted)),
                      ),
                      Expanded(
                        child: Text(
                          '${fmtMoney((t['invested'] as num?)?.toDouble() ?? 0)} → ${fmtMoney((t['value'] as num?)?.toDouble() ?? 0)}',
                          style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                        ),
                      ),
                      Text(fmtMoney((t['gain'] as num?)?.toDouble() ?? 0, sign: true),
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: gainColor((t['gain'] as num?)?.toDouble() ?? 0))),
                    ],
                  ),
                ))
            .toList(),
      ),
    );
  }
}

class _TermChip extends StatelessWidget {
  final String term;
  const _TermChip({required this.term});

  @override
  Widget build(BuildContext context) {
    final isLong = term == 'long';
    final color = isLong ? AppTheme.green : AppTheme.amber;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        isLong ? 'LT' : 'ST',
        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: color),
      ),
    );
  }
}
