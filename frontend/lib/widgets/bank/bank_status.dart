import 'package:flutter/material.dart';
import 'package:frontend/core/bank_health.dart';
import 'package:frontend/core/theme.dart';

/// One colour and icon per health state, used everywhere a bank's state is shown, so it always reads the same.
Color bankHealthColor(BankHealth h) => switch (h) {
      BankHealth.healthy => AppTheme.green,
      BankHealth.delayed => AppTheme.brandLight, // calm: the app is handling it
      BankHealth.needsLogin || BankHealth.expiring => AppTheme.amber,
      BankHealth.revoked || BankHealth.config => AppTheme.red,
      BankHealth.disconnected => AppTheme.textFaint,
    };

IconData bankHealthIcon(BankHealth h) => switch (h) {
      BankHealth.healthy => Icons.check_circle_rounded,
      BankHealth.delayed => Icons.schedule_rounded,
      BankHealth.needsLogin => Icons.lock_reset_rounded,
      BankHealth.expiring => Icons.hourglass_bottom_rounded,
      BankHealth.revoked => Icons.link_off_rounded,
      BankHealth.config => Icons.settings_suggest_rounded,
      BankHealth.disconnected => Icons.link_off_rounded,
    };

String bankHealthLabel(BankHealth h) => switch (h) {
      BankHealth.healthy => 'Connected',
      BankHealth.delayed => 'Retrying',
      BankHealth.needsLogin => 'Sign in',
      BankHealth.expiring => 'Expiring',
      BankHealth.revoked => 'Removed',
      BankHealth.config => 'Setup',
      BankHealth.disconnected => 'Disconnected',
    };

/// A small coloured pill with the state's icon and one word.
class BankStatusChip extends StatelessWidget {
  final BankHealth health;
  const BankStatusChip({super.key, required this.health});

  @override
  Widget build(BuildContext context) {
    final c = bankHealthColor(health);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.withValues(alpha: 0.4)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(bankHealthIcon(health), size: 12, color: c),
        const SizedBox(width: 4),
        Text(bankHealthLabel(health), style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: c)),
      ]),
    );
  }
}
