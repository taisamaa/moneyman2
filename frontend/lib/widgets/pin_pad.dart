import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:frontend/core/theme.dart';

/// The row of PIN entry dots (filled as digits are entered). Shared by the lock
/// screen and the change-PIN flow so they look identical.
class PinDots extends StatelessWidget {
  final int filled;
  final int length;
  const PinDots({super.key, required this.filled, this.length = 4});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: List.generate(length, (i) {
        final on = i < filled;
        return Container(
          width: 16,
          height: 16,
          margin: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: on ? AppTheme.brand : Colors.transparent,
            border: Border.all(
              color: on ? AppTheme.brand : AppTheme.fg.withValues(alpha: 0.3),
              width: 1.6,
            ),
          ),
        );
      }),
    );
  }
}

/// The numeric keypad: 1-9, 0, optional backspace, and an optional biometric
/// key in the bottom-left corner.
class PinKeypad extends StatelessWidget {
  final void Function(String digit) onDigit;
  final VoidCallback onBackspace;
  final bool showBackspace;
  final bool showBiometric;
  final VoidCallback? onBiometric;

  const PinKeypad({
    super.key,
    required this.onDigit,
    required this.onBackspace,
    required this.showBackspace,
    this.showBiometric = false,
    this.onBiometric,
  });

  static final _digitKeys = {
    LogicalKeyboardKey.digit0: '0', LogicalKeyboardKey.numpad0: '0',
    LogicalKeyboardKey.digit1: '1', LogicalKeyboardKey.numpad1: '1',
    LogicalKeyboardKey.digit2: '2', LogicalKeyboardKey.numpad2: '2',
    LogicalKeyboardKey.digit3: '3', LogicalKeyboardKey.numpad3: '3',
    LogicalKeyboardKey.digit4: '4', LogicalKeyboardKey.numpad4: '4',
    LogicalKeyboardKey.digit5: '5', LogicalKeyboardKey.numpad5: '5',
    LogicalKeyboardKey.digit6: '6', LogicalKeyboardKey.numpad6: '6',
    LogicalKeyboardKey.digit7: '7', LogicalKeyboardKey.numpad7: '7',
    LogicalKeyboardKey.digit8: '8', LogicalKeyboardKey.numpad8: '8',
    LogicalKeyboardKey.digit9: '9', LogicalKeyboardKey.numpad9: '9',
  };

  // Every screen that uses this pad (lock, change-PIN, verify-PIN) is
  // tap-only by design on mobile (there's no physical keyboard), but on the
  // web/desktop build these are the only way in — without this, a
  // keyboard-only user had no way to enter a PIN at all. Handled once here,
  // centrally, rather than duplicated per screen, so every current and
  // future PinKeypad consumer gets it automatically.
  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final digit = _digitKeys[event.logicalKey];
    if (digit != null) {
      onDigit(digit);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.backspace) {
      onBackspace();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    // Centered, fixed-width grid with even gaps so the pad looks balanced on
    // any screen size rather than stretching edge-to-edge.
    return Focus(
      autofocus: true,
      onKeyEvent: _handleKey,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 300),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final row in const [
                ['1', '2', '3'],
                ['4', '5', '6'],
                ['7', '8', '9'],
              ])
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [for (final d in row) _digitKey(d)],
                ),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  showBiometric && onBiometric != null
                      ? _iconKey(Icons.fingerprint_rounded, onBiometric!,
                          color: AppTheme.brand)
                      : const _KeySlot(),
                  _digitKey('0'),
                  showBackspace
                      ? _iconKey(Icons.backspace_rounded, onBackspace)
                      : const _KeySlot(),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _digitKey(String d) => _KeyButton(
        onTap: () => onDigit(d),
        child: Text(
          d,
          style: TextStyle(
            fontSize: 28,
            fontWeight: FontWeight.w500,
            color: AppTheme.text,
          ),
        ),
      );

  Widget _iconKey(IconData icon, VoidCallback onTap, {Color? color}) =>
      _KeyButton(
        onTap: onTap,
        child: Icon(icon, color: color ?? AppTheme.textMuted, size: 25),
      );
}

/// A blank cell that reserves the same footprint as a key, so rows stay aligned.
class _KeySlot extends StatelessWidget {
  const _KeySlot();
  @override
  Widget build(BuildContext context) => const SizedBox(width: 84, height: 84);
}

class _KeyButton extends StatelessWidget {
  final Widget child;
  final VoidCallback onTap;
  const _KeyButton({required this.child, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 84,
      height: 84,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Material(
          color: AppTheme.surfaceHigh,
          shape: CircleBorder(
            side: BorderSide(color: AppTheme.fg.withValues(alpha: 0.07)),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            splashColor: AppTheme.brand.withValues(alpha: 0.25),
            highlightColor: AppTheme.brand.withValues(alpha: 0.10),
            child: Center(child: child),
          ),
        ),
      ),
    );
  }
}
