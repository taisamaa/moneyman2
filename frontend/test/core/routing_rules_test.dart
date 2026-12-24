import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/routing_rules.dart';

void main() {
  group('worstPercent', () {
    test('rules for every deposit just add up', () {
      expect(worstPercent([(sourceId: null, pct: 30), (sourceId: null, pct: 25)]), 55);
    });

    test('rules for different incomes do not add up with each other', () {
      expect(worstPercent([(sourceId: 1, pct: 80), (sourceId: 2, pct: 80)]), 80);
    });

    test('rules for one income add up', () {
      expect(worstPercent([(sourceId: 1, pct: 30), (sourceId: 1, pct: 50)]), 80);
    });

    test('every-deposit rules count against each income', () {
      expect(worstPercent([(sourceId: null, pct: 20), (sourceId: 1, pct: 50), (sourceId: 2, pct: 70)]), 90);
    });

    test('nothing is nothing', () {
      expect(worstPercent(const []), 0);
    });

    test('mirrors the server: 60 for everyone plus 50 for one income is over 100', () {
      expect(worstPercent([(sourceId: null, pct: 60), (sourceId: 1, pct: 50)]) > 100, isTrue);
    });
  });

  group('percentAvailable', () {
    test('a rule for one income uses only that income\'s room', () {
      final existing = [(sourceId: 1, pct: 70), (sourceId: 2, pct: 10)];
      expect(percentAvailable(existing, 1), 30);
      expect(percentAvailable(existing, 2), 90);
    });

    test('every-deposit rules shrink the room for each income', () {
      final existing = [(sourceId: null, pct: 20), (sourceId: 1, pct: 50)];
      expect(percentAvailable(existing, 1), 30);
      expect(percentAvailable(existing, 2), 80);
    });

    test('a new every-deposit rule must fit under the fullest income', () {
      final existing = [(sourceId: 1, pct: 70), (sourceId: 2, pct: 40)];
      expect(percentAvailable(existing, null), 30);
    });

    test('never negative', () {
      expect(percentAvailable([(sourceId: null, pct: 100), (sourceId: 1, pct: 40)], 1), 0);
    });
  });
}
