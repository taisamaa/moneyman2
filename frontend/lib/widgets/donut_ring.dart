import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';

/// One slice of a [DonutRing].
class DonutSegment {
  final double value;
  final Color color;
  const DonutSegment(this.value, this.color);
}

/// MoneyMan's chart: a ring (the donut). Slices start at twelve o'clock and run clockwise with a small gap between them; the empty part
/// of a ring that is not full (a goal's progress) shows the track. Put the number in [center]: colour is never the only signal.
///
/// [total] fixes what a full circle means (100 for a percentage); leave it null and the circle is the sum of the segments.
class DonutRing extends StatelessWidget {
  final List<DonutSegment> segments;
  final double size;
  final double thickness;
  final double? total;
  final Widget? center;
  final String? semanticsLabel;

  /// A tick on the ring at this fraction of a full circle (a goal's "where you should be today"), or null for none.
  final double? marker;

  const DonutRing({
    super.key,
    required this.segments,
    this.size = 64,
    this.thickness = 9,
    this.total,
    this.center,
    this.semanticsLabel,
    this.marker,
  });

  @override
  Widget build(BuildContext context) {
    final ring = SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          CustomPaint(size: Size.square(size), painter: DonutPainter(segments, thickness, total, AppTheme.surfaceHigher, marker: marker, markerColor: AppTheme.text)),
          if (center != null) center!,
        ],
      ),
    );
    return Semantics(label: semanticsLabel, image: semanticsLabel != null, child: ExcludeSemantics(excluding: semanticsLabel != null, child: ring));
  }
}

class DonutPainter extends CustomPainter {
  final List<DonutSegment> segments;
  final double thickness;
  final double? total;
  final Color track;
  final double? marker;
  final Color? markerColor;
  const DonutPainter(this.segments, this.thickness, this.total, this.track, {this.marker, this.markerColor});

  /// The start angle and sweep of each drawn slice, in radians, gaps already taken off (also used by the tests).
  static List<(double, double)> arcs(List<DonutSegment> segments, double radius, double? total) {
    final shown = segments.where((s) => s.value > 0).toList();
    final sum = total ?? shown.fold<double>(0, (a, s) => a + s.value);
    if (sum <= 0) return const [];
    final gap = shown.length > 1 ? 2.4 / radius : 0.0; // a fixed-width gap, whatever the ring's size
    var angle = -math.pi / 2;
    final out = <(double, double)>[];
    for (final s in shown) {
      final sweep = s.value / sum * 2 * math.pi;
      out.add((angle + gap / 2, math.max(sweep - gap, 0.012)));
      angle += sweep;
    }
    return out;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final radius = (size.shortestSide - thickness) / 2;
    final rect = Rect.fromCircle(center: size.center(Offset.zero), radius: radius);
    final base = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = thickness;
    canvas.drawCircle(rect.center, radius, base..color = track);
    final drawn = segments.where((s) => s.value > 0).toList();
    final spans = arcs(segments, radius, total);
    for (var i = 0; i < spans.length; i++) {
      canvas.drawArc(rect, spans[i].$1, spans[i].$2, false, base..color = drawn[i].color);
    }
    final m = marker;
    if (m != null && m > 0 && m < 1) {
      final a = -math.pi / 2 + m * 2 * math.pi;
      final dir = Offset(math.cos(a), math.sin(a));
      final tick = Paint()
        ..color = markerColor ?? AppTheme.text
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(rect.center + dir * (radius - thickness / 2 - 2), rect.center + dir * (radius + thickness / 2 + 2), tick);
    }
  }

  @override
  bool shouldRepaint(DonutPainter old) =>
      old.thickness != thickness || old.total != total || old.track != track || old.marker != marker || old.markerColor != markerColor || old.segments.length != segments.length ||
      [for (var i = 0; i < segments.length; i++) if (old.segments[i].value != segments[i].value || old.segments[i].color != segments[i].color) i].isNotEmpty;
}
