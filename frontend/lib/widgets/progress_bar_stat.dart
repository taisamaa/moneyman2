import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';

/// A thin rounded progress bar with a trailing percentage, plus a caption
/// row below it (a value label, and an optional warning tag shown when
/// [isWarn] is true). Generalized from the bucket-cap progress block on the
/// dashboard so it can be reused wherever a "label + progress + value"
/// stat is needed.
class ProgressBarStat extends StatelessWidget {
  final double progress;
  final Color color;
  final String valueLabel;
  final bool isWarn;
  final Color? warnColor;
  final String? warnLabel;

  const ProgressBarStat({
    super.key,
    required this.progress,
    required this.color,
    required this.valueLabel,
    this.isWarn = false,
    this.warnColor,
    this.warnLabel,
  });

  @override
  Widget build(BuildContext context) {
    final activeColor = isWarn ? (warnColor ?? AppTheme.amber) : color;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(100),
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 4,
                  backgroundColor: activeColor.withValues(alpha: 0.12),
                  valueColor: AlwaysStoppedAnimation<Color>(activeColor),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '${(progress * 100).toStringAsFixed(0)}%',
              style: TextStyle(
                fontSize: 12,
                color: activeColor,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Row(
          children: [
            Text(valueLabel, style: TextStyle(fontSize: 11, color: AppTheme.textFaint)),
            if (isWarn && warnLabel != null) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
                decoration: BoxDecoration(
                  color: (warnColor ?? AppTheme.amber).withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  warnLabel!,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: warnColor,
                  ),
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}
