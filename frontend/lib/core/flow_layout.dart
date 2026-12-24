/// Layout of the Routing flow diagram: incomes on the left, goals on the right, a ribbon for each rule whose thickness is the dollars
/// a month it sends. Pure geometry (no drawing), so it can be tested: nodes are stacked with a gap, and every ribbon takes a slice of
/// its income's node and a slice of its goal's node, in order, so slices never overlap.
library;

class FlowNode {
  final String key;
  final String label;
  final double amount;
  final int? bucketId; // right-hand nodes only
  final double y;
  final double height;
  const FlowNode({required this.key, required this.label, required this.amount, this.bucketId, required this.y, required this.height});
}

class FlowRibbon {
  final int fromIndex; // index into FlowLayout.left
  final int toIndex; // index into FlowLayout.right
  final double fromY;
  final double toY;
  final double height;
  final int bucketId;
  const FlowRibbon({required this.fromIndex, required this.toIndex, required this.fromY, required this.toY, required this.height, required this.bucketId});
}

class FlowLayout {
  final List<FlowNode> left;
  final List<FlowNode> right;
  final List<FlowRibbon> ribbons;
  final double total;
  const FlowLayout(this.left, this.right, this.ribbons, this.total);

  bool get isEmpty => ribbons.isEmpty;

  /// Builds the layout from the `streams` of the Routing response. Only rules that are active now and have a known dollar amount are
  /// drawn. A stream's own rules and the rules it inherits (those that name no income, so they take from every deposit into its account)
  /// are both drawn: the server only makes an "every deposit" stream for an account that has no income named, so nothing is drawn twice.
  factory FlowLayout.fromStreams(List<dynamic> streams, {double height = 330, double gap = 10, double pad = 8}) {
    final leftRows = <({String key, String label, List<Map<String, dynamic>> rules})>[];
    for (final s in streams) {
      final rules = <Map<String, dynamic>>[
        for (final r in [...(s['rules'] as List<dynamic>? ?? []), ...(s['inherited_rules'] as List<dynamic>? ?? [])])
          if (r['active'] != false && ((r['monthly'] as num?) ?? 0) > 0) Map<String, dynamic>.from(r as Map),
      ];
      if (rules.isNotEmpty) leftRows.add((key: s['key'] as String, label: s['name'] as String, rules: rules));
    }
    final goalTotals = <int, double>{};
    final goalNames = <int, String>{};
    for (final row in leftRows) {
      for (final r in row.rules) {
        final id = r['bucket_id'] as int;
        goalTotals[id] = (goalTotals[id] ?? 0) + (r['monthly'] as num).toDouble();
        goalNames[id] = r['bucket_name'] as String;
      }
    }
    final goalIds = goalTotals.keys.toList()..sort((a, b) => goalTotals[b]!.compareTo(goalTotals[a]!));
    final total = goalTotals.values.fold<double>(0, (s, v) => s + v);
    if (total <= 0) return const FlowLayout([], [], [], 0);

    final rows = leftRows.length > goalIds.length ? leftRows.length : goalIds.length;
    final scale = (height - pad * 2 - gap * (rows - 1)) / total;

    final left = <FlowNode>[];
    var y = pad;
    for (final row in leftRows) {
      final amount = row.rules.fold<double>(0, (s, r) => s + (r['monthly'] as num).toDouble());
      left.add(FlowNode(key: row.key, label: row.label, amount: amount, y: y, height: amount * scale));
      y += amount * scale + gap;
    }
    final right = <FlowNode>[];
    y = pad;
    for (final id in goalIds) {
      right.add(FlowNode(key: 'goal:$id', label: goalNames[id]!, amount: goalTotals[id]!, bucketId: id, y: y, height: goalTotals[id]! * scale));
      y += goalTotals[id]! * scale + gap;
    }

    final leftUsed = List<double>.filled(left.length, 0);
    final rightUsed = List<double>.filled(right.length, 0);
    final ribbons = <FlowRibbon>[];
    for (var i = 0; i < leftRows.length; i++) {
      for (final r in leftRows[i].rules) {
        final j = goalIds.indexOf(r['bucket_id'] as int);
        final h = (r['monthly'] as num).toDouble() * scale;
        ribbons.add(FlowRibbon(fromIndex: i, toIndex: j, fromY: left[i].y + leftUsed[i], toY: right[j].y + rightUsed[j], height: h, bucketId: r['bucket_id'] as int));
        leftUsed[i] += h;
        rightUsed[j] += h;
      }
    }
    return FlowLayout(left, right, ribbons, total);
  }
}
