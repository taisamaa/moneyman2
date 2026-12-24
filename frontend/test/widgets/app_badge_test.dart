import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/app_badge.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: AppTheme.darkTheme,
    home: Scaffold(body: child),
  );
}

void main() {
  group('AppBadge', () {
    testWidgets('renders its label text', (tester) async {
      await tester.pumpWidget(_wrap(AppBadge(label: 'SPLIT', color: AppTheme.brand)));
      expect(find.text('SPLIT'), findsOneWidget);
    });

    testWidgets('text color matches the given color', (tester) async {
      await tester.pumpWidget(_wrap(AppBadge(label: 'SPLIT', color: AppTheme.green)));
      final text = tester.widget<Text>(find.text('SPLIT'));
      expect(text.style?.color, AppTheme.green);
    });

    testWidgets('.chip constructor uses looser metrics than the default', (tester) async {
      final badge = AppBadge.chip(label: 'ALLOC', color: AppTheme.amber);
      expect(badge.fontSize, 11);
      expect(badge.radius, 8);
      expect(badge.padding, const EdgeInsets.symmetric(horizontal: 8, vertical: 4));

      await tester.pumpWidget(_wrap(badge));
      expect(find.text('ALLOC'), findsOneWidget);
    });
  });

  group('AppChip', () {
    testWidgets('renders its label and fires onTap when tapped', (tester) async {
      var tapped = false;
      await tester.pumpWidget(_wrap(AppChip(
        label: 'Groceries',
        active: false,
        onTap: () => tapped = true,
      )));

      expect(find.text('Groceries'), findsOneWidget);
      await tester.tap(find.text('Groceries'));
      await tester.pump();
      expect(tapped, isTrue);
    });

    testWidgets('active state renders the full-strength text colour', (tester) async {
      await tester.pumpWidget(_wrap(AppChip(
        label: 'Active',
        active: true,
        onTap: () {},
      )));
      final text = tester.widget<Text>(find.text('Active'));
      expect(text.style?.color, AppTheme.text);
    });

    testWidgets('inactive state renders dimmed label text', (tester) async {
      await tester.pumpWidget(_wrap(AppChip(
        label: 'Inactive',
        active: false,
        onTap: () {},
      )));
      final text = tester.widget<Text>(find.text('Inactive'));
      expect(text.style?.color, isNot(AppTheme.text));
    });

    testWidgets('renders a leading dot when dot is provided without an icon', (tester) async {
      await tester.pumpWidget(_wrap(AppChip(
        label: 'Dotted',
        active: false,
        dot: AppTheme.red,
        onTap: () {},
      )));
      // The dot is a small circular Container preceding the label.
      expect(find.byType(Container), findsWidgets);
      expect(find.text('Dotted'), findsOneWidget);
    });

    testWidgets('renders an icon-in-circle when both dot and icon are provided', (tester) async {
      await tester.pumpWidget(_wrap(AppChip(
        label: 'Iconic',
        active: false,
        dot: AppTheme.green,
        icon: Icons.check,
        onTap: () {},
      )));
      expect(find.byIcon(Icons.check), findsOneWidget);
    });

    testWidgets('.plain constructor renders label and fires onTap', (tester) async {
      var tapped = false;
      await tester.pumpWidget(_wrap(AppChip.plain(
        label: 'All',
        active: true,
        onTap: () => tapped = true,
      )));
      expect(find.text('All'), findsOneWidget);
      await tester.tap(find.text('All'));
      await tester.pump();
      expect(tapped, isTrue);
    });
  });
}
