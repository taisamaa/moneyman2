import 'package:flutter/material.dart';
import 'package:frontend/core/theme.dart';

/// Small uppercase section title, with an optional trailing widget (e.g. an
/// action button) laid out at the end of the row.
class SectionHeader extends StatelessWidget {
  final String title;
  final Widget? trailing;
  final TextStyle? style;

  const SectionHeader({super.key, required this.title, this.trailing, this.style});

  @override
  Widget build(BuildContext context) {
    final effectiveStyle = style ??
        TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: AppTheme.textMuted,
        );

    if (trailing == null) {
      return Text(title, style: effectiveStyle);
    }

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(title, style: effectiveStyle),
        trailing!,
      ],
    );
  }
}
