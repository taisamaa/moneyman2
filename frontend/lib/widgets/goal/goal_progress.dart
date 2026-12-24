import 'package:flutter/material.dart';
import 'package:frontend/core/goal_style.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/app_badge.dart';

/// A progress bar for a goal: how much is saved, with a marker where the goal should be today if it is to reach its target on time.
/// [progress] and [expected] are percentages (0 to 100); [expected] is null when the goal has no date.
class GoalProgressBar extends StatelessWidget {
  final double progress;
  final double? expected;
  final Color color;
  final double height;

  const GoalProgressBar({super.key, required this.progress, this.expected, required this.color, this.height = 8});

  @override
  Widget build(BuildContext context) {
    final p = (progress.clamp(0, 100)) / 100;
    final e = expected == null ? null : (expected!.clamp(0, 100)) / 100;
    // Fractional sizing rather than a LayoutBuilder, so the bar can sit inside an IntrinsicHeight (paired half-width cards).
    return SizedBox(
      height: height + 8,
      child: Stack(
        alignment: Alignment.centerLeft,
        children: [
          Container(
            height: height,
            decoration: BoxDecoration(color: AppTheme.surfaceHigher, borderRadius: BorderRadius.circular(height / 2)),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: AnimatedFractionallySizedBox(
              duration: const Duration(milliseconds: 250),
              widthFactor: p,
              child: Container(height: height, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(height / 2))),
            ),
          ),
          if (e != null)
            Align(
              alignment: Alignment(e * 2 - 1, 0),
              child: Container(
                key: const ValueKey('pace-marker'),
                width: 2,
                height: height + 8,
                decoration: BoxDecoration(color: AppTheme.textMuted, borderRadius: BorderRadius.circular(1)),
              ),
            ),
        ],
      ),
    );
  }
}

/// The status pill for a goal ("On track", "Behind", ...). Draws nothing for a goal with no target.
class PaceBadge extends StatelessWidget {
  final String? pace;
  const PaceBadge({super.key, required this.pace});

  @override
  Widget build(BuildContext context) {
    final style = paceStyle(pace);
    if (style.label.isEmpty) return const SizedBox.shrink();
    return AppBadge(label: style.label, color: style.color);
  }
}

/// The pace marker position (percent of the target) from a bucket's `pace` block, or null when the goal has no date.
double? expectedPct(Map<String, dynamic> bucket) {
  final pace = bucket['pace'] as Map<String, dynamic>?;
  final expected = (pace?['expected_amount'] as num?)?.toDouble();
  final target = (bucket['target_amount'] as num?)?.toDouble();
  if (expected == null || target == null || target <= 0) return null;
  return expected / target * 100;
}
