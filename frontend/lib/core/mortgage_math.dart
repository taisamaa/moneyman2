/// The Home planner's maths (v0.11.0). Pure functions, no UI and no network: everything the planner shows is computed here from
/// the inputs, so it can be tested against independent calculations.
///
/// Estimates only. Real quotes depend on the lender, the borrower and the location; the constants below are common national
/// figures and are named so they are easy to find and change.
library;

import 'dart:math' as math;

enum LoanType { conventional, fha, va }

/// How a credit score band changes the private mortgage insurance estimate (conventional loans only).
enum CreditBand {
  excellent(0.8, '760 or higher'),
  good(1.0, '700 to 759'),
  fair(1.4, '640 to 699'),
  low(1.9, 'Under 640');

  final double pmiMultiplier;
  final String label;
  const CreditBand(this.pmiMultiplier, this.label);
}

enum Verdict { ok, stretch, over }

/// Everything the planner asks the user for. `income` is gross (before tax) per year, `monthlyDebts` is what they already pay each
/// month, and `downPct` is a percentage of the price.
class HomeInputs {
  final double price;
  final double downPct;
  final double ratePct;
  final int termYears;
  final LoanType loan;
  final double taxPct;
  final double insurancePerYear;
  final double hoaPerMonth;
  final CreditBand credit;
  final double closingPct;
  final double moving;
  final int reserveMonths;
  final double income;
  final double monthlyDebts;
  final bool firstTime;

  const HomeInputs({
    this.price = 0,
    this.downPct = 10,
    this.ratePct = 7,
    this.termYears = 30,
    this.loan = LoanType.conventional,
    this.taxPct = 1.25,
    this.insurancePerYear = 1500,
    this.hoaPerMonth = 0,
    this.credit = CreditBand.good,
    this.closingPct = 3,
    this.moving = 2000,
    this.reserveMonths = 3,
    this.income = 0,
    this.monthlyDebts = 0,
    this.firstTime = false,
  });

  HomeInputs copyWith({
    double? price,
    double? downPct,
    double? ratePct,
    int? termYears,
    LoanType? loan,
    double? taxPct,
    double? insurancePerYear,
    double? hoaPerMonth,
    CreditBand? credit,
    double? closingPct,
    double? moving,
    int? reserveMonths,
    double? income,
    double? monthlyDebts,
    bool? firstTime,
  }) =>
      HomeInputs(
        price: price ?? this.price,
        downPct: downPct ?? this.downPct,
        ratePct: ratePct ?? this.ratePct,
        termYears: termYears ?? this.termYears,
        loan: loan ?? this.loan,
        taxPct: taxPct ?? this.taxPct,
        insurancePerYear: insurancePerYear ?? this.insurancePerYear,
        hoaPerMonth: hoaPerMonth ?? this.hoaPerMonth,
        credit: credit ?? this.credit,
        closingPct: closingPct ?? this.closingPct,
        moving: moving ?? this.moving,
        reserveMonths: reserveMonths ?? this.reserveMonths,
        income: income ?? this.income,
        monthlyDebts: monthlyDebts ?? this.monthlyDebts,
        firstTime: firstTime ?? this.firstTime,
      );

  Map<String, dynamic> toJson() => {
        'price': price,
        'downPct': downPct,
        'ratePct': ratePct,
        'termYears': termYears,
        'loan': loan.name,
        'taxPct': taxPct,
        'insurancePerYear': insurancePerYear,
        'hoaPerMonth': hoaPerMonth,
        'credit': credit.name,
        'closingPct': closingPct,
        'moving': moving,
        'reserveMonths': reserveMonths,
        'income': income,
        'monthlyDebts': monthlyDebts,
        'firstTime': firstTime,
      };

  /// Reads inputs back from [toJson] output (a saved scenario). Anything missing or of the wrong type falls back to the default,
  /// so an older or damaged scenario still opens.
  factory HomeInputs.fromJson(Map<String, dynamic> j) {
    double d(String k, double fallback) => (j[k] is num) ? (j[k] as num).toDouble() : fallback;
    const base = HomeInputs();
    return HomeInputs(
      price: d('price', base.price),
      downPct: d('downPct', base.downPct),
      ratePct: d('ratePct', base.ratePct),
      termYears: (j['termYears'] is num && const [15, 20, 30].contains((j['termYears'] as num).toInt()))
          ? (j['termYears'] as num).toInt()
          : base.termYears,
      loan: LoanType.values.firstWhere((e) => e.name == j['loan'], orElse: () => base.loan),
      taxPct: d('taxPct', base.taxPct),
      insurancePerYear: d('insurancePerYear', base.insurancePerYear),
      hoaPerMonth: d('hoaPerMonth', base.hoaPerMonth),
      credit: CreditBand.values.firstWhere((e) => e.name == j['credit'], orElse: () => base.credit),
      closingPct: d('closingPct', base.closingPct),
      moving: d('moving', base.moving),
      reserveMonths: (j['reserveMonths'] is num) ? (j['reserveMonths'] as num).toInt() : base.reserveMonths,
      income: d('income', base.income),
      monthlyDebts: d('monthlyDebts', base.monthlyDebts),
      firstTime: j['firstTime'] == true,
    );
  }
}

