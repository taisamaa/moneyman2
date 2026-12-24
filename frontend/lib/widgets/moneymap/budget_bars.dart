import 'package:flutter/material.dart';
import 'package:frontend/core/money_map.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/investments_screen.dart' show fmtMoney;

Map<String, Color> get _groupColors => {'fixed': AppTheme.p.layerFixed, 'flex': AppTheme.p.layerFlex, 'unb': AppTheme.p.layerUnb};
Color get _overColor => AppTheme.amber;

/// Budget vs actual: the overall verdict, a filter, and each budget category as a pair of bars (the outlined bar is the budget, the solid
/// bar is what was spent, a striped part is over). A category over its own budget while total spending is still within the overall budget is
/// shown calmly as *covered*; once the overall budget is blown the same stripe turns orange.
class BudgetBars extends StatelessWidget {
  final Map<String, dynamic> bars;
  /// 'fixed' | 'flex' | 'unb' to show one group, or null for all.
  final String? filter;
  final ValueChanged<String?> onFilter;
  const BudgetBars({super.key, required this.bars, required this.filter, required this.onFilter});

  @override
  Widget build(BuildContext context) {
    final overall = Map<String, dynamic>.from(bars['overall'] as Map);
    final groups = (bars['groups'] as List).map((g) => Map<String, dynamic>.from(g as Map)).toList();
    // With no filter, a group with nothing in it (usually Unbudgeted) is left out; asking for it explicitly shows "Nothing here".
    final shown = filter == null ? groups.where((g) => (g['categories'] as List).isNotEmpty).toList() : groups.where((g) => g['id'] == filter).toList();
    final rows = shown.expand((g) => (g['categories'] as List).map((c) => Map<String, dynamic>.from(c as Map))).toList();
    final scaleMax = rows.fold<double>(0, (m, c) {
      final b = (c['budget'] as num?)?.toDouble() ?? 0;
      final a = (c['actual'] as num).toDouble();
      return [m, b, a].reduce((x, y) => x > y ? x : y);
    });
    final over = overall['over'] == true;
    final headColor = over ? _overColor : AppTheme.green;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          key: const ValueKey('overall-banner'),
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: headColor.withValues(alpha: 0.45)),
            color: AppTheme.tinted(headColor, strength: 0.07),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(overallHeadline(overall, fmtMoney), style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: over ? _overColor : AppTheme.text)),
            const SizedBox(height: 4),
            Text(overallDetail(overall, fmtMoney), style: TextStyle(fontSize: 12, height: 1.35, color: AppTheme.textMuted)),
          ]),
        ),
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 8, children: [
          _chip('All', filter == null, () => onFilter(null)),
          for (final g in groups) _chip(g['id'] == 'flex' ? 'Flexible' : (g['id'] == 'unb' ? 'Unbudgeted' : 'Fixed'), filter == g['id'], () => onFilter(filter == g['id'] ? null : g['id'] as String)),
        ]),
        const SizedBox(height: 12),
        _key(),
        for (final g in shown) ...[
          Padding(
            padding: const EdgeInsets.only(top: 16, bottom: 2),
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              Text(g['name'] as String, key: ValueKey('group-${g['id']}'), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.textMuted)),
              Text(g['id'] == 'unb' ? fmtMoney(g['actual'] as num) : '${fmtMoney(g['actual'] as num)} of ${fmtMoney(g['budget'] as num)}',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
            ]),
          ),
          if ((g['categories'] as List).isEmpty)
            Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text('Nothing here for this period.', style: TextStyle(fontSize: 14, color: AppTheme.textMuted))),
          for (final c in (g['categories'] as List))
            _CategoryRow(
              key: ValueKey('cat-${g['id']}-${(c as Map)['name']}'),
              data: Map<String, dynamic>.from(c),
              group: g['id'] as String,
              scaleMax: scaleMax,
            ),
        ],
      ],
    );
  }

  Widget _chip(String label, bool on, VoidCallback onTap) => InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: on ? AppTheme.selectedFill : Colors.transparent,
            border: Border.all(color: AppTheme.trackBorder),
          ),
          child: Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: on ? AppTheme.text : AppTheme.textMuted)),
        ),
      );

  Widget _key() {
    Widget item(Widget swatch, String text) => Row(mainAxisSize: MainAxisSize.min, children: [swatch, const SizedBox(width: 8), Text(text, style: TextStyle(fontSize: 12, color: AppTheme.textMuted))]);
    final blue = AppTheme.p.layerFixed;
    return Wrap(spacing: 12, runSpacing: 4, children: [
      item(_BarSwatch(color: blue, mode: _SwatchMode.budget), 'Budget'),
      item(_BarSwatch(color: blue, mode: _SwatchMode.spent), 'Spent'),
      item(_BarSwatch(color: blue, mode: _SwatchMode.stripe), 'Over, covered'),
      item(_BarSwatch(color: _overColor, mode: _SwatchMode.stripe), 'Over, not covered'),
    ]);
  }
}

enum _SwatchMode { budget, spent, stripe }

class _BarSwatch extends StatelessWidget {
  final Color color;
  final _SwatchMode mode;
  const _BarSwatch({required this.color, required this.mode});

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 20,
        height: 8,
        child: CustomPaint(painter: _BarPainter(color: color, budget: mode == _SwatchMode.budget, stripe: mode == _SwatchMode.stripe)),
      );
}

