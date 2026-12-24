import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import 'package:frontend/screens/biometric_offer_screen.dart';
import 'package:frontend/screens/lock_screen.dart';
import 'package:frontend/screens/login_screen.dart';
import 'package:frontend/services/ledger_controller.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/services/auth_token_storage.dart';
import 'package:frontend/services/lock_service.dart';
import 'package:frontend/widgets/splash_screen.dart';

/// The app's real Navigator key — attached to MaterialApp in main.dart.
/// Lives here (not main.dart) because [AppLock.pushDeepLink] is the only
/// thing that should ever push onto it directly; everything else, deep
/// links included, should go through that method instead, since this key's
/// Navigator isn't actually mounted until after the first unlock (see
/// [AppLock]'s class doc).
final navigatorKey = GlobalKey<NavigatorState>();

/// Global app-lock gate. Wrap the app's content (via MaterialApp.builder) so the
/// lock overlays every route. Two layers, checked in order:
///  1. A real backend session (access/refresh token) — no session -> login.
///  2. The local PIN/biometric lock on top of that session (unchanged UX).
/// Locks on cold start, and re-locks when the app returns from the
/// background after [LockService.lockTimeout].
class AppLock extends StatefulWidget {
  final Widget child;
  const AppLock({super.key, required this.child});

  static _AppLockState? _instance;

  /// A deep-link push (invite/reset-password) that arrived while no
  /// Navigator was actually available to receive it — see [pushDeepLink].
  static WidgetBuilder? _pendingDeepLink;

  /// Lock the app immediately (e.g. from a "Lock" button).
  static void lockNow() => _instance?._lock();

  /// Routes an invite/reset-password deep link (from main.dart's cold- or
  /// warm-start handling) into whichever Navigator is actually live right
  /// now — there are three, mutually exclusive possibilities:
  ///  - not logged in: the local login-time Navigator below (the app's own
  ///    [navigatorKey] Navigator isn't mounted at all pre-login — see
  ///    build()'s `if (_everUnlocked) widget.child`);
  ///  - logged in but still PIN-locked this session (also pre-`_everUnlocked`,
  ///    same reason, and the lock screen itself has no Navigator to push
  ///    onto): queued and flushed once unlocked;
  ///  - fully in the app: the real app Navigator, [navigatorKey].
  /// Without this, a deep link arriving while logged out (the *normal* case
  /// for a fresh invite, or exactly when someone actually needs "forgot
  /// password") would silently no-op against a null `navigatorKey.currentState`.
  static void pushDeepLink(WidgetBuilder builder) {
    final state = _instance;
    if (state == null) {
      _pendingDeepLink = builder;
      return;
    }
    state._handleDeepLink(builder);
  }

  /// Tells the lock gate a session now exists outside of [LoginScreen]'s own
  /// submit flow — e.g. AcceptInviteScreen just created an account and saved
  /// tokens directly. Proceeds into the PIN-lock layer exactly like a normal
  /// login would.
  static void notifyLoggedIn() => _instance?._onLoggedIn();

  /// Explicit logout (e.g. from Settings). Clears the session and the PIN's
  /// unlocked state, then routes back to the login screen.
  static Future<void> logout() async {
    final refreshToken = await AuthTokenStorage.getRefreshToken();
    if (refreshToken != null) {
      try {
        await ApiService().logout(refreshToken);
      } catch (_) {
        // Best-effort — still clear locally even if the backend call fails.
      }
    }
    await AuthTokenStorage.clear();
    await LedgerController.instance.reset(); // the next person to sign in starts with no ledger chosen
    ApiService.isLoggedIn.value = false;
  }

  @override
  State<AppLock> createState() => _AppLockState();
}

class _AppLockState extends State<AppLock> with WidgetsBindingObserver {
  final _loginNavKey = GlobalKey<NavigatorState>();
  bool _ready = false; // finished the startup session/PIN check
  bool _needsLogin = true; // no valid backend session -> show login
  bool _locked = true; // gated until first unlock
  bool _needsSetup = false; // no PIN yet -> first-boot setup
  bool _offerBiometric = false; // a PIN was just created: ask once about fingerprint/face before going in
  bool _everUnlocked = false; // mount content only after the first unlock
  DateTime? _pausedAt;

