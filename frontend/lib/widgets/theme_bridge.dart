import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:frontend/core/theme.dart';

/// Sits just inside MaterialApp. It tells [AppTheme] which palette is on screen and, when that changes, rebuilds every screen
/// already open so the ones that read a colour role directly (not through Theme.of) pick the new palette up too, without losing the
/// screen the member is on or what they typed.
class ThemeBridge extends StatefulWidget {
  final Widget child;
  const ThemeBridge({super.key, required this.child});

  @override
  State<ThemeBridge> createState() => _ThemeBridgeState();
}

class _ThemeBridgeState extends State<ThemeBridge> {
  Brightness? _applied;

  static void rebuildAll(BuildContext context) {
    void rebuild(Element element) {
      element.markNeedsBuild();
      element.visitChildren(rebuild);
    }

    (context as Element).visitChildren(rebuild);
  }

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    if (_applied != brightness) {
      final first = _applied == null;
      AppTheme.brightness = brightness;
      _applied = brightness;
      if (!first) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) rebuildAll(context);
        });
      }
    }
    // Screens without an app bar still get the right system bars.
    return AnnotatedRegion<SystemUiOverlayStyle>(value: AppTheme.overlayStyleFor(AppTheme.p), child: widget.child);
  }
}
