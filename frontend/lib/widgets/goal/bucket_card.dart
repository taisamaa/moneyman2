import 'package:flutter/material.dart';
import 'package:frontend/core/goal_style.dart';
import 'package:frontend/core/money.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/widgets/app_badge.dart';
import 'package:frontend/widgets/app_card.dart';
import 'package:frontend/widgets/donut_ring.dart';
import 'package:frontend/widgets/goal/goal_progress.dart';

/// A bucket in the Buckets list. A plain bucket looks as it always did (balance, optional cap, allocation chips). A bucket with a
/// target adds its pace status, a progress bar with a "where you should be today" marker, and what is left to save.
class BucketGoalCard extends StatelessWidget {
  final Map<String, dynamic> bucket;
  final Color color;

  /// Formats the balance (the Dashboard shows cents).
  final String Function(double) fmt;
  final VoidCallback onTap;

  const BucketGoalCard({super.key, required this.bucket, required this.color, required this.fmt, required this.onTap});

  static String _date(DateTime d) => monthYear(d);

  @override
  Widget build(BuildContext context) {
    final name = bucket['name'] as String;
    final balance = (bucket['balance'] as num?)?.toDouble() ?? 0.0;
    final maxLimit = (bucket['max_limit'] as num?)?.toDouble();
    final isSplit = bucket['is_split_routing'] == true;
    final status = (bucket['status'] as String?) ?? 'active';
    final allocations = bucket['allocations'] as List<dynamic>? ?? [];
    final hasCap = maxLimit != null && maxLimit > 0;
    final atCap = hasCap && balance >= maxLimit;
    final goal = hasTarget(bucket);
    final pace = bucket['pace'] as Map<String, dynamic>? ?? const {};
    final paceName = pace['pace'] as String?;
    final target = (bucket['target_amount'] as num?)?.toDouble() ?? 0;
    final targetDate = DateTime.tryParse(bucket['target_date'] as String? ?? '');
    final remaining = (pace['remaining'] as num?)?.toDouble();
    final sourceCount = allocations.length;
    final dimmed = status != 'active';

    return Opacity(
      opacity: dimmed ? 0.7 : 1,
      child: AppCard(
        onTap: onTap,
        radius: 20,
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                width: 3.5,
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: const BorderRadius.only(topLeft: Radius.circular(16), bottomLeft: Radius.circular(16)),
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          if (bucket['icon'] != null) ...[
                            Container(
                              width: 30,
                              height: 30,
                              decoration: BoxDecoration(color: color.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(8)),
                              child: Icon(goalIcon(bucket), size: 16, color: color),
                            ),
                            const SizedBox(width: 8),
                          ],
                          Expanded(
                            child: Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontWeight: FontWeight.w500, fontSize: 16, color: AppTheme.text),
                            ),
                          ),
                          if (status == 'archived') ...[
                            const SizedBox(width: 8),
                            AppBadge(label: 'Archived', color: AppTheme.textMuted),
                          ] else if (goal) ...[
                            const SizedBox(width: 8),
                            PaceBadge(pace: paceName),
                          ],
                          if (isSplit) ...[
                            const SizedBox(width: 8),
                            AppBadge(label: 'Split', color: color),
                          ],
                          const SizedBox(width: 4),
                          Icon(Icons.chevron_right_rounded, size: 18, color: AppTheme.fg.withValues(alpha: 0.24)),
                        ],
                      ),
                      const SizedBox(height: 8),
                      _body(
                        balance: balance,
                        goal: goal,
                        hasCap: hasCap,
                        atCap: atCap,
                        maxLimit: maxLimit,
                        target: target,
                        remaining: remaining,
                        targetDate: targetDate,
                        paceName: paceName,
                        status: status,
                        sourceCount: sourceCount,
                        pace: pace,
                      ),
                      if (allocations.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          children: allocations.map<Widget>((alloc) {
                            final pct = alloc['percentage'];
                            final fixed = alloc['fixed_amount'];
                            final amount = fixed != null ? '\$${(fixed as num).toStringAsFixed(fixed == fixed.roundToDouble() ? 0 : 2)}' : '$pct%';
                            final source = alloc['income_source_name'] as String?;
                            final start = DateTime.tryParse(alloc['start_date'] as String? ?? '');
                            final end = DateTime.tryParse(alloc['end_date'] as String? ?? '');
                            final range = (start != null || end != null) ? '  ${start == null ? 'Any' : _date(start)}→${end == null ? 'Any' : _date(end)}' : '';
                            return AppBadge.chip(label: '${source ?? alloc['account_name']}  $amount$range', color: color);
                          }).toList(),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The balance and, for a goal or a capped bucket, a ring: the share saved (a goal) or of the cap used, with a tick where a goal
  /// should be today. Plain buckets keep just the balance.
  Widget _body({
    required double balance,
    required bool goal,
    required bool hasCap,
    required bool atCap,
    required double? maxLimit,
    required double target,
    required double? remaining,
    required DateTime? targetDate,
    required String? paceName,
    required String status,
    required int sourceCount,
    required Map<String, dynamic> pace,
  }) {
    final amounts = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            fmt(balance),
            style: TextStyle(fontSize: 28, fontWeight: FontWeight.w600, color: balance < 0 ? AppTheme.red : AppTheme.text, height: 1.0),
          ),
        ),
        if (goal) ...[
          const SizedBox(height: 4),
          Text('of ${usd(target)}', style: TextStyle(fontSize: 14, color: AppTheme.textFaint)),
          const SizedBox(height: 8),
          Text(
            status == 'completed'
                ? 'Completed'
                : paceName == 'complete'
                    ? 'Target reached'
                    : '${usd(remaining ?? 0)} to go${targetDate == null ? '' : ' · by ${_date(targetDate)}'}',
            style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
          ),
          const SizedBox(height: 2),
          Text('$sourceCount source${sourceCount == 1 ? '' : 's'}', style: TextStyle(fontSize: 12, color: AppTheme.textFaint)),
          if (atCap && status == 'active')
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('Contributions paused at target',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.amber)),
            ),
        ] else if (hasCap) ...[
          const SizedBox(height: 4),
          Text('cap ${fmt(maxLimit!)}', style: TextStyle(fontSize: 14, color: AppTheme.textFaint)),
          if (atCap) ...[
            const SizedBox(height: 8),
            Text('Contributions paused', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.amber)),
          ],
        ],
      ],
    );
    if (!goal && !hasCap) return amounts;
    final pct = goal ? ((pace['progress_pct'] as num?)?.toDouble() ?? 0).clamp(0.0, 100.0) : (balance / maxLimit!).clamp(0.0, 1.0) * 100;
    final warn = !goal && atCap;
    final expected = goal ? expectedPct(bucket) : null;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        DonutRing(
          key: const ValueKey('goal-ring'),
          size: 76,
          thickness: 11,
          total: 100,
          segments: [DonutSegment(pct, warn ? AppTheme.amber : color)],
          marker: expected == null ? null : (expected / 100).clamp(0.0, 1.0),
          semanticsLabel: goal ? '${pct.round()} percent saved' : '${pct.round()} percent of the cap used',
          center: Text('${pct.round()}%', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: AppTheme.text)),
        ),
        const SizedBox(width: 12),
        Expanded(child: amounts),
      ],
    );
  }
}
