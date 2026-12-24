import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// A pinned sliver header is rebuilt only when its delegate's shouldRebuild says so. After a theme switch the app rebuilds every screen
/// (ThemeBridge), but such a header would keep the old theme's colours unless its delegate notices the theme changed (found on a phone: a
/// light Dashboard header in dark mode). So every SliverPersistentHeaderDelegate must compare the brightness it was built for.
void main() {
  test('every pinned header delegate notices a theme change', () {
    final offenders = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final src = f.readAsStringSync();
      for (final m in RegExp(r'class\s+(\w+)\s+extends\s+SliverPersistentHeaderDelegate').allMatches(src)) {
        final rest = src.substring(m.end);
        final next = rest.indexOf(RegExp(r'\nclass\s'));
        final body = next < 0 ? rest : rest.substring(0, next);
        if (!body.contains('AppTheme.brightness') || !RegExp(r'shouldRebuild[\s\S]*brightness').hasMatch(body)) {
          offenders.add('${f.path}: ${m.group(1)}');
        }
      }
    }
    expect(offenders, isEmpty, reason: 'Add `final Brightness brightness = AppTheme.brightness;` and compare it in shouldRebuild:\n${offenders.join('\n')}');
  });
}
