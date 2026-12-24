import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Storage for the backend auth session (access + refresh tokens).
///
/// Native (Android/iOS): [FlutterSecureStorage], same pattern as
/// `lock_service.dart` — this is a *separate* store, though: the PIN lock
/// gates local UI access, this gates whether we have a real backend session
/// at all.
///
/// Web: deliberately NOT [FlutterSecureStorage] — its web
/// backend requires a secure context (HTTPS, or localhost) to use the
/// browser's WebCrypto API, and this app is explicitly documented as a
/// plain-HTTP-on-your-LAN deployment by default (see docs/INSTALLATION.md
/// step 8). Over plain HTTP, every write silently throws, which — since it
/// happens right after a successful login API call while saving the
/// returned tokens — showed up as a generic "Could not sign in" error on a
/// login that had actually already succeeded server-side. [SharedPreferences]
/// (already a dependency) has no such restriction; the tradeoff is that
/// tokens sit in unencrypted browser storage rather than WebCrypto-encrypted
/// storage, which matches the security posture this deployment already has
/// over plain HTTP regardless of where the tokens are cached client-side.
class AuthTokenStorage {
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );
  static const _kAccessToken = 'auth_access_token';
  static const _kRefreshToken = 'auth_refresh_token';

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

  /// True when a refresh token is stored — i.e. there is a session that can
  /// at least be attempted (it may still turn out to be invalid/expired).
  static Future<bool> hasSession() async => (await _read(_kRefreshToken)) != null;

  static Future<String?> getAccessToken() => _read(_kAccessToken);

  static Future<String?> getRefreshToken() => _read(_kRefreshToken);

  static Future<void> saveTokens(String accessToken, String refreshToken) async {
    await _write(_kAccessToken, accessToken);
    await _write(_kRefreshToken, refreshToken);
  }

  /// Clear the stored session (logout, forced-logout on refresh failure).
  static Future<void> clear() async {
    await _delete(_kAccessToken);
    await _delete(_kRefreshToken);
  }
}