  @override
  void initState() {
    super.initState();
    AppLock._instance = this;
    WidgetsBinding.instance.addObserver(this);
    ApiService.isLoggedIn.addListener(_onAuthChanged);
    // A deep link may have arrived (via AppLock.pushDeepLink) before this
    // State existed to receive it — e.g. a cold-start link raced ahead of
    // the very first frame. _init() settles the real _needsLogin/_ready
    // state first, then flush picks it up against that settled state.
    _init().then((_) => _flushPendingDeepLink());
  }

  /// Routes a deep-link push to whichever Navigator is actually live right
  /// now — see [AppLock.pushDeepLink] for why this can't just always use
  /// the app's own [navigatorKey].
  void _handleDeepLink(WidgetBuilder builder) {
    if (_needsLogin) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _loginNavKey.currentState?.push(MaterialPageRoute(builder: builder));
      });
    } else if (!_everUnlocked) {
      // Logged in but still PIN-locked this session (or mid-startup check) —
      // no Navigator exists yet either way. Queue it; _onUnlocked flushes it.
      AppLock._pendingDeepLink = builder;
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        navigatorKey.currentState?.push(MaterialPageRoute(builder: builder));
      });
    }
  }

  void _flushPendingDeepLink() {
    final pending = AppLock._pendingDeepLink;
    if (pending == null) return;
    AppLock._pendingDeepLink = null;
    _handleDeepLink(pending);
  }

  /// Fires when the Dio interceptor force-clears the session (silent refresh
  /// failed on a live request), or after an explicit [AppLock.logout].
  void _onAuthChanged() {
    if (!ApiService.isLoggedIn.value && mounted) {
      setState(() {
        _needsLogin = true;
        _locked = true;
        _everUnlocked = false;
      });
    }
  }

  Future<void> _init() async {
    // No backend chosen yet (very first launch) — there's nothing to log
    // into. Skip the login gate and fall through to the local PIN layer as
    // before; main.dart routes to /setup underneath the lock. (Web has no
    // PIN layer at all — see the kIsWeb branch below — but it always has a
    // backend chosen by this point, since main.dart defaults web to its own
    // origin, so this specific branch is native-only in practice anyway.)
    if (ApiService().baseUrl.isEmpty) {
      final pinSet = await LockService.isPinSet();
      if (!mounted) return;
      if (!pinSet && !kIsWeb) {
        // Very first launch: nothing to lock yet. The order is: connect to the server, sign in, then create the PIN (and be asked about
        // biometrics), so the PIN is only asked for once someone is signed in to protect. Mounting the app shows the setup screen.
        setState(() {
          _needsLogin = false;
          _needsSetup = false;
          _locked = false;
          _everUnlocked = true;
          _ready = true;
        });
        return;
      }
      setState(() {
        _needsLogin = false;
        _needsSetup = !pinSet;
        _locked = true;
        _ready = true;
      });
      return;
    }

    final hasSession = await AuthTokenStorage.hasSession();
    var loggedIn = false;
    if (hasSession) {
      loggedIn = await _trySilentRefresh();
    }
    if (!loggedIn) {
      await AuthTokenStorage.clear();
      if (!mounted) return;
      setState(() {
        _needsLogin = true;
        _ready = true;
      });
      return;
    }
    ApiService.isLoggedIn.value = true;
    if (!mounted) return;
    if (kIsWeb) {
      // The web build has no PIN/biometric layer — a password at sign-in is
      // the only lock, the same posture as Immich/Nextcloud and every other
      // browser-first self-hosted app. Go straight to the unlocked app.
      setState(() {
        _needsLogin = false;
        _locked = false;
        _everUnlocked = true;
        _ready = true;
      });
      return;
    }
    final pinSet = await LockService.isPinSet();
    if (!mounted) return;
    setState(() {
      _needsLogin = false;
      _needsSetup = !pinSet;
      _locked = true;
      _ready = true;
    });
  }

  Future<bool> _trySilentRefresh() async {
    try {
      final refreshToken = await AuthTokenStorage.getRefreshToken();
      if (refreshToken == null) return false;
      final result = await ApiService().refresh(refreshToken);
      await AuthTokenStorage.saveTokens(
        result['access_token'] as String,
        result['refresh_token'] as String,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  void _lock() {
    // No PIN screen to lock *to* on web (see _onLoggedIn/_init) — nothing to
    // do. The one caller of AppLock.lockNow() (a "Lock" button in
    // DashboardScreen) is itself hidden behind kIsWeb, but this stays a
    // no-op too in case anything else ever calls it.
    if (kIsWeb) return;
    if (mounted) setState(() => _locked = true);
  }

  /// Called by [LoginScreen] once tokens are saved. Proceeds into the (still
  /// separate) PIN-lock layer — except on web, which has no PIN layer at all
  /// (see the matching kIsWeb branch in [_init]): straight to the unlocked
  /// app, a password at sign-in being the only lock there.
  Future<void> _onLoggedIn() async {
    if (kIsWeb) {
      if (!mounted) return;
      setState(() {
        _needsLogin = false;
        _locked = false;
        _everUnlocked = true;
      });
      _flushPendingDeepLink();
      return;
    }
    final pinSet = await LockService.isPinSet();
    if (!mounted) return;
    setState(() {
      _needsLogin = false;
      _needsSetup = !pinSet;
      _locked = true;
    });
  }

  /// The PIN screen is done: either an unlock, or (in setup mode) a brand-new PIN. After a new one, ask once about biometrics, if the phone
  /// has any, before going in.
  Future<void> _onUnlocked() async {
    if (!mounted) return;
    final createdPin = _needsSetup;
    if (createdPin && !kIsWeb && await LockService.biometricAvailable() && !await LockService.isBiometricEnabled()) {
      if (mounted) setState(() => _offerBiometric = true);
      return;
    }
    _finishUnlock();
  }

  void _biometricOfferDone() {
    if (!mounted) return;
    setState(() => _offerBiometric = false);
    _finishUnlock();
  }

  void _finishUnlock() {
    if (!mounted) return;
    setState(() {
      _locked = false;
      _needsSetup = false;
      _everUnlocked = true;
    });
    _flushPendingDeepLink();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Only `paused` marks a real background. `hidden`/`inactive` are also
    // emitted transitionally on the way *back* to the foreground, so using
    // them here would reset the timer right before `resumed` and never lock.
    if (state == AppLifecycleState.paused) {
      _pausedAt = DateTime.now();
    } else if (state == AppLifecycleState.resumed) {
      final pausedAt = _pausedAt;
      _pausedAt = null;
      if (!_locked &&
          pausedAt != null &&
          DateTime.now().difference(pausedAt) >= LockService.lockTimeout) {
        _lock();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ApiService.isLoggedIn.removeListener(_onAuthChanged);
    if (AppLock._instance == this) AppLock._instance = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        // Content is mounted only after the first unlock, so nothing loads
        // behind the lock at startup. Once mounted it stays, so a background
        // re-lock just overlays it without losing navigation state.
        if (_everUnlocked) widget.child,
        if (!_ready)
          const SplashScreen()
        else if (_needsLogin)
          // LoginScreen (and screens it pushes, e.g. the MFA challenge or
          // accept-invite dialog) needs a Navigator to push routes/dialogs
          // onto. It has none here otherwise: this branch renders as a bare
          // Stack sibling of the app's real Navigator (widget.child), which
          // isn't even mounted yet at this point (see _everUnlocked above) —
          // so Navigator.push/showDialog from within LoginScreen would throw
          // "no Navigator" without this local one to resolve to. Also the
          // target for AppLock.pushDeepLink's not-logged-in case — pushing
          // an invite/reset-password screen onto the app's own [navigatorKey]
          // would silently no-op here, since that Navigator isn't mounted yet
          // either.
          // `.none`: it must not borrow MaterialApp's HeroController. On the web, signing in mounts the app's Navigator before this one is
          // torn down, and the teardown would detach the shared controller, after which every push in the app throws.
          HeroControllerScope.none(
            child: Navigator(
              key: _loginNavKey,
              onGenerateRoute: (settings) => MaterialPageRoute(
                builder: (_) => LoginScreen(onLoggedIn: _onLoggedIn),
              ),
            ),
          )
        else if (_locked && _offerBiometric)
          BiometricOfferScreen(onDone: _biometricOfferDone)
        else if (_locked)
          LockScreen(setupMode: _needsSetup, onUnlocked: _onUnlocked),
      ],
    );
  }
}
