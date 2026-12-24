import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';

/// WCAG relative luminance and contrast ratio, with the second colour composited over a backdrop when it has opacity.
double _lum(Color c) {
  double ch(double v) => v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b);
}

double ratio(Color a, Color b) {
  final x = _lum(a), y = _lum(b);
  return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05);
}

Color over(Color fg, Color bg) => Color.alphaBlend(fg, bg);

void main() {
  for (final entry in {'dark': AppPalette.dark, 'light': AppPalette.light}.entries) {
    final p = entry.value;
    group('${entry.key} palette contrast', () {
      void text(String name, Color fg, Color bg, [double need = 4.5]) {
        test('$name is readable (needs $need:1)', () => expect(ratio(fg, bg), greaterThanOrEqualTo(need), reason: '${ratio(fg, bg).toStringAsFixed(2)}:1'));
      }

      text('text on the page background', p.text, p.bg);
      text('text on a card', p.text, p.surface);
      text('text on a raised surface', p.text, p.surfaceHigh);
      text('muted text on a card', p.textMuted, p.surface);
      text('muted text on a raised surface', p.textMuted, p.surfaceHigh);
      text('muted text on the page background', p.textMuted, p.bg);
      text('faint text on a card', p.textFaint, p.surface);
      text('faint text on a raised surface', p.textFaint, p.surfaceHigh);
      text('faint text on the page background', p.textFaint, p.bg);
      text('brand text on a card', p.brandText, p.surface);
      text('brand text on a raised surface', p.brandText, p.surfaceHigh);
      text('label on a brand button', p.onBrand, p.brand);
      for (final s in {'green': p.green, 'amber': p.amber, 'red': p.red}.entries) {
        text('${s.key} text on a card', s.value, p.surface);
        text('${s.key} text on a raised surface', s.value, p.surfaceHigh);
        text('${s.key} text on its own tinted badge', s.value, over(s.value.withValues(alpha: 0.12), p.surface));
        text('${s.key} text on a raised surface tinted with itself', s.value, over(s.value.withValues(alpha: 0.12), p.surfaceHigh));
      }
      text('brand text on its tinted badge', p.brandText, over(p.brand.withValues(alpha: 0.12), p.surface));

      // graphics: donut layers, goal colours, controls
      text('brand fill against a card', p.brand, p.surface, 3);
      text('keyboard focus ring against a card', p.focus, p.surface, 3);
      text('an off switch against a card', p.switchOff, p.surface, 3);
      final layers = {
        'taxes': p.layerTax, 'fixed': p.layerFixed, 'flexible': p.layerFlex, 'fronted': p.layerFront,
        'saved': p.layerSave, 'planned': p.layerPlan, 'unbudgeted': p.layerUnb, 'left over': p.layerLeft,
      };
      for (final l in layers.entries) {
        text('the ${l.key} layer against a card', l.value, p.surface, 3);
      }
      final goals = {'brand': p.goalBrand, 'green': p.goalGreen, 'amber': p.goalAmber, 'pink': p.goalPink, 'cyan': p.goalCyan, 'violet': p.goalViolet};
      for (final g in goals.entries) {
        text('the ${g.key} goal colour against a card', g.value, p.surface, 3);
      }

      test('the greys are kept apart: planned, unbudgeted and left over are different', () {
        final greys = {p.layerPlan, p.layerUnb, p.layerLeft};
        expect(greys.length, 3);
        expect(ratio(p.layerPlan, p.layerUnb), greaterThan(1.5));
      });
    });
  }

  test('the light and dark palettes differ in brightness the way their names say', () {
    expect(_lum(AppPalette.light.bg), greaterThan(_lum(AppPalette.light.text)));
    expect(_lum(AppPalette.dark.bg), lessThan(_lum(AppPalette.dark.text)));
    expect(AppPalette.light.brightness, Brightness.light);
    expect(AppPalette.dark.brightness, Brightness.dark);
  });

  test('the label on a selected segment or chip is readable on its fill, in both themes (found on a phone)', () {
    for (final p in [AppPalette.dark, AppPalette.light]) {
      final scheme = (p == AppPalette.dark ? AppTheme.darkTheme : AppTheme.lightTheme).colorScheme;
      final fill = over(scheme.secondaryContainer, p.surface);
      expect(ratio(scheme.onSecondaryContainer, fill), greaterThanOrEqualTo(4.5), reason: p.brightness.name);
      expect(ratio(scheme.onSurfaceVariant, p.surface), greaterThanOrEqualTo(4.5), reason: p.brightness.name);
      expect(ratio(scheme.onErrorContainer, over(scheme.errorContainer, p.surface)), greaterThanOrEqualTo(4.5), reason: p.brightness.name);
    }
  });

  test('a snackbar action (Undo) is readable on the snackbar in both themes (found on a phone)', () {
    for (final p in [AppPalette.dark, AppPalette.light]) {
      final theme = p == AppPalette.dark ? AppTheme.darkTheme : AppTheme.lightTheme;
      final snack = theme.snackBarTheme;
      expect(snack.actionTextColor, p.brandText);
      expect(ratio(snack.actionTextColor!, snack.backgroundColor!), greaterThanOrEqualTo(4.5), reason: '${p.brightness.name}');
    }
  });

  test('outlined and text button words are readable on every surface (navy is too deep for text on dark)', () {
    for (final p in [AppPalette.dark, AppPalette.light]) {
      final theme = p == AppPalette.dark ? AppTheme.darkTheme : AppTheme.lightTheme;
      for (final style in [theme.outlinedButtonTheme.style!, theme.textButtonTheme.style!]) {
        final words = style.foregroundColor!.resolve({})!;
        for (final surface in [p.bg, p.surface, p.surfaceHigh]) {
          expect(ratio(words, surface), greaterThanOrEqualTo(4.5), reason: p.brightness.name);
        }
      }
    }
  });

  test('the role getters answer for the theme on screen', () {
    addTearDown(() => AppTheme.brightness = Brightness.dark);
    AppTheme.brightness = Brightness.light;
    expect(AppTheme.surface, AppPalette.light.surface);
    expect(AppTheme.text, AppPalette.light.text);
    expect(AppTheme.fg, AppPalette.light.text);
    AppTheme.brightness = Brightness.dark;
    expect(AppTheme.surface, AppPalette.dark.surface);
    expect(AppTheme.fg, Colors.white);
    expect(AppTheme.goalColor('pink'), AppPalette.dark.goalPink);
    expect(AppTheme.goalColor('nope'), isNull);
  });
}
