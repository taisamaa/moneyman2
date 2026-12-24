import 'package:flutter/material.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';

/// Settings → About: the time zone the server uses, with a plain warning when its date is not the phone's. The server decides what "today"
/// and "this month" are, and a container is UTC unless it is given `TZ`, so in the evening in the Americas the server is a day ahead and the
/// MoneyMap, budgets and Carefree fund jump to next month early (v0.13.3). Shows nothing from a server too old to say.
class ServerClockRows extends StatefulWidget {
  final ApiService? api;
  final DateTime Function()? now; // for tests
  const ServerClockRows({super.key, this.api, this.now});

  /// 'YYYY-MM-DD' of a local moment.
  static String isoDate(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  @override
  State<ServerClockRows> createState() => _ServerClockRowsState();
}

class _ServerClockRowsState extends State<ServerClockRows> {
  late final ApiService _api = widget.api ?? ApiService();
  Map<String, dynamic>? _clock;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final c = await _api.getServerClock();
      if (mounted && c['timezone'] != null) setState(() => _clock = c);
    } catch (_) {} // an extra: nothing to show when the server cannot say
  }

  @override
  Widget build(BuildContext context) {
    final c = _clock;
    if (c == null) return const SizedBox.shrink();
    final now = (widget.now ?? DateTime.now)();
    final zone = c['timezone'] as String;
    final serverDate = c['server_date'] as String?;
    final phoneDate = ServerClockRows.isoDate(now);
    final differs = serverDate != null && serverDate != phoneDate;
    final utcFarFromHere = zone == 'UTC' && now.timeZoneOffset != Duration.zero;
    final note = differs
        ? "The server's date is $serverDate but your phone's is $phoneDate, so this month changes on the server's clock, not yours. "
            "Ask whoever runs the server to set TZ (for example America/Los_Angeles) and restart it."
        : utcFarFromHere
            ? 'The server is on UTC, so some evenings it is already tomorrow there and a new month starts early. '
                'Set TZ on the server (for example America/Los_Angeles) to follow your clock.'
            : null;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        key: const ValueKey('server-timezone'),
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(children: [
          Text('Server time zone', style: TextStyle(color: AppTheme.textMuted, fontSize: 14)),
          const SizedBox(width: 16),
          Expanded(child: Text(zone, textAlign: TextAlign.right, style: TextStyle(color: AppTheme.text, fontSize: 14))),
        ]),
      ),
      if (note != null)
        Padding(
          key: const ValueKey('server-clock-warning'),
          padding: const EdgeInsets.only(top: 2, bottom: 4),
          child: Text(note, style: TextStyle(color: AppTheme.amber, fontSize: 12, height: 1.4)),
        ),
    ]);
  }
}
