import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/money_map.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/investments_screen.dart' show fmtMoney;

Map<String, dynamic> _overall({bool over = false, num diff = 90, int cats = 1, num overSum = 30, num unused = 120, num unb = 140, String basis = 'to_date'}) =>
    {'over': over, 'diff': diff, 'over_categories': cats, 'over_sum': overSum, 'unused': unused, 'unbudgeted': unb, 'basis': basis};

void main() {
  group('layer styles', () {
    for (final brightness in Brightness.values) {
      test('grey is unbudgeted (${brightness.name} theme)', () {
        AppTheme.brightness = brightness;
        addTearDown(() => AppTheme.brightness = Brightness.dark);
        expect(layerStyle('unb').color, AppTheme.p.layerUnb);
        expect(layerStyle('left').pattern, LayerPattern.outline); // what is left looks unlike anything spent
      });

      test('up to sixteen budget categories never look alike, and none looks like the unbudgeted slice (${brightness.name} theme)', () {
        AppTheme.brightness = brightness;
        addTearDown(() => AppTheme.brightness = Brightness.dark);
        String look(LayerStyle s) => '${s.color.toARGB32()}-${s.pattern.name}';
        final cats = [for (var i = 0; i < 16; i++) look(categoryStyle(i))];
        expect(cats.toSet().length, 16);
        expect(cats, isNot(contains(look(layerStyle('unb')))));
        expect(cats, isNot(contains(look(layerStyle('left')))));
      });
    }

    test('parseLayers numbers the budget-category slices in order and leaves Unbudgeted alone', () {
      final layers = parseLayers({
        'layers': [
          {'id': 'cat:7', 'name': 'Housing', 'group': 'fixed', 'amount': 100, 'pct': 50},
          {'id': 'cat:9', 'name': 'Food', 'group': 'flex', 'amount': 100, 'pct': 50},
          {'id': 'trips', 'name': 'Trips', 'group': 'flex', 'amount': 10, 'pct': 5},
          {'id': 'unb', 'name': 'Unbudgeted', 'hint': 'h', 'group': 'unb', 'amount': 1000, 'pct': 20.0},
        ],
      });
      expect(layers.map((l) => l.index), [0, 1, 2, 0]);
      expect(layers.map((l) => l.group), ['fixed', 'flex', 'flex', 'unb']);
      expect(layers[0].style.color, categoryStyle(0).color);
      expect(layers[1].style.color, categoryStyle(1).color);
      expect(layers[3].hint, 'h');
      expect(parseLayers({}), isEmpty);
    });
  });

  group('category state', () {
    test('an unbudgeted category is never "over"', () {
      expect(categoryState({'budget': null, 'actual': 140, 'over': false, 'covered': false}, unbudgetedGroup: true), CategoryState.unbudgeted);
    });

    test('over its own budget while the overall budget holds is covered; once the overall is blown it is over', () {
      expect(categoryState({'budget': 100, 'over': true, 'covered': true}, unbudgetedGroup: false), CategoryState.covered);
      expect(categoryState({'budget': 100, 'over': true, 'covered': false}, unbudgetedGroup: false), CategoryState.over);
    });

    test('under budget and no budget set', () {
      expect(categoryState({'budget': 100, 'over': false, 'covered': false}, unbudgetedGroup: false), CategoryState.under);
      expect(categoryState({'budget': null}, unbudgetedGroup: false), CategoryState.notSet);
    });
  });

  group('the verdict in words', () {
    test('within the overall budget, with a category covered by the rest', () {
      expect(overallHeadline(_overall(), fmtMoney), 'Within overall budget · \$90.00 left');
      final detail = overallDetail(_overall(), fmtMoney);
      expect(detail, contains('1 category is over its own budget by \$30.00 in total'));
      expect(detail, contains('Unused budget in other categories (\$120.00) covers it'));
      expect(detail, contains('Includes \$140.00 unbudgeted'));
    });

    test(r'does not say "Includes $0.00 unbudgeted" when nothing is unbudgeted', () {
      expect(overallDetail(_overall(unb: 0), fmtMoney), isNot(contains('unbudgeted')));
      expect(overallDetail(_overall(unb: 0, over: true, diff: -5), fmtMoney), isNot(contains('unbudgeted')));
      expect(overallDetail(_overall(unb: 0, cats: 0, overSum: 0), fmtMoney), 'No category is over its budget.');
    });

    test('plural categories', () {
      expect(overallDetail(_overall(cats: 3), fmtMoney), contains('3 categories are over'));
    });

    test('nothing over at all', () {
      expect(overallDetail(_overall(cats: 0, overSum: 0), fmtMoney), startsWith('No category is over its budget.'));
    });

    test('over the overall budget', () {
      expect(overallHeadline(_overall(over: true, diff: -50), fmtMoney), 'Over overall budget by \$50.00');
      expect(overallDetail(_overall(over: true, diff: -50), fmtMoney), contains('the rest cannot cover it'));
    });

    test('over the total with no single category over still says so', () {
      expect(overallDetail(_overall(over: true, diff: -10, cats: 0, overSum: 0), fmtMoney), contains('spending is past the total'));
    });

    test('the full-year budget says what is left for the rest of the year', () {
      expect(overallHeadline(_overall(basis: 'annual', diff: 1810), fmtMoney), endsWith('left for the rest of the year'));
    });
  });

  group('period', () {
    test('month is first (the default) and labels are plain', () {
      expect(MoneyMapPeriod.values.first, MoneyMapPeriod.month);
      expect(MoneyMapPeriod.values.map((p) => p.label), ['Month', 'Year to date', 'Year']);
      expect(MoneyMapPeriod.ytd.apiValue, 'ytd');
    });
  });

  group('tapping the donut', () {
    // three equal slices: 0-120 deg, 120-240 deg, 240-360 deg, clockwise from twelve o'clock
    const amounts = [100.0, 100.0, 100.0];

    test('the hole and the outside are not a slice', () {
      expect(hitSlice(amounts, 0, 0, 60, 100), isNull);
      expect(hitSlice(amounts, 0, -150, 60, 100), isNull);
    });

    test('just right of twelve o\'clock is the first slice, and so on round the ring', () {
      expect(hitSlice(amounts, 10, -80, 60, 100), 0);   // up and slightly right
      expect(hitSlice(amounts, 0, 80, 60, 100), 1);     // straight down is 180 deg
      expect(hitSlice(amounts, -70, -20, 60, 100), 2);  // left of centre, a little above
    });

    test('empty slices are skipped and an empty chart has nothing to hit', () {
      expect(hitSlice([0, 100, 0], 0, -80, 60, 100), 1);
      expect(hitSlice([0, 0], 0, -80, 60, 100), isNull);
    });
  });
}