/// The lender limits people usually quote: housing payment as a share of income (front end) and all debts as a share (back end).
/// VA has no front-end limit.
class LenderLimits {
  final double? front;
  final double back;
  const LenderLimits(this.front, this.back);
}

LenderLimits limitsFor(LoanType loan) => switch (loan) {
      LoanType.conventional => const LenderLimits(28, 36),
      LoanType.fha => const LenderLimits(31, 43),
      LoanType.va => const LenderLimits(null, 41),
    };

/// The smallest down payment (percent) the loan type allows. Conventional is 3% for a first-time buyer, 5% otherwise.
double minDownPct(LoanType loan, {bool firstTime = false}) => switch (loan) {
      LoanType.va => 0,
      LoanType.fha => 3.5,
      LoanType.conventional => firstTime ? 3 : 5,
    };

const fhaUpfrontPremiumPct = 1.75;
const fhaAnnualPremiumPct = 0.55;
const earnestMoneyPct = 1.5;

/// The VA funding fee for a first-time use, by down payment.
double vaFundingFeePct(double downPct) => downPct < 5 ? 2.15 : (downPct < 10 ? 1.5 : 1.25);

/// Annual PMI as a percent of the loan, by loan-to-value band, before the credit adjustment. Applies above 80% LTV.
double pmiBasePct(double ltv) => ltv > 95 ? 1.10 : (ltv > 90 ? 0.85 : (ltv > 85 ? 0.55 : 0.30));

/// The standard amortization payment: loan × r(1+r)^n ÷ ((1+r)^n − 1), with r the monthly rate and n the number of payments.
double monthlyPayment(double loan, double annualRatePct, int termYears) {
  final n = termYears * 12;
  final r = annualRatePct / 1200.0;
  if (loan <= 0) return 0;
  if (r == 0) return loan / n;
  final growth = math.pow(1 + r, n).toDouble();
  return loan * (r * growth) / (growth - 1);
}

class HomeResult {
  final double down;
  final double baseLoan;
  final double fee;
  final String feeLabel;
  final double loan;
  final double principalAndInterest;
  final double ltv;
  final double mortgageInsurance;
  final String mortgageInsuranceLabel;
  final double tax;
  final double insurance;
  final double hoa;
  final double housing;
  final double frontPct;
  final double backPct;
  final LenderLimits limits;
  final Verdict verdict;
  final double closing;
  final double reserves;
  final double cashNeeded;
  final double earnest;

  const HomeResult({
    required this.down,
    required this.baseLoan,
    required this.fee,
    required this.feeLabel,
    required this.loan,
    required this.principalAndInterest,
    required this.ltv,
    required this.mortgageInsurance,
    required this.mortgageInsuranceLabel,
    required this.tax,
    required this.insurance,
    required this.hoa,
    required this.housing,
    required this.frontPct,
    required this.backPct,
    required this.limits,
    required this.verdict,
    required this.closing,
    required this.reserves,
    required this.cashNeeded,
    required this.earnest,
  });

  /// True when income was entered, so the fit against lender limits means something.
  bool get hasFit => frontPct.isFinite && backPct.isFinite;
}

/// Works out the payment, the fit against lender limits and the cash needed. Requires a positive price.
HomeResult calcHome(HomeInputs s) {
  assert(s.price > 0, 'calcHome needs a price');
  final down = s.price * s.downPct / 100;
  final base = s.price - down;
  var fee = 0.0;
  var feeLabel = '';
  if (s.loan == LoanType.fha) {
    fee = base * fhaUpfrontPremiumPct / 100;
    feeLabel = 'Upfront FHA premium, added to the loan';
  } else if (s.loan == LoanType.va) {
    final pct = vaFundingFeePct(s.downPct);
    fee = base * pct / 100;
    feeLabel = 'VA funding fee ($pct%), added to the loan';
  }
  final loan = base + fee;
  final pi = monthlyPayment(loan, s.ratePct, s.termYears);
  final ltv = base / s.price * 100;

  var mi = 0.0;
  var miLabel = 'Mortgage insurance';
  if (s.loan == LoanType.conventional && ltv > 80) {
    mi = base * pmiBasePct(ltv) * s.credit.pmiMultiplier / 100 / 12;
    miLabel = 'PMI';
  } else if (s.loan == LoanType.fha) {
    mi = base * fhaAnnualPremiumPct / 100 / 12;
    miLabel = 'FHA premium';
  }

  final tax = s.price * s.taxPct / 100 / 12;
  final ins = s.insurancePerYear / 12;
  final hoa = s.hoaPerMonth;
  final housing = pi + tax + ins + hoa + mi;

  final monthlyIncome = s.income / 12;
  final front = monthlyIncome > 0 ? housing / monthlyIncome * 100 : double.infinity;
  final back = monthlyIncome > 0 ? (housing + s.monthlyDebts) / monthlyIncome * 100 : double.infinity;
  final lim = limitsFor(s.loan);
  final frontOk = lim.front == null || front <= lim.front!;
  final frontNear = lim.front == null || front <= lim.front! + 5;
  final verdict = (frontOk && back <= lim.back)
      ? Verdict.ok
      : (frontNear && back <= lim.back + 7)
          ? Verdict.stretch
          : Verdict.over;

  final closing = s.price * s.closingPct / 100;
  final reserves = housing * s.reserveMonths;
  return HomeResult(
    down: down,
    baseLoan: base,
    fee: fee,
    feeLabel: feeLabel,
    loan: loan,
    principalAndInterest: pi,
    ltv: ltv,
    mortgageInsurance: mi,
    mortgageInsuranceLabel: miLabel,
    tax: tax,
    insurance: ins,
    hoa: hoa,
    housing: housing,
    frontPct: front,
    backPct: back,
    limits: lim,
    verdict: verdict,
    closing: closing,
    reserves: reserves,
    cashNeeded: down + closing + s.moving + reserves,
    earnest: s.price * earnestMoneyPct / 100,
  );
}

