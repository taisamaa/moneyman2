import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';

/// Shared card shell: rounded surface container with the app's standard
/// border/background, optional tap ripple, and optional gradient overlay.
///
/// This only handles the *chrome* (background, border, radius, tap
/// feedback) — callers own their own internal padding/layout via [child],
/// since different cards (bucket cards with an accent bar flush to the
/// edge, simple padded account rows, non-interactive breakdown cards)
/// need different internal structure.
class AppCard extends StatelessWidget {
  final Widget child;
  final VoidCallback? onTap;
  final double radius;
  final Color? color;
  final Gradient? gradient;
  final EdgeInsetsGeometry? padding;

  const AppCard({
    super.key,
    required this.child,
    this.onTap,
    this.radius = 16,
    this.color,
    this.gradient,
    this.padding,
  });

  @override
  Widget build(BuildContext context) {
    final decoration = BoxDecoration(
      color: color ?? AppTheme.surface,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: AppTheme.fg.withValues(alpha: AppTheme.isDark ? 0.08 : 0.09)),
      boxShadow: AppTheme.lift,
      gradient: gradient,
    );
    final content = padding != null ? Padding(padding: padding!, child: child) : child;

    if (onTap == null) {
      return Container(decoration: decoration, child: content);
    }

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(radius),
        child: Ink(
          decoration: decoration,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(radius),
            child: content,
          ),
        ),
      ),
    );
  }
}
