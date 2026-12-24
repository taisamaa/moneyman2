import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/app_card.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: AppTheme.darkTheme,
    home: Scaffold(body: child),
  );
}

void main() {
  group('AppCard', () {
    testWidgets('renders its child without throwing', (tester) async {
      await tester.pumpWidget(_wrap(const AppCard(child: Text('hello card'))));
      expect(find.text('hello card'), findsOneWidget);
    });

    testWidgets('without onTap, renders a plain Container (no ripple)', (tester) async {
      await tester.pumpWidget(_wrap(const AppCard(child: Text('static'))));
      expect(find.byType(InkWell), findsNothing);
      expect(find.text('static'), findsOneWidget);
    });

    testWidgets('with onTap, wraps content in an InkWell and fires the callback on tap',
        (tester) async {
      var tapped = false;
      await tester.pumpWidget(_wrap(AppCard(
        onTap: () => tapped = true,
        child: const Text('tap me'),
      )));

      expect(find.byType(InkWell), findsOneWidget);
      expect(tapped, isFalse);

      await tester.tap(find.byType(InkWell));
      await tester.pump();

      expect(tapped, isTrue);
    });

    testWidgets('applies the given padding around the child', (tester) async {
      await tester.pumpWidget(_wrap(const AppCard(
        padding: EdgeInsets.all(24),
        child: Text('padded'),
      )));
      // Container auto-inserts its own Padding(EdgeInsets.all(1)) for the
      // card's 1px border (decoration.padding), ahead of AppCard's own
      // explicit padding in traversal order — match on value, not position.
      final matches = find.byWidgetPredicate(
        (w) => w is Padding && w.padding == const EdgeInsets.all(24),
      );
      expect(matches, findsOneWidget);
    });

    testWidgets('applies a custom border radius to the decoration', (tester) async {
      await tester.pumpWidget(_wrap(const AppCard(
        radius: 8,
        child: Text('rounded'),
      )));
      final container = tester.widget<Container>(find.byType(Container).first);
      final decoration = container.decoration as BoxDecoration;
      expect(decoration.borderRadius, BorderRadius.circular(8));
    });
  });
}
