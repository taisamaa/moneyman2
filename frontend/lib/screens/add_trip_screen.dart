import 'package:flutter/material.dart';
import 'package:frontend/core/account_type.dart';

import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/skeleton.dart';
import 'package:frontend/core/theme.dart';

/// Create (or edit, when [tripId] is set) a trip: name, optional location,
/// a date range, and the account scope transactions auto-associate against
/// (see services/trip_service.py's find_active_trip_for/backfill on the
/// backend). Prefill params let the booking-detection banner on
/// ExpensesScreen jump straight here with a sensible starting point.
class AddTripScreen extends StatefulWidget {
  final int? tripId;
  final String? prefillName;
  final DateTime? prefillStartDate;

  const AddTripScreen({super.key, this.tripId, this.prefillName, this.prefillStartDate});

  @override
  State<AddTripScreen> createState() => _AddTripScreenState();
}

class _AddTripScreenState extends State<AddTripScreen> {
  final _api = ApiService();

  final _nameCtrl = TextEditingController();
  final _locationCtrl = TextEditingController();
  late DateTime _startDate = widget.prefillStartDate ?? DateTime.now();
  late DateTime _endDate = widget.prefillStartDate ?? DateTime.now();

  List<Map<String, dynamic>> _accounts = [];
  final Set<int> _selectedAccountIds = {};
  bool _loading = true;
  bool _saving = false;

  bool get _isEdit => widget.tripId != null;

  @override
  void initState() {
    super.initState();
    if (widget.prefillName != null) _nameCtrl.text = widget.prefillName!;
    _load();
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _locationCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      // A trip can use any spending account, hand-kept or bank-linked. Investment accounts and synced brokerage cash (HYSA) aren't
      // spending accounts, so they are never offered.
      final accounts = (await _api.getAccounts())
          .where((a) => a['is_investment'] != true && (a['is_plaid_linked'] == true || a['is_plaid_synced'] != true))
          .cast<Map<String, dynamic>>()
          .toList();
      Map<String, dynamic>? existing;
      if (_isEdit) {
        existing = await _api.getTripDetail(widget.tripId!);
      }
      setState(() {
        _accounts = accounts;
        if (existing != null) {
          _nameCtrl.text = existing['name'] as String;
          _locationCtrl.text = (existing['location'] as String?) ?? '';
          _startDate = DateTime.parse(existing['start_date'] as String);
          _endDate = DateTime.parse(existing['end_date'] as String);
          _selectedAccountIds.addAll((existing['account_ids'] as List).cast<int>());
        }
        _loading = false;
      });
    } catch (_) {
      setState(() => _loading = false);
    }
  }

  String _iso(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Future<void> _pickStart() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _startDate,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked == null) return;
    setState(() {
      _startDate = picked;
      if (_endDate.isBefore(_startDate)) _endDate = _startDate;
    });
  }

  Future<void> _pickEnd() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _endDate,
      firstDate: _startDate,
      lastDate: DateTime(2100),
    );
    if (picked != null) setState(() => _endDate = picked);
  }

  Future<void> _save() async {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) return _toast('Enter a trip name.');
    if (_selectedAccountIds.isEmpty) return _toast('Choose at least one account.');

    setState(() => _saving = true);
    try {
      final location = _locationCtrl.text.trim();
      if (_isEdit) {
        await _api.updateTrip(
          widget.tripId!,
          name: name,
          location: location.isEmpty ? null : location,
          startDate: _iso(_startDate),
          endDate: _iso(_endDate),
          accountIds: _selectedAccountIds.toList(),
        );
      } else {
        await _api.createTrip(
          name: name,
          location: location.isEmpty ? null : location,
          startDate: _iso(_startDate),
          endDate: _iso(_endDate),
          accountIds: _selectedAccountIds.toList(),
        );
      }
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      _toast('Could not save. Check your connection.');
    }
  }

  void _toast(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: SkeletonFormRows(count: 4, padding: EdgeInsets.all(20)));
    }
    return Scaffold(
      appBar: AppBar(title: Text(_isEdit ? 'Edit trip' : 'New trip')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
        children: [
          _label('Trip name'),
          const SizedBox(height: 8),
          TextField(
            controller: _nameCtrl,
            decoration: const InputDecoration(hintText: 'e.g. Tokyo 2026'),
          ),
          const SizedBox(height: 20),
          _label('Location (optional)'),
          const SizedBox(height: 4),
          Text(
            'Setting this auto-tags matching expenses on any of your accounts '
            'during this date range, not just the ones picked below.',
            style: TextStyle(fontSize: 12, color: AppTheme.textFaint),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _locationCtrl,
            decoration: const InputDecoration(hintText: 'e.g. Tokyo, Japan'),
          ),
          const SizedBox(height: 20),
          Row(
            children: [
              Expanded(
                child: _DateField(label: 'Start date', date: _startDate, onTap: _pickStart),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _DateField(label: 'End date', date: _endDate, onTap: _pickEnd),
              ),
            ],
          ),
          const SizedBox(height: 20),
          _label('Accounts on this trip'),
          const SizedBox(height: 4),
          Text(
            'Transactions on these accounts, during this date range, auto-associate to the trip.',
            style: TextStyle(fontSize: 12, color: AppTheme.textFaint),
          ),
          const SizedBox(height: 8),
          _accounts.isEmpty
              ? Text('No accounts yet.', style: TextStyle(color: AppTheme.textFaint))
              : Column(
                  children: [
                    for (final a in _accounts)
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        value: _selectedAccountIds.contains(a['id']),
                        title: Text('${a['name']}  ·  ${accountTypeLabel(a['type'] as String?)}'),
                        onChanged: (checked) => setState(() {
                          final id = a['id'] as int;
                          if (checked == true) {
                            _selectedAccountIds.add(id);
                          } else {
                            _selectedAccountIds.remove(id);
                          }
                        }),
                      ),
                  ],
                ),
          const SizedBox(height: 28),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(_isEdit ? 'Save changes' : 'Create trip'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _label(String t) => Text(
        t,
        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.textMuted),
      );
}

class _DateField extends StatelessWidget {
  final String label;
  final DateTime date;
  final VoidCallback onTap;
  const _DateField({required this.label, required this.date, required this.onTap});

  String _iso(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppTheme.textMuted),
        ),
        const SizedBox(height: 8),
        InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: InputDecorator(
            decoration: const InputDecoration(prefixIcon: Icon(Icons.calendar_today_rounded, size: 18)),
            child: Text(_iso(date)),
          ),
        ),
      ],
    );
  }
}
