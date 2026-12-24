import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/moneyman_logo.dart';

import 'helpers/fonts.dart';

/// Width and height from a PNG file's header, without decoding the image.
(int, int, int) _png(String path) {
  final bytes = File(path).readAsBytesSync();
  expect(bytes.sublist(0, 8), [137, 80, 78, 71, 13, 10, 26, 10], reason: '$path is not a PNG');
  final data = ByteData.sublistView(Uint8List.fromList(bytes.sublist(16, 26)));
  return (data.getUint32(0), data.getUint32(4), data.getUint8(9)); // width, height, colour type
}

void main() {
  setUpAll(loadAppFonts);

  group('the files the logo is shipped in', () {
    const res = 'android/app/src/main/res';
    const adaptive = {'mdpi': 108, 'hdpi': 162, 'xhdpi': 216, 'xxhdpi': 324, 'xxxhdpi': 432};
    const legacy = {'mdpi': 48, 'hdpi': 72, 'xhdpi': 96, 'xxhdpi': 144, 'xxxhdpi': 192};

    test('every Android density has the right size for each adaptive layer', () {
      adaptive.forEach((density, px) {
        for (final layer in ['foreground', 'background', 'monochrome']) {
          final (w, h, _) = _png('$res/mipmap-$density/ic_launcher_$layer.png');
          expect((w, h), (px, px), reason: '$density $layer');
        }
      });
    });

    test('every Android density has the older square and round icons at the right size', () {
      legacy.forEach((density, px) {
        for (final name in ['ic_launcher', 'ic_launcher_round']) {
          final (w, h, _) = _png('$res/mipmap-$density/$name.png');
          expect((w, h), (px, px), reason: '$density $name');
        }
      });
    });

    test('the adaptive icon uses all three layers, including the themed (monochrome) one', () {
      for (final name in ['ic_launcher.xml', 'ic_launcher_round.xml']) {
        final xml = File('$res/mipmap-anydpi-v26/$name').readAsStringSync();
        expect(xml, contains('@mipmap/ic_launcher_background'));
        expect(xml, contains('@mipmap/ic_launcher_foreground'));
        expect(xml, contains('<monochrome android:drawable="@mipmap/ic_launcher_monochrome"'));
      }
    });

    test('the web icons are the right size, and the favicon is no longer a blurry 16 pixels', () {
      expect(_png('web/favicon.png').$1, 32);
      for (final (file, px) in [('Icon-192', 192), ('Icon-512', 512), ('Icon-maskable-192', 192), ('Icon-maskable-512', 512), ('apple-touch-icon', 180)]) {
        final (w, h, _) = _png('web/icons/$file.png');
        expect((w, h), (px, px), reason: file);
      }
    });

    test('the manifest and the page point at icons that exist', () {
      final html = File('web/index.html').readAsStringSync();
      expect(html, contains('href="favicon.svg"'));
      expect(html, contains('icons/apple-touch-icon.png'));
      for (final ref in RegExp(r'"src":\s*"([^"]+)"').allMatches(File('web/manifest.json').readAsStringSync())) {
        expect(File('web/${ref.group(1)}').existsSync(), isTrue, reason: ref.group(1));
      }
      expect(File('web/favicon.svg').existsSync(), isTrue);
    });

    test('the vector favicon and the SVG logos draw the same four slices as the app', () {
      for (final f in ['web/favicon.svg', '../branding/moneyman-mark.svg', '../branding/moneyman-mark-dark.svg', '../branding/moneyman-icon.svg']) {
        final svg = File(f).readAsStringSync();
        expect('<circle'.allMatches(svg).length, 4, reason: f);
        expect(svg, contains('stroke-width="11"'));
        expect(svg, contains('r="22"'));
      }
    });
  });

  group('the geometry in the app is the geometry the icons were drawn from', () {
    test('the numbers match branding/make_icons.py', () {
      final py = File('../branding/make_icons.py').readAsStringSync();
      expect(py, contains('R = ${LogoGeometry.radius.toInt()}.0'));
      expect(py, contains('STROKE = ${LogoGeometry.stroke.toInt()}.0'));
      expect(py, contains('GAP = ${LogoGeometry.gap}'));
      expect(py, contains('FRACTIONS = (${LogoGeometry.fractions.map((f) => f.toStringAsFixed(2)).join(', ')})'));
    });

    test('the slices add up to a full ring and each one is shorter than its share by the same gap', () {
      expect(LogoGeometry.fractions.fold<double>(0, (a, b) => a + b), closeTo(1.0, 1e-9));
      final arcs = LogoPainter.arcs();
      expect(arcs.length, 4);
      for (var i = 0; i < 4; i++) {
        expect(arcs[i].$2, closeTo(2 * math.pi * LogoGeometry.fractions[i] - LogoGeometry.gapAngle, 1e-9));
      }
      // the first slice starts just after twelve o'clock, and each next one starts where the last share ended plus half a gap
      expect(arcs[0].$1, closeTo(-math.pi / 2 + LogoGeometry.gapAngle / 2, 1e-9));
      expect(arcs[1].$1 - (arcs[0].$1 + arcs[0].$2), closeTo(LogoGeometry.gapAngle, 1e-9));
    });
  });

  group('the widgets', () {
    Future<void> show(WidgetTester tester, Widget child, {Color? bg}) => tester.pumpWidget(MaterialApp(
          theme: AppTheme.darkTheme,
          home: Scaffold(backgroundColor: bg, body: Center(child: child)),
        ));

    testWidgets('the mark is square, the size asked for, and described for a screen reader', (tester) async {
      await show(tester, const MoneyManMark(size: 72));
      expect(tester.getSize(find.byType(MoneyManMark)), const Size(72, 72));
      expect(find.bySemanticsLabel('MoneyMan logo'), findsOneWidget);
    });

    testWidgets('the tile is the size asked for', (tester) async {
      await show(tester, const MoneyManTile(size: 60));
      expect(tester.getSize(find.byKey(const ValueKey('moneyman-tile'))), const Size(60, 60));
    });

    testWidgets('the lockup shows the name next to the mark', (tester) async {
      await show(tester, const MoneyManLockup(height: 30));
      expect(find.textContaining('Money', findRichText: true), findsOneWidget);
      expect(find.byType(MoneyManTile), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('it paints something on every part of the ring and nothing in the middle', (tester) async {
      final key = GlobalKey();
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(backgroundColor: Colors.black, body: Center(child: RepaintBoundary(key: key, child: const MoneyManMark(size: 128)))),
      ));
      final image = await tester.runAsync(() async {
        final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        return boundary.toImage(pixelRatio: 1);
      });
      final data = (await tester.runAsync(() => image!.toByteData()))!;
      int alphaAt(int x, int y) => data.getUint8((y * 128 + x) * 4 + 3);
      Color at(int x, int y) => Color.fromARGB(255, data.getUint8((y * 128 + x) * 4), data.getUint8((y * 128 + x) * 4 + 1), data.getUint8((y * 128 + x) * 4 + 2));
      // scale: 128 px for the 55-unit ring, so the ring's middle is 22 units from the centre = 51 px
      const c = 64;
      expect(alphaAt(c, c), 0, reason: 'the middle of the ring is empty');
      expect(alphaAt(c + 51, c), isNot(0), reason: 'three o\'clock is inside a slice');
      expect(alphaAt(c, c + 51), isNot(0), reason: 'six o\'clock is inside a slice');
      expect(alphaAt(c - 51, c), isNot(0), reason: 'nine o\'clock is inside a slice');
      // the first slice (the biggest, indigo) is just right of twelve o'clock, and the last one (amber) is just left of it
      expect(at(c + 6, c - 51), LogoPalette.standard.slices[0]);
      expect(at(c - 6, c - 51), LogoPalette.standard.slices[3]);
    });

    testWidgets('the painter repaints when the palette changes', (tester) async {
      const a = LogoPainter(LogoPalette.standard, 1);
      expect(a.shouldRepaint(const LogoPainter(LogoPalette.onTile, 1)), isTrue);
      expect(a.shouldRepaint(const LogoPainter(LogoPalette.standard, 0.7)), isTrue);
      expect(a.shouldRepaint(const LogoPainter(LogoPalette.standard, 1)), isFalse);
    });
  });
}
