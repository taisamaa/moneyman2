import 'package:flutter/material.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/core/error_text.dart';

class AddAccountScreen extends StatefulWidget {
  const AddAccountScreen({super.key});

  @override
  State<AddAccountScreen> createState() => _AddAccountScreenState();
}

class _AddAccountScreenState extends State<AddAccountScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _balanceController = TextEditingController();
  final ApiService _apiService = ApiService();

  String _selectedType = 'Checking Acc';
  bool _isSubmitting = false;

  // Since v0.13.0 there is no Manual/Auto mode: any account can be added by hand. A bank-linked account is switched between Synced and
  // By hand on its own, in Settings -> Accounts & syncing.

  // isInvestment/isLiability tell the backend how to interpret this
  // account's balance (see AccountModel.is_investment/is_liability) — a
  // 401k/Roth IRA/Stocks/HSA account is investment-tracked (required before
  // "Add holding"/"Import from Fidelity" will accept it), a Credit Card
  // balance is a debt (subtracts from net worth, not adds).
  static const _types = [
    (label: 'Checking', value: 'Checking Acc', icon: Icons.credit_card_rounded, isInvestment: false, isLiability: false),
    (label: 'Savings', value: 'Savings', icon: Icons.savings_rounded, isInvestment: false, isLiability: false),
    (label: 'HYSA', value: 'HYSA', icon: Icons.savings_rounded, isInvestment: false, isLiability: false),
    (label: 'Credit Card', value: 'Credit Card', icon: Icons.credit_card_rounded, isInvestment: false, isLiability: true),
    (label: '401k', value: '401k', icon: Icons.trending_up_rounded, isInvestment: true, isLiability: false),
    (label: 'Roth IRA', value: 'Roth IRA', icon: Icons.account_balance_rounded, isInvestment: true, isLiability: false),
    (label: 'Stocks', value: 'Stocks', icon: Icons.show_chart_rounded, isInvestment: true, isLiability: false),
    (label: 'HSA', value: 'Health Savings', icon: Icons.health_and_safety_rounded, isInvestment: true, isLiability: false),
  ];

  @override
  void dispose() {
    _nameController.dispose();
    _balanceController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _isSubmitting = true);
    try {
      final selected = _types.firstWhere((t) => t.value == _selectedType);
      await _apiService.createAccount({
        'name': _nameController.text.trim(),
        'type': _selectedType,
        'balance': double.tryParse(_balanceController.text.trim()) ?? 0.0,
        'is_investment': selected.isInvestment,
        'is_liability': selected.isLiability,
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Account created successfully.')),
        );
        // Back to where you came from, which then shows the new account (the message above is shown there).
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isSubmitting = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed: ${errorText(e)}')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('New Account'),
      ),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 40),
          children: [
            Text(
              'Add a financial account to your ledger.',
              style: TextStyle(color: AppTheme.textFaint, fontSize: 14),
            ),
            const SizedBox(height: 28),

            // Account name
            TextFormField(
              controller: _nameController,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(
                labelText: 'Account name',
                hintText: 'e.g., Chase Checking',
                prefixIcon: Icon(Icons.label_outline_rounded),
              ),
              validator: (v) =>
                  v == null || v.trim().isEmpty ? 'Name is required' : null,
            ),
            const SizedBox(height: 28),

            // Account type — visual card selector
            Text(
              'Account type',
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    color: AppTheme.textMuted,
                    fontWeight: FontWeight.w500,
                  ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 86,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _types.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (_, i) {
                  final t = _types[i];
                  final selected = _selectedType == t.value;
                  return _TypeCard(
                    label: t.label,
                    icon: t.icon,
                    selected: selected,
                    disabled: false,
                    onTap: () => setState(() => _selectedType = t.value),
                  );
                },
              ),
            ),
            const SizedBox(height: 28),

            // Initial balance
            TextFormField(
              controller: _balanceController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                labelText: 'Starting balance',
                hintText: '0.00',
                prefixIcon: Icon(Icons.attach_money_rounded),
              ),
              validator: (v) {
                if (v != null && v.trim().isNotEmpty) {
                  if (double.tryParse(v.trim()) == null) return 'Enter a valid number';
                }
                return null;
              },
            ),
            const SizedBox(height: 40),

            ElevatedButton(
              onPressed: _isSubmitting ? null : _submit,
              style: ElevatedButton.styleFrom(
                disabledBackgroundColor: AppTheme.fg.withValues(alpha: 0.04),
                disabledForegroundColor: AppTheme.fg.withValues(alpha: 0.24),
              ),
              child: _isSubmitting
                  ? SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.onBrand))
                  : const Text('Add Account'),
            ),
          ],
        ),
      ),
    );
  }
}

class _TypeCard extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final bool disabled;
  final VoidCallback? onTap;

  const _TypeCard({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
    this.disabled = false,
  });

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: disabled ? 0.35 : 1.0,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          width: 78,
          decoration: BoxDecoration(
            color: selected
                ? AppTheme.brand.withValues(alpha: 0.14)
                : AppTheme.surfaceHigh,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: selected
                  ? AppTheme.brand.withValues(alpha: 0.5)
                  : AppTheme.fg.withValues(alpha: 0.08),
              width: selected ? 1.5 : 1,
            ),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: selected
                      ? AppTheme.brand.withValues(alpha: 0.18)
                      : AppTheme.fg.withValues(alpha: 0.05),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(
                  icon,
                  size: 18,
                  color: selected ? AppTheme.brandLight : AppTheme.textFaint,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: selected ? AppTheme.brandLight : AppTheme.textFaint,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
