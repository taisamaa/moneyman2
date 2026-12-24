import 'package:flutter/foundation.dart';

/// "Something changed on the server that the tabs on screen don't know about" (a bank was linked, the app was pointed at another
/// backend). The tabs stay alive underneath whatever screen was pushed over them (Settings, a drawer page), so they would keep showing
/// the old numbers until the next pull-to-refresh. The shell listens here and rebuilds the visible tab, which reloads its data; the
/// selected tab is kept.
class DataRefresh {
  DataRefresh._();

  static final ValueNotifier<int> epoch = ValueNotifier<int>(0);

  static void bump() => epoch.value++;
}
