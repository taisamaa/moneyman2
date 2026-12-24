/// The result cards of the Home planner (v0.11.0). Each takes the planner's inputs and the maths result and draws them: no state, no network.
library;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:frontend/core/money.dart';
import 'package:frontend/core/mortgage_math.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/app_badge.dart';
import 'package:frontend/widgets/app_card.dart';
import 'package:frontend/widgets/goal/goal_progress.dart';

String _pctText(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2).replaceFirst(RegExp(r'0$'), '');

TextStyle get _labelStyle => TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: AppTheme.textFaint);

/// A titled card in the planner's result column.
class PlannerSection extends StatelessWidget {
  final String title;
  final Widget child;
  const PlannerSection({super.key, required this.title, required this.child});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AppCard(
        radius: 20,
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: _labelStyle),
            const SizedBox(height: 12),
            child,
          ],
        ),
      ),
    );
  }
}

/// A short note that sits under a card: used for "Estimates only".
class PlannerFinePrint extends StatelessWidget {
  final String text;
  const PlannerFinePrint(this.text, {super.key});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
        child: Text(text, textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: AppTheme.textFaint, height: 1.5)),
      );
}

// ── Monthly payment ─────────────────────────────────────────────────────────

class PaymentHero extends StatelessWidget {
  final HomeInputs inputs;
  final HomeResult? result;
  const PaymentHero({super.key, required this.inputs, required this.result});

  @override
  Widget build(BuildContext context) {
    final r = result;
    final parts = r == null
        ? const <(String, double, Color)>[]
        : [
            ('Loan repayment', r.principalAndInterest, AppTheme.p.goalBrand),
            ('Property tax', r.tax, AppTheme.p.goalGreen),
            ('Insurance', r.insurance, AppTheme.p.goalAmber),
            if (r.hoa > 0) ('HOA', r.hoa, AppTheme.p.goalCyan),
            if (r.mortgageInsurance > 0) (r.mortgageInsuranceLabel, r.mortgageInsurance, AppTheme.p.goalPink),
          ];
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.fg.withValues(alpha: 0.07)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Estimated monthly payment', style: _labelStyle),
          const SizedBox(height: 8),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text.rich(TextSpan(children: [
              TextSpan(text: r == null ? '—' : usd(r.housing), style: const TextStyle(fontSize: 36, fontWeight: FontWeight.w600)),
              TextSpan(text: '  a month', style: TextStyle(fontSize: 14, color: AppTheme.textMuted)),
            ])),
          ),
          const SizedBox(height: 2),
          Text(
            r == null
                ? (inputs.price <= 0 ? 'Enter a home price below to see your payment.' : 'Enter an interest rate below to see your payment.')
                : '${inputs.termYears}-year fixed · ${_pctText(inputs.ratePct)}% · ${usd(r.loan)} loan${r.fee > 0 ? ' (includes ${usd(r.fee)} fee)' : ''}',
            style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
          ),
          const SizedBox(height: 16),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: SizedBox(
              height: 8,
              child: Row(
                children: parts.isEmpty
                    ? [Expanded(child: Container(color: AppTheme.surfaceHigher))]
                    : [for (final p in parts) Expanded(flex: (p.$2 * 100).round().clamp(1, 1 << 30), child: Container(margin: const EdgeInsets.only(right: 2), color: p.$3))],
              ),
            ),
          ),
          if (parts.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(spacing: 12, runSpacing: 8, children: [
              for (final p in parts)
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Container(width: 7, height: 7, decoration: BoxDecoration(color: p.$3, shape: BoxShape.circle)),
                  const SizedBox(width: 8),
                  Text('${p.$1} ', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
                  Text(usd(p.$2), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
                ]),
            ]),
          ],
        ],
      ),
    );
  }
}

// ── Can you afford it ───────────────────────────────────────────────────────

class FitCard extends StatelessWidget {
  final HomeInputs inputs;
  final HomeResult result;
  const FitCard({super.key, required this.inputs, required this.result});