class YearPoint {
  final int year;
  final double balance;
  final double interestToDate;
  const YearPoint(this.year, this.balance, this.interestToDate);
}

class Amortization {
  final int months;
  final double totalInterest;
  final List<YearPoint> years; // starts with year 0 (the loan itself)
  final int? pmiEndMonth;
  const Amortization(this.months, this.totalInterest, this.years, this.pmiEndMonth);
}

/// Pays the loan down month by month, with [extra] added to each payment. `pmiEndMonth` is the month the balance first reaches 78% of
/// the price (when PMI is removed automatically), or null if it never starts above that.
Amortization amortize(double loan, double annualRatePct, int termYears, {double extra = 0, double price = 0}) {
  final n = termYears * 12;
  final r = annualRatePct / 1200.0;
  final payment = monthlyPayment(loan, annualRatePct, termYears);
  var balance = loan;
  var interest = 0.0;
  var month = 0;
  int? pmiEnd;
  final years = <YearPoint>[YearPoint(0, loan, 0)];
  while (balance > 0.005 && month < n + 600) {
    month++;
    final interestThisMonth = balance * r;
    var principal = payment - interestThisMonth + extra;
    if (principal > balance) principal = balance;
    balance -= principal;
    interest += interestThisMonth;
    if (pmiEnd == null && price > 0 && balance <= 0.78 * price) pmiEnd = month;
    if (month % 12 == 0) years.add(YearPoint(month ~/ 12, balance, interest));
  }
  if (month % 12 != 0) years.add(YearPoint((month / 12).ceil(), balance, interest));
  return Amortization(month, interest, years, pmiEnd);
}

/// The highest price whose total monthly payment stays at or under [cap], with a fixed amount down. Bisection: the payment rises with
/// the price, so there is exactly one crossing.
double maxPriceFor(HomeInputs template, double cap, double downAmount) {
  var lo = downAmount;
  var hi = 3e6;
  for (var i = 0; i < 50; i++) {
    final mid = (lo + hi) / 2;
    final t = template.copyWith(price: mid, downPct: downAmount / mid * 100);
    if (calcHome(t).housing > cap) {
      hi = mid;
    } else {
      lo = mid;
    }
  }
  return lo;
}

class AffordLevel {
  final String name;
  final double price;
  final double payment;
  final double downPct;
  const AffordLevel(this.name, this.price, this.payment, this.downPct);
}

/// The price range that fits income and debts: Comfortable keeps the payment at 85% of the usual lender limit, Standard at the limit
/// and Stretch 15% past it. Returns an empty list without income.
List<AffordLevel> affordLevels(HomeInputs s, double downSaved) {
  if (s.income <= 0) return const [];
  final monthlyIncome = s.income / 12;
  final lim = limitsFor(s.loan);
  final levels = <AffordLevel>[];
  for (final (name, k) in const [('Comfortable', 0.85), ('Standard', 1.0), ('Stretch', 1.15)]) {
    final capFront = lim.front == null ? double.infinity : monthlyIncome * lim.front! / 100 * k;
    final capBack = monthlyIncome * lim.back / 100 * k - s.monthlyDebts;
    final cap = math.min(capFront, capBack);
    if (cap <= 0) {
      levels.add(AffordLevel(name, 0, 0, 0));
      continue;
    }
    final price = maxPriceFor(s, cap, downSaved);
    levels.add(AffordLevel(name, price, cap, price > 0 ? downSaved / price * 100 : 0));
  }
  return levels;
}
