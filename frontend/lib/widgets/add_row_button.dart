import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';

/// Trailing "Add new ..." row button — sits at the end of lists (and their
/// empty states) so the "add" action lives right where the list already is.
class AddRowButton extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  const AddRowButton({super.key, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            // a hairline, like the cards it sits among; the brand colour is in the plus and the words
            border: Border.all(color: AppTheme.fg.withValues(alpha: AppTheme.isDark ? 0.16 : 0.2)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.add_rounded, size: 18, color: AppTheme.brandLight),
              const SizedBox(width: 8),
              Text(
                label,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.brandLight,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
