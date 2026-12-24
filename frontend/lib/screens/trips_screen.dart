import 'package:flutter/material.dart';

import 'package:frontend/core/theme.dart';
import 'package:frontend/screens/add_trip_screen.dart';
import 'package:frontend/screens/trip_detail_screen.dart';
import 'package:frontend/services/api_service.dart';
import 'package:frontend/widgets/app_card.dart';
import 'package:frontend/widgets/empty_state.dart';
import 'package:frontend/widgets/skeleton.dart';

class TripsScreen extends StatefulWidget {
  const TripsScreen({super.key});

  @override
  State<TripsScreen> createState() => _TripsScreenState();
}

class _TripsScreenState extends State<TripsScreen> {
  final _api = ApiService();
  List<Map<String, dynamic>> _trips = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final trips = (await _api.getTrips()).cast<Map<String, dynamic>>();
      if (!mounted) return;
      setState(() {
        _trips = trips;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  Future<void> _openAdd() async {
    final created = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => const AddTripScreen()),
    );
    if (created == true) _load();
  }

  Future<void> _openDetail(int tripId) async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => TripDetailScreen(tripId: tripId)),
    );
    if (changed == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Trips'),
        actions: [
          IconButton(tooltip: 'New trip', onPressed: _openAdd, icon: const Icon(Icons.add_rounded)),
        ],
      ),
      body: _loading
          ? const SkeletonListGroup(count: 3, padding: EdgeInsets.all(16))
          : _trips.isEmpty
              ? EmptyStateView(
                  icon: Icons.card_travel_rounded,
                  title: 'No trips yet',
                  subtitle: 'Create one to start tracking spend on a trip.',
                  addLabel: 'New trip',
                  onAdd: _openAdd,
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView.separated(
                    padding: const EdgeInsets.all(16),
                    itemCount: _trips.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 12),
                    itemBuilder: (_, i) => _TripCard(
                      trip: _trips[i],
                      onTap: () => _openDetail(_trips[i]['id'] as int),
                    ),
                  ),
                ),
    );
  }
}

class _TripCard extends StatelessWidget {
  final Map<String, dynamic> trip;
  final VoidCallback onTap;
  const _TripCard({required this.trip, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final location = trip['location'] as String?;
    final total = (trip['total_spend'] as num).toDouble();
    return AppCard(
      onTap: onTap,
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: AppTheme.brand.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(Icons.card_travel_rounded, color: AppTheme.brandLight, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  trip['name'] as String,
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                Text(
                  [
                    '${trip['start_date']} – ${trip['end_date']}',
                    if (location != null && location.isNotEmpty) location,
                  ].join('  ·  '),
                  style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                ),
              ],
            ),
          ),
          Text(
            '\$${total.toStringAsFixed(2)}',
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}
