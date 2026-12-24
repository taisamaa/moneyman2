import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';

/// One destination in [KindTabs].
class KindTabSpec {
  final String value;
  final String label;
  final Color accent;

  /// Shown as a Material 3 badge when > 0 (e.g. lines waiting for a decision).
  final int badge;
  const KindTabSpec({required this.value, required this.label, required this.accent, this.badge = 0});
}

/// The Expenses screen's view switcher (Spending / Income / Credits / HYSA / Uncategorized), as Material 3 **scrollable primary
/// tabs**: the M3 pattern for several peer views of one list, which — unlike a segmented control — doesn't squeeze five labels into
/// one row. The active tab is filled like every other tab control in the app; a count shows as an M3 [Badge].
class KindTabs extends StatefulWidget {
  final String kind;
  final List<KindTabSpec> tabs;
  final ValueChanged<String> onChanged;
  const KindTabs({super.key, required this.kind, required this.tabs, required this.onChanged});

  @override
  State<KindTabs> createState() => _KindTabsState();
}

class _KindTabsState extends State<KindTabs> with SingleTickerProviderStateMixin {
  late final TabController _controller;

  int _indexOf(String kind) {
    final i = widget.tabs.indexWhere((t) => t.value == kind);
    return i < 0 ? 0 : i;
  }

  @override
  void initState() {
    super.initState();
    _controller = TabController(length: widget.tabs.length, vsync: this, initialIndex: _indexOf(widget.kind));
  }

  @override
  void didUpdateWidget(covariant KindTabs old) {
    super.didUpdateWidget(old);
    final i = _indexOf(widget.kind);
    if (i != _controller.index) _controller.animateTo(i); // the screen changed the view itself
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TabBar(
      controller: _controller,
      isScrollable: true,
      tabAlignment: TabAlignment.start,
      padding: EdgeInsets.zero,
      labelPadding: const EdgeInsets.symmetric(horizontal: 12),
      indicatorPadding: const EdgeInsets.symmetric(vertical: 4),
      overlayColor: WidgetStateProperty.all(AppTheme.fg.withValues(alpha: 0.05)),
      onTap: (i) => widget.onChanged(widget.tabs[i].value),
      tabs: [
        for (final t in widget.tabs)
          Tab(
            height: 46,
            child: t.badge > 0
                ? Badge(
                    label: Text('${t.badge}'),
                    backgroundColor: t.accent,
                    textColor: AppTheme.bg,
                    offset: const Offset(12, -6),
                    child: Padding(padding: const EdgeInsets.only(right: 2), child: Text(t.label)),
                  )
                : Text(t.label),
          ),
      ],
    );
  }
}

/// A two-option switch under the tabs (From/To HYSA, To sort/Hidden payments): the Material 3 [SegmentedButton], each side
/// with a small total underneath.
class SubSegments extends StatelessWidget {
  final String leftLabel;
  final String leftValue;
  final String rightLabel;
  final String rightValue;
  final bool rightSelected;
  final ValueChanged<bool> onChanged; // true = the right side
  const SubSegments({
    super.key,
    required this.leftLabel,
    required this.leftValue,
    required this.rightLabel,
    required this.rightValue,
    required this.rightSelected,
    required this.onChanged,
  });

  Widget _label(String label, String value) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
          Text(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
        ],
      );

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: SegmentedButton<bool>(
        showSelectedIcon: false,
        segments: [
          ButtonSegment(value: false, label: _label(leftLabel, leftValue)),
          ButtonSegment(value: true, label: _label(rightLabel, rightValue)),
        ],
        selected: {rightSelected},
        onSelectionChanged: (s) => onChanged(s.first),
        style: ButtonStyle(
          minimumSize: const WidgetStatePropertyAll(Size(0, 56)),
          padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 8, vertical: 8)),
        ),
      ),
    );
  }
}
