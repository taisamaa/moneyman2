import 'package:flutter/foundation.dart';

/// The bottom-bar (and web top-bar) tabs, in order.
enum ShellTab { dashboard, invest, expenses, moneyMap, goals }

/// A request, from anywhere in the app, to land on one of the shell's tabs. A screen that was pushed on top of the shell (the drawer's
/// destinations, a goal, a dialog) cannot reach the shell's own state, so it asks here: the shell closes whatever is on top and switches.
class ShellNav {
  ShellNav._();

  static final ValueNotifier<ShellRequest?> request = ValueNotifier(null);

  /// Which section of the MoneyMap tab to show: 'overview' or 'budgets'. The tab reads this when it opens and whenever it changes.
  static final ValueNotifier<String> moneyMapSection = ValueNotifier('overview');

  /// Set to have the Expenses tab open on the lines that need a decision. The tab clears it once it has.
  static final ValueNotifier<bool> reviewUncategorized = ValueNotifier(false);

  static void open(ShellTab tab, {String? moneyMapSection}) {
    if (moneyMapSection != null) ShellNav.moneyMapSection.value = moneyMapSection;
    request.value = ShellRequest(tab);
  }
}

class ShellRequest {
  final ShellTab tab;
  // A fresh object each time, so asking for the same tab twice still notifies.
  ShellRequest(this.tab);
}
