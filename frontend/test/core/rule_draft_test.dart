import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/bucket_payload.dart';
import 'package:frontend/core/rule_draft.dart';

RuleDraft rule({String? account = 'Checking', int? source, bool fixed = false, String text = '10'}) =>
    RuleDraft(account: account, sourceId: source, fixed: fixed, text: text);

void main() {
  group('RuleDraft', () {
    test('reads a percentage rule from the server', () {
      final r = RuleDraft.fromAllocation({'account_name': 'Checking', 'percentage': 15, 'income_source_id': 3, 'start_date': '2026-01-01'});
      expect(r.account, 'Checking');
      expect(r.sourceId, 3);
      expect(r.fixed, isFalse);
      expect(r.value.text, '15');
      expect(r.start, DateTime(2026, 1, 1));
      expect(r.percent, 15);
    });

    test('reads a fixed-dollar rule from the server, without a trailing .0', () {
      final r = RuleDraft.fromAllocation({'account_name': 'Savings', 'fixed_amount': 150.0});
      expect(r.fixed, isTrue);
      expect(r.value.text, '150');
      expect(r.percent, 0);
      expect(RuleDraft.fromAllocation({'account_name': 'S', 'fixed_amount': 12.5}).value.text, '12.5');
    });

    test('writes what the server expects', () {
      expect(rule(source: 4, text: '20').toJson(), {'account_name': 'Checking', 'percentage': 20, 'income_source_id': 4});
      expect(rule(fixed: true, text: '150').toJson(), {'account_name': 'Checking', 'fixed_amount': 150.0});
      final dated = rule()..start = DateTime(2026, 3, 1)..end = DateTime(2026, 9, 30);
      expect(dated.toJson()['start_date'], '2026-03-01');
      expect(dated.toJson()['end_date'], '2026-09-30');
    });

    test('says what is wrong with a rule', () {
      expect(rule(account: null).problem, 'Choose an account.');
      expect(rule(text: '').problem, 'Enter a percentage above zero.');
      expect(rule(text: '0').problem, 'Enter a percentage above zero.');
      expect(rule(text: '101').problem, 'A percentage cannot be more than 100.');
      expect(rule(text: '12.5').problem, 'Use a whole percentage.');
      expect(rule(fixed: true, text: '0').problem, 'Enter a dollar amount above zero.');
      expect(rule(text: '100').problem, isNull);
      expect(rule(fixed: true, text: '12.5').problem, isNull);
    });
  });

  group('rulesProblem', () {
    test('a goal needs at least one rule', () {
      expect(rulesProblem([], {}), 'Add at least one rule.');
    });

    test('the first invalid rule is reported', () {
      expect(rulesProblem([rule(), rule(text: '0')], {}), 'Enter a percentage above zero.');
    });

    test('rules on one account together may not pass 100 percent', () {
      expect(rulesProblem([rule(text: '60'), rule(text: '50')], {}), 'Rules on Checking add up to more than 100%.');
      expect(rulesProblem([rule(text: '60'), rule(text: '40')], {}), isNull);
    });

    test('other goals on the same account count against it', () {
      final others = {'Checking': [(sourceId: null, pct: 70)]};
      expect(rulesProblem([rule(text: '40')], others), 'Rules on Checking add up to more than 100%.');
      expect(rulesProblem([rule(text: '30')], others), isNull);
      expect(rulesProblem([rule(account: 'Savings', text: '90')], others), isNull);
    });

    test('rules for different incomes are checked separately', () {
      final others = {'Checking': [(sourceId: 1, pct: 80)]};
      expect(rulesProblem([rule(source: 2, text: '80')], others), isNull);
      expect(rulesProblem([rule(source: 1, text: '30')], others), 'Rules on Checking add up to more than 100%.');
    });

    test('fixed-dollar rules do not use up percentage room', () {
      expect(rulesProblem([rule(text: '100'), rule(fixed: true, text: '500')], {}), isNull);
    });
  });

  group('allocationsPayload', () {
    test('resends a goal\'s rules in the shape the update expects, dropping what the server added', () {
      final payload = allocationsPayload({
        'allocations': [
          {'account_name': 'Checking', 'percentage': 15, 'fixed_amount': null, 'start_date': null, 'end_date': '2027-01-01', 'income_source_id': 2, 'income_source_name': 'Sam paycheck'},
          {'account_name': 'Savings', 'percentage': null, 'fixed_amount': 100.0},
        ]
      });
      expect(payload, [
        {'account_name': 'Checking', 'percentage': 15, 'end_date': '2027-01-01', 'income_source_id': 2},
        {'account_name': 'Savings', 'fixed_amount': 100.0},
      ]);
    });

    test('a goal with no rules sends none', () {
      expect(allocationsPayload({}), isEmpty);
    });
  });
}
