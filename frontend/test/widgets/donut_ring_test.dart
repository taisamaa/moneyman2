import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/donut_ring.dart';

import '../helpers/fonts.dart';

void main() {
  setUpAll(loadAppFonts);

  group('the slices', () {
    test('start at twelve o\'clock and run clockwise, each one shorter than its share by the same gap', () {
      final arcs = DonutPainter.arcs(const [DonutSegment(25, Colors.red), DonutSegment(75, Colors.blue)], 30, null);
      expect(arcs.length, 2);
      final gap = 2.4 / 30;
      expect(arcs[0].$1, closeTo(-math.pi / 2 + gap / 2, 1e-9));
      expect(arcs[0].$2, closeTo(0.25 * 2 * math.pi - gap, 1e-9));
      expect(arcs[1].$2, closeTo(0.75 * 2 * math.pi - gap, 1e-9));
      expect(arcs[1].$1 - (arcs[0].$1 + arcs[0].$2), closeTo(gap, 1e-9));   // the same gap between the two
    });

    test('a single slice has no gap, and a fixed total leaves the rest of the circle empty (a goal at 40%)', () {
      final arcs = DonutPainter.arcs(const [DonutSegment(40, Colors.red)], 30, 100);
      expect(arcs.single.$1, closeTo(-math.pi / 2, 1e-9));
      expect(arcs.single.$2, closeTo(0.4 * 2 * math.pi, 1e-9));
    });

    test('empty and zero-sized slices are skipped, and nothing at all draws nothing', () {
      expect(DonutPainter.arcs(const [DonutSegment(0, Colors.red), DonutSegment(10, Colors.blue)], 30, null).length, 1);
      expect(DonutPainter.arcs(const [], 30, null), isEmpty);
      expect(DonutPainter.arcs(const [DonutSegment(0, Colors.red)], 30, null), isEmpty);
    });
  });

  testWidgets('it is the size asked for, puts the middle widget in the middle, and is described for a screen reader', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.darkTheme,
      home: const Scaffold(
        body: Center(
          child: DonutRing(segments: [DonutSegment(60, Colors.green)], total: 100, size: 80, center: Text('60%'), semanticsLabel: '60 percent saved'),
        ),
      ),
    ));
    expect(tester.getSize(find.byType(DonutRing)), const Size(80, 80));
    expect(find.text('60%'), findsOneWidget);    // seen on screen; a screen reader hears the label instead
    expect(find.bySemanticsLabel('60 percent saved'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('it repaints when a slice changes and not when nothing did', (tester) async {
    const a = DonutPainter([DonutSegment(10, Colors.red)], 9, 100, Color(0xFF000000));
    expect(a.shouldRepaint(const DonutPainter([DonutSegment(20, Colors.red)], 9, 100, Color(0xFF000000))), isTrue);
    expect(a.shouldRepaint(const DonutPainter([DonutSegment(10, Colors.blue)], 9, 100, Color(0xFF000000))), isTrue);
    expect(a.shouldRepaint(const DonutPainter([DonutSegment(10, Colors.red)], 9, 100, Color(0xFF000000))), isFalse);
  });
}
