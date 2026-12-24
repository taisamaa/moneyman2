import 'package:flutter/material.dart';
import 'package:frontend/core/money_map.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/investments_screen.dart' show fmtMoney;
import 'package:frontend/widgets/moneymap/budget_bars.dart';
import 'package:frontend/widgets/moneymap/money_map_donut.dart';

/// The MoneyMap tab's Overview: the donut and its layers, the Net saved strip, and budget vs actual. On a wide screen the donut and the bars
/// sit side by side; on a phone they stack.
class MoneyMapOverview extends StatelessWidget {
  final Map<String, dynamic> data;
  final String? selectedLayer;
  final ValueChanged<String?> onSelectLayer;
  const MoneyMapOverview({super.key, required this.data, required this.selectedLayer, required this.onSelectLayer});

  @override
  Widget build(BuildContext context) {
    final layers = parseLayers(data);
    final bars = Map<String, dynamic>.from(data['bars'] as Map);
    MoneyMapLayer? picked;
    for (final l in layers) {
      if (l.id == selectedLayer) picked = l;
    }
    // A slice that is budget spending shows its group of bars (fixed, flexible or unbudgeted); Left over shows all.
    // (The bar chips pick a group directly, by its id.)
    final filter = picked?.group ?? (const {'fixed', 'flex', 'unb'}.contains(selectedLayer) ? selectedLayer : null);
    final where = _Where(data: data, layers: layers, selectedLayer: selectedLayer, onSelectLayer: onSelectLayer);
    final vs = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _SectionTitle('Budget vs actual'),
        const SizedBox(height: 8),
        BudgetBars(bars: bars, filter: filter, onFilter: onSelectLayer),
        if (selectedLayer != null && filter == null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('That slice is not budget spending, so every category is shown.', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
          ),
      ],
    );
    return LayoutBuilder(builder: (context, c) {
      if (c.maxWidth >= 820) {
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(width: 340, child: where),
            const SizedBox(width: 28),
            Expanded(child: vs),
          ],
        );
      }
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [where, const SizedBox(height: 28), vs]);
    });
  }
}

class _SectionTitle extends StatelessWidget {
  final String text;
  const _SectionTitle(this.text);
  @override
  Widget build(BuildContext context) => Text(text, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600));
}

class _Where extends StatelessWidget {
  final Map<String, dynamic> data;
  final List<MoneyMapLayer> layers;
  final String? selectedLayer;
  final ValueChanged<String?> onSelectLayer;
  const _Where({required this.data, required this.layers, required this.selectedLayer, required this.onSelectLayer});

  @override
  Widget build(BuildContext context) {
    final strip = Map<String, dynamic>.from(data['strip'] as Map);
    final moneyIn = (Map<String, dynamic>.from(data['money_in'] as Map))['total'] as num;
    final spent = (data['spent'] as num?) ?? 0;
    final overBy = (data['over_by'] as num).toDouble();
    MoneyMapLayer? sel;
    for (final l in layers) {
      if (l.id == selectedLayer) sel = l;
    }
    final period = data['period'] as String;
    final nextLabel = period == 'month' ? 'Next month starts with' : 'Next period starts with';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [
          Expanded(child: _Stat(label: 'Net saved', value: fmtMoney(strip['net_saved'] as num), key: const ValueKey('stat-net-saved'))),
          const SizedBox(width: 8),
          Expanded(child: _Stat(label: nextLabel, value: fmtMoney(strip['next_month_start'] as num), key: const ValueKey('stat-next'))),
        ]),
        const SizedBox(height: 16),
        const _SectionTitle('Where it went'),
        const SizedBox(height: 4),
        Text('Each budget category, what was not budgeted, and what is left', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
        const SizedBox(height: 12),
        Center(
          child: MoneyMapDonut(
            layers: layers,
            selectedId: selectedLayer,
            onSelect: (id) => onSelectLayer(id == selectedLayer ? null : id),
            centerTop: fmtMoney(sel?.amount ?? moneyIn),
            centerBottom: sel == null ? 'money in' : '${sel.name} · ${sel.pct.round()}%',
          ),
        ),
        if (overBy > 0)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Container(
              key: const ValueKey('over-by'),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), color: AppTheme.tinted(AppTheme.amber), border: Border.all(color: AppTheme.amber.withValues(alpha: 0.6))),
              child: Text('Spent ${fmtMoney(overBy)} more than came in this period.', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: AppTheme.amber)),
            ),
          ),
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Center(child: Text('${fmtMoney(spent)} spent of the ${fmtMoney(moneyIn)} that came in', key: const ValueKey('money-in-line'), style: TextStyle(fontSize: 12, color: AppTheme.textMuted))),
        ),
        const SizedBox(height: 8),
        for (final l in layers)
            _LayerRow(layer: l, selected: l.id == selectedLayer, onTap: () => onSelectLayer(l.id == selectedLayer ? null : l.id)),
        const SizedBox(height: 8),
        Text('Spending in budget categories plus the unbudgeted amount matches the Expenses screen for this period, after repayments. Hidden transactions are left out.',
            style: TextStyle(fontSize: 12, height: 1.4, color: AppTheme.textMuted)),
      ],
    );
  }
}

class _Stat extends StatelessWidget {
  final String label;
  final String value;
  const _Stat({super.key, required this.label, required this.value});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(color: AppTheme.surfaceHigh, borderRadius: BorderRadius.circular(12)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
          const SizedBox(height: 2),
          FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(value, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600))),
        ]),
      );
}

class _LayerRow extends StatelessWidget {
  final MoneyMapLayer layer;
  final bool selected;
  final VoidCallback onTap;
  const _LayerRow({required this.layer, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        selected: selected,
        label: '${layer.name}, ${fmtMoney(layer.amount)}, ${layer.pct.round()} percent',
        child: InkWell(
          key: ValueKey('layer-${layer.id}'),
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              color: selected ? AppTheme.fg.withValues(alpha: 0.06) : null,
              border: selected ? Border.all(color: AppTheme.brandLight, width: 1.5) : Border(bottom: BorderSide(color: AppTheme.fg.withValues(alpha: 0.06))),
            ),
            child: Row(children: [
              LayerSwatch(layer),
              const SizedBox(width: 8),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(layer.name, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
                  Text(layer.hint, style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
                ]),
              ),
              Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Text(fmtMoney(layer.amount), style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
                Text('${layer.pct.round()}%', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
              ]),
            ]),
          ),
        ),
      );
}
