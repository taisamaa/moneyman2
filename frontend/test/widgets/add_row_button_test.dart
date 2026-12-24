import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/add_row_button.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: AppTheme.darkTheme,
    home: Scaffold(body: child),
  );
}

void main() {
  group('AddRowButton', () {
    testWidgets('renders its label and a leading add icon', (tester) async {
      await tester.pumpWidget(_wrap(AddRowButton(label: 'Add account', onTap: () {})));
      expect(find.text('Add account'), findsOneWidget);
      expect(find.byIcon(Icons.add_rounded), findsOneWidget);
    });

    testWidgets('fires onTap when tapped', (tester) async {
      var tapped = false;
      await tester.pumpWidget(_wrap(AddRowButton(
        label: 'Add bucket',
        onTap: () => tapped = true,
      )));

      await tester.tap(find.byType(AddRowButton));
      await tester.pump();

      expect(tapped, isTrue);
    });
  });
}
