import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/core/theme_controller.dart';
import 'package:frontend/widgets/theme_bridge.dart';
import 'package:frontend/screens/accept_invite_screen.dart';
import 'package:frontend/screens/backend_setup_screen.dart';
import 'package:frontend/screens/change_password_screen.dart';
import 'package:frontend/widgets/ledger_gate.dart';
import 'package:frontend/screens/navigation_shell.dart';
import 'package:frontend/screens/reset_password_screen.dart';
import 'package:frontend/screens/settings_screen.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/services/backend_config.dart';
import 'package:frontend/services/ledger_controller.dart';
import 'package:frontend/widgets/app_lock.dart';
import 'package:frontend/widgets/splash_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // The saved theme (System, Light or Dark) is read before the first frame, so the app never flashes the wrong one.
  await ThemeController.instance.load();
  // Put the logo and a loading bar on screen straight away; the real app replaces it as soon as it is ready.
  runApp(SplashApp(mode: ThemeController.instance.mode));
  // Point the HTTP client at the previously chosen backend, if any. When none
  // is stored (first launch) the app routes to the setup screen instead —
  // except on web, where the page is already being served BY some backend,
  // so defaulting to that same origin (rather than making a first-time
  // visitor type in a URL that's already implicit in the page they're on)
  // is the sensible default. Only applies once, before anything is stored;
  // switching to a different backend afterward still works the same way as
  // on mobile, via Settings.
  var storedUrl = await BackendConfig.getBaseUrl();
  if (kIsWeb && storedUrl == null) {
    final origin = Uri.base.origin;
    if (origin.isNotEmpty) {
      await BackendConfig.setBaseUrl(origin);
      storedUrl = await BackendConfig.getBaseUrl();
    }
  }

  // A cold-start invite/reset-password deep link can carry a `host` param
  // (see routers/auth_router.py's admin_create_invite and
  // password_reset_service.py) so a fresh install that hasn't been pointed
  // at a backend yet still knows where to go.
  //
  // Web has no `moneyman://` custom scheme to receive — a browser can't
  // register one the way Android/iOS do — so on web the token is instead a
  // plain query param on the page's own URL (see backend/main.py's
  // GET /invite/{token} and GET /reset-password/{token} pages, which link
  // to "?invite_token=...&host=..." / "?reset_token=...&host=..." for
  // visitors already using the web app). AppLinks() is native-only: it's
  // never touched on web, both here and in the warm-start listener below.
  //
  // Native links are distinguished by host (`moneyman://invite` vs
  // `moneyman://reset-password` — see AndroidManifest.xml's two
  // host-specific intent-filter entries), not just by scheme.
  String? pendingInviteToken;
  String? pendingResetToken;
  if (kIsWeb) {
    final uri = Uri.base;
    final host = uri.queryParameters['host'];
    if (host != null && host.isNotEmpty) {
      await BackendConfig.setBaseUrl(host);
      storedUrl = await BackendConfig.getBaseUrl();
    }
    pendingInviteToken = uri.queryParameters['invite_token'];
    pendingResetToken = uri.queryParameters['reset_token'];
  } else {
    try {
      final initialLink = await AppLinks().getInitialLink();
      if (initialLink != null && initialLink.scheme == 'moneyman') {
        final linkHost = initialLink.queryParameters['host'];
        if (linkHost != null && linkHost.isNotEmpty) {
          await BackendConfig.setBaseUrl(linkHost);
          storedUrl = await BackendConfig.getBaseUrl();
        }
        if (initialLink.host == 'reset-password') {
          pendingResetToken = initialLink.queryParameters['token'];
        } else {
          pendingInviteToken = initialLink.queryParameters['token'];
        }
      }
    } catch (_) {
      // No initial link, or the platform channel isn't available — proceed
      // exactly as if the app were opened normally.
    }
  }

  if (storedUrl != null) {
    ApiService().configure(storedUrl);
  }
  BackendConfig.chosen.value = storedUrl != null;
  runApp(FinanceApp(
    hasBackend: storedUrl != null,
    pendingInviteToken: pendingInviteToken,
    pendingResetToken: pendingResetToken,
  ));

  // Warm-start links (app already running) arrive on this stream. Native
  // only — see the comment above main()'s cold-start handling.
  if (!kIsWeb) {
    AppLinks().uriLinkStream.listen((uri) async {
      if (uri.scheme != 'moneyman') return;
      final host = uri.queryParameters['host'];
      if (host != null && host.isNotEmpty) {
        await BackendConfig.setBaseUrl(host);
        ApiService().configure(host);
      }
      final token = uri.queryParameters['token'];
      if (token == null || token.isEmpty) return;
      if (uri.host == 'reset-password') {
        AppLock.pushDeepLink((_) => ResetPasswordScreen(token: token));
      } else {
        AppLock.pushDeepLink((_) => AcceptInviteScreen(token: token));
      }
    });
  }
}

