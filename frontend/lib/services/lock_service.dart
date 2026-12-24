import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// App-lock backend: a single shared 4-digit PIN (stored only as a salted hash
/// in the OS secure store) plus optional biometric convenience unlock on mobile.
/// This is a local lock on the app UI — it does not secure the backend API.
class LockService {
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );
  static const _kPinHash = 'lock_pin_hash';
  static const _kPinSalt = 'lock_pin_salt';
  static const _kBiometric = 'lock_biometric_enabled';

  // Web: deliberately NOT FlutterSecureStorage — same reasoning as
  // auth_token_storage.dart. Its web backend requires a secure context
  // (HTTPS, or localhost) to use the browser's WebCrypto API, and this app
  // is explicitly documented as a plain-HTTP-on-your-LAN deployment by
  // default (see docs/INSTALLATION.md step 8). Over plain HTTP every write
  // silently throws, which surfaced as "Could not save PIN. Please try
  // again." on an otherwise-successful PIN entry. SharedPreferences
  // (already a dependency) has no such restriction; same security-posture
  // tradeoff already accepted for the auth tokens.
  static Future<String?> _read(String key) async {
    if (kIsWeb) return (await SharedPreferences.getInstance()).getString(key);
    return _storage.read(key: key);
  }

  static Future<void> _write(String key, String value) async {
    if (kIsWeb) {
      await (await SharedPreferences.getInstance()).setString(key, value);
      return;
    }
    await _storage.write(key: key, value: value);
  }

  static Future<void> _delete(String key) async {
    if (kIsWeb) {
      await (await SharedPreferences.getInstance()).remove(key);
      return;
    }
    await _storage.delete(key: key);
  }

  static final LocalAuthentication _auth = LocalAuthentication();

  /// How long the app may sit in the background before it re-locks on resume.
  static const Duration lockTimeout = Duration(seconds: 90);

  /// Wrong-PIN attempts allowed before a cooldown kicks in.
  static const int maxAttempts = 5;
  static const Duration cooldown = Duration(seconds: 30);

  // ---- PIN ---------------------------------------------------------------

  static Future<bool> isPinSet() async => (await _read(_kPinHash)) != null;

  static String _hashPin(String pin, String salt) =>
      sha256.convert(utf8.encode('$salt::$pin')).toString();

  static Future<void> setPin(String pin) async {
    final salt = base64Url.encode(
      List<int>.generate(16, (_) => Random.secure().nextInt(256)),
    );
    await _write(_kPinSalt, salt);
    await _write(_kPinHash, _hashPin(pin, salt));
  }

  static Future<bool> verifyPin(String pin) async {
    final salt = await _read(_kPinSalt);
    final hash = await _read(_kPinHash);
    if (salt == null || hash == null) return false;
    return _hashPin(pin, salt) == hash;
  }

  // ---- Biometric ---------------------------------------------------------

  /// Only Android/iOS expose biometrics through local_auth; desktop is PIN-only.
  static bool get biometricPlatform =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  /// True when the device can actually do a biometric/strong-auth check.
  static Future<bool> biometricAvailable() async {
    if (!biometricPlatform) return false;
    try {
      return await _auth.isDeviceSupported() && await _auth.canCheckBiometrics;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> isBiometricEnabled() async =>
      (await _read(_kBiometric)) == 'true';

  static Future<void> setBiometricEnabled(bool enabled) async =>
      _write(_kBiometric, enabled ? 'true' : 'false');

  /// Run the OS biometric prompt. Our own PIN is the fallback, so we request
  /// biometricOnly (no OS device-credential path). Returns true on success.
  static Future<bool> authenticateBiometric() async {
    if (!biometricPlatform) return false;
    try {
      return await _auth.authenticate(
        localizedReason: 'Unlock MoneyMan',
        // Our own PIN is the fallback, so request biometric-only (no OS
        // device-credential path).
        biometricOnly: true,
        persistAcrossBackgrounding: true,
      );
    } catch (_) {
      return false;
    }
  }

  /// Clear all lock credentials (used if the user resets the PIN).
  static Future<void> reset() async {
    await _delete(_kPinHash);
    await _delete(_kPinSalt);
    await _delete(_kBiometric);
  }
}
