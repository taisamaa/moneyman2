import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/skeleton.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: AppTheme.darkTheme,
    home: Scaffold(body: child),
  );
}

void main() {
  group('Shimmer', () {
    testWidgets('renders its child and animates without throwing', (tester) async {
      await tester.pumpWidget(_wrap(const Shimmer(child: SkeletonBox(height: 20))));
      expect(find.byType(SkeletonBox), findsOneWidget);

      // Pump a few animation frames to exercise the repeating AnimationController.
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(ShaderMask), findsOneWidget);
    });

    testWidgets(
      'disposes its AnimationController cleanly when removed from the tree '
      '(regression check: a leaked repeating Ticker fails this test)',
      (tester) async {
        await tester.pumpWidget(_wrap(const Shimmer(child: SkeletonBox(height: 20))));
        await tester.pump(const Duration(milliseconds: 100));

        // Swap the widget tree out entirely — Shimmer's State.dispose() must
        // dispose its AnimationController, or the test framework will flag a
        // pending timer / ticker still running after this pumpWidget call.
        await tester.pumpWidget(Container());
        await tester.pump(const Duration(milliseconds: 100));

        // If we reach here without the test framework throwing a "Timer is
        // still pending" / "Ticker must be disposed" error, disposal was clean.
        expect(find.byType(Shimmer), findsNothing);
      },
    );
  });

  group('SkeletonBox', () {
    testWidgets('renders with the given width/height without throwing', (tester) async {
      await tester.pumpWidget(_wrap(const SkeletonBox(width: 40, height: 12)));
      expect(find.byType(SkeletonBox), findsOneWidget);
      final sizedBox = tester.widget<SizedBox>(find.byType(SizedBox).first);
      expect(sizedBox.width, 40);
      expect(sizedBox.height, 12);
    });
  });

  group('SkeletonCard', () {
    testWidgets('renders without throwing, with progress bar by default', (tester) async {
      await tester.pumpWidget(_wrap(const SkeletonCard()));
      expect(find.byType(SkeletonCard), findsOneWidget);
      // title box + value box + progress bar = 3 SkeletonBox instances
      expect(find.byType(SkeletonBox), findsNWidgets(3));
    });

    testWidgets('omits the progress bar when showProgressBar is false', (tester) async {
      await tester.pumpWidget(_wrap(const SkeletonCard(showProgressBar: false)));
      // title box + value box only = 2 SkeletonBox instances
      expect(find.byType(SkeletonBox), findsNWidgets(2));
    });
  });

  group('SkeletonListRow', () {
    testWidgets('renders leading and trailing placeholders by default', (tester) async {
      await tester.pumpWidget(_wrap(const SkeletonListRow()));
      expect(find.byType(SkeletonListRow), findsOneWidget);
      // leading avatar + title + subtitle + trailing = 4 boxes
      expect(find.byType(SkeletonBox), findsNWidgets(4));
    });

    testWidgets('omits leading/trailing placeholders when disabled', (tester) async {
      await tester.pumpWidget(_wrap(const SkeletonListRow(showLeading: false, showTrailing: false)));
      // title + subtitle only = 2 boxes
      expect(find.byType(SkeletonBox), findsNWidgets(2));
    });
  });

  group('SkeletonHero', () {
    testWidgets('renders without throwing', (tester) async {
      await tester.pumpWidget(_wrap(const SkeletonHero()));
      expect(find.byType(SkeletonHero), findsOneWidget);
      expect(find.byType(SkeletonBox), findsNWidgets(3));
    });
  });

  group('SkeletonBlock', () {
    testWidgets('renders a single full-width placeholder box', (tester) async {
      await tester.pumpWidget(_wrap(const SkeletonBlock(height: 100)));
      expect(find.byType(SkeletonBlock), findsOneWidget);
      final box = tester.widget<SkeletonBox>(find.byType(SkeletonBox));
      expect(box.height, 100);
      expect(box.width, double.infinity);
    });
  });

  group('SkeletonListGroup', () {
    testWidgets('renders `count` rows under a single shared Shimmer', (tester) async {
      await tester.pumpWidget(_wrap(const SkeletonListGroup(count: 4)));
      expect(find.byType(Shimmer), findsOneWidget);
      expect(find.byType(SkeletonListRow), findsNWidgets(4));
    });

    testWidgets('scrollable:true renders rows inside a ListView', (tester) async {
      await tester.pumpWidget(_wrap(const SkeletonListGroup(count: 2, scrollable: true)));
      expect(find.byType(ListView), findsOneWidget);
    });

    testWidgets('disposes cleanly on removal (no leaked shared Shimmer ticker)', (tester) async {
      await tester.pumpWidget(_wrap(const SkeletonListGroup(count: 3)));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpWidget(Container());
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(SkeletonListGroup), findsNothing);
    });
  });

  group('SkeletonFormRows', () {
    testWidgets('renders `count` input-shaped placeholder bars', (tester) async {
      await tester.pumpWidget(_wrap(const SkeletonFormRows(count: 3)));
      expect(find.byType(SkeletonBox), findsNWidgets(3));
    });

    testWidgets('disposes cleanly on removal (no leaked shared Shimmer ticker)', (tester) async {
      await tester.pumpWidget(_wrap(const SkeletonFormRows(count: 2)));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpWidget(Container());
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(SkeletonFormRows), findsNothing);
    });
  });
}
