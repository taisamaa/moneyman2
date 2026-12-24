import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';

/// The shared look of a notice banner (a booking was detected, transactions need a category, an account is paused, a statement warning):
/// a neutral surface with a hairline, like a card, and the colour only on a small round icon. A tinted fill over the grey page read as
/// beige in the light theme; this keeps colour for the one thing that means something.
BoxDecoration noticeDecoration({double radius = 12}) => BoxDecoration(
      color: AppTheme.surface,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: AppTheme.fg.withValues(alpha: 0.12)),
      boxShadow: AppTheme.lift,
    );

/// The small tinted round icon at the start of a notice.
class NoticeIcon extends StatelessWidget {
  final IconData icon;
  final Color color;
  final double size;
  const NoticeIcon({super.key, required this.icon, required this.color, this.size = 28});

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(color: color.withValues(alpha: AppTheme.isDark ? 0.2 : 0.12), shape: BoxShape.circle),
        child: Icon(icon, size: size * 0.57, color: color),
      );
}
