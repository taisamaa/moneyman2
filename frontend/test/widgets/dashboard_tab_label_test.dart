import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/dashboard_tab_label.dart';

import '../helpers/fonts.dart';

void main() {
  setUpAll(loadAppFonts);

  // Found on a device at 360 px wide: "Accounts  2" and its icon overflowed their tab by 15 px.
  testWidgets('a label with a count fits a tab on a 360 px phone', (tester) async {
    const tabWidth = (360 - 32 - 6) / 3; // screen, side padding, pill padding, three tabs
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.darkTheme,
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: tabWidth,
            child: const DefaultTextStyle(
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
              child: DashboardTabLabel(icon: Icons.account_balance_rounded, text: 'Accounts  12'),
            ),
          ),
        ),
      ),
    ));
    expect(tester.takeException(), isNull);
    expect(find.text('Accounts  12'), findsOneWidget);
    expect(tester.getSize(find.byType(DashboardTabLabel)).width, lessThanOrEqualTo(tabWidth));
  });
}
