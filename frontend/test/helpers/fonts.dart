import 'dart:io';

import 'package:flutter/services.dart';

/// Loads the real Roboto font (the one Android and the web build draw with) into the test harness.
///
/// Flutter's tests draw every character as a square a full em wide, which makes text about 40% wider than on a device, so a screen
/// that fits on a phone can look like it overflows in a test, and a real overflow can hide. With Roboto the measurements match.
/// The files ship inside the Flutter SDK; if they cannot be found the tests simply run with the default font.
Future<void> loadAppFonts() async {
  final dir = _findFontDir();
  if (dir == null) return;
  final loader = FontLoader('Roboto');
  for (final name in ['Regular', 'Medium', 'Bold', 'Light', 'Black', 'Italic', 'BoldItalic']) {
    final f = File('${dir.path}/Roboto-$name.ttf');
    if (f.existsSync()) loader.addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
  }
  await loader.load();
  // The app's own typeface (pubspec.yaml fonts), so widths in tests match the screen. `flutter test` runs from the frontend folder.
  final plex = FontLoader('IBMPlexSans');
  for (final name in ['Regular', 'Medium', 'SemiBold']) {
    final f = File('assets/fonts/IBMPlexSans-$name.ttf');
    if (f.existsSync()) plex.addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
  }
  await plex.load();
}

Directory? _findFontDir() {
  final env = Platform.environment['FLUTTER_ROOT'];
  final starts = <Directory>[
    if (env != null) Directory(env),
    File(Platform.resolvedExecutable).parent,
  ];
  for (final start in starts) {
    var dir = start;
    for (var i = 0; i < 10; i++) {
      for (final rel in ['bin/cache/artifacts/material_fonts', 'cache/artifacts/material_fonts', 'artifacts/material_fonts', 'material_fonts']) {
        final candidate = Directory('${dir.path}/$rel');
        if (candidate.existsSync()) return candidate;
      }
      if (dir.parent.path == dir.path) break;
      dir = dir.parent;
    }
  }
  return null;
}
