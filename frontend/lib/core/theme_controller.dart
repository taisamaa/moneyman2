import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The member's theme choice: System (follow the phone), Light or Dark. Kept on this device only (not per ledger: two people sharing
/// a ledger can each use their own) and read before the first frame so the app never flashes the wrong theme at launch.
class ThemeController extends ChangeNotifier {
  ThemeController._();
  static final ThemeController instance = ThemeController._();

  static const _key = 'theme_mode';
  ThemeMode _mode = ThemeMode.system;
  ThemeMode get mode => _mode;

  static ThemeMode parse(String? stored) => switch (stored) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      };

  static String _name(ThemeMode m) => switch (m) {
        ThemeMode.light => 'light',
        ThemeMode.dark => 'dark',
        ThemeMode.system => 'system',
      };

  /// Reads the saved choice. A missing or unreadable store leaves System.
  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _mode = parse(prefs.getString(_key));
    } catch (_) {
      _mode = ThemeMode.system;
    }
  }

  /// Applies the choice at once and remembers it.
  Future<void> set(ThemeMode mode) async {
    if (mode == _mode) return;
    _mode = mode;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key, _name(mode));
    } catch (_) {
      // The choice still applies for this session; it just will not be remembered.
    }
  }

  /// For tests: back to the default without touching storage.
  void resetForTest() {
    _mode = ThemeMode.system;
  }
}
