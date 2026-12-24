import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';

/// The MoneyMan logo: four slices of a ring (the MoneyMap donut), clockwise from twelve o'clock, with a small gap between them.
///
/// The numbers are the same as `branding/make_icons.py`, which draws the launcher and web icons; `test/branding_test.dart` checks they
/// agree. Change both together.
class LogoGeometry {
  LogoGeometry._();

  /// Everything below is in a 64 x 64 box.
  static const double radius = 22; // the centre of the ring's stroke
  static const double stroke = 11;
  static const double gap = 3.2; // between slices, measured along the middle of the ring
  static const List<double> fractions = [0.40, 0.27, 0.20, 0.13];
  static const double markDiameter = 2 * (radius + stroke / 2); // 55

  /// The gap as an angle, in radians.
  static double get gapAngle => gap / radius;
}

/// One colour per slice, in order.
class LogoPalette {
  final List<Color> slices;
  const LogoPalette(this.slices);

  /// On a light page or the dark app background: the app's own navy, blue, green and amber.
  static const standard = LogoPalette([Color(0xFF2F579B), Color(0xFF3B82F6), Color(0xFF10B981), Color(0xFFF59E0B)]);

  /// On the navy tile: grey-white, soft blue, mint and gold.
  static const onTile = LogoPalette([Color(0xFFF1F3F6), Color(0xFFA9C1EA), Color(0xFF6EE7B7), Color(0xFFFCD34D)]);
}

/// The mark alone, [size] logical pixels square (the ring's outer diameter fills [fill] of it).
class MoneyManMark extends StatelessWidget {
  final double size;
  final LogoPalette palette;
  final double fill;
  const MoneyManMark({super.key, this.size = 40, this.palette = LogoPalette.standard, this.fill = 1.0});

  @override
  Widget build(BuildContext context) => Semantics(
        label: 'MoneyMan logo',
        image: true,
        child: CustomPaint(size: Size.square(size), painter: LogoPainter(palette, fill)),
      );
}

/// The mark on the navy tile, like the app icon: for headers where the logo needs a place to sit.
class MoneyManTile extends StatelessWidget {
  final double size;
  const MoneyManTile({super.key, this.size = 44});

  @override
  Widget build(BuildContext context) => Container(
        key: const ValueKey('moneyman-tile'),
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(size * 0.2237),
          gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0xFF27467F), Color(0xFF12244A)]),
        ),
        child: MoneyManMark(size: size, palette: LogoPalette.onTile, fill: 0.68),
      );
}

/// The mark and the name side by side, for the top bar.
class MoneyManLockup extends StatelessWidget {
  final double height;
  final Color? textColor;
  const MoneyManLockup({super.key, this.height = 30, this.textColor});

  @override
  Widget build(BuildContext context) {
    final color = textColor ?? AppTheme.text;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      MoneyManTile(size: height),
      SizedBox(width: height * 0.3),
      Text.rich(
        TextSpan(children: [
          TextSpan(text: 'Money', style: TextStyle(fontWeight: FontWeight.w800, color: color)),
          TextSpan(text: 'Man', style: TextStyle(fontWeight: FontWeight.w500, color: color.withValues(alpha: 0.62))),
        ]),
        style: TextStyle(fontSize: height * 0.52, letterSpacing: -0.4, height: 1),
      ),
    ]);
  }
}

class LogoPainter extends CustomPainter {
  final LogoPalette palette;
  final double fill;
  const LogoPainter(this.palette, this.fill);

  /// The angle where each slice starts and ends, in radians (twelve o'clock is -pi/2), gaps already taken off.
  static List<(double, double)> arcs() {
    final out = <(double, double)>[];
    var angle = -math.pi / 2;
    for (final f in LogoGeometry.fractions) {
      final span = 2 * math.pi * f;
      out.add((angle + LogoGeometry.gapAngle / 2, span - LogoGeometry.gapAngle));
      angle += span;
    }
    return out;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.shortestSide * fill / LogoGeometry.markDiameter;
    final center = size.center(Offset.zero);
    final rect = Rect.fromCircle(center: center, radius: LogoGeometry.radius * scale);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = LogoGeometry.stroke * scale
      ..strokeCap = StrokeCap.butt
      ..isAntiAlias = true;
    final arcs = LogoPainter.arcs();
    for (var i = 0; i < arcs.length; i++) {
      paint.color = palette.slices[i % palette.slices.length];
      canvas.drawArc(rect, arcs[i].$1, arcs[i].$2, false, paint);
    }
  }

  @override
  bool shouldRepaint(covariant LogoPainter old) => old.palette != palette || old.fill != fill;
}
