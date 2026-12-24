/// One routing rule while a goal is being edited: which deposits it applies to, how much of them goes to the goal, and when.
/// Kept apart from the screen so the validation and the JSON the server expects can be tested on their own.
library;

import 'package:flutter/material.dart';
import 'package:frontend/core/money.dart';
import 'package:frontend/core/routing_rules.dart';

class RuleDraft {
  String? account;

  /// The income this rule is for; null means every deposit into [account].
  int? sourceId;
  bool fixed;
  final TextEditingController value;
  DateTime? start;
  DateTime? end;

  RuleDraft({this.account, this.sourceId, this.fixed = false, String text = '', this.start, this.end})
      : value = TextEditingController(text: text);

  /// From an allocation the server returned (see BucketResponse).
  factory RuleDraft.fromAllocation(Map<String, dynamic> a) {
    final fixedAmount = (a['fixed_amount'] as num?)?.toDouble();
    final pct = (a['percentage'] as num?)?.toInt();
    return RuleDraft(
      account: a['account_name'] as String?,
      sourceId: (a['income_source_id'] as num?)?.toInt(),
      fixed: fixedAmount != null,
      text: fixedAmount != null ? _trim(fixedAmount) : (pct?.toString() ?? ''),
      start: DateTime.tryParse(a['start_date'] as String? ?? ''),
      end: DateTime.tryParse(a['end_date'] as String? ?? ''),
    );
  }

  static String _trim(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();

  double? get amount => double.tryParse(value.text.trim());

  /// The percentage this rule claims of a deposit (0 for a fixed-dollar rule or a blank field).
  int get percent => fixed ? 0 : (amount?.round() ?? 0);

  PercentRow get percentRow => (sourceId: sourceId, pct: percent);

  /// What is wrong with this rule, or null.
  String? get problem {
    if (account == null) return 'Choose an account.';
    final a = amount;
    if (a == null || a <= 0) return fixed ? 'Enter a dollar amount above zero.' : 'Enter a percentage above zero.';
    if (!fixed) {
      if (a > 100) return 'A percentage cannot be more than 100.';
      if (a != a.roundToDouble()) return 'Use a whole percentage.';
    }
    return null;
  }

  Map<String, dynamic> toJson() => {
        'account_name': account,
        if (fixed) 'fixed_amount': amount else 'percentage': percent,
        'income_source_id': ?sourceId,
        if (start != null) 'start_date': isoDate(start!),
        if (end != null) 'end_date': isoDate(end!),
      };

  void dispose() => value.dispose();
}

/// The first thing wrong with a set of rules for one goal, or null. [others] are the percentage rules of every OTHER goal, keyed by the
/// account they draw from, so a shared account can never be over-committed.
String? rulesProblem(List<RuleDraft> rules, Map<String, List<PercentRow>> others) {
  if (rules.isEmpty) return 'Add at least one rule.';
  for (final r in rules) {
    final p = r.problem;
    if (p != null) return p;
  }
  final accounts = {for (final r in rules) r.account!};
  for (final account in accounts) {
    final mine = rules.where((r) => r.account == account).map((r) => r.percentRow);
    if (worstPercent([...(others[account] ?? const []), ...mine]) > 100) {
      return 'Rules on $account add up to more than 100%.';
    }
  }
  return null;
}