  @override
  Widget build(BuildContext context) {
    final r = result;
    return PlannerSection(
      title: 'Can you afford it?',
      child: !r.hasFit
          ? _callout(AppTheme.brand, Icons.flag_outlined, 'Add your income before tax below to see how this payment fits. Tap Prefill to start from your ledger.')
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    _verdictBadge(r.verdict),
                    Flexible(child: Text('on ${usd(inputs.income)} a year, before tax', overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: AppTheme.textMuted))),
                  ],
                ),
                if (r.limits.front != null) _Meter(key: const ValueKey('meter-front'), label: 'Housing payment, share of income', value: r.frontPct, limit: r.limits.front!),
                _Meter(key: const ValueKey('meter-back'), label: 'Housing plus other debts, share of income', value: r.backPct, limit: r.limits.back),
                const SizedBox(height: 4),
                _verdictCallout(r.verdict, inputs.loan),
              ],
            ),
    );
  }

  static Widget _callout(Color color, IconData icon, String text) => Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.09), borderRadius: BorderRadius.circular(12), border: Border.all(color: color.withValues(alpha: 0.28))),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 14, height: 1.45))),
        ]),
      );

  static Widget _verdictBadge(Verdict v) {
    final (label, color) = switch (v) {
      Verdict.ok => ('Comfortable fit', AppTheme.green),
      Verdict.stretch => ('A stretch', AppTheme.amber),
      Verdict.over => ('Over the usual limit', AppTheme.red),
    };
    return AppBadge(label: label, color: color);
  }

  static Widget _verdictCallout(Verdict v, LoanType loan) {
    final name = switch (loan) { LoanType.conventional => 'conventional', LoanType.fha => 'FHA', LoanType.va => 'VA' };
    final (color, text) = switch (v) {
      Verdict.ok => (AppTheme.green, 'This payment sits inside the usual lender limits for a $name loan.'),
      Verdict.stretch => (AppTheme.amber, 'A lender may approve this, but it leaves little room. Try a lower price or a larger down payment.'),
      Verdict.over => (AppTheme.red, 'Most lenders would not approve this. Lower the price, add down payment, or pay off debt first.'),
    };
    return _callout(color, Icons.flag_outlined, text);
  }
}

/// A share-of-income bar with a marker at the usual lender limit.
class _Meter extends StatelessWidget {
  final String label;
  final double value;
  final double limit;
  const _Meter({super.key, required this.label, required this.value, required this.limit});

  @override
  Widget build(BuildContext context) {
    final max = limit * 1.4 < 60 ? 60.0 : limit * 1.4;
    final over = value > limit;
    return Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(child: Text(label, style: const TextStyle(fontSize: 14))),
              Text('${value.toStringAsFixed(1)}%', style: TextStyle(fontWeight: FontWeight.w600, color: over ? AppTheme.amber : AppTheme.text)),
            ],
          ),
          const SizedBox(height: 8),
          GoalProgressBar(progress: (value / max * 100).clamp(0, 100), expected: limit / max * 100, color: over ? AppTheme.amber : AppTheme.brandLight),
          Text('Typical limit ${_pctText(limit)}%', style: TextStyle(fontSize: 12, color: AppTheme.textFaint)),
        ],
      ),
    );
  }
}

// ── Cash you need ───────────────────────────────────────────────────────────

class CashCard extends StatelessWidget {
  final HomeInputs inputs;
  final HomeResult result;

  /// The goal being saved toward the home (null when none is chosen).
  final String? goalName;
  final double? saved;
  final double? monthlyIntoGoal;
  final DateTime now;
  final double? goalTarget;
  final VoidCallback? onSetGoal;

  const CashCard({
    super.key,
    required this.inputs,
    required this.result,
    required this.now,
    this.goalName,
    this.saved,
    this.monthlyIntoGoal,
    this.goalTarget,
    this.onSetGoal,
  });

