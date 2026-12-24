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
  _Section _section = _Section.savings;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Invest'),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(52),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: SizedBox(
              width: double.infinity,
              child: SegmentedButton<_Section>(
                key: const ValueKey('invest-sections'),
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: _Section.savings, label: Text('Savings')),
                  ButtonSegment(value: _Section.retirement, label: Text('Retirement')),
                  ButtonSegment(value: _Section.accounts, label: Text('All accounts')),
                ],
                selected: {_section},
                onSelectionChanged: (v) => setState(() => _section = v.first),
              ),
            ),
          ),
        ),
      ),
      body: switch (_section) {
        _Section.savings => SavingsView(key: const ValueKey('view-savings'), api: widget.api),
        _Section.retirement => RetirementView(key: const ValueKey('view-retirement'), api: widget.api),
        _Section.accounts => const InvestmentsScreen(key: ValueKey('view-accounts'), embedded: true),
      },
    );
  }
}
