import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/core/category_icons.dart';

void main() {
  group('categoryIcon', () {
    // Every icon-name string emitted by the backend seed data — see
    // STARTER_EXPENSE_CATEGORIES / STARTER_INCOME_CATEGORIES in
    // backend/services/expense_seed_service.py, plus the system "Ignored"
    // category's "block" icon.
    const expectedByName = <String, IconData>{
      // Expense categories
      'restaurant': Icons.restaurant_rounded,
      'moped': Icons.moped_rounded,
      'shopping_cart': Icons.shopping_cart_rounded,
      'local_gas_station': Icons.local_gas_station_rounded,
      'shopping_bag': Icons.shopping_bag_rounded,
      'receipt_long': Icons.receipt_long_rounded,
      'autorenew': Icons.autorenew_rounded,
      'movie': Icons.movie_rounded,
      'flight': Icons.flight_rounded,
      'health_and_safety': Icons.health_and_safety_rounded,
      'swap_horiz': Icons.swap_horiz_rounded,
      'category': Icons.category_rounded,
      // Income categories
      'work': Icons.work_rounded,
      'redeem': Icons.redeem_rounded,
      'savings': Icons.savings_rounded,
      'assignment_return': Icons.assignment_return_rounded,
      'storefront': Icons.storefront_rounded,
      'attach_money': Icons.attach_money_rounded,
      // System category (expense_seed_service.py's "Ignored" category)
      'block': Icons.block_rounded,
    };

    expectedByName.forEach((name, expectedIcon) {
      test('maps "$name" to the correct IconData', () {
        expect(categoryIcon(name), expectedIcon);
      });
    });

    test('every mapped icon is distinct (no accidental collisions)', () {
      final icons = expectedByName.values.toList();
      final uniqueIcons = icons.toSet();
      expect(uniqueIcons.length, icons.length,
          reason: 'Two or more category names map to the same IconData');
    });

    test('null icon name falls back to Icons.category_rounded', () {
      expect(categoryIcon(null), Icons.category_rounded);
    });

    test('unrecognized icon name falls back to Icons.category_rounded', () {
      expect(categoryIcon('totally_unknown_icon_name'), Icons.category_rounded);
    });

    test('empty string falls back to Icons.category_rounded', () {
      expect(categoryIcon(''), Icons.category_rounded);
    });

    test('is case-sensitive (backend names are stored lowercase)', () {
      // A miscapitalized name should not accidentally match — it should
      // fall back like any other unrecognized string.
      expect(categoryIcon('Restaurant'), Icons.category_rounded);
    });
  });
}
