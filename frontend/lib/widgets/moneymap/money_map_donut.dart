import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:frontend/core/money_map.dart';
import 'package:frontend/core/theme.dart';

/// The donut: each layer is an arc sized by its share of the money in. Drawn by hand (not fl_chart) so a slice can carry a pattern as well
/// as a colour. Tap a slice to select it; the centre shows the total, or the selected layer.
class MoneyMapDonut extends StatelessWidget {
  final List<MoneyMapLayer> layers;
  final String? selectedId;
  final ValueChanged<String?> onSelect;
  final String centerTop;
  final String centerBottom;
  final double size;
  const MoneyMapDonut({
    super.key,
    required this.layers,
    required this.selectedId,
    required this.onSelect,
    required this.centerTop,
    required this.centerBottom,
    this.size = 240,
  });

  double get _stroke => size * 0.14;
  double get _outerR => size / 2;
  double get _innerR => size / 2 - _stroke;

  @override
  Widget build(BuildContext context) {
    final amounts = layers.map((l) => l.amount).toList();
    return Semantics(
      container: true,
      label: 'Donut chart. ${layers.where((l) => l.amount > 0).map((l) => '${l.name} ${l.pct.round()} percent').join(', ')}',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (d) {
          final i = hitSlice(amounts, d.localPosition.dx - size / 2, d.localPosition.dy - size / 2, _innerR - 6, _outerR + 8);
          onSelect(i == null ? null : layers[i].id);
        },
        child: SizedBox(
          width: size,
          height: size,
          child: CustomPaint(
            key: const ValueKey('moneymap-donut'),
            painter: _DonutPainter(layers, selectedId, _stroke),
            child: Center(
              child: Padding(
                padding: EdgeInsets.all(_stroke + 8),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(centerTop, key: const ValueKey('donut-center-top'), style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w600)),
                    ),
                    const SizedBox(height: 2),
                    Text(centerBottom, key: const ValueKey('donut-center-bottom'), textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DonutPainter extends CustomPainter {
  final List<MoneyMapLayer> layers;
  final String? selectedId;
  final double stroke;
  _DonutPainter(this.layers, this.selectedId, this.stroke);

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final outer = size.width / 2;
    final inner = outer - stroke;
    final total = layers.fold<double>(0, (a, l) => a + (l.amount > 0 ? l.amount : 0));
    if (total <= 0) {
      final p = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..color = AppTheme.fg.withValues(alpha: 0.08);
      canvas.drawCircle(center, outer - stroke / 2, p);
      return;
    }
    var start = -math.pi / 2;
    const gap = 0.014;
    for (final l in layers) {
      if (l.amount <= 0) continue;
      final sweep = l.amount / total * 2 * math.pi;
      final drawSweep = math.max(sweep - gap, 0.004);
      final dimmed = selectedId != null && selectedId != l.id;
      _slice(canvas, center, outer, inner, start + gap / 2, drawSweep, l, dimmed);
      start += sweep;
    }
  }

  void _slice(Canvas canvas, Offset c, double outer, double inner, double start, double sweep, MoneyMapLayer l, bool dimmed) {
    final path = Path()
      ..arcTo(Rect.fromCircle(center: c, radius: outer), start, sweep, true)
      ..arcTo(Rect.fromCircle(center: c, radius: inner), start + sweep, -sweep, false)
      ..close();
    final style = l.style;
    final a = dimmed ? 0.22 : 1.0;
    switch (style.pattern) {
      case LayerPattern.dashed:
        canvas.drawPath(path, Paint()..color = style.color.withValues(alpha: 0.28 * (dimmed ? 0.6 : 1)));
        canvas.drawPath(path, Paint()..style = PaintingStyle.stroke..strokeWidth = 1.4..color = style.color.withValues(alpha: 0.9 * a));
        return;
      case LayerPattern.outline:
        canvas.drawPath(path, Paint()..color = style.color.withValues(alpha: 0.14 * (dimmed ? 0.6 : 1)));
        canvas.drawPath(path, Paint()..style = PaintingStyle.stroke..strokeWidth = 1.4..color = style.color.withValues(alpha: 0.8 * a));
        return;
      default:
        break;
    }
    canvas.drawPath(path, Paint()..color = style.color.withValues(alpha: a));
    if (style.pattern == LayerPattern.solid) return;
    canvas.save();
    canvas.clipPath(path);
    final mark = Paint()
      ..color = AppTheme.patternInk.withValues(alpha: AppTheme.patternInk.a * a)
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;
    final box = Rect.fromCircle(center: c, radius: outer);
    switch (style.pattern) {
      case LayerPattern.lines:
        for (var y = box.top; y < box.bottom; y += 6) {
          canvas.drawLine(Offset(box.left, y), Offset(box.right, y), mark);
        }
      case LayerPattern.hatch:
        for (var x = box.left - box.height; x < box.right; x += 7) {
          canvas.drawLine(Offset(x, box.bottom), Offset(x + box.height, box.top), mark);
        }
      case LayerPattern.dots:
        final dot = Paint()..color = AppTheme.patternInk.withValues(alpha: AppTheme.patternInk.a * a);
        for (var y = box.top; y < box.bottom; y += 7) {
          for (var x = box.left; x < box.right; x += 7) {
            canvas.drawCircle(Offset(x, y), 1.4, dot);
          }
        }
      default:
        break;
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _DonutPainter old) => old.selectedId != selectedId || old.layers != layers || old.stroke != stroke;
}

/// The small square beside a layer name, drawn with the same pattern as its slice.
class LayerSwatch extends StatelessWidget {
  final MoneyMapLayer layer;
  final double size;
  const LayerSwatch(this.layer, {super.key, this.size = 16});

  @override
  Widget build(BuildContext context) => CustomPaint(size: Size.square(size), painter: _SwatchPainter(layer.style));
}

class _SwatchPainter extends CustomPainter {
  final LayerStyle style;
  _SwatchPainter(this.style);

  @override
  void paint(Canvas canvas, Size s) {
    final r = RRect.fromRectAndRadius(Offset.zero & s, const Radius.circular(4));
    if (style.pattern == LayerPattern.dashed || style.pattern == LayerPattern.outline) {
      canvas.drawRRect(r, Paint()..color = style.color.withValues(alpha: 0.18));
      canvas.drawRRect(r.deflate(0.75), Paint()..style = PaintingStyle.stroke..strokeWidth = 1.5..color = style.color);
      return;
    }
    canvas.drawRRect(r, Paint()..color = style.color);
    if (style.pattern == LayerPattern.solid) return;
    canvas.save();
    canvas.clipRRect(r);
    final mark = Paint()..color = AppTheme.patternInk..strokeWidth = 1.6..style = PaintingStyle.stroke;
    switch (style.pattern) {
      case LayerPattern.lines:
        for (var y = 3.0; y < s.height; y += 4) {
          canvas.drawLine(Offset(0, y), Offset(s.width, y), mark);
        }
      case LayerPattern.hatch:
        for (var x = -s.height; x < s.width; x += 5) {
          canvas.drawLine(Offset(x, s.height), Offset(x + s.height, 0), mark);
        }
      case LayerPattern.dots:
        final dot = Paint()..color = AppTheme.patternInk;
        for (var y = 3.0; y < s.height; y += 5) {
          for (var x = 3.0; x < s.width; x += 5) {
            canvas.drawCircle(Offset(x, y), 1.1, dot);
          }
        }
      default:
        break;
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _SwatchPainter old) => old.style != style;
}
