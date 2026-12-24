import 'package:flutter/material.dart';

/// Maps a category's stored Material icon-name string (e.g. `shopping_cart`)
/// to the concrete [IconData] used to render it.
///
/// The name strings come straight from the backend seed data — see
/// `STARTER_EXPENSE_CATEGORIES` / `STARTER_INCOME_CATEGORIES` in
/// `backend/services/expense_seed_service.py`, plus the system "Ignored"
/// category's `"block"` icon. Custom, user-created categories may carry a
/// null or unrecognized icon name, so unknown values fall back to a generic
/// category glyph rather than throwing.
IconData categoryIcon(String? iconName) {
  switch (iconName) {
    // Expense categories
    case 'restaurant':
      return Icons.restaurant_rounded;
    case 'moped':
      return Icons.moped_rounded;
    case 'shopping_cart':
      return Icons.shopping_cart_rounded;
    case 'local_gas_station':
      return Icons.local_gas_station_rounded;
    case 'shopping_bag':
      return Icons.shopping_bag_rounded;
    case 'receipt_long':
      return Icons.receipt_long_rounded;
    case 'autorenew':
      return Icons.autorenew_rounded;
    case 'movie':
      return Icons.movie_rounded;
    case 'flight':
      return Icons.flight_rounded;
    case 'health_and_safety':
      return Icons.health_and_safety_rounded;
    case 'swap_horiz':
      return Icons.swap_horiz_rounded;
    case 'category':
      return Icons.category_rounded;

    // Income categories
    case 'work':
      return Icons.work_rounded;
    case 'redeem':
      return Icons.redeem_rounded;
    case 'savings':
      return Icons.savings_rounded;
    case 'assignment_return':
      return Icons.assignment_return_rounded;
    case 'storefront':
      return Icons.storefront_rounded;
    case 'attach_money':
      return Icons.attach_money_rounded;

    // System categories
    case 'block':
      return Icons.block_rounded;

    default:
      return Icons.category_rounded;
  }
}
