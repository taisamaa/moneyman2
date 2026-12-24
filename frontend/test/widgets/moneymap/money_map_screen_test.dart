import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/shell_nav.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/money_map_screen.dart';
import 'package:frontend/widgets/moneymap/money_map_donut.dart';

import '../../helpers/fake_api.dart';
import '../../helpers/fonts.dart';
import 'money_map_fixtures.dart';

FakeApi _api({Map<String, dynamic>? month, Map<String, dynamic>? ytd, Map<String, dynamic>? year, bool budgets = true}) {
  final api = FakeApi()
    ..responses['getMoneyMap:month'] = month ?? moneyMapResponse()
    ..responses['getMoneyMap:ytd'] = ytd ?? moneyMapResponse(period: 'ytd')
    ..responses['getMoneyMap:year'] = year ?? moneyMapResponse(period: 'year');
  if (budgets) api.responses['getBudgets'] = budgetsResponse();
  return api;
}

Future<void> _open(WidgetTester tester, FakeApi api, {double width = 390, double height = 2400}) async {
  tester.view.physicalSize = Size(width * 3, height * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  ShellNav.moneyMapSection.value = 'overview';
  await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: MoneyMapScreen(api: api, clock: () => DateTime(2026, 11, 22))));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadAppFonts);

  group('Overview', () {
    testWidgets('opens on Month, shows the donut, the layers and the Net saved strip', (tester) async {
      final api = _api();
      await _open(tester, api);
      expect(api.moneyMapRequests.first, {'period': 'month', 'month': null, 'year': null});
      expect(find.byKey(const ValueKey('moneymap-donut')), findsOneWidget);
      expect(find.byKey(const ValueKey('donut-center-top')), findsOneWidget);
      expect((tester.widget(find.byKey(const ValueKey('donut-center-top'))) as Text).data, r'$5,000.00');
      expect(find.text('money in'), findsOneWidget);
      expect(find.text(r'$2,360.00 spent of the $5,000.00 that came in'), findsOneWidget);
      for (final name in ['Housing', 'Food', 'Eating out', 'Unbudgeted', 'Left over']) {
        expect(find.text(name), findsWidgets);
      }
      expect(find.byKey(const ValueKey('stat-net-saved')), findsOneWidget);
      expect(find.text(r'$2,640.00'), findsNWidgets(3)); // net saved, what next month starts with, and the Left over slice: all the same number
    });

    testWidgets('the donut shows the budget categories, not Fixed/Flexible totals', (tester) async {
      await _open(tester, _api());
      for (final id in ['cat:1', 'cat:2', 'cat:3']) {
        expect(find.byKey(ValueKey('layer-$id')), findsOneWidget);
      }
      expect(find.text('Fixed bill · budget \$1,650.00'), findsOneWidget);
      expect(find.byKey(const ValueKey('layer-fixed')), findsNothing);
      expect(find.byKey(const ValueKey('layer-flex')), findsNothing);
    });

    testWidgets('the donut is one slice per budget category, Unbudgeted and Left over, and nothing else', (tester) async {
      await _open(tester, _api());
      for (final id in ['tax', 'trips', 'front', 'save', 'plan']) {
        expect(find.byKey(ValueKey('layer-$id')), findsNothing, reason: id);
      }
      for (final id in ['unb', 'left']) {
        expect(find.byKey(ValueKey('layer-$id')), findsOneWidget, reason: id);
      }
      expect(find.text('Came in but not spent'), findsOneWidget);
    });

    testWidgets('tapping a slice puts it in the middle of the donut and tapping it again clears it', (tester) async {
      await _open(tester, _api());
      await tester.tap(find.byKey(const ValueKey('layer-cat:2')));
      await tester.pump();
      expect((tester.widget(find.byKey(const ValueKey('donut-center-top'))) as Text).data, r'$440.00');
      expect(find.text('Food · 9%'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('layer-cat:2')));
      await tester.pump();
      expect(find.text('money in'), findsOneWidget);
    });

    testWidgets('tapping a fixed category slice filters the bars to the fixed group; the chip does the same in reverse', (tester) async {
      await _open(tester, _api());
      expect(find.byKey(const ValueKey('cat-flex-Food')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('layer-cat:1')));
      await tester.pump();
      expect(find.byKey(const ValueKey('cat-fixed-Housing')), findsOneWidget);
      expect(find.byKey(const ValueKey('cat-flex-Food')), findsNothing);
      await tester.tap(find.text('Flexible'));
      await tester.pump();
      expect(find.byKey(const ValueKey('cat-flex-Food')), findsOneWidget);
      expect(find.byKey(const ValueKey('cat-fixed-Housing')), findsNothing);
      await tester.tap(find.text('All'));
      await tester.pump();
      expect(find.byKey(const ValueKey('cat-fixed-Housing')), findsOneWidget);
    });

    testWidgets('Left over is not budget spending, so it shows every category and says why', (tester) async {
      await _open(tester, _api());
      await tester.tap(find.byKey(const ValueKey('layer-left')));
      await tester.pump();
      expect(find.textContaining('not budget spending'), findsOneWidget);
      expect(find.byKey(const ValueKey('cat-fixed-Housing')), findsOneWidget);
    });

    testWidgets('the Unbudgeted slice filters the bars to the unbudgeted group', (tester) async {
      await _open(tester, _api());
      await tester.tap(find.byKey(const ValueKey('layer-unb')));
      await tester.pump();
      expect(find.byKey(const ValueKey('cat-fixed-Housing')), findsNothing);
      expect(find.byKey(const ValueKey('cat-flex-Food')), findsNothing);
    });

    testWidgets('empty data shows a plain empty state, not a broken chart', (tester) async {
      await _open(tester, _api(month: moneyMapResponse(empty: true)));
      expect(find.byKey(const ValueKey('moneymap-empty')), findsOneWidget);
      expect(find.byKey(const ValueKey('moneymap-donut')), findsNothing);
    });

    testWidgets('spending more than came in says so', (tester) async {
      await _open(tester, _api(month: moneyMapResponse(overBy: 300)));
      expect(find.byKey(const ValueKey('over-by')), findsOneWidget);
      expect(find.text(r'Spent $300.00 more than came in this period.'), findsOneWidget);
    });

    testWidgets('a failed load shows the problem and a way to retry that works', (tester) async {
      final api = _api()..failing.add('getMoneyMap');
      await _open(tester, api);
      expect(find.text('Could not load the Money Map. Please try again.'), findsOneWidget);
      expect(find.textContaining('Pull down'), findsNothing); // there is nothing to pull on the error screen: the button is the way back
      api.failing.clear();
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('moneymap-donut')), findsOneWidget);
    });
  });

  group('what was fixed after trying it on a phone', () {
    testWidgets('the period switch scrolls with the page instead of staying pinned above it', (tester) async {
      await _open(tester, _api(), height: 700);
      final inList = find.descendant(of: find.byType(Scrollable), matching: find.byKey(const ValueKey('period-month')));
      expect(inList, findsOneWidget);
      await tester.drag(find.byType(ListView).first, const Offset(0, -900));
      await tester.pump();
      // scrolled away with the content; only the Overview / Budgets switch stays put
      expect(find.byKey(const ValueKey('section-overview')).hitTestable(), findsOneWidget);
      expect(find.byKey(const ValueKey('period-month')).hitTestable(), findsNothing);
    });

    testWidgets('the year picker sits under the period label, never beside it where it could cover the text', (tester) async {
      final api = _api(year: moneyMapResponse(period: 'year'));
      await _open(tester, api, width: 360);
      await tester.tap(find.byKey(const ValueKey('period-year')));
      await tester.pumpAndSettle();
      final label = tester.getRect(find.byKey(const ValueKey('period-label')));
      final chip = tester.getRect(find.byKey(const ValueKey('year-2025')));
      expect(chip.top, greaterThanOrEqualTo(label.bottom));
      expect(tester.takeException(), isNull);
    });

    testWidgets('an empty Unbudgeted group is left out, and shown as empty when you ask for it', (tester) async {
      await _open(tester, _api(month: moneyMapResponse(noUnbudgeted: true)));
      expect(find.byKey(const ValueKey('group-unb')), findsNothing);
      expect(find.text('Nothing here for this period.'), findsNothing);
      await tester.tap(find.text('Unbudgeted').last); // the chip (the layer list above has one too)
      await tester.pump();
      expect(find.byKey(const ValueKey('group-unb')), findsOneWidget);
      expect(find.text('Nothing here for this period.'), findsOneWidget);
    });

    testWidgets('the verdict does not mention unbudgeted money when there is none', (tester) async {
      await _open(tester, _api(month: moneyMapResponse(noUnbudgeted: true)));
      expect(find.textContaining('unbudgeted.'), findsNothing);
    });

    testWidgets('with the server unreachable it says so in words, not a generic line', (tester) async {
      final api = _api()..throwing['getMoneyMap'] = DioException(requestOptions: RequestOptions(path: '/moneymap'), type: DioExceptionType.connectionError);
      await _open(tester, api);
      expect(find.text('Could not reach MoneyMan. Check your connection and try again.'), findsOneWidget);
    });

    testWidgets('switching period never shows the old period\'s figures under the new name', (tester) async {
      final api = _api();
      await _open(tester, api);
      expect(find.byKey(const ValueKey('period-label')), findsOneWidget);
      api.failing.add('getMoneyMap');
      await tester.tap(find.byKey(const ValueKey('period-ytd')));
      await tester.pumpAndSettle();
      // the load failed: no stale month label, no stale donut, only the error and the period switch
      expect(find.byKey(const ValueKey('period-label')), findsNothing);
      expect(find.byKey(const ValueKey('moneymap-donut')), findsNothing);
      expect(find.byKey(const ValueKey('period-ytd')), findsOneWidget);
    });

    testWidgets('a pull-to-refresh that fails keeps the numbers on screen and says it could not refresh', (tester) async {
      final api = _api();
      await _open(tester, api);
      api.failing.add('getMoneyMap');
      // the same refresh a pull-down starts
      unawaited(tester.state<RefreshIndicatorState>(find.byType(RefreshIndicator)).show());
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('moneymap-donut')), findsOneWidget);
      expect(find.textContaining('Could not refresh'), findsOneWidget);
    });

    testWidgets('a failed load still shows the period switch so another view can be tried', (tester) async {
      final api = _api()..failing.add('getMoneyMap');
      await _open(tester, api);
      expect(find.byKey(const ValueKey('period-ytd')), findsOneWidget);
    });
  });

  group('over a category budget but within the overall budget', () {
    testWidgets('is shown as covered, not as an overspend', (tester) async {
      await _open(tester, _api());
      expect(find.text(r'Within overall budget · $90.00 left'), findsOneWidget);
      expect(find.textContaining('1 category is over its own budget by'), findsOneWidget);
      expect(find.text(r'$30.00 over · covered by other categories'), findsOneWidget);
    });

    testWidgets('once the overall budget is blown the same category is a plain overspend', (tester) async {
      await _open(tester, _api(month: moneyMapResponse(overallOver: true)));
      expect(find.text(r'Over overall budget by $10.00'), findsOneWidget);
      expect(find.textContaining('covered by other categories'), findsNothing);
      expect(find.text(r'$30.00 over'), findsOneWidget);
    });

    testWidgets('an unbudgeted category says it has no budget and is never "over"', (tester) async {
      await _open(tester, _api());
      expect(find.text('No budget · add it in Budgets'), findsOneWidget);
    });
  });

  group('periods', () {
    testWidgets('Year to date asks for ytd and shows its own label', (tester) async {
      final api = _api();
      await _open(tester, api);
      await tester.tap(find.byKey(const ValueKey('period-ytd')));
      await tester.pumpAndSettle();
      expect(api.moneyMapRequests.last['period'], 'ytd');
      expect(find.textContaining('Jan 2026 to Nov 2026'), findsOneWidget);
      expect(find.textContaining('Budget year start to today'), findsOneWidget);
    });

    testWidgets('Year asks for year, says what is left for the rest of the year, and offers every year with data', (tester) async {
      final api = _api(year: moneyMapResponse(period: 'year'));
      await _open(tester, api);
      await tester.tap(find.byKey(const ValueKey('period-year')));
      await tester.pumpAndSettle();
      expect(api.moneyMapRequests.last['period'], 'year');
      expect(find.textContaining('left for the rest of the year'), findsOneWidget);
      expect(find.byKey(const ValueKey('year-2025')), findsOneWidget);
      expect(find.byKey(const ValueKey('year-2026')), findsOneWidget);
    });

    testWidgets('Month can step back to a previous month, forward again, or jump from the list', (tester) async {
      final api = _api();
      await _open(tester, api);
      expect(find.text('March 2026'), findsWidgets);
      expect(tester.widget<IconButton>(find.byKey(const ValueKey('month-next'))).onPressed, isNull); // already on the latest month
      await tester.tap(find.byKey(const ValueKey('month-prev')));
      await tester.pumpAndSettle();
      expect(api.moneyMapRequests.last, {'period': 'month', 'month': '2026-02', 'year': null});
      await tester.tap(find.byKey(const ValueKey('month-list')));
      await tester.pumpAndSettle();
      expect(find.text('January 2026'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('month-2026-01')));
      await tester.pumpAndSettle();
      expect(api.moneyMapRequests.last['month'], '2026-01');
    });

    testWidgets('the month stepper is not on the year views', (tester) async {
      final api = _api();
      await _open(tester, api);
      await tester.tap(find.byKey(const ValueKey('period-year')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('month-prev')), findsNothing);
    });

    testWidgets('picking another year reloads with that year', (tester) async {
      final api = _api();
      await _open(tester, api);
      await tester.tap(find.byKey(const ValueKey('period-year')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('year-2025')));
      await tester.pumpAndSettle();
      expect(api.moneyMapRequests.last, {'period': 'year', 'month': null, 'year': 2025});
    });

    testWidgets('the year picker is absent on Month and when there is only one year of data', (tester) async {
      final api = _api(year: moneyMapResponse(period: 'year', years: const [2026]));
      await _open(tester, api);
      expect(find.byKey(const ValueKey('year-2026')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('period-year')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('year-2026')), findsNothing);
    });

    testWidgets('going back to Month forgets the chosen year and any selected layer', (tester) async {
      final api = _api();
      await _open(tester, api);
      await tester.tap(find.byKey(const ValueKey('period-year')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('year-2025')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('layer-cat:1')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('period-month')));
      await tester.pumpAndSettle();
      expect(api.moneyMapRequests.last, {'period': 'month', 'month': null, 'year': null});
      expect(find.text('money in'), findsOneWidget);
    });
  });

  group('layout', () {
    testWidgets('fits a 360 px phone without overflowing', (tester) async {
      await _open(tester, _api(), width: 360);
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('moneymap-donut')), findsOneWidget);
    });

    testWidgets('on a wide screen the donut and the bars sit side by side', (tester) async {
      await _open(tester, _api(), width: 1100, height: 1400);
      expect(tester.takeException(), isNull);
      final donut = tester.getTopLeft(find.byKey(const ValueKey('moneymap-donut')));
      final banner = tester.getTopLeft(find.byKey(const ValueKey('overall-banner')));
      expect(banner.dx, greaterThan(donut.dx + 200));
    });

    testWidgets('the swatches use the layer patterns, not just colours', (tester) async {
      await _open(tester, _api());
      expect(find.byType(LayerSwatch), findsWidgets);
    });
  });

  group('sections', () {
    testWidgets('Budgets opens the editor and Overview comes back', (tester) async {
      final api = _api();
      await _open(tester, api);
      await tester.tap(find.byKey(const ValueKey('section-budgets')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('overall-budget')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('section-overview')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('moneymap-donut')), findsOneWidget);
    });

    testWidgets('another screen can ask for the Budgets section (ShellNav)', (tester) async {
      await _open(tester, _api());
      ShellNav.moneyMapSection.value = 'budgets';
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('overall-budget')), findsOneWidget);
    });
  });
}
