import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/core/theme_controller.dart';

/// Settings -> Appearance: System (follow the phone, the default), Light or Dark. Three tiles that preview the result, so the choice
/// is recognised rather than remembered; the chosen one has a thick border, a tint and a check mark, and the line underneath says
/// what System is matching right now. Applies at once and is remembered on this device.
class AppearanceCard extends StatelessWidget {
  final ThemeController? controller;
  const AppearanceCard({super.key, this.controller});

  @override
  Widget build(BuildContext context) {
    final c = controller ?? ThemeController.instance;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final phoneIsDark = MediaQuery.platformBrightnessOf(context) == Brightness.dark;
        final mode = c.mode;
        final note = switch (mode) {
          ThemeMode.system => 'Matches your phone (${phoneIsDark ? 'dark' : 'light'} now). It switches when your phone does.',
          ThemeMode.light => 'Always light, whatever your phone is set to.',
          ThemeMode.dark => 'Always dark, whatever your phone is set to.',
        };
        return Container(
          key: const ValueKey('appearance-card'),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: AppTheme.surfaceHigh,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppTheme.fg.withValues(alpha: 0.08)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                container: true,
                label: 'Theme',
                child: Row(
                  children: [
                    for (final m in const [ThemeMode.system, ThemeMode.light, ThemeMode.dark]) ...[
                      Expanded(child: _Tile(mode: m, selected: mode == m, onTap: () => c.set(m))),
                      if (m != ThemeMode.dark) const SizedBox(width: 8),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Text(note, key: const ValueKey('appearance-note'), style: TextStyle(color: AppTheme.textMuted, fontSize: 12, height: 1.4)),
            ],
          ),
        );
      },
    );
  }
}

class _Tile extends StatelessWidget {
  final ThemeMode mode;
  final bool selected;
  final VoidCallback onTap;
  const _Tile({required this.mode, required this.selected, required this.onTap});

  String get _label => switch (mode) {
        ThemeMode.system => 'System',
        ThemeMode.light => 'Light',
        ThemeMode.dark => 'Dark',
      };

  IconData get _icon => switch (mode) {
        ThemeMode.system => Icons.phone_android_rounded,
        ThemeMode.light => Icons.light_mode_rounded,
        ThemeMode.dark => Icons.dark_mode_rounded,
      };

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: '$_label theme',
      child: InkWell(
        key: ValueKey('theme-${mode.name}'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: selected ? AppTheme.brand.withValues(alpha: 0.1) : AppTheme.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: selected ? AppTheme.brand : AppTheme.fg.withValues(alpha: 0.12), width: selected ? 2 : 1.5),
              ),
              child: Column(
                children: [
                  _Thumb(mode: mode),
                  const SizedBox(height: 8),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(_icon, size: 14, color: AppTheme.text),
                      const SizedBox(width: 4),
                      Text(_label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.text)),
                    ],
                  ),
                ],
              ),
            ),
            if (selected)
              Positioned(
                top: -7,
                right: -7,
                child: Container(
                  width: 20,
                  height: 20,
                  decoration: BoxDecoration(color: AppTheme.brand, shape: BoxShape.circle),
                  child: Icon(Icons.check_rounded, size: 14, color: AppTheme.onBrand),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A tiny picture of the app in that theme. Fixed colours on purpose: it shows what the choice looks like, whatever theme is on now.
class _Thumb extends StatelessWidget {
  final ThemeMode mode;
  const _Thumb({required this.mode});

  Widget _screen(AppPalette p) => Container(
        color: p.bg,
        padding: const EdgeInsets.all(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(width: 28, height: 5, decoration: BoxDecoration(color: p.textFaint, borderRadius: BorderRadius.circular(4))),
            const SizedBox(height: 4),
            Container(height: 9, decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(4), border: Border.all(color: p.surfaceHigher))),
            const SizedBox(height: 4),
            Container(height: 9, decoration: BoxDecoration(color: p.surfaceHigh, borderRadius: BorderRadius.circular(4))),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        height: 62,
        child: switch (mode) {
          ThemeMode.light => _screen(AppPalette.light),
          ThemeMode.dark => _screen(AppPalette.dark),
          ThemeMode.system => LayoutBuilder(
              builder: (context, box) {
                final w = box.maxWidth;
                // the left half of the light screen beside the right half of the dark one
                return Stack(
                  children: [
                    Positioned.fill(child: _screen(AppPalette.light)),
                    Positioned(
                      left: w / 2,
                      width: w / 2,
                      top: 0,
                      bottom: 0,
                      child: ClipRect(child: OverflowBox(alignment: Alignment.centerRight, minWidth: w, maxWidth: w, child: _screen(AppPalette.dark))),
                    ),
                  ],
                );
              },
            ),
        },
      ),
    );
  }
}
