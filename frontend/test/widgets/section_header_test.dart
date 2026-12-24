import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/section_header.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: AppTheme.darkTheme,
    home: Scaffold(body: child),
  );
}

void main() {
  group('SectionHeader', () {
    testWidgets('renders just the title text when no trailing is given', (tester) async {
      await tester.pumpWidget(_wrap(const SectionHeader(title: 'ACCOUNTS')));
      expect(find.text('ACCOUNTS'), findsOneWidget);
      expect(find.byType(Row), findsNothing);
    });

    testWidgets('renders title and trailing in a spaceBetween row when trailing is given',
        (tester) async {
      await tester.pumpWidget(_wrap(const SectionHeader(
        title: 'BUCKETS',
        trailing: Icon(Icons.add),
      )));
      expect(find.text('BUCKETS'), findsOneWidget);
      expect(find.byIcon(Icons.add), findsOneWidget);
      final row = tester.widget<Row>(find.byType(Row));
      expect(row.mainAxisAlignment, MainAxisAlignment.spaceBetween);
    });

    testWidgets('uses a custom style when provided', (tester) async {
      const customStyle = TextStyle(fontSize: 20, color: Colors.red);
      await tester.pumpWidget(_wrap(const SectionHeader(title: 'CUSTOM', style: customStyle)));
      final text = tester.widget<Text>(find.text('CUSTOM'));
      expect(text.style, customStyle);
    });
  });
}
