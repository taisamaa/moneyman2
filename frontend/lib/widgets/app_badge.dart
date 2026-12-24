import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';

/// Small filled, non-interactive label badge — a colored pill with a tinted
/// background/border and bold text, used for short status/allocation tags.
///
/// The default constructor matches the original dashboard `_Badge` (e.g.
/// "SPLIT" tags); [AppBadge.chip] matches the original `_AllocChip` (e.g.
/// allocation summary tags), which uses slightly larger/looser metrics.
class AppBadge extends StatelessWidget {
  final String label;
  final Color color;
  final EdgeInsetsGeometry padding;
  final double radius;
  final double fontSize;
  final FontWeight fontWeight;
  final double letterSpacing;
  final double backgroundAlpha;
  final double borderAlpha;

  const AppBadge({
    super.key,
    required this.label,
    required this.color,
    this.padding = const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    this.radius = 6,
    this.fontSize = 11,
    this.fontWeight = FontWeight.w600,
    this.letterSpacing = 0.2,
    this.backgroundAlpha = 0.12,
    this.borderAlpha = 0.25,
  });

  const AppBadge.chip({
    super.key,
    required this.label,
    required this.color,
    this.padding = const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    this.radius = 8,
    this.fontSize = 11,
    this.fontWeight = FontWeight.w500,
    this.letterSpacing = 0.1,
    this.backgroundAlpha = 0.09,
    this.borderAlpha = 0.2,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: color.withValues(alpha: backgroundAlpha),
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: color.withValues(alpha: borderAlpha)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: fontSize,
          fontWeight: fontWeight,
          color: color,
          letterSpacing: letterSpacing,
        ),
      ),
    );
  }
}

/// A filter chip's shape: a pill with a hairline, and a brand tint with a brand outline when it is on.
BoxDecoration _chipDecoration(bool active) => BoxDecoration(
      color: active ? AppTheme.brand.withValues(alpha: AppTheme.isDark ? 0.26 : 0.07) : Colors.transparent,
      borderRadius: BorderRadius.circular(999),
      border: Border.all(color: active ? AppTheme.brandLight.withValues(alpha: 0.55) : AppTheme.fg.withValues(alpha: AppTheme.isDark ? 0.14 : 0.18)),
    );

/// Toggleable filter chip.
///
/// The default constructor matches the original expenses `_Pill` (brand-
/// colored fill when active, optional leading color [dot]); [AppChip.plain]
/// matches the original `_AllPill` ("All" filter — outline-only, with
/// inverted active/inactive text emphasis).
class AppChip extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;
  final Color? dot;
  final IconData? icon;
  final bool _plain;

  const AppChip({
    super.key,
    required this.label,
    required this.active,
    required this.onTap,
    this.dot,
    this.icon,
  }) : _plain = false;

  const AppChip.plain({
    super.key,
    required this.label,
    required this.active,
    required this.onTap,
  })  : dot = null,
        icon = null,
        _plain = true;

  @override
  Widget build(BuildContext context) {
    if (_plain) {
      return GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          // "All" is lit like the other chips when everything is selected.
          decoration: _chipDecoration(active),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: active ? AppTheme.text : AppTheme.textMuted,
            ),
          ),
        ),
      );
    }

    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: _chipDecoration(active),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (dot != null && icon != null) ...[
              Container(
                width: 16,
                height: 16,
                decoration: BoxDecoration(color: dot!.withValues(alpha: 0.22), shape: BoxShape.circle),
                child: Icon(icon, size: 10, color: dot),
              ),
              const SizedBox(width: 8),
            ] else if (dot != null) ...[
              Container(width: 7, height: 7, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
              const SizedBox(width: 8),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: active ? AppTheme.text : AppTheme.textMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
