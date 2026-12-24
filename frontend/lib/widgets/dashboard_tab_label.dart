import 'package:flutter/material.dart';

/// The icon and text inside one of the Dashboard's Overview / Buckets / Accounts tabs. Each tab is a third of the screen, which
/// on a 360 px phone is too narrow for "Accounts  12" next to an icon, so the pair scales down instead of overflowing.
class DashboardTabLabel extends StatelessWidget {
  final IconData icon;
  final String text;
  const DashboardTabLabel({super.key, required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14),
          const SizedBox(width: 8),
          Text(text, maxLines: 1),
        ],
      ),
    );
  }
}
