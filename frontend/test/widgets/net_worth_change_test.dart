import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/widgets/net_worth_widgets.dart';

void main() {
  Map<String, dynamic> point(num v) => {'net_worth': v};

  test('keeps the percent for an ordinary change', () {
    expect(netWorthChange([point(1000), point(1500)])!.pct, 50);
  });

  test('leaves the percent out when the start was close to nothing', () {
    final c = netWorthChange([point(110), point(112319)])!;
    expect(c.amount, 112209);
    expect(c.pct, isNull);
    expect(netWorthChange([point(0), point(5)])!.pct, isNull);
  });
}
