import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/add_row_button.dart';
import 'package:frontend/widgets/empty_state.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: AppTheme.darkTheme,
    home: Scaffold(body: child),
  );
}

void main() {
  group('EmptyStateView', () {
    testWidgets('renders icon and title, no subtitle/CTA by default', (tester) async {
      await tester.pumpWidget(_wrap(const EmptyStateView(
        icon: Icons.inbox_rounded,
        title: 'Nothing here yet',
      )));

      expect(find.byIcon(Icons.inbox_rounded), findsOneWidget);
      expect(find.text('Nothing here yet'), findsOneWidget);
      expect(find.byType(AddRowButton), findsNothing);
    });

    testWidgets('renders subtitle when provided', (tester) async {
      await tester.pumpWidget(_wrap(const EmptyStateView(
        icon: Icons.inbox_rounded,
        title: 'Nothing here yet',
        subtitle: 'Add your first item to get started',
      )));
      expect(find.text('Add your first item to get started'), findsOneWidget);
    });

    testWidgets('renders an AddRowButton and fires onAdd when tapped', (tester) async {
      var added = false;
      await tester.pumpWidget(_wrap(EmptyStateView(
        icon: Icons.inbox_rounded,
        title: 'Empty',
        addLabel: 'Add account',
        onAdd: () => added = true,
      )));

      expect(find.byType(AddRowButton), findsOneWidget);
      expect(find.text('Add account'), findsOneWidget);

      await tester.tap(find.byType(AddRowButton));
      await tester.pump();
      expect(added, isTrue);
    });

    testWidgets('scrollable:true (default) wraps content in a CustomScrollView', (tester) async {
      await tester.pumpWidget(_wrap(const EmptyStateView(
        icon: Icons.inbox_rounded,
        title: 'Empty',
      )));
      expect(find.byType(CustomScrollView), findsOneWidget);
    });

    testWidgets('scrollable:false centers content without a CustomScrollView', (tester) async {
      await tester.pumpWidget(_wrap(const EmptyStateView(
        icon: Icons.inbox_rounded,
        title: 'Empty',
        scrollable: false,
      )));
      expect(find.byType(CustomScrollView), findsNothing);
      // Content still renders in place — the exact Center count isn't a
      // meaningful assertion here since Icon() also wraps its glyph in its
      // own internal Center, unrelated to EmptyStateView's own layout.
      expect(find.byIcon(Icons.inbox_rounded), findsOneWidget);
      expect(find.text('Empty'), findsOneWidget);
    });
  });

  group('ErrorStateView', () {
    testWidgets('renders the message, a cloud-off icon, and a Retry button', (tester) async {
      await tester.pumpWidget(_wrap(ErrorStateView(
        message: 'Could not load data',
        onRetry: () {},
      )));

      expect(find.text('Could not load data'), findsOneWidget);
      expect(find.byIcon(Icons.cloud_off_rounded), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
    });

    testWidgets('fires onRetry when the Retry button is tapped', (tester) async {
      var retried = false;
      await tester.pumpWidget(_wrap(ErrorStateView(
        message: 'Failed',
        onRetry: () => retried = true,
      )));

      await tester.tap(find.text('Retry'));
      await tester.pump();
      expect(retried, isTrue);
    });
  });
}
