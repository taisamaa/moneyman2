import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';

/// Loading-state placeholders ("skeletons") shaped like the app's real
/// content — cards, list rows, hero figures — so a section reads as
/// "about to appear" rather than blocking on a bare spinner.
///
/// [Shimmer] drives the animated highlight sweep using the theme's own
/// `surfaceHigh` → `surfaceHigher` tokens (see lib/core/theme.dart), so the
/// effect reads as part of this dark theme rather than a generic overlay.
/// Wrap a group of skeleton pieces in one [Shimmer] so the sweep is
/// synchronized and only a single AnimationController is created.

/// Animates a diagonal highlight band across [child] on a loop. [child]
/// should be built from opaque shapes (e.g. [SkeletonBox]) — the shimmer
/// recolors those shapes' pixels as the band passes over them.
class Shimmer extends StatefulWidget {
  final Widget child;
  const Shimmer({super.key, required this.child});

  @override
  State<Shimmer> createState() => _ShimmerState();
}

class _ShimmerState extends State<Shimmer> with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        return ShaderMask(
          blendMode: BlendMode.srcATop,
          shaderCallback: (bounds) {
            return LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: [
                AppTheme.surfaceHigh,
                AppTheme.surfaceHigher,
                AppTheme.surfaceHigh,
              ],
              stops: const [0.35, 0.5, 0.65],
              transform: _SlidingGradientTransform(_controller.value),
            ).createShader(bounds);
          },
          child: child,
        );
      },
      child: widget.child,
    );
  }
}

class _SlidingGradientTransform extends GradientTransform {
  final double percent;
  const _SlidingGradientTransform(this.percent);

  @override
  Matrix4? transform(Rect bounds, {TextDirection? textDirection}) {
    // Sweeps from fully off-screen left to fully off-screen right.
    return Matrix4.translationValues(bounds.width * (percent * 3 - 1.5), 0, 0);
  }
}

/// A single opaque placeholder shape — the base unit every other skeleton
/// piece is built from.
class SkeletonBox extends StatelessWidget {
  final double? width;
  final double height;
  final double radius;
  final Color? color;

  const SkeletonBox({
    super.key,
    this.width,
    required this.height,
    this.radius = 6,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(color: color ?? AppTheme.surfaceHigh, borderRadius: BorderRadius.circular(radius)),
      child: SizedBox(width: width, height: height),
    );
  }
}

/// Matches [AppCard]'s shell (20-radius surface with a hairline border) with
/// an accent bar + a few placeholder lines — the shape of `_BucketCard` /
/// `_AccountCard`-style list items on the dashboard and investments screens.
class SkeletonCard extends StatelessWidget {
  final double titleWidthFraction;
  final double valueWidthFraction;
  final bool showProgressBar;

  const SkeletonCard({
    super.key,
    this.titleWidthFraction = 0.5,
    this.valueWidthFraction = 0.42,
    this.showProgressBar = true,
  });

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07)),
      ),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              width: 3.5,
              decoration: BoxDecoration(
                color: AppTheme.surfaceHigher,
                borderRadius: BorderRadius.only(
                  topLeft: Radius.circular(16),
                  bottomLeft: Radius.circular(16),
                ),
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    FractionallySizedBox(
                      widthFactor: titleWidthFraction,
                      child: const SkeletonBox(height: 14, radius: 4),
                    ),
                    const SizedBox(height: 12),
                    FractionallySizedBox(
                      widthFactor: valueWidthFraction,
                      child: const SkeletonBox(height: 26, radius: 6),
                    ),
                    if (showProgressBar) ...[
                      const SizedBox(height: 16),
                      const SkeletonBox(height: 6, radius: 3, width: double.infinity),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A simple row placeholder — leading icon/avatar circle, a title + subtitle
/// line, and a trailing value — matching transaction/list-item rows
/// (expenses, positions, admin lists, settings sections).
class SkeletonListRow extends StatelessWidget {
  final bool showLeading;
  final bool showTrailing;

  const SkeletonListRow({
    super.key,
    this.showLeading = true,
    this.showTrailing = true,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07)),
      ),
      child: Row(
        children: [
          if (showLeading) ...[
            const SkeletonBox(width: 36, height: 36, radius: 18),
            const SizedBox(width: 12),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const FractionallySizedBox(
                  widthFactor: 0.55,
                  child: SkeletonBox(height: 13, radius: 4),
                ),
                const SizedBox(height: 8),
                FractionallySizedBox(
                  widthFactor: 0.3,
                  child: const SkeletonBox(height: 11, radius: 4),
                ),
              ],
            ),
          ),
          if (showTrailing) ...[
            const SizedBox(width: 12),
            const SkeletonBox(width: 52, height: 15, radius: 4),
          ],
        ],
      ),
    );
  }
}

