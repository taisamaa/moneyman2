import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:frontend/services/api_service.dart';

/// Which ledger the app is working in, and the ledgers the signed-in user can switch between.
///
/// A ledger owns everything financial (accounts, categories, buckets, trips, budgets, Plaid links);
/// the user is a member of one or more, or of none (then the app shows a "contact your admin" screen
/// and lets them ask to join). The chosen ledger is sent on every request (X-Ledger-Id) — the backend
/// verifies membership — and remembered here between launches.
class LedgerController extends ChangeNotifier {
  LedgerController._() {
    ApiService.onLedgerError = _onLedgerError;
    // Any end of session — explicit logout OR an expired/revoked token — wipes this, so the next person to
    // sign in on the device never inherits the previous user's ledger list or choice.
    ApiService.isLoggedIn.addListener(() {
      if (!ApiService.isLoggedIn.value) reset();
    });
  }
  static final LedgerController instance = LedgerController._();

  static const _kActiveLedger = 'active_ledger_id';

  /// The two calls this makes to the backend. Real API by default; replaceable in tests (widget tests run on a
  /// fake clock, so a real network call's timeout would never fire).
  @visibleForTesting
  Future<Map<String, dynamic>> Function() fetchLedgers = () => ApiService().getLedgers();
  @visibleForTesting
  Future<void> Function(int ledgerId) sendActivate = (id) => ApiService().activateLedger(id);
  @visibleForTesting
  Future<List<dynamic>> Function() fetchRequestable = () => ApiService().getRequestableLedgers();
  @visibleForTesting
  Future<void> Function(int ledgerId) sendJoinRequest = (id) => ApiService().requestToJoinLedger(id);

  List<Map<String, dynamic>> ledgers = [];
  List<Map<String, dynamic>> pendingRequests = [];
  int? activeId;
  bool loaded = false;
  bool loading = false;
  String? error;

  bool get hasNoLedger => loaded && ledgers.isEmpty;
  bool get canSwitch => ledgers.length > 1;

  String get activeName {
    for (final l in ledgers) {
      if (l['id'] == activeId) return l['name'] as String;
    }
    return '';
  }

  /// Reload the user's ledgers and settle on the active one: the stored choice if the user is still a
  /// member of it, else the backend's answer (last used, else the default ledger).
  Future<void> refresh() async {
    loading = true;
    error = null;
    notifyListeners();
    try {
      final data = await fetchLedgers();
      ledgers = (data['ledgers'] as List).cast<Map<String, dynamic>>();
      pendingRequests = (data['pending_requests'] as List).cast<Map<String, dynamic>>();
      final stored = await _storedId();
      final ids = ledgers.map((l) => l['id'] as int).toSet();
      activeId = (stored != null && ids.contains(stored)) ? stored : data['active_ledger_id'] as int?;
      ApiService.activeLedgerId = activeId;
      if (activeId != null && activeId != stored) await _store(activeId);
      loaded = true;
    } catch (_) {
      error = 'Could not load your ledgers.';
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  /// Switch to [ledgerId] (must be one of [ledgers]). Everything on screen reloads: the gate re-keys
  /// the app under the new ledger.
  Future<void> switchTo(int ledgerId) async {
    if (ledgerId == activeId) return;
    activeId = ledgerId;
    ApiService.activeLedgerId = ledgerId;
    await _store(ledgerId);
    notifyListeners();
    // Best effort, and never worth making the user wait for: it only sets the server-side "last used" fallback
    // (every request still names its ledger explicitly).
    unawaited(sendActivate(ledgerId).catchError((_) {}));
  }

  /// Ledger names this user (who is in none) can ask to join.
  Future<List<Map<String, dynamic>>> requestableLedgers() async => (await fetchRequestable()).cast<Map<String, dynamic>>();

  /// Ask to join [ledgerId]; the admin approves or denies it.
  Future<void> requestToJoin(int ledgerId) => sendJoinRequest(ledgerId);

  /// Forget everything — on logout, so the next user starts clean.
  Future<void> reset() async {
    ledgers = [];
    pendingRequests = [];
    activeId = null;
    loaded = false;
    error = null;
    ApiService.activeLedgerId = null;
    try {
      (await SharedPreferences.getInstance()).remove(_kActiveLedger);
    } catch (_) {}
    notifyListeners();
  }

  void _onLedgerError(String code) {
    // no_ledger: removed from the last ledger (or never in one); not_a_member: the chosen one isn't theirs
    // any more. Either way the ledger list is stale — reload it and let the gate decide what to show.
    if (!loading) refresh();
  }

  Future<int?> _storedId() async {
    try {
      return (await SharedPreferences.getInstance()).getInt(_kActiveLedger);
    } catch (_) {
      return null;
    }
  }

  Future<void> _store(int? id) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (id == null) {
        await prefs.remove(_kActiveLedger);
      } else {
        await prefs.setInt(_kActiveLedger, id);
      }
    } catch (_) {}
  }
}
