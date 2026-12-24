/// Money formatting shared by the Dashboard, goals, Routing and the Home planner.
library;

String _group(String digits) {
  final buf = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) buf.write(',');
    buf.write(digits[i]);
  }
  return buf.toString();
}

/// Whole dollars: $1,234 (negatives as −$1,234). Used wherever cents would be noise.
String usd(num amount) {
  final rounded = amount.round();
  return '${rounded < 0 ? '−' : ''}\$${_group(rounded.abs().toString())}';
}

/// Dollars and cents: $1,234.56.
String usd2(num amount) {
  final negative = amount < 0;
  final parts = amount.abs().toStringAsFixed(2).split('.');
  return '${negative ? '−' : ''}\$${_group(parts[0])}.${parts[1]}';
}

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// "Mar 2027".
String monthYear(DateTime d) => '${_months[d.month - 1]} ${d.year}';

/// "Mar 5".
String monthDay(DateTime d) => '${_months[d.month - 1]} ${d.day}';

/// 2026-10-05 for the API.
String isoDate(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