/// Matches the big rounded-24 gradient hero card used for headline figures
/// (net worth, portfolio value, spend total) — e.g. `_HeroCard` on
/// investments, `_Hero` on expenses, `_Hero` on account analysis.
class SkeletonHero extends StatelessWidget {
  const SkeletonHero({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: AppTheme.surfaceHigh,
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.08)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const FractionallySizedBox(
            widthFactor: 0.4,
            child: SkeletonBox(height: 12, radius: 4),
          ),
          const SizedBox(height: 12),
          const FractionallySizedBox(
            widthFactor: 0.55,
            child: SkeletonBox(height: 34, radius: 6),
          ),
          const SizedBox(height: 16),
          const FractionallySizedBox(
            widthFactor: 0.35,
            child: SkeletonBox(height: 16, radius: 4),
          ),
        ],
      ),
    );
  }
}

/// A plain shimmering rounded rect standing in for a chart, QR code, or
/// other non-text visual — sized by the caller to approximate the real
/// content's footprint.
class SkeletonBlock extends StatelessWidget {
  final double height;
  final double radius;

  const SkeletonBlock({super.key, this.height = 160, this.radius = 20});

  @override
  Widget build(BuildContext context) {
    return SkeletonBox(height: height, radius: radius, width: double.infinity);
  }
}

/// Convenience wrapper for the common case: a vertical list of
/// [SkeletonListRow]s under one synchronized [Shimmer], for screens whose
/// loading state stands in for a plain list (search results, admin lists,
/// parsed-import previews, settings sub-lists).
class SkeletonListGroup extends StatelessWidget {
  final int count;
  final EdgeInsetsGeometry padding;
  final bool showLeading;
  final bool showTrailing;
  final bool scrollable;

  const SkeletonListGroup({
    super.key,
    this.count = 3,
    this.padding = EdgeInsets.zero,
    this.showLeading = true,
    this.showTrailing = true,
    this.scrollable = false,
  });

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    for (var i = 0; i < count; i++) {
      if (i > 0) rows.add(const SizedBox(height: 8));
      rows.add(SkeletonListRow(showLeading: showLeading, showTrailing: showTrailing));
    }
    return Shimmer(
      child: scrollable
          ? ListView(
              physics: const NeverScrollableScrollPhysics(),
              padding: padding,
              children: rows,
            )
          // Placeholders that do not fit are cut off, not reported as an overflow.
          : SingleChildScrollView(
              physics: const NeverScrollableScrollPhysics(),
              padding: padding,
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows),
            ),
    );
  }
}

/// Convenience wrapper for a loading form: a stack of input-field-shaped
/// bars matching the app's standard 54px-tall filled input decoration.
class SkeletonFormRows extends StatelessWidget {
  final int count;
  final EdgeInsetsGeometry padding;

  const SkeletonFormRows({super.key, this.count = 4, this.padding = EdgeInsets.zero});

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    for (var i = 0; i < count; i++) {
      if (i > 0) rows.add(const SizedBox(height: 12));
      rows.add(const SkeletonBox(height: 54, radius: 14, width: double.infinity));
    }
    return Shimmer(
      child: Padding(
        padding: padding,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows),
      ),
    );
  }
}