/// Where the app starts: the app proper once a backend is chosen, else the setup screen.
String initialRouteFor({required bool backendChosen}) => backendChosen ? '/home' : '/setup';

class FinanceApp extends StatefulWidget {
  final bool hasBackend;
  final String? pendingInviteToken;
  final String? pendingResetToken;
  const FinanceApp({
    super.key,
    required this.hasBackend,
    this.pendingInviteToken,
    this.pendingResetToken,
  });

  @override
  State<FinanceApp> createState() => _FinanceAppState();
}

class _FinanceAppState extends State<FinanceApp> {
  bool _passwordScreenOpen = false;

  /// The server refused a request because this account is still on a temporary password: show the (un-skippable) change screen
  /// once, however many requests were in flight when it said so.
  Future<void> _requirePasswordChange() async {
    if (_passwordScreenOpen) return;
    _passwordScreenOpen = true;
    try {
      await navigatorKey.currentState?.push(
        MaterialPageRoute(builder: (_) => const ChangePasswordScreen(forced: true)),
      );
      // Whatever was loading when the server refused (the ledger list, first of all) failed; load it again now it will succeed.
      if (ApiService.isLoggedIn.value) unawaited(LedgerController.instance.refresh());
    } finally {
      _passwordScreenOpen = false;
    }
  }

  @override
  void initState() {
    super.initState();
    ApiService.onPasswordChangeRequired = _requirePasswordChange;
    final inviteToken = widget.pendingInviteToken;
    final resetToken = widget.pendingResetToken;
    if (resetToken != null) {
      AppLock.pushDeepLink((_) => ResetPasswordScreen(token: resetToken));
    } else if (inviteToken != null) {
      AppLock.pushDeepLink((_) => AcceptInviteScreen(token: inviteToken));
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: BackendConfig.chosen,
      builder: (context, backendChosen, _) => _buildApp(backendChosen),
    );
  }

  Widget _buildApp(bool backendChosen) {
    return ListenableBuilder(
      listenable: ThemeController.instance,
      builder: (context, _) => _materialApp(backendChosen),
    );
  }

  Widget _materialApp(bool backendChosen) {
    return MaterialApp(
      navigatorKey: navigatorKey,
      title: 'MoneyMan',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: ThemeController.instance.mode,
      // ThemeBridge tells AppTheme which palette is showing and refreshes every open screen when it changes. App lock (PIN /
      // biometric) overlays every route. It self-gates: first launch creates a PIN, later launches require unlock.
      builder: (context, child) =>
          ThemeBridge(child: AppLock(child: child ?? const SizedBox.shrink())),
      // First launch (no backend chosen) starts at setup; otherwise go home.
      initialRoute: initialRouteFor(backendChosen: backendChosen),
      routes: {
        '/setup': (context) => const BackendSetupScreen(),
        // The gate loads the user's ledgers first: none -> "contact your admin", otherwise the app, rebuilt per ledger.
        '/home': (context) => const LedgerGate(child: NavigationShell()),
        '/settings': (context) => const SettingsScreen(),
      },
    );
  }
}
