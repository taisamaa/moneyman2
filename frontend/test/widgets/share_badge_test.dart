import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/core/spend_total.dart';
import 'package:frontend/screens/expenses_screen.dart';

Future<void> _show(WidgetTester tester, Map<String, dynamic> txn) =>
    tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: Scaffold(body: Center(child: shareBadge(txn) ?? const Text('no badge')))));

void main() {
  testWidgets('a shared expense with nothing back yet says Shared', (tester) async {
    await _show(tester, {'id': 1, 'kind': 'expense', 'is_shared': true, 'repaid': 0.0});
    expect(find.text('Shared'), findsOneWidget);
  });

  testWidgets('a shared expense says how much came back', (tester) async {
    await _show(tester, {'id': 1, 'kind': 'expense', 'is_shared': true, 'repaid': 45.0});
    expect(find.text(r'Shared · $45.00 back'), findsOneWidget);
  });

  testWidgets('a written-off share says so instead of promising money', (tester) async {
    await _show(tester, {'id': 1, 'kind': 'expense', 'is_shared': true, 'repaid': 0.0, 'share_written_off': true});
    expect(find.text('Shared · written off'), findsOneWidget);
  });

  testWidgets('a credit that has been matched says how much', (tester) async {
    await _show(tester, {'id': 2, 'kind': 'credit', 'allocated': 135.0});
    expect(find.text(r'Matched $135.00'), findsOneWidget);
  });

  testWidgets('lines that are not shared or matched get no badge', (tester) async {
    for (final txn in [
      {'id': 3, 'kind': 'expense', 'is_shared': false, 'repaid': 0.0},
      {'id': 4, 'kind': 'credit', 'allocated': 0.0},
      {'id': 5, 'kind': 'credit'},
      {'id': 6, 'kind': 'income'},
      {'id': 7, 'kind': 'expense'},
    ]) {
      expect(shareBadge(Map<String, dynamic>.from(txn)), isNull, reason: '$txn');
    }
  });

  group('the total above the list', () {
    test('a shared expense counts only what it really cost after repayments', () {
      expect(heroTotal([
        {'kind': 'expense', 'amount': -130.0, 'repaid': 45.0},
        {'kind': 'expense', 'amount': -120.0, 'repaid': 80.0},
        {'kind': 'expense', 'amount': -70.0},
      ]), 130 - 45 + 120 - 80 + 70);
    });

    test('a credit counts only the part not matched to an expense', () {
      expect(heroTotal([
        {'kind': 'credit', 'amount': 135.0, 'allocated': 90.0},
        {'kind': 'credit', 'amount': 60.0, 'allocated': 0.0},
        {'kind': 'credit', 'amount': 25.0},
      ]), 45 + 60 + 25);
    });

    test('lines with nothing repaid are unchanged, and an empty list is zero', () {
      expect(heroTotal([{'kind': 'income', 'amount': 3500.0}, {'kind': 'expense', 'amount': -10.0}]), 3510);
      expect(heroTotal(const []), 0);
    });

    test('Spending uses the server total so spread shares count; other tabs add their lines', () {
      final lines = [{'kind': 'expense', 'amount': -100.0}];
      expect(heroTotalFor('expense', {'total_expense': 575.75}, lines), 575.75); // 100 listed + 475.75 of earlier spread charges
      expect(heroTotalFor('expense', null, lines), 100);
      expect(heroTotalFor('income', {'total_expense': 575.75}, [{'kind': 'income', 'amount': 20.0}]), 20);
    });
  });
}
