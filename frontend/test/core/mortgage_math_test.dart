import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/mortgage_math.dart';

// Expected values below were computed independently (a separate implementation in Python), not copied from this code.
void main() {
  group('monthlyPayment', () {
    test(r'$200,000 at 6% for 30 years is $1,199.10', () {
      expect(monthlyPayment(200000, 6, 30), closeTo(1199.10, 0.005));
    });
    test('a zero rate just splits the loan evenly', () {
      expect(monthlyPayment(120000, 0, 10), closeTo(1000, 1e-9));
    });
    test('no loan, no payment', () {
      expect(monthlyPayment(0, 6.5, 30), 0);
    });
    test('a shorter term costs more each month', () {
      expect(monthlyPayment(300000, 6.5, 15), greaterThan(monthlyPayment(300000, 6.5, 30)));
    });
  });

  group('calcHome: conventional', () {
    const inputs = HomeInputs(price: 320000, downPct: 15, ratePct: 6.75, income: 132000, monthlyDebts: 620);
    final r = calcHome(inputs);

    test('the payment is principal and interest plus tax, insurance and PMI', () {
      expect(r.baseLoan, 272000);
      expect(r.principalAndInterest, closeTo(1764.19, 0.005));
      expect(r.tax, closeTo(333.33, 0.005));
      expect(r.insurance, closeTo(125, 1e-9));
      expect(r.mortgageInsurance, closeTo(68.0, 0.005)); // 85% LTV is in the lowest PMI band (0.30% a year)
      expect(r.mortgageInsuranceLabel, 'PMI');
      expect(r.housing, closeTo(2290.52, 0.01));
    });

    test('the fit against income is measured before tax', () {
      expect(r.frontPct, closeTo(20.82, 0.01));
      expect(r.backPct, closeTo(26.46, 0.01));
      expect(r.verdict, Verdict.ok);
    });

    test('cash needed is the down payment, closing costs, moving and a reserve', () {
      expect(r.down, 48000);
      expect(r.closing, 9600);
      expect(r.reserves, closeTo(3 * 2290.52, 0.05));
      expect(r.cashNeeded, closeTo(66471.56, 0.05));
      expect(r.earnest, 4800);
    });

    test('20% or more down means no PMI', () {
      final r20 = calcHome(const HomeInputs(price: 500000, downPct: 20, ratePct: 6));
      expect(r20.mortgageInsurance, 0);
      expect(r20.principalAndInterest, closeTo(2398.20, 0.005));
    });

    test('PMI steps up as the down payment shrinks', () {
      double pmi(double down) => calcHome(HomeInputs(price: 300000, downPct: down)).mortgageInsurance;
      expect(pmi(5), greaterThan(pmi(10)));
      expect(pmi(10), greaterThan(pmi(15)));
      expect(pmi(15), greaterThan(0));
      expect(pmi(20), 0);
    });

    test('a lower credit band raises PMI and an excellent one lowers it', () {
      double pmi(CreditBand b) => calcHome(HomeInputs(price: 300000, downPct: 10, credit: b)).mortgageInsurance;
      expect(pmi(CreditBand.excellent), lessThan(pmi(CreditBand.good)));
      expect(pmi(CreditBand.low), greaterThan(pmi(CreditBand.fair)));
      expect(pmi(CreditBand.good), greaterThan(pmi(CreditBand.excellent)));
    });

    test('HOA dues are added to the payment', () {
      final withHoa = calcHome(inputs.copyWith(hoaPerMonth: 250));
      expect(withHoa.housing - r.housing, closeTo(250, 1e-9));
    });
  });

  group('calcHome: FHA and VA', () {
    test('FHA adds an upfront premium to the loan and a monthly premium on top', () {
      final r = calcHome(const HomeInputs(price: 300000, downPct: 3.5, ratePct: 7, loan: LoanType.fha));
      expect(r.fee, closeTo(5066.25, 0.005));
      expect(r.loan, closeTo(294566.25, 0.005));
      expect(r.principalAndInterest, closeTo(1959.76, 0.005));
      expect(r.mortgageInsurance, closeTo(132.69, 0.005));
      expect(r.mortgageInsuranceLabel, 'FHA premium');
      expect(r.housing, closeTo(2529.94, 0.01));
    });

    test('VA charges a funding fee instead of monthly insurance', () {
      final r = calcHome(const HomeInputs(price: 400000, downPct: 0, ratePct: 6.5, loan: LoanType.va));
      expect(r.fee, closeTo(8600, 0.005)); // 2.15% with nothing down
      expect(r.mortgageInsurance, 0);
      expect(r.principalAndInterest, closeTo(2582.63, 0.005));
    });

    test('the VA fee drops as the down payment grows', () {
      expect(vaFundingFeePct(0), 2.15);
      expect(vaFundingFeePct(5), 1.5);
      expect(vaFundingFeePct(10), 1.25);
    });
  });

  group('limits and minimums', () {
    test('usual lender limits by loan type', () {
      expect(limitsFor(LoanType.conventional).front, 28);
      expect(limitsFor(LoanType.conventional).back, 36);
      expect(limitsFor(LoanType.fha).front, 31);
      expect(limitsFor(LoanType.fha).back, 43);
      expect(limitsFor(LoanType.va).front, isNull);
      expect(limitsFor(LoanType.va).back, 41);
    });

    test('minimum down payment by loan type, and for a first-time buyer', () {
      expect(minDownPct(LoanType.conventional), 5);
      expect(minDownPct(LoanType.conventional, firstTime: true), 3);
      expect(minDownPct(LoanType.fha), 3.5);
      expect(minDownPct(LoanType.va), 0);
    });

    test('verdict: ok inside both limits, a stretch just past them, otherwise over', () {
      Verdict v(double income, double debts) =>
          calcHome(HomeInputs(price: 320000, downPct: 15, ratePct: 6.75, income: income, monthlyDebts: debts)).verdict;
      expect(v(132000, 620), Verdict.ok);
      expect(v(98000, 620), Verdict.stretch); // housing is about 28% to 33% of income
      expect(v(60000, 1500), Verdict.over);
    });

    test('without income the fit is unknown, not zero', () {
      expect(calcHome(const HomeInputs(price: 300000)).hasFit, isFalse);
      expect(calcHome(const HomeInputs(price: 300000, income: 100000)).hasFit, isTrue);
    });
  });

  group('amortize', () {
    test('a 30-year loan runs 360 months and pays the expected interest', () {
      final a = amortize(200000, 6, 30);
      expect(a.months, 360);
      expect(a.totalInterest, closeTo(231676.38, 0.05));
      final y10 = a.years.firstWhere((p) => p.year == 10);
      expect(y10.balance, closeTo(167371.45, 0.05));
      expect(y10.interestToDate, closeTo(111263.58, 0.05));
    });

    test('the chart starts at the full loan and ends at zero', () {
      final a = amortize(200000, 6, 30);
      expect(a.years.first.year, 0);
      expect(a.years.first.balance, 200000);
      expect(a.years.last.balance, closeTo(0, 0.01));
    });

    test('extra payments shorten the loan and save interest', () {
      final base = amortize(200000, 6, 30);
      final extra = amortize(200000, 6, 30, extra: 200);
      expect(extra.months, 252);
      expect(extra.totalInterest, closeTo(151875.87, 0.05));
      expect(base.totalInterest - extra.totalInterest, greaterThan(70000));
    });

    test('PMI ends when the balance reaches 78% of the price', () {
      final a = amortize(272000, 6.75, 30, price: 320000);
      expect(a.pmiEndMonth, 77);
    });

    test('a loan that already starts below 78% of the price reaches it in the first month', () {
      final a = amortize(200000, 6, 30, price: 500000);
      expect(a.pmiEndMonth, 1);
    });

    test('a zero-rate loan has no interest', () {
      final a = amortize(120000, 0, 10);
      expect(a.totalInterest, closeTo(0, 1e-6));
      expect(a.months, 120);
    });
  });

  group('affordLevels', () {
    const base = HomeInputs(ratePct: 6.75, income: 132000, monthlyDebts: 620);

    test('three levels, each a higher price than the last', () {
      final levels = affordLevels(base, 48000);
      expect(levels.map((l) => l.name), ['Comfortable', 'Standard', 'Stretch']);
      expect(levels[0].price, lessThan(levels[1].price));
      expect(levels[1].price, lessThan(levels[2].price));
    });

    test('the standard price fits the conventional limits and matches an independent solve', () {
      final levels = affordLevels(base, 48000);
      expect(levels[0].price, closeTo(353911, 5));
      expect(levels[1].price, closeTo(411762, 5));
      expect(levels[2].price, closeTo(469614, 5));
      expect(levels[1].payment, closeTo(3080, 0.01));
    });

    test('the price found really produces the payment cap', () {
      final std = affordLevels(base, 48000)[1];
      final r = calcHome(base.copyWith(price: std.price, downPct: 48000 / std.price * 100));
      expect(r.housing, closeTo(std.payment, 0.5));
    });

    test('more savings buys a more expensive home', () {
      expect(affordLevels(base, 90000)[1].price, greaterThan(affordLevels(base, 20000)[1].price));
    });

    test('more existing debt lowers the price', () {
      expect(affordLevels(base.copyWith(monthlyDebts: 1500), 48000)[1].price, lessThan(affordLevels(base, 48000)[1].price));
    });

    test('FHA allows a higher payment than conventional', () {
      expect(affordLevels(base.copyWith(loan: LoanType.fha), 48000)[1].payment, greaterThan(affordLevels(base, 48000)[1].payment));
    });

    test('no income means no levels', () {
      expect(affordLevels(const HomeInputs(), 48000), isEmpty);
    });

    test('debts that eat the whole allowance leave nothing to afford', () {
      final levels = affordLevels(base.copyWith(monthlyDebts: 9000), 48000);
      expect(levels.every((l) => l.price == 0), isTrue);
    });
  });

  group('saved scenarios', () {
    test('inputs survive a round trip through JSON', () {
      const a = HomeInputs(
          price: 410000, downPct: 12.5, ratePct: 6.9, termYears: 20, loan: LoanType.fha, taxPct: 1.1,
          insurancePerYear: 1800, hoaPerMonth: 90, credit: CreditBand.fair, closingPct: 4, moving: 3500, reserveMonths: 6,
          income: 150000, monthlyDebts: 800, firstTime: true);
      final b = HomeInputs.fromJson(a.toJson());
      expect(b.toJson(), a.toJson());
    });

    test('a damaged or old scenario still opens, with defaults for what is missing', () {
      final b = HomeInputs.fromJson({'price': 300000, 'loan': 'bogus', 'termYears': 7, 'credit': 5});
      expect(b.price, 300000);
      expect(b.loan, LoanType.conventional);
      expect(b.termYears, 30);
      expect(b.credit, CreditBand.good);
    });
  });
}