  Widget _row(String label, String? detail, String value, {bool bold = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(label, style: TextStyle(fontSize: bold ? 16 : 14, fontWeight: bold ? FontWeight.w600 : FontWeight.w400)),
                if (detail != null) Text(detail, style: TextStyle(fontSize: 12, color: AppTheme.textFaint, height: 1.3)),
              ]),
            ),
            const SizedBox(width: 8),
            Text(value, style: TextStyle(fontSize: bold ? 16 : 14, fontWeight: bold ? FontWeight.w600 : FontWeight.w500)),
          ],
        ),
      );

  /// The goal target a "Set my goal" button would use: what is needed, rounded up to the next $1,000.
  static double roundedTarget(double need) => (need / 1000).ceil() * 1000.0;

  @override
  Widget build(BuildContext context) {
    final r = result;
    final need = r.cashNeeded;
    final have = saved ?? 0;
    final gap = (need - have).clamp(0, double.infinity);
    final months = (monthlyIntoGoal != null && monthlyIntoGoal! > 0 && gap > 0) ? (gap / monthlyIntoGoal!).ceil() : null;
    final when = months == null ? null : DateTime(now.year, now.month + months, now.day);
    final target = roundedTarget(need);
    final synced = goalTarget != null && goalTarget == target;
    return PlannerSection(
      title: 'Cash you need',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _row('Down payment', '${_pctText(inputs.downPct)}% of the price', usd(r.down)),
          _row('Closing costs', '${_pctText(inputs.closingPct)}% of the price: lender, title, appraisal, prepaid items', usd(r.closing)),
          _row('Moving and setup', null, usd(inputs.moving)),
          _row('Safety cushion', '${inputs.reserveMonths} months of this payment, kept after closing', usd(r.reserves)),
          const Divider(height: 12),
          _row('Total cash needed', null, usd(need), bold: true),
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              'Earnest money (about ${usd(r.earnest)}, 1.5%) is paid when your offer is accepted and counts toward your down payment and closing costs, so it is not an extra cost.',
              style: TextStyle(fontSize: 12, color: AppTheme.textFaint, height: 1.45),
            ),
          ),
          if (goalName != null) ...[
            const Divider(height: 28),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Flexible(child: Text(goalName!, maxLines: 1, overflow: TextOverflow.ellipsis, style: _labelStyle)),
                Text('${usd(have)} saved', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
              ],
            ),
            const SizedBox(height: 8),
            GoalProgressBar(progress: need <= 0 ? 100 : (have / need * 100).clamp(0, 100), color: AppTheme.brandLight),
            const SizedBox(height: 8),
            Text(
              gap <= 0
                  ? 'You already have enough saved for this plan.'
                  : months == null
                      ? 'You still need ${usd(gap)}. Add income sources to this goal to see how long it would take.'
                      : 'You still need ${usd(gap)}. At about ${usd(monthlyIntoGoal!)} a month going into this goal, you get there in about $months month${months == 1 ? '' : 's'} (${monthYear(when!)}).',
              key: const ValueKey('cash-plan'),
              style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.45),
            ),
            if (onSetGoal != null) ...[
              const SizedBox(height: 12),
              FilledButton(
                key: const ValueKey('set-goal'),
                onPressed: synced ? null : onSetGoal,
                style: synced ? FilledButton.styleFrom(backgroundColor: AppTheme.green.withValues(alpha: 0.18), foregroundColor: AppTheme.green, disabledBackgroundColor: AppTheme.green.withValues(alpha: 0.15), disabledForegroundColor: AppTheme.green) : null,
                child: Text(synced ? 'Goal target is ${usd(target)}' : 'Set my goal target to ${usd(target)}'),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

// ── Over the life of the loan ───────────────────────────────────────────────

class LoanCard extends StatelessWidget {
  final HomeInputs inputs;
  final HomeResult result;
  final double extra;
  final ValueChanged<double> onExtra;
  final VoidCallback onSchedule;
  final DateTime now;

  const LoanCard({super.key, required this.inputs, required this.result, required this.extra, required this.onExtra, required this.onSchedule, required this.now});

  static const extras = [0.0, 100.0, 200.0, 500.0];

  @override
  Widget build(BuildContext context) {
    final r = result;
    final a = amortize(r.loan, inputs.ratePct, inputs.termYears, extra: extra, price: inputs.price);
    final a0 = extra > 0 ? amortize(r.loan, inputs.ratePct, inputs.termYears, price: inputs.price) : a;
    final payoff = DateTime(now.year, now.month + a.months, now.day);
    final sooner = a0.months - a.months;
    final pmiEnd = inputs.loan == LoanType.conventional && r.ltv > 80 && a.pmiEndMonth != null ? DateTime(now.year, now.month + a.pmiEndMonth!, now.day) : null;
    return PlannerSection(
      title: 'Over the life of the loan',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(height: 160, child: _LoanChart(amortization: a)),
          const SizedBox(height: 8),
          Row(children: [
            _LegendLine(color: AppTheme.p.goalBrand, label: 'Loan balance'),
            SizedBox(width: 12),
            _LegendLine(color: AppTheme.p.goalPink, label: 'Interest paid so far'),
          ]),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: _Stat(label: 'Total interest', value: usd(a.totalInterest), hint: extra > 0 ? 'saves ${usd(a0.totalInterest - a.totalInterest)}' : 'over ${(a.months / 12).round()} years')),
            const SizedBox(width: 8),
            Expanded(
              child: _Stat(
                label: 'Paid off',
                value: monthYear(payoff),
                hint: extra > 0 ? '${sooner >= 12 ? '${sooner ~/ 12} yr ' : ''}${sooner % 12} mo sooner' : '${inputs.termYears}-year term',
              ),
            ),
          ]),
          if (pmiEnd != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: FitCard._callout(AppTheme.brand, Icons.check_rounded, 'PMI drops off around ${monthYear(pmiEnd)}, when your balance reaches 78% of the price. You can ask to remove it at 80%.'),
            )
          else if (inputs.loan == LoanType.fha)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: _FhaNote(),
            ),
          const SizedBox(height: 16),
          Text('Pay extra each month', style: _labelStyle),
          const SizedBox(height: 8),
          SegmentedButton<double>(
            key: const ValueKey('extra-seg'),
            segments: [for (final e in extras) ButtonSegment(value: e, label: Text(e == 0 ? 'None' : '+\$${e.toInt()}'))],
            selected: {extra},
            showSelectedIcon: false,
            onSelectionChanged: (s) => onExtra(s.first),
          ),
          const SizedBox(height: 12),
          OutlinedButton(key: const ValueKey('schedule-button'), onPressed: onSchedule, child: const Text('See the year-by-year schedule')),
        ],
      ),
    );
  }
}

