import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/flow_layout.dart';

Map<String, dynamic> rule(int bucket, String name, double monthly, {bool active = true}) =>
    {'bucket_id': bucket, 'bucket_name': name, 'monthly': monthly, 'active': active};

Map<String, dynamic> stream(String key, String name, List<Map<String, dynamic>> rules) => {'key': key, 'name': name, 'rules': rules, 'inherited_rules': []};

void main() {
  test('rules a stream inherits (no income named) are drawn from that stream, once', () {
    final withInherited = [
      {
        'key': 'source:1',
        'name': 'Sam paycheck',
        'rules': [rule(3, 'House', 1040)],
        'inherited_rules': [rule(1, 'Emergency', 520)],
      },
      {
        'key': 'source:2',
        'name': 'Side gig',
        'rules': [],
        'inherited_rules': [rule(1, 'Emergency', 90)],
      },
    ];
    final l = FlowLayout.fromStreams(withInherited);
    expect(l.left.map((n) => n.label), ['Sam paycheck', 'Side gig']);
    expect(l.right.map((n) => '${n.label} ${n.amount}'), ['House 1040.0', 'Emergency 610.0']);
    expect(l.total, 1650);
  });

  final streams = [
    stream('source:1', 'Sam paycheck', [rule(1, 'Emergency', 412), rule(3, 'House', 618)]),
    stream('source:2', 'Priya paycheck', [rule(1, 'Emergency', 400), rule(3, 'House', 528)]),
    stream('source:3', 'Etsy', [rule(4, 'Laptop', 102)]),
  ];

  test('incomes on the left in order, goals on the right largest first', () {
    final l = FlowLayout.fromStreams(streams);
    expect(l.left.map((n) => n.label), ['Sam paycheck', 'Priya paycheck', 'Etsy']);
    expect(l.right.map((n) => n.label), ['House', 'Emergency', 'Laptop']);
    expect(l.right.map((n) => n.amount), [1146.0, 812.0, 102.0]);
  });

  test('node heights are proportional to the dollars they carry', () {
    final l = FlowLayout.fromStreams(streams);
    final scale = l.left.first.height / l.left.first.amount;
    for (final n in [...l.left, ...l.right]) {
      expect(n.height, closeTo(n.amount * scale, 1e-9));
    }
    expect(l.total, 2060);
  });

  test('both columns are the same total height and fit the drawing', () {
    final l = FlowLayout.fromStreams(streams, height: 330);
    double sum(List<FlowNode> n) => n.fold<double>(0, (s, e) => s + e.height);
    expect(sum(l.left), closeTo(sum(l.right), 1e-9));
    final bottom = [...l.left, ...l.right].map((n) => n.y + n.height).reduce((a, b) => a > b ? a : b);
    expect(bottom, lessThanOrEqualTo(330));
  });

  test('nodes in a column never overlap', () {
    final l = FlowLayout.fromStreams(streams);
    for (final col in [l.left, l.right]) {
      for (var i = 1; i < col.length; i++) {
        expect(col[i].y, greaterThanOrEqualTo(col[i - 1].y + col[i - 1].height));
      }
    }
  });

  test('every rule is a ribbon, its thickness matching its dollars, and slices of a node do not overlap', () {
    final l = FlowLayout.fromStreams(streams);
    expect(l.ribbons.length, 5);
    final scale = l.left.first.height / l.left.first.amount;
    for (final r in l.ribbons) {
      expect(r.height, greaterThan(0));
      expect(r.fromY, greaterThanOrEqualTo(l.left[r.fromIndex].y));
      expect(r.fromY + r.height, lessThanOrEqualTo(l.left[r.fromIndex].y + l.left[r.fromIndex].height + 1e-9));
      expect(r.toY + r.height, lessThanOrEqualTo(l.right[r.toIndex].y + l.right[r.toIndex].height + 1e-9));
    }
    final firstTwo = l.ribbons.where((r) => r.fromIndex == 0).toList();
    expect(firstTwo[1].fromY, closeTo(firstTwo[0].fromY + firstTwo[0].height, 1e-9));
    expect(firstTwo[0].height, closeTo(412 * scale, 1e-9));
  });

  test('ribbons into one goal stack in order', () {
    final l = FlowLayout.fromStreams(streams);
    final house = l.ribbons.where((r) => r.bucketId == 3).toList();
    expect(house.length, 2);
    expect(house[1].toY, closeTo(house[0].toY + house[0].height, 1e-9));
  });

  test('rules outside their dates or with no known amount are left out', () {
    final l = FlowLayout.fromStreams([
      stream('a', 'A', [rule(1, 'G', 100), rule(2, 'Old', 50, active: false), {'bucket_id': 3, 'bucket_name': 'Unknown', 'monthly': null, 'active': true}]),
    ]);
    expect(l.ribbons.length, 1);
    expect(l.right.map((n) => n.label), ['G']);
  });

  test('a stream with nothing to draw is skipped; with nothing at all the layout is empty', () {
    expect(FlowLayout.fromStreams([stream('a', 'A', [])]).isEmpty, isTrue);
    expect(FlowLayout.fromStreams(const []).isEmpty, isTrue);
    final l = FlowLayout.fromStreams([stream('a', 'Empty', []), stream('b', 'B', [rule(1, 'G', 10)])]);
    expect(l.left.map((n) => n.label), ['B']);
  });

  test('a single rule fills its nodes', () {
    final l = FlowLayout.fromStreams([stream('a', 'A', [rule(1, 'G', 100)])], height: 200, pad: 8);
    expect(l.left.single.height, closeTo(184, 1e-9));
    expect(l.right.single.height, closeTo(184, 1e-9));
    expect(l.ribbons.single.height, closeTo(184, 1e-9));
  });
}
