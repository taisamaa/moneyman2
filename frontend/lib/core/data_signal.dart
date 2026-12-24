import 'package:flutter/foundation.dart';

/// "Transactions changed somewhere else": a screen that changes many transactions at once (tidying names, an import started from the
/// side menu) calls [transactionsChanged], and the Expenses tab, which stays alive behind it, listens and reloads. Without this the
/// list kept showing the old names until the member pulled to refresh.
class DataSignal {
  DataSignal._();

  static final ValueNotifier<int> transactions = ValueNotifier<int>(0);

  static void transactionsChanged() => transactions.value++;
}