class _FhaNote extends StatelessWidget {
  const _FhaNote();
  @override
  Widget build(BuildContext context) =>
      FitCard._callout(AppTheme.amber, Icons.flag_outlined, 'FHA premiums usually last the life of the loan unless you put 10% or more down. Refinancing can remove them.');
}

class _Stat extends StatelessWidget {
  final String label;
  final String value;
  final String hint;
  const _Stat({required this.label, required this.value, required this.hint});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: AppTheme.surfaceHigh, borderRadius: BorderRadius.circular(12)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: AppTheme.textFaint)),
          const SizedBox(height: 4),
          FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(value, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600))),
          Text(hint, style: TextStyle(fontSize: 12, color: AppTheme.textFaint)),
        ]),
      );
}

class _LegendLine extends StatelessWidget {
  final Color color;
  final String label;
  const _LegendLine({required this.color, required this.label});
  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 14, height: 2, color: color),
        const SizedBox(width: 8),
        Text(label, style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
      ]);
}

class _LoanChart extends StatelessWidget {
  final Amortization amortization;
  const _LoanChart({required this.amortization});

  @override
  Widget build(BuildContext context) {
    final years = amortization.years;
    final balance = [for (final p in years) FlSpot(p.year.toDouble(), p.balance)];
    final interest = [for (final p in years) FlSpot(p.year.toDouble(), p.interestToDate)];
    final maxY = [years.first.balance, years.last.interestToDate].reduce((a, b) => a > b ? a : b) * 1.05;
    final maxX = years.last.year.toDouble();
    return LineChart(
      LineChartData(
        minX: 0,
        maxX: maxX <= 0 ? 1 : maxX,
        minY: 0,
        maxY: maxY <= 0 ? 1 : maxY,
        gridData: FlGridData(drawVerticalLine: false, horizontalInterval: maxY / 3 <= 0 ? 1 : maxY / 3, getDrawingHorizontalLine: (_) => FlLine(color: AppTheme.fg.withValues(alpha: 0.06), strokeWidth: 1)),
        borderData: FlBorderData(show: false),
        titlesData: FlTitlesData(
          topTitles: const AxisTitles(),
          rightTitles: const AxisTitles(),
          leftTitles: const AxisTitles(),
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 22,
              interval: (maxX / 4).clamp(1, double.infinity),
              getTitlesWidget: (v, meta) => Padding(padding: const EdgeInsets.only(top: 8), child: Text(v == 0 ? 'Now' : 'Yr ${v.round()}', style: TextStyle(fontSize: 11, color: AppTheme.textFaint))),
            ),
          ),
        ),
        lineTouchData: LineTouchData(
          touchTooltipData: LineTouchTooltipData(
            getTooltipColor: (_) => AppTheme.surfaceHigher,
            getTooltipItems: (items) => [for (final it in items) LineTooltipItem(usd(it.y), TextStyle(color: it.bar.color, fontWeight: FontWeight.w600))],
          ),
        ),
        lineBarsData: [
          LineChartBarData(
            spots: balance,
            color: AppTheme.p.goalBrand,
            barWidth: 2.5,
            dotData: const FlDotData(show: false),
            belowBarData: BarAreaData(show: true, gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [AppTheme.p.goalBrand.withValues(alpha: 0.3), AppTheme.p.goalBrand.withValues(alpha: 0)])),
          ),
          LineChartBarData(spots: interest, color: AppTheme.p.goalPink, barWidth: 2.2, dotData: const FlDotData(show: false)),
        ],
      ),
    );
  }
}

