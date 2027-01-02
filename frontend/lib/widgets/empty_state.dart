import 'package:flutter/material.dart';

import 'package:frontend/widgets/add_row_button.dart';
import 'package:frontend/core/theme.dart';

/// Empty-state placeholder: a dim 72x72 rounded icon tile, a title, an
/// optional subtitle, and an optional "add" CTA.
///
/// By default this fills the remaining space of a scrollable (so pages that
/// swap a list for this view keep pull-to-refresh); pass [scrollable]:
/// false to render it centered in place instead (for pages that aren't
/// inside a scrollable, e.g. a plain `Center`).
class EmptyStateView extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;
  final Color? titleColor;
  final String? addLabel;
  final VoidCallback? onAdd;
  final bool scrollable;

  const EmptyStateView({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.titleColor,
    this.addLabel,
    this.onAdd,
    this.scrollable = true,
  });

  Widget _content() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 72,
          height: 72,
          decoration: BoxDecoration(
            color: AppTheme.fg.withValues(alpha: 0.04),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Icon(icon, size: 32, color: AppTheme.textDisabled),
        ),
        const SizedBox(height: 16),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(color: titleColor, fontSize: 16, fontWeight: FontWeight.w500),
          ),
        ),
        if (subtitle != null) ...[
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(subtitle!, textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textFaint, fontSize: 14)),
          ),
        ],
        if (onAdd != null) ...[
          const SizedBox(height: 20),
          // The button's Row fills the width it's given; keep the usual 16px page gutter instead of edge-to-edge.
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: AddRowButton(label: addLabel ?? 'Add', onTap: onAdd!),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!scrollable) {
      return Center(child: _content());
    }
    return CustomScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverFillRemaining(
          child: Center(child: _content()),
        ),
      ],
    );
  }
}

/// Error-state placeholder: an icon, a message, and a "Retry" button.
class ErrorStateView extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;

  const ErrorStateView({super.key, required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.cloud_off_rounded, size: 40, color: AppTheme.textFaint),
          const SizedBox(height: 12),
          Text(message, style: TextStyle(color: AppTheme.textMuted)),
          const SizedBox(height: 16),
          OutlinedButton(onPressed: onRetry, child: const Text('Retry')),
        ],
      ),
    );
  }
}
