/// The Dashboard Overview's widgets and a member's layout of them (v0.11.0).
///
/// The server owns the list of valid widgets and their sizes (services/dashboard_service.py); this file mirrors it so the app can show
/// titles and descriptions and edit a layout offline. A widget the server knows but this build does not is simply not drawn.
library;

enum WidgetSize { half, full }

class WidgetSpec {
  final String id;
  final String title;
  final String description;
  final List<WidgetSize> sizes;
  const WidgetSpec(this.id, this.title, this.description, this.sizes);

  bool get canResize => sizes.length > 1;
}

const _fullOnly = [WidgetSize.full];
const _either = [WidgetSize.half, WidgetSize.full];

const List<WidgetSpec> kWidgetSpecs = [
  WidgetSpec('nw', 'Net worth', 'Total over time, with year to date and what it is made of', _fullOnly),
  WidgetSpec('runway', 'Emergency runway', 'Months your emergency fund would cover', _either),
  WidgetSpec('savings', 'Savings rate', 'Share of income you kept, last 30 days', _either),
  WidgetSpec('goals', 'Goals', 'Goals with a target, and whether they are on pace', _fullOnly),
  WidgetSpec('cashflow', 'Cash flow', 'Income and spending, month by month', _fullOnly),
  WidgetSpec('budget', 'Budget', 'This month against your limits', _fullOnly),
  WidgetSpec('upcoming', 'Coming up', 'Bills and income expected soon', _fullOnly),
  WidgetSpec('spending', 'Where it went', 'Top categories compared with the month before', _fullOnly),
  WidgetSpec('recent', 'Recent transactions', 'Latest activity across the ledger', _fullOnly),
  WidgetSpec('invest', 'Investments', 'Value, today\'s change and top movers', _fullOnly),
  WidgetSpec('trips', 'Trips', 'Next trip and what is left in the travel goal', _either),
  WidgetSpec('attention', 'Needs attention', 'Uncategorized spending, stale balances, bank sign-ins', _fullOnly),
];

WidgetSpec? specFor(String id) {
  for (final s in kWidgetSpecs) {
    if (s.id == id) return s;
  }
  return null;
}

class Placement {
  final String id;
  final WidgetSize size;
  final bool hidden;
  const Placement(this.id, this.size, this.hidden);

  Placement copyWith({WidgetSize? size, bool? hidden}) => Placement(id, size ?? this.size, hidden ?? this.hidden);

  Map<String, dynamic> toJson() => {'id': id, 'size': size.name, 'hidden': hidden};

  factory Placement.fromJson(Map<String, dynamic> j) {
    final spec = specFor(j['id'] as String? ?? '');
    final size = WidgetSize.values.firstWhere(
      (s) => s.name == j['size'] && (spec?.sizes.contains(s) ?? true),
      orElse: () => spec?.sizes.last ?? WidgetSize.full,
    );
    return Placement(j['id'] as String, size, j['hidden'] == true);
  }
}

/// A member's Overview layout: every known widget appears exactly once, shown or hidden, in their order.
class OverviewLayout {
  final List<Placement> widgets;
  final bool isDefault;
  const OverviewLayout(this.widgets, {this.isDefault = false});

  List<Placement> get visible => widgets.where((w) => !w.hidden).toList();
  List<Placement> get hiddenWidgets => widgets.where((w) => w.hidden).toList();

  factory OverviewLayout.fromJson(Map<String, dynamic> j) {
    final list = (j['widgets'] as List<dynamic>? ?? [])
        .map((e) => Placement.fromJson(Map<String, dynamic>.from(e as Map)))
        .where((p) => specFor(p.id) != null)
        .toList();
    return OverviewLayout(list, isDefault: j['is_default'] == true);
  }

  Map<String, dynamic> toJson() => {'widgets': widgets.map((w) => w.toJson()).toList()};

  OverviewLayout _with(List<Placement> next) => OverviewLayout(next); // any edit makes it no longer "the default" until the server says so

  /// Moves a visible widget from position [oldIndex] to [newIndex] among the visible widgets (the numbering a drag list uses, where
  /// [newIndex] is the slot after removal). Hidden widgets keep their places.
  OverviewLayout moveVisible(int oldIndex, int newIndex) {
    final vis = visible;
    if (oldIndex < 0 || oldIndex >= vis.length) return this;
    final moved = vis[oldIndex];
    final target = newIndex.clamp(0, vis.length - 1);
    if (target == oldIndex) return this;
    final next = widgets.where((w) => w.id != moved.id).toList();
    final remaining = next.where((w) => !w.hidden).toList();
    final at = target >= remaining.length ? next.indexOf(remaining.last) + 1 : next.indexOf(remaining[target]);
    next.insert(at, moved);
    return _with(next);
  }

  OverviewLayout toggleSize(String id) => _with([
        for (final w in widgets)
          if (w.id == id && (specFor(id)?.canResize ?? false))
            w.copyWith(size: w.size == WidgetSize.half ? WidgetSize.full : WidgetSize.half)
          else
            w
      ]);

  OverviewLayout hide(String id) => _with([for (final w in widgets) w.id == id ? w.copyWith(hidden: true) : w]);

  /// Shows a hidden widget at the end of the visible ones, so it appears where the member is looking rather than somewhere in the middle.
  OverviewLayout show(String id) {
    final target = widgets.firstWhere((w) => w.id == id, orElse: () => const Placement('', WidgetSize.full, true));
    if (target.id.isEmpty) return this;
    final next = widgets.where((w) => w.id != id).toList();
    var at = 0;
    for (var i = 0; i < next.length; i++) {
      if (!next[i].hidden) at = i + 1;
    }
    next.insert(at, target.copyWith(hidden: false));
    return _with(next);
  }
}

/// The layout a member starts from, mirroring the server's default (services/dashboard_service.py). Used when the server cannot be reached.
OverviewLayout defaultOverviewLayout() => const OverviewLayout([
      Placement('nw', WidgetSize.full, false),
      Placement('runway', WidgetSize.half, false),
      Placement('savings', WidgetSize.half, false),
      Placement('goals', WidgetSize.full, false),
      Placement('cashflow', WidgetSize.full, false),
      Placement('budget', WidgetSize.full, false),
      Placement('upcoming', WidgetSize.full, false),
      Placement('spending', WidgetSize.full, false),
      Placement('recent', WidgetSize.full, false),
      Placement('attention', WidgetSize.full, false),
      Placement('invest', WidgetSize.full, true),
      Placement('trips', WidgetSize.full, true),
    ], isDefault: true);