// ── What if ─────────────────────────────────────────────────────────────────

/// One "what if" tile: the change in the monthly payment if a single input moved.
class WhatIfOption {
  final String label;
  final double delta;
  final HomeInputs inputs;
  const WhatIfOption(this.label, this.delta, this.inputs);
}

List<WhatIfOption> whatIfOptions(HomeInputs inputs, double currentPayment) {
  final lowerRate = inputs.copyWith(ratePct: (inputs.ratePct - 0.5).clamp(0.5, 20));
  final cheaper = inputs.copyWith(price: (inputs.price - 10000).clamp(10000, double.infinity));
  final moreDown = inputs.copyWith(downPct: (inputs.downPct + 5).clamp(0, 50));
  return [
    WhatIfOption('Rate −0.5%', calcHome(lowerRate).housing - currentPayment, lowerRate),
    WhatIfOption('Price −\$10k', calcHome(cheaper).housing - currentPayment, cheaper),
    WhatIfOption('Down +5%', calcHome(moreDown).housing - currentPayment, moreDown),
  ];
}

class WhatIfCard extends StatelessWidget {
  final HomeInputs inputs;
  final HomeResult result;
  final ValueChanged<HomeInputs> onApply;
  const WhatIfCard({super.key, required this.inputs, required this.result, required this.onApply});

