import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The Android side of updating the app from inside the app (v0.13.1): where to put the download, whether Android lets MoneyMan
/// install apps, and handing the APK to the package installer. The installer always asks the member to confirm, and keeps the app's
/// data (sign-in, PIN) because the new APK has the same package name and signing key. Tests replace this with a fake.
class AppUpdater {
  static const _channel = MethodChannel('moneyman/installer');
  static const _kAuto = 'update_auto_check';
  static const _kLast = 'update_last_check_ms';

  /// The Android flavor this build is ("prod", "dev", or null for a plain build); tests pass it in.
  final String? flavor;
  AppUpdater({this.flavor = appFlavor});

  /// Only Android can install an APK, and never from the dev app: the server only ever carries the PRODUCTION APK, so a dev build
  /// "updating itself" from a test server would install or overwrite the real MoneyMan app.
  bool get supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.android && flavor != 'dev';

  Future<String> downloadPath(String version) async {
    final dir = Directory(await _channel.invokeMethod<String>('updatesDir') ?? '');
    if (dir.existsSync()) {
      for (final f in dir.listSync()) {
        try {
          f.deleteSync(recursive: true); // an older download is never needed again
        } catch (_) {}
      }
    }
    return '${dir.path}/MoneyMan-$version.apk';
  }

  /// Once the app is running version [running], earlier downloads are dead weight on the phone (tens of MB each): delete every
  /// `MoneyMan-<version>.apk` older than it and keep the one that matches (the last one). Files that are not ours are left alone.
  /// Returns how many were deleted. [dir] is for tests; the app asks Android for its updates folder.
  Future<int> cleanOldDownloads(String running, {Directory? dir}) async {
    try {
      final d = dir ?? Directory(await _channel.invokeMethod<String>('updatesDir') ?? '');
      if (!d.existsSync()) return 0;
      var n = 0;
      for (final f in d.listSync()) {
        if (f is! File || !isStaleDownload(f.uri.pathSegments.last, running)) continue;
        try {
          f.deleteSync();
          n++;
        } catch (_) {}
      }
      return n;
    } catch (_) {
      return 0; // clearing space is never worth an error
    }
  }

  Future<bool> canInstall() async => (await _channel.invokeMethod<bool>('canInstall')) ?? false;
  Future<void> openInstallSettings() => _channel.invokeMethod('openInstallSettings');
  /// "ok" | "other_package" | "other_signature" | "unreadable": would Android accept this file as an update of this app?
  Future<String> checkApk(String path) async => (await _channel.invokeMethod<String>('checkApk', {'path': path})) ?? 'unreadable';
  Future<void> install(String path) => _channel.invokeMethod('install', {'path': path});

  /// Does the downloaded file match the hash the server published?
  Future<bool> matches(String path, String sha256Hex) async {
    final digest = await sha256.bind(File(path).openRead()).first;
    return digest.toString() == sha256Hex.toLowerCase();
  }

  Future<void> delete(String path) async {
    try {
      await File(path).delete();
    } catch (_) {}
  }

  Future<bool> autoCheck() async {
    try {
      return (await SharedPreferences.getInstance()).getBool(_kAuto) ?? true;
    } catch (_) {
      return true;
    }
  }

  Future<void> setAutoCheck(bool on) async {
    try {
      await (await SharedPreferences.getInstance()).setBool(_kAuto, on);
    } catch (_) {}
  }

  /// True at most once a day, and only when automatic checking is on. Records that it checked.
  Future<bool> dueForAutoCheck({DateTime? now}) async {
    try {
      if (!await autoCheck()) return false;
      final prefs = await SharedPreferences.getInstance();
      final t = (now ?? DateTime.now()).millisecondsSinceEpoch;
      final last = prefs.getInt(_kLast) ?? 0;
      if (t - last < const Duration(hours: 24).inMilliseconds) return false;
      await prefs.setInt(_kLast, t);
      return true;
    } catch (_) {
      return false;
    }
  }
}

/// 1 when [a] is a newer version than [b], -1 when older, 0 when equal ("0.13.1" vs "0.13.0"). Non-numeric parts count as 0.
int compareVersions(String a, String b) {
  List<int> parts(String v) => v.split(RegExp(r'[-+]')).first.split('.').map((p) => int.tryParse(p.trim()) ?? 0).toList();
  final x = parts(a), y = parts(b);
  for (var i = 0; i < (x.length > y.length ? x.length : y.length); i++) {
    final p = i < x.length ? x[i] : 0, q = i < y.length ? y[i] : 0;
    if (p != q) return p > q ? 1 : -1;
  }
  return 0;
}

final _downloadName = RegExp(r'^MoneyMan-(\d+(?:\.\d+)*)\.apk$');

/// True for a file this updater downloaded (`MoneyMan-0.13.6.apk`) that is older than the running version.
bool isStaleDownload(String fileName, String running) {
  final m = _downloadName.firstMatch(fileName);
  return m != null && compareVersions(m.group(1)!, running) < 0;
}
