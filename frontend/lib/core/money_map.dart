import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:frontend/core/theme.dart';

/// How a donut slice (and its swatch) is drawn besides its colour, so the chart never depends on colour alone.
enum LayerPattern { solid, lines, dots, hatch, dashed, outline }

class LayerStyle {
  final Color color;
  final LayerPattern pattern;
  const LayerStyle(this.color, this.pattern);
}

/// The donut: one slice for each bar row that has spending (every budget category, and Trips, in the chart palette), the one grey slice for
/// spending in no budget, and an outlined Left over slice (money in minus spent) when anything is left. Together they add up to money in.
const kLayerOrder = ['unb', 'left'];

/// Is this layer a budget category (or Trips), i.e. one the member's own budget names?
bool isCategoryLayer(String id) => id.startsWith('cat:') || id == 'trips';

/// The look of the [index]th budget-category slice: the chart palette's eight colours, which stay apart in both themes, then the same
/// colours again with lines through them, so up to sixteen categories never look alike.
LayerStyle categoryStyle(int index) {
  final base = AppTheme.chartPalette;
  return LayerStyle(base[index % base.length], (index ~/ base.length) % 2 == 0 ? LayerPattern.solid : LayerPattern.lines);
}

LayerStyle layerStyle(String id, {int index = 0}) => switch (id) {
      'unb' => LayerStyle(AppTheme.p.layerUnb, LayerPattern.solid),
      'left' => LayerStyle(AppTheme.p.layerLeft, LayerPattern.outline),
      _ => categoryStyle(index),
    };

class MoneyMapLayer {
  final String id;
  final String name;
  final String hint;
  final double amount;
  final double pct;
  /// 'fixed' | 'flex' | 'unb' for a layer that is (or stands in for) budget spending, else null: which group of bars it belongs to.
  final String? group;
  /// For a budget-category slice, its position among them (picks its colour and pattern).
  final int index;
  const MoneyMapLayer({required this.id, required this.name, required this.hint, required this.amount, required this.pct, this.group, this.index = 0});

  factory MoneyMapLayer.fromJson(Map<String, dynamic> j) => MoneyMapLayer(
        group: j['group'] as String?,
        id: j['id'] as String,
        name: j['name'] as String,
        hint: (j['hint'] as String?) ?? '',
        amount: (j['amount'] as num).toDouble(),
        pct: (j['pct'] as num).toDouble(),
      );

  LayerStyle get style => layerStyle(id, index: index);
}

List<MoneyMapLayer> parseLayers(Map<String, dynamic> data) {
  var n = 0;
  return ((data['layers'] as List?) ?? const []).map((l) {
    final layer = MoneyMapLayer.fromJson(Map<String, dynamic>.from(l as Map));
    if (!isCategoryLayer(layer.id)) return layer;
    return MoneyMapLayer(id: layer.id, name: layer.name, hint: layer.hint, amount: layer.amount, pct: layer.pct, group: layer.group, index: n++);
  }).toList();
}

/// The three views of the Money Map. Month is the default.
/// 'YYYY-MM' as "December 2026".
String monthLabel(String key) {
  const names = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
  final parts = key.split('-');
  final m = parts.length == 2 ? int.tryParse(parts[1]) : null;
  if (m == null || m < 1 || m > 12) return key;
  return '${names[m - 1]} ${parts[0]}';
}

enum MoneyMapPeriod { month, ytd, year }

extension MoneyMapPeriodX on MoneyMapPeriod {
  String get apiValue => name;
  String get label => switch (this) { MoneyMapPeriod.month => 'Month', MoneyMapPeriod.ytd => 'Year to date', MoneyMapPeriod.year => 'Year' };
}

/// Where a budget category stands. `covered` is over its own budget while total spending is still within the overall budget.
enum CategoryState { notSet, unbudgeted, under, covered, over }

CategoryState categoryState(Map<String, dynamic> c, {required bool unbudgetedGroup}) {
  if (unbudgetedGroup) return CategoryState.unbudgeted;
  if (c['budget'] == null) return CategoryState.notSet;
  if (c['over'] == true) return c['covered'] == true ? CategoryState.covered : CategoryState.over;
  return CategoryState.under;
}

/// One plain-language line for the verdict banner. [basis] is 'annual' when the budget is the whole year's (so "left" means for the rest of it).
String overallHeadline(Map<String, dynamic> overall, String Function(num) money) {
  final diff = (overall['diff'] as num).toDouble();
  if (overall['over'] == true) return 'Over overall budget by ${money(-diff)}';
  final rest = overall['basis'] == 'annual' ? ' left for the rest of the year' : ' left';
  return 'Within overall budget · ${money(diff)}$rest';
}

String overallDetail(Map<String, dynamic> overall, String Function(num) money) {
  final n = (overall['over_categories'] as num).toInt();
  final overSum = money(overall['over_sum'] as num);
  final unbAmount = (overall['unbudgeted'] as num).toDouble();
  // Only worth saying when there is some: "Includes $0.00 unbudgeted" is noise.
  final unbNote = unbAmount > 0 ? ' Includes ${money(unbAmount)} unbudgeted.' : '';
  final cats = n == 1 ? '1 category is' : '$n categories are';
  if (overall['over'] == true) {
    final lead = n == 0 ? 'No category is over its own budget, but spending is past the total. ' : '$cats over its own budget by $overSum and the rest cannot cover it. ';
    return '$lead${unbNote.trim()}'.trim();
  }
  final lead = n == 0
      ? 'No category is over its budget. '
      : '$cats over its own budget by $overSum in total. Unused budget in other categories (${money(overall['unused'] as num)}) covers it. ';
  return '$lead${unbNote.trim()}'.trim();
}

/// Which slice a tap at [dx],[dy] (from the donut's centre) landed on: null for the hole or outside the ring. Slices run clockwise from
/// twelve o'clock in the order given, each sized by its share of [amounts]' total.
int? hitSlice(List<double> amounts, double dx, double dy, double innerR, double outerR) {
  final r = math.sqrt(dx * dx + dy * dy);
  if (r < innerR || r > outerR) return null;
  final total = amounts.fold<double>(0, (a, b) => a + (b > 0 ? b : 0));
  if (total <= 0) return null;
  var angle = math.atan2(dy, dx) + math.pi / 2; // 0 at twelve o'clock
  if (angle < 0) angle += 2 * math.pi;
  var acc = 0.0;
  for (var i = 0; i < amounts.length; i++) {
    if (amounts[i] <= 0) continue;
    acc += amounts[i] / total * 2 * math.pi;
    if (angle <= acc + 1e-9) return i;
  }
  return amounts.length - 1;
}