  @override
  Widget build(BuildContext context) {
    final options = whatIfOptions(inputs, result.housing);
    return PlannerSection(
      title: 'What if',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              for (var i = 0; i < options.length; i++) ...[
                if (i > 0) const SizedBox(width: 8),
                Expanded(
                  child: InkWell(
                    key: ValueKey('whatif-$i'),
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => onApply(options[i].inputs),
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(color: AppTheme.surfaceHigh, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppTheme.fg.withValues(alpha: 0.1))),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(options[i].label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
                        const SizedBox(height: 8),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text('${options[i].delta < 0 ? '−' : '+'}${usd(options[i].delta.abs())}', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: options[i].delta < 0 ? AppTheme.green : AppTheme.red)),
                        ),
                        Text('a month', style: TextStyle(fontSize: 11, color: AppTheme.textFaint)),
                      ]),
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          Text('Tap one to try it. Each card shows how your monthly payment would change.', style: TextStyle(fontSize: 12, color: AppTheme.textFaint, height: 1.4)),
        ],
      ),
    );
  }
}

// ── First-time buyers ───────────────────────────────────────────────────────

class FirstTimeCard extends StatelessWidget {
  const FirstTimeCard({super.key});

  Widget _row(String title, String detail) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: const TextStyle(fontWeight: FontWeight.w500)),
          Text(detail, style: TextStyle(fontSize: 12, color: AppTheme.textMuted, height: 1.4)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    return PlannerSection(
      title: 'First-time buyer options',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _row('FHA loan', '3.5% down. Credit score minimums apply. Adds mortgage insurance.'),
          _row('Low-down conventional', '3% down for eligible first-time buyers. PMI until about 20% equity.'),
          _row('VA or USDA', '0% down if you qualify by service, or by a rural area and income.'),
          _row('Down payment help', 'Many state and local agencies offer grants or low-cost second loans. Income and price limits apply, and some require a buyer course.'),
          const SizedBox(height: 4),
          Text('Eligibility depends on your state and lender. Ask your lender which programs you qualify for.', style: TextStyle(fontSize: 12, color: AppTheme.textFaint, height: 1.4)),
        ],
      ),
    );
  }
}

// ── What can I afford ───────────────────────────────────────────────────────

class AffordCard extends StatelessWidget {
  final List<AffordLevel> levels;
  final ValueChanged<AffordLevel> onPlan;
  const AffordCard({super.key, required this.levels, required this.onPlan});

  static Color _color(String name) => switch (name) { 'Comfortable' => AppTheme.green, 'Standard' => AppTheme.brandLight, _ => AppTheme.amber };

  static double roundedPrice(double p) => (p / 1000).round() * 1000.0;

  @override
  Widget build(BuildContext context) {
    return PlannerSection(
      title: 'You could afford',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < levels.length; i++) ...[
            if (i > 0) const Divider(height: 22),
            Row(
              children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(levels[i].price <= 0 ? '—' : usd(roundedPrice(levels[i].price)), style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: _color(levels[i].name))),
                    Text(
                      levels[i].price <= 0 ? '${levels[i].name} · your debts leave no room' : '${levels[i].name} · about ${usd(levels[i].payment)} a month · ${levels[i].downPct.toStringAsFixed(0)}% down',
                      style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                    ),
                  ]),
                ),
                if (levels[i].price > 0)
                  OutlinedButton(
                    key: ValueKey('plan-${levels[i].name}'),
                    onPressed: () => onPlan(levels[i]),
                    style: OutlinedButton.styleFrom(minimumSize: const Size(0, 34), padding: const EdgeInsets.symmetric(horizontal: 12), textStyle: const TextStyle(fontSize: 12)),
                    child: const Text('Plan this'),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          Text(
            'Comfortable keeps your payment at 85% of the usual lender limit, Standard uses the limit, and Stretch goes 15% past it. The price is worked out so the full payment (loan, tax, insurance and mortgage insurance) fits after your other debts.',
            style: TextStyle(fontSize: 12, color: AppTheme.textFaint, height: 1.45),
          ),
        ],
      ),
    );
  }
}
