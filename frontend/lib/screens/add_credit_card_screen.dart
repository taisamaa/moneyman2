import 'package:flutter/material.dart';

import 'package:frontend/services/api_service.dart';
import 'package:frontend/core/theme.dart';

/// Deliberately minimal — one field. A credit card only needs a name to
/// become an import/manual-entry target; its balance is derived from
/// transactions (see AccountModel.is_liability), not entered by hand, so
/// there's nothing else to ask for here. This is the friction-free
/// alternative to the general Add Account form for cards specifically.
class AddCreditCardScreen extends StatefulWidget {
  const AddCreditCardScreen({super.key});

  @override
  State<AddCreditCardScreen> createState() => _AddCreditCardScreenState();
}

class _AddCreditCardScreenState extends State<AddCreditCardScreen> {
  final _api = ApiService();
  final _nameCtrl = TextEditingController();
  bool _saving = false;

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter a name for the card.')),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      await _api.createAccount({
        'name': name,
        'type': 'Credit Card',
        'balance': 0.0,
        'is_liability': true,
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      final msg = e.toString().contains('already deployed')
          ? 'A card or account named "$name" already exists.'
          : 'Could not save. Check your connection.';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Add credit card')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 40),
        children: [
          Text(
            'Card name',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: AppTheme.textMuted,
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _nameCtrl,
            autofocus: true,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(
              hintText: 'e.g. Chase Sapphire, Discover it',
              prefixIcon: Icon(Icons.credit_card_rounded),
            ),
            onSubmitted: (_) => _save(),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.only(left: 4),
            child: Text(
              'That\'s it — its balance is calculated from the statements you '
              'import and any expenses you log against it, not entered by hand.',
              style: TextStyle(fontSize: 12, color: AppTheme.textFaint, height: 1.4),
            ),
          ),
          const SizedBox(height: 28),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('Add card'),
            ),
          ),
        ],
      ),
    );
  }
}
