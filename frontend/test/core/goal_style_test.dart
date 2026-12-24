import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/goal_style.dart';
import 'package:frontend/core/money.dart';
import 'package:frontend/core/theme.dart';

void main() {
  group('goal colours and icons', () {
    test('a chosen colour and icon are used', () {
      expect(goalColor({'color': 'green'}, 3), AppTheme.green);
      expect(goalIcon({'icon': 'home'}), Icons.home_outlined);
    });

    test('a goal without them still gets a stable colour and a default icon', () {
      expect(goalColor({}, 0), goalColorForKey('brand'));
      expect(goalColor({}, 1), goalColorForKey('green'));
      expect(goalColor({}, 6), goalColorForKey('brand')); // wraps around
      expect(goalIcon({}), Icons.savings_outlined);
      expect(goalColor({'color': 'not-a-colour'}, 2), goalColorForKey('amber'));
    });
  });

  group('pace', () {
    test('each status the server sends has a label and colour', () {
      expect(paceStyle('ahead').label, 'Ahead');
      expect(paceStyle('on_track').label, 'On track');
      expect(paceStyle('behind').color, AppTheme.amber);
      expect(paceStyle('past_due').color, AppTheme.red);
      expect(paceStyle('complete').label, 'Complete');
      expect(paceStyle('no_date').label, 'No date');
    });

    test('no target means no badge', () {
      expect(paceStyle('no_target').label, '');
      expect(paceStyle(null).label, '');
    });

    test('a target must be positive to count', () {
      expect(hasTarget({'target_amount': 500}), isTrue);
      expect(hasTarget({'target_amount': 0}), isFalse);
      expect(hasTarget({}), isFalse);
    });
  });

  group('money', () {
    test('whole dollars with thousands separators', () {
      expect(usd(0), r'$0');
      expect(usd(999), r'$999');
      expect(usd(1234567.6), r'$1,234,568');
    });

    test('negatives use a minus sign', () {
      expect(usd(-1500), '−\$1,500');
      expect(usd2(-1234.5), '−\$1,234.50');
    });

    test('cents', () {
      expect(usd2(0), r'$0.00');
      expect(usd2(86.4), r'$86.40');
      expect(usd2(1234567.891), r'$1,234,567.89');
    });

    test('dates', () {
      expect(monthYear(DateTime(2027, 3, 1)), 'Mar 2027');
      expect(monthDay(DateTime(2026, 10, 5)), 'Oct 5');
      expect(isoDate(DateTime(2026, 1, 9)), '2026-01-09');
    });
  });
}
