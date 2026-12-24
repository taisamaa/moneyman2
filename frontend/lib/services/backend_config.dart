import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The API contract version this frontend build speaks. A backend is
/// considered compatible when its reported `api_version` shares the same major
/// version. Bump the major here whenever the app starts relying on a breaking
/// backend change.
///
/// 4.0.0 (v0.10.2): matches backend/main.py's API_VERSION bump — ledgers own everything (every data request
/// carries X-Ledger-Id), per-account sharing and per-user Plaid keys are gone, one admin per instance.
/// 3.0.0: investment-mode endpoints removed, budgets' response shape changed.
const String kAppApiVersion = '4.0.0';

/// Stored backend selection + URL helpers. The base URL is persisted so the
/// app remembers which backend to talk to across launches, and can be switched
/// at any time from settings.
class BackendConfig {
  static const _kBaseUrlKey = 'backend_base_url';

  /// Whether a backend has been chosen, kept LIVE rather than frozen at launch. The app's Navigator is torn down and
  /// rebuilt when the session ends or a login completes (see AppLock), and a rebuilt Navigator reads its initial route
  /// again: with a launch-time value, a fresh install that had just connected to its backend came back to the setup
  /// screen after the first sign-in. main() sets it from storage; the setup screen flips it once the user connects.
  static final ValueNotifier<bool> chosen = ValueNotifier<bool>(false);

  /// The saved backend base URL (host root, e.g. `http://10.0.2.2:8000`), or
  /// null when the user has not connected to any backend yet (first launch).
  static Future<String?> getBaseUrl() async {
    final prefs = await SharedPreferences.getInstance();
    final v = prefs.getString(_kBaseUrlKey);
    if (v == null || v.trim().isEmpty) return null;
    return v;
  }

  static Future<void> setBaseUrl(String url) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kBaseUrlKey, normalizeUrl(url));
  }

  /// Normalize user input into a host root: add a scheme if missing and strip a
  /// trailing slash or `/api` so callers can paste either `http://host:8000` or
  /// `http://host:8000/api`.
  static String normalizeUrl(String raw) {
    var u = raw.trim();
    if (u.isEmpty) return u;
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      u = 'http://$u';
    }
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    if (u.endsWith('/api')) {
      u = u.substring(0, u.length - 4);
    }
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    return u;
  }

  /// True when [raw] is a plain-http address that is NOT on your own network (localhost, a private LAN range, a `.local`/`.lan`
  /// name, or a Tailscale address). Credentials and bank data sent that way cross the internet readable by anyone on the path,
  /// so the connect screen warns. https, and http on a home network or VPN, are fine.
  static bool isInsecureOverInternet(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return false;
    final uri = Uri.tryParse(normalizeUrl(text));
    if (uri == null || uri.scheme != 'http' || uri.host.isEmpty) return false;
    return !_isPrivateHost(uri.host.toLowerCase());
  }

  static bool _isPrivateHost(String host) {
    if (host == 'localhost' || host.endsWith('.local') || host.endsWith('.lan') || host.endsWith('.internal') || host.endsWith('.home.arpa')) {
      return true;
    }
    if (!host.contains('.')) return true; // a bare machine name, e.g. "nas"
    final parts = host.split('.');
    if (parts.length != 4) return false;
    final n = parts.map(int.tryParse).toList();
    if (n.any((x) => x == null || x < 0 || x > 255)) return false;
    final a = n[0]!, b = n[1]!;
    return a == 10 ||
        a == 127 ||
        (a == 192 && b == 168) ||
        (a == 172 && b >= 16 && b <= 31) ||
        (a == 169 && b == 254) ||
        (a == 100 && b >= 64 && b <= 127); // Tailscale / carrier-grade NAT range
  }
}

int _major(String version) {
  final parts = version.split('.');
  if (parts.isEmpty) return -1;
  return int.tryParse(parts.first.trim()) ?? -1;
}

/// True when a backend reporting [backendApiVersion] is compatible with this
/// frontend build (same major version).
bool isBackendCompatible(String backendApiVersion) {
  final b = _major(backendApiVersion);
  final f = _major(kAppApiVersion);
  return b != -1 && b == f;
}

/// Result of probing a candidate backend's `/api/version` endpoint.
class BackendProbe {
  final bool reachable;
  final bool hasVersionEndpoint;
  final String? name;
  final String? apiVersion;
  final String? env; // "development" | "production" | null when unknown
  final String? error;

  const BackendProbe({
    required this.reachable,
    required this.hasVersionEndpoint,
    this.name,
    this.apiVersion,
    this.env,
    this.error,
  });

  bool get isProduction => env == 'production';

  /// Compatible only when we could read a version and its major matches ours.
  bool get compatible =>
      hasVersionEndpoint && apiVersion != null && isBackendCompatible(apiVersion!);

  /// Human-readable summary of why a switch may be blocked or warned about.
  String get summary {
    if (!reachable) return error ?? 'Backend unreachable.';
    if (!hasVersionEndpoint) {
      return 'No /api/version endpoint — likely an older backend (pre-v2). '
          'Compatibility cannot be verified.';
    }
    if (!compatible) {
      return 'Backend API $apiVersion is not compatible with this app '
          '(needs major v${_major(kAppApiVersion)}).';
    }
    return 'Compatible — API $apiVersion${env != null ? ' ($env)' : ''}.';
  }
}

/// What the UI should do with a probed backend before connecting/switching.
enum SwitchDecision {
  /// Compatible — connect without friction.
  allow,

  /// Incompatible but a dev build against a non-prod backend — let the user
  /// proceed after an explicit confirmation.
  warn,

  /// Refuse the switch (incompatible in a release build, an incompatible
  /// production backend, or unreachable).
  block,
}

/// Compatibility policy: warn-but-allow in dev, block in prod.
///
/// - Compatible backend -> [SwitchDecision.allow].
/// - Unreachable -> [SwitchDecision.block] (nothing usable to connect to).
/// - Incompatible/unknown -> [SwitchDecision.block] in release builds or when
///   the target reports `env=production`; otherwise [SwitchDecision.warn].
SwitchDecision decideSwitch(BackendProbe probe) {
  if (probe.compatible) return SwitchDecision.allow;
  if (!probe.reachable) return SwitchDecision.block;
  if (kReleaseMode || probe.isProduction) return SwitchDecision.block;
  return SwitchDecision.warn;
}
