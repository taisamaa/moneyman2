import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/progress_bar_stat.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: AppTheme.darkTheme,
    home: Scaffold(body: child),
  );
}

void main() {
  group('ProgressBarStat', () {
    testWidgets('renders the rounded percentage and the value label', (tester) async {
      await tester.pumpWidget(_wrap(ProgressBarStat(
        progress: 0.42,
        color: AppTheme.brand,
        valueLabel: r'$42 of $100',
      )));

      expect(find.text('42%'), findsOneWidget);
      expect(find.text(r'$42 of $100'), findsOneWidget);
    });

    testWidgets('LinearProgressIndicator reflects the given progress value', (tester) async {
      await tester.pumpWidget(_wrap(ProgressBarStat(
        progress: 0.75,
        color: AppTheme.green,
        valueLabel: '75%',
      )));

      final indicator = tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator));
      expect(indicator.value, 0.75);
    });

    testWidgets('uses the base color and no warn tag when isWarn is false', (tester) async {
      await tester.pumpWidget(_wrap(ProgressBarStat(
        progress: 0.5,
        color: AppTheme.green,
        valueLabel: 'on track',
        isWarn: false,
        warnLabel: 'OVER LIMIT',
      )));

      final percentText = tester.widget<Text>(find.text('50%'));
      expect(percentText.style?.color, AppTheme.green);
      expect(find.text('OVER LIMIT'), findsNothing);
    });

    testWidgets('uses the warn color and shows the warn tag when isWarn is true', (tester) async {
      await tester.pumpWidget(_wrap(ProgressBarStat(
        progress: 1.0,
        color: AppTheme.green,
        valueLabel: 'at cap',
        isWarn: true,
        warnColor: AppTheme.red,
        warnLabel: 'OVER LIMIT',
      )));

      final percentText = tester.widget<Text>(find.text('100%'));
      expect(percentText.style?.color, AppTheme.red);
      expect(find.text('OVER LIMIT'), findsOneWidget);
    });

    testWidgets('does not render a warn tag if isWarn is true but warnLabel is null',
        (tester) async {
      await tester.pumpWidget(_wrap(ProgressBarStat(
        progress: 1.0,
        color: AppTheme.green,
        valueLabel: 'at cap',
        isWarn: true,
      )));
      // No warnLabel text should be findable; only the base texts exist.
      expect(find.text('100%'), findsOneWidget);
      expect(find.text('at cap'), findsOneWidget);
    });
  });
}
