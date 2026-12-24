/// The big number above a list of transactions: the listed lines added up, with the repaid part of a shared expense and the matched part of a
/// credit taken off (v0.12.0), so it agrees with the summary strip, the Money Map and the Dashboard.
double heroTotal(List<dynamic> transactions) => transactions.fold<double>(0.0, (sum, t) {
      final txn = t as Map;
      var value = (txn['amount'] as num?)?.toDouble().abs() ?? 0;
      if (txn['kind'] == 'expense') value -= (txn['repaid'] as num?)?.toDouble() ?? 0;
      if (txn['kind'] == 'credit') value -= (txn['allocated'] as num?)?.toDouble() ?? 0;
      return sum + value;
    });

/// The hero for a tab. Spending takes the server's total when it has one: a charge spread over months counts its monthly share in every month
/// it covers (v0.14.0), and those shares are not lines in the month's list, so adding up the list alone would leave them out and disagree with
/// the summary strip, budgets and the Money Map. The other tabs are plain sums of their lines.
double heroTotalFor(String kind, Map<String, dynamic>? summary, List<dynamic> transactions) {
  final server = summary?['total_expense'];
  if (kind == 'expense' && server is num) return server.toDouble();
  return heroTotal(transactions);
}
