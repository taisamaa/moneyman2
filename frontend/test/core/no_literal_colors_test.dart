import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Since v0.13.0 every colour in the app is a named role in `core/theme.dart` (a light and a dark value, checked for contrast).
/// A literal colour written into a screen would look right in one theme and wrong in the other, so this fails the build instead.
void main() {
  test('no screen or widget names a colour literally', () {
    const allowed = {
      'lib/core/theme.dart',                // the palette itself
      'lib/widgets/moneyman_logo.dart',     // the brand mark's own fixed colours
    };
    final literal = RegExp(r'Colors\.(white|black)\d*\b|Color\(0x[0-9A-Fa-f]{8}\)|Colors\.(grey|red|green|amber|blue|orange|purple|pink|cyan|teal|indigo|\w+Accent)\b');
    // the one deliberate literal: a QR code must be black on white to scan
    final qrWhite = RegExp(r'backgroundColor:\s*Colors\.white\b');
    final offenders = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final path = f.path.replaceAll('\\', '/');
      if (allowed.contains(path)) continue;
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        if (line.trimLeft().startsWith('//')) continue;
        final cleaned = line.replaceAll(qrWhite, '');
        if (literal.hasMatch(cleaned) && !cleaned.contains('Colors.transparent')) {
          offenders.add('$path:${i + 1}: ${line.trim()}');
        }
      }
    }
    expect(offenders, isEmpty, reason: 'Use a role from AppTheme (or add one to AppPalette) instead:\n${offenders.join('\n')}');
  });
}
