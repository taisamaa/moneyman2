/// Shared building blocks for the "pick a file → preview → confirm" import
/// screens (statement import, expense import). Kept intentionally small and
/// generic — only the pieces that were byte-for-byte identical (module the
/// hint text) across those screens live here; each screen's actual preview
/// content (stat rows, transaction rows, etc.) differs enough in the data it
/// binds and the actions it offers that it stays local to that screen.
library;

import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/app_notice.dart';

/// Tappable file-picker target showing either a prompt to choose a file or
/// the currently-chosen file's name.
class ImportFileDropTarget extends StatelessWidget {
  final String? fileName;
  final VoidCallback onTap;

  /// Short subtitle shown under the prompt/filename, e.g. the accepted file
  /// types ("OFX · QFX · CSV"). Screens differ on which extensions they take.
  final String hint;

  const ImportFileDropTarget({
    super.key,
    required this.fileName,
    required this.onTap,
    required this.hint,
  });

  @override
  Widget build(BuildContext context) {
    final hasFile = fileName != null;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Ink(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
          decoration: BoxDecoration(
            color: AppTheme.surfaceHigh,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: hasFile
                  ? AppTheme.brand.withValues(alpha: 0.4)
                  : AppTheme.fg.withValues(alpha: 0.12),
              width: hasFile ? 1.5 : 1,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: AppTheme.brand.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  hasFile
                      ? Icons.description_rounded
                      : Icons.upload_file_rounded,
                  color: AppTheme.brandLight,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      hasFile ? fileName! : 'Choose a statement file',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                          color: AppTheme.text),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      hasFile ? 'Tap to choose a different file' : hint,
                      style: TextStyle(fontSize: 12, color: AppTheme.textFaint),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: AppTheme.fg.withValues(alpha: 0.24)),
            ],
          ),
        ),
      ),
    );
  }
}

/// Colored, icon-led inline banner used for import errors and warnings.
class ImportBanner extends StatelessWidget {
  final Color color;
  final IconData icon;
  final String text;
  const ImportBanner({super.key, required this.color, required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: noticeDecoration(),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          NoticeIcon(icon: icon, color: color),
          const SizedBox(width: 12),
          Expanded(
            child: Text(text,
                style: TextStyle(fontSize: 13, color: AppTheme.text, height: 1.4)),
          ),
        ],
      ),
    );
  }
}

/// Small rounded pill label used for format/bank tags in preview headers.
/// Defaults to the brand color; pass [color] for others (e.g. the muted
/// masked-account-number tag on the statement import screen).
class ImportTag extends StatelessWidget {
  final String label;
  final Color? color;
  const ImportTag({super.key, required this.label, this.color});

  @override
  Widget build(BuildContext context) {
    final color = this.color ?? AppTheme.brandLight;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Text(label,
          style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: color == AppTheme.fg.withValues(alpha: 0.24) ? AppTheme.textMuted : color,
              )),
    );
  }
}
