/// How a goal (bucket) looks: its colour and icon from the keys the server stores, and the label and colour for each pace status.
library;

import 'package:flutter/material.dart';
import 'package:frontend/core/theme.dart';

/// The colour keys a goal can be given (the server stores the key); the colours themselves come from the theme.
const List<String> kGoalColorKeys = ['brand', 'green', 'amber', 'pink', 'cyan', 'violet'];

/// A goal colour by key for the theme on screen, or null for an unknown key.
Color? goalColorForKey(String? key) => AppTheme.goalColor(key);

const Map<String, IconData> kGoalIcons = {
  'shield': Icons.shield_outlined,
  'plane': Icons.flight_takeoff_rounded,
  'home': Icons.home_outlined,
  'laptop': Icons.laptop_mac_rounded,
  'wrench': Icons.build_outlined,
  'gift': Icons.card_giftcard_rounded,
};

/// The colour a goal is drawn in: its chosen one, else a stable pick by position so goals without a colour still differ.
Color goalColor(Map<String, dynamic> bucket, int index) {
  final key = bucket['color'] as String?;
  return goalColorForKey(key) ?? goalColorForKey(kGoalColorKeys[index % kGoalColorKeys.length])!;
}

IconData goalIcon(Map<String, dynamic> bucket) => kGoalIcons[bucket['icon']] ?? Icons.savings_outlined;

class PaceStyle {
  final String label;
  final Color color;
  const PaceStyle(this.label, this.color);
}

/// Label and colour for the pace status the server reports (services/goal_service.py).
PaceStyle paceStyle(String? pace) => switch (pace) {
      'ahead' => PaceStyle('Ahead', AppTheme.green),
      'on_track' => PaceStyle('On track', AppTheme.green),
      'behind' => PaceStyle('Behind', AppTheme.amber),
      'past_due' => PaceStyle('Past due', AppTheme.red),
      'complete' => PaceStyle('Complete', AppTheme.brandLight),
      'no_date' => PaceStyle('No date', AppTheme.textMuted),
      _ => PaceStyle('', AppTheme.textMuted),
    };

/// True when the goal has a target worth showing progress for.
bool hasTarget(Map<String, dynamic> bucket) => ((bucket['target_amount'] as num?) ?? 0) > 0;
