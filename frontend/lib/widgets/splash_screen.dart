import 'package:flutter/material.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/moneyman_logo.dart';

/// What the app shows while it starts: the MoneyMan logo in the middle of the screen with a loading bar centred under it. The Android launch
/// screen shows the same logo in the same place before the app is running (res/drawable/launch_background.xml), so nothing jumps.
class SplashScreen extends StatelessWidget {
  const SplashScreen({super.key});

  /// The logo's size: 96 logical pixels, the same as the launch screen's.
  static const double logoSize = 96;
  static const double barWidth = 140;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'MoneyMan is loading',
      child: ColoredBox(
        key: const ValueKey('splash-screen'),
        color: AppTheme.bg,
        // Fill the whole screen: without this the box shrinks to its contents and sits in a corner.
        child: SizedBox.expand(
          child: Stack(
          alignment: Alignment.center,
          children: [
            // The logo is exactly in the middle of the screen, as it is on the launch screen...
            const MoneyManTile(size: logoSize),
            // ...and the bar is centred across the screen, a little below it.
            Transform.translate(
              offset: const Offset(0, logoSize / 2 + 36),
              child: SizedBox(
                width: barWidth,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    key: const ValueKey('splash-progress'),
                    minHeight: 4,
                    color: AppTheme.brand,
                    backgroundColor: AppTheme.fg.withValues(alpha: 0.12),
                  ),
                ),
              ),
            ),
          ],
        ),
        ),
      ),
    );
  }
}

/// The very first thing the app puts on screen: [SplashScreen] in the saved theme, before anything has been read or checked.
class SplashApp extends StatelessWidget {
  final ThemeMode mode;
  const SplashApp({super.key, required this.mode});

  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: mode,
        home: Builder(builder: (context) {
          // AppTheme's colours follow the brightness that is actually showing; tell it before drawing (ThemeBridge does this for the app).
          AppTheme.brightness = Theme.of(context).brightness;
          return const Scaffold(body: SplashScreen());
        }),
      );
}