class _BarPainter extends CustomPainter {
  final Color color;
  final bool budget;
  final bool stripe;
  const _BarPainter({required this.color, required this.budget, required this.stripe});

  @override
  void paint(Canvas canvas, Size s) {
    final r = RRect.fromRectAndRadius(Offset.zero & s, const Radius.circular(4));
    if (budget) {
      canvas.drawRRect(r, Paint()..color = color.withValues(alpha: 0.2));
      canvas.drawRRect(r.deflate(0.5), Paint()..style = PaintingStyle.stroke..color = color);
    } else if (stripe) {
      canvas.drawRRect(r, Paint()..color = color.withValues(alpha: 0.12));
      canvas.save();
      canvas.clipRRect(r);
      final p = Paint()..color = color..strokeWidth = 1.6;
      for (var x = -s.height; x < s.width; x += 4.5) {
        canvas.drawLine(Offset(x, s.height), Offset(x + s.height, 0), p);
      }
      canvas.restore();
      canvas.drawRRect(r.deflate(0.5), Paint()..style = PaintingStyle.stroke..color = color);
    } else {
      canvas.drawRRect(r, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(covariant _BarPainter old) => old.color != color || old.budget != budget || old.stripe != stripe;
}

class _CategoryRow extends StatelessWidget {
  final Map<String, dynamic> data;
  final String group;
  final double scaleMax;
  const _CategoryRow({super.key, required this.data, required this.group, required this.scaleMax});

  @override
  Widget build(BuildContext context) {
    final color = _groupColors[group] ?? AppTheme.textMuted;
    final state = categoryState(data, unbudgetedGroup: group == 'unb');
    final budget = (data['budget'] as num?)?.toDouble();
    final actual = (data['actual'] as num).toDouble();
    final max = scaleMax <= 0 ? 1.0 : scaleMax;
    final status = switch (state) {
      CategoryState.over => Text('${fmtMoney(actual - budget!)} over', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: _overColor)),
      CategoryState.covered => Text.rich(TextSpan(children: [
          TextSpan(text: '${fmtMoney(actual - budget!)} over', style: TextStyle(fontWeight: FontWeight.w600, color: AppTheme.text)),
          TextSpan(text: ' · covered by other categories', style: TextStyle(color: AppTheme.textMuted)),
        ]), style: const TextStyle(fontSize: 12)),
      CategoryState.under => Text('${fmtMoney(budget! - actual)} left', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
      CategoryState.notSet when data['carefree'] == true =>
        Text('Set aside for your Carefree funds. Spending tagged Carefree is paid from it.', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
      CategoryState.notSet => Text('No budget set', style: TextStyle(fontSize: 12, fontStyle: FontStyle.italic, color: AppTheme.textMuted)),
      CategoryState.unbudgeted => Text('No budget · add it in Budgets', style: TextStyle(fontSize: 12, fontStyle: FontStyle.italic, color: AppTheme.textMuted)),
    };
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: AppTheme.fg.withValues(alpha: 0.07)))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Expanded(child: Text(data['name'] as String, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500), overflow: TextOverflow.ellipsis)),
          const SizedBox(width: 8),
          Text(budget == null ? fmtMoney(actual) : '${fmtMoney(actual)} of ${fmtMoney(budget)}', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
        ]),
        const SizedBox(height: 8),
        if (budget != null) _bar(color, budget / max, outlined: true),
        if (budget != null) const SizedBox(height: 4),
        LayoutBuilder(builder: (context, c) {
          final w = c.maxWidth;
          if (budget == null || actual <= budget) {
            return _barBox(w, actual / max, color, filled: true);
          }
          final over = state == CategoryState.over ? _overColor : color;
          return Row(children: [
            SizedBox(width: w * (budget / max), height: 10, child: DecoratedBox(decoration: BoxDecoration(color: color, borderRadius: const BorderRadius.horizontal(left: Radius.circular(4))))),
            SizedBox(
              width: w * ((actual - budget) / max),
              height: 10,
              child: CustomPaint(painter: _OverPainter(over)),
            ),
          ]);
        }),
        const SizedBox(height: 4),
        status,
      ]),
    );
  }

  Widget _bar(Color color, double frac, {required bool outlined}) => LayoutBuilder(builder: (context, c) => _barBox(c.maxWidth, frac, color, filled: false));

  Widget _barBox(double w, double frac, Color color, {required bool filled}) => SizedBox(
        width: w * frac.clamp(0, 1),
        height: 10,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: filled ? color : color.withValues(alpha: 0.2),
            border: filled ? null : Border.all(color: color),
            borderRadius: BorderRadius.circular(4),
          ),
        ),
      );
}

class _OverPainter extends CustomPainter {
  final Color color;
  const _OverPainter(this.color);

  @override
  void paint(Canvas canvas, Size s) {
    final r = RRect.fromRectAndCorners(Offset.zero & s, topRight: const Radius.circular(4), bottomRight: const Radius.circular(4));
    canvas.drawRRect(r, Paint()..color = color.withValues(alpha: 0.14));
    canvas.save();
    canvas.clipRRect(r);
    final p = Paint()..color = color..strokeWidth = 1.8;
    for (var x = -s.height; x < s.width; x += 5) {
      canvas.drawLine(Offset(x, s.height), Offset(x + s.height, 0), p);
    }
    canvas.restore();
    canvas.drawRRect(r.deflate(0.5), Paint()..style = PaintingStyle.stroke..color = color);
  }

  @override
  bool shouldRepaint(covariant _OverPainter old) => old.color != color;
}
