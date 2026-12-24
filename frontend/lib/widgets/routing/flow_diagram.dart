import 'package:flutter/material.dart';
import 'package:frontend/core/flow_layout.dart';
import 'package:frontend/core/money.dart';
import 'package:frontend/core/theme.dart';

/// Draws a [FlowLayout]: incomes on the left, goals on the right, ribbons between them. Tapping a goal calls [onOpenGoal].
class FlowDiagram extends StatelessWidget {
  final FlowLayout layout;
  final Map<int, Color> goalColors;
  final ValueChanged<int>? onOpenGoal;
  final double height;

  const FlowDiagram({super.key, required this.layout, required this.goalColors, this.onOpenGoal, this.height = 330});

  static const double _labelWidth = 104;
  static const double _nodeWidth = 8;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final width = c.maxWidth;
      final geometry = _Geometry(width, _labelWidth, _nodeWidth);
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (d) {
          final goal = _goalAt(d.localPosition, geometry);
          if (goal != null) onOpenGoal?.call(goal);
        },
        child: SizedBox(
          width: width,
          height: height,
          child: CustomPaint(painter: _FlowPainter(layout, goalColors, geometry)),
        ),
      );
    });
  }

  int? _goalAt(Offset p, _Geometry g) {
    if (p.dx < g.rightNodeX - 6) return null;
    for (final n in layout.right) {
      if (p.dy >= n.y - 6 && p.dy <= n.y + n.height + 6) return n.bucketId;
    }
    return null;
  }
}

class _Geometry {
  final double width;
  final double leftNodeX;
  final double rightNodeX;
  final double nodeWidth;
  _Geometry(this.width, double labelWidth, this.nodeWidth)
      : leftNodeX = labelWidth,
        rightNodeX = width - labelWidth - nodeWidth;
}

class _FlowPainter extends CustomPainter {
  final FlowLayout layout;
  final Map<int, Color> colors;
  final _Geometry g;
  _FlowPainter(this.layout, this.colors, this.g);

  @override
  void paint(Canvas canvas, Size size) {
    final xl = g.leftNodeX + g.nodeWidth;
    final xr = g.rightNodeX;
    final mid = (xl + xr) / 2;
    for (final r in layout.ribbons) {
      final path = Path()
        ..moveTo(xl, r.fromY)
        ..cubicTo(mid, r.fromY, mid, r.toY, xr, r.toY)
        ..lineTo(xr, r.toY + r.height)
        ..cubicTo(mid, r.toY + r.height, mid, r.fromY + r.height, xl, r.fromY + r.height)
        ..close();
      canvas.drawPath(path, Paint()..color = (colors[r.bucketId] ?? AppTheme.brand).withValues(alpha: 0.42));
    }
    for (final n in layout.left) {
      _node(canvas, g.leftNodeX, n, AppTheme.brandLight);
      _label(canvas, n, x: g.leftNodeX - 8, align: TextAlign.right, maxWidth: g.leftNodeX - 8);
    }
    for (final n in layout.right) {
      _node(canvas, g.rightNodeX, n, colors[n.bucketId] ?? AppTheme.brand);
      _label(canvas, n, x: g.rightNodeX + g.nodeWidth + 8, align: TextAlign.left, maxWidth: g.width - (g.rightNodeX + g.nodeWidth + 8));
    }
  }

  void _node(Canvas canvas, double x, FlowNode n, Color color) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(x, n.y, g.nodeWidth, n.height < 2 ? 2 : n.height), const Radius.circular(2)),
      Paint()..color = color,
    );
  }

  void _label(Canvas canvas, FlowNode n, {required double x, required TextAlign align, required double maxWidth}) {
    // The name may wrap to two lines; the amount is its own line below so a long name never pushes it out.
    final width = maxWidth < 10 ? 10.0 : maxWidth;
    TextPainter line(String text, double size, double alpha, int maxLines) => TextPainter(
          text: TextSpan(text: text, style: TextStyle(fontFamily: AppTheme.fontFamily, fontSize: size, color: AppTheme.text.withValues(alpha: alpha), height: 1.25)),
          textAlign: align,
          textDirection: TextDirection.ltr,
          maxLines: maxLines,
          ellipsis: '…',
        )..layout(maxWidth: width);
    final name = line(n.label, 11, 0.88, 2);
    final amount = line('${usd(n.amount)}/mo', 10, 0.5, 1);
    var y = n.y + n.height / 2 - (name.height + amount.height) / 2;
    for (final tp in [name, amount]) {
      tp.paint(canvas, Offset(align == TextAlign.right ? x - tp.width : x, y));
      y += tp.height;
    }
  }

  @override
  bool shouldRepaint(_FlowPainter old) => old.layout != layout || old.colors != colors || old.g.width != g.width;
}
