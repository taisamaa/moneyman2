import 'package:flutter/material.dart';

import 'package:frontend/screens/invest/retirement_view.dart';
import 'package:frontend/screens/invest/savings_view.dart';
import 'package:frontend/screens/investments_screen.dart';
import 'package:frontend/services/api_service.dart';

/// The Invest tab (v0.14.0): Savings (HYSA & cash and Investments), Retirement, and All accounts (the original portfolio view with
/// holdings, lots and gain charts, unchanged). Savings and Retirement are what the member sorts and tracks; All accounts is the detail.
class InvestHubScreen extends StatefulWidget {
  final ApiService? api;
  const InvestHubScreen({super.key, this.api});

  @override
  State<InvestHubScreen> createState() => _InvestHubScreenState();
}

enum _Section { savings, retirement, accounts }

class _InvestHubScreenState extends State<InvestHubScreen> {
  _Section? _chosen;
  // Null until the server has answered, so a section is never shown and then taken away.
  List<_Section>? _sections;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    List<_Section> found;
    try {
      final present = await (widget.api ?? ApiService()).getInvestSections();
      found = [
        if (present['savings'] == true) _Section.savings,
        if (present['retirement'] == true) _Section.retirement,
        _Section.accounts, // always: it is where an account or holding is added
      ];
    } catch (_) {
      found = _Section.values; // an older or unreachable server: offer everything, and each view says what went wrong
    }
    if (mounted) setState(() => _sections = found);
  }

  static const _labels = {_Section.savings: 'Savings', _Section.retirement: 'Retirement', _Section.accounts: 'All accounts'};

  @override
  Widget build(BuildContext context) {
    final sections = _sections;
    final section = sections == null ? null : (sections.contains(_chosen) ? _chosen! : sections.first);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Invest'),
        bottom: sections == null || sections.length < 2
            ? null
            : PreferredSize(
                preferredSize: const Size.fromHeight(52),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: SizedBox(
                    width: double.infinity,
                    child: SegmentedButton<_Section>(
                      key: const ValueKey('invest-sections'),
                      showSelectedIcon: false,
                      segments: [for (final s in sections) ButtonSegment(value: s, label: FittedBox(fit: BoxFit.scaleDown, child: Text(_labels[s]!, softWrap: false)))],
                      selected: {section!},
                      onSelectionChanged: (v) {
                        setState(() => _chosen = v.first);
                        _load(); // an account added meanwhile brings its section with it
                      },
                    ),
                  ),
                ),
              ),
      ),
      body: switch (section) {
        null => const Center(child: CircularProgressIndicator()),
        _Section.savings => SavingsView(key: const ValueKey('view-savings'), api: widget.api),
        _Section.retirement => RetirementView(key: const ValueKey('view-retirement'), api: widget.api),
        _Section.accounts => const InvestmentsScreen(key: ValueKey('view-accounts'), embedded: true),
      },
    );
  }
}
