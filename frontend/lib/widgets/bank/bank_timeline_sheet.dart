import 'package:flutter/material.dart';
import 'package:frontend/core/bank_health.dart';
import 'package:frontend/core/theme.dart';
import 'package:frontend/services/api_service.dart';

/// What happened to one bank, newest first: problems, recoveries, repairs. Only changes are listed, never every successful sync.
Future<void> showBankTimelineSheet(BuildContext context, {required int itemId, required String bankName, ApiService? api, DateTime Function()? clock}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    backgroundColor: AppTheme.surface,
    builder: (_) => BankTimelineSheet(itemId: itemId, bankName: bankName, api: api, clock: clock),
  );
}

class BankTimelineSheet extends StatefulWidget {
  final int itemId;
  final String bankName;
  final ApiService? api;
  final DateTime Function()? clock;
  const BankTimelineSheet({super.key, required this.itemId, required this.bankName, this.api, this.clock});

  @override
  State<BankTimelineSheet> createState() => _BankTimelineSheetState();
}

class _BankTimelineSheetState extends State<BankTimelineSheet> {
  late final ApiService _api = widget.api ?? ApiService();
  List<Map<String, dynamic>>? _events;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _api.getPlaidItemEvents(widget.itemId).then((rows) {
      if (mounted) setState(() => _events = rows.cast<Map<String, dynamic>>());
    }).catchError((_) {
      if (mounted) setState(() => _failed = true);
    });
  }

  static (IconData, Color, String) _describe(Map<String, dynamic> e) {
    final title = e['title'] as String?;
    switch (e['kind']) {
      case 'failed':
        return (Icons.error_outline_rounded, AppTheme.amber, title ?? 'A problem came up');
      case 'recovered':
        return (Icons.check_circle_outline_rounded, AppTheme.green, 'Connected again');
      case 'repaired':
        return (Icons.lock_open_rounded, AppTheme.green, 'You signed in again');
      case 'probe':
        return (Icons.search_rounded, AppTheme.brandLight, 'Plaid no longer reports a problem');
      case 'expiring':
        return (Icons.hourglass_bottom_rounded, AppTheme.amber, 'Access is about to end');
      case 'relinked':
        return (Icons.link_rounded, AppTheme.green, 'Connected again, existing accounts kept');
      case 'retry_now':
        return (Icons.refresh_rounded, AppTheme.textMuted, 'You tried again');
      default:
        return (Icons.circle_outlined, AppTheme.textFaint, '${e['kind']}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final now = (widget.clock ?? () => DateTime.now().toUtc())();
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.75),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${widget.bankName}: what happened', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              Text('Only changes are listed, not every sync.', style: TextStyle(color: AppTheme.textMuted, fontSize: 12)),
              const SizedBox(height: 12),
              if (_failed)
                Text('Could not load the history right now.', style: TextStyle(color: AppTheme.textMuted))
              else if (_events == null)
                const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator()))
              else if (_events!.isEmpty)
                Text('Nothing has gone wrong with this bank.', style: TextStyle(color: AppTheme.textMuted))
              else
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final e in _events!)
                        Builder(builder: (_) {
                          final (icon, color, text) = _describe(e);
                          final when = parseServerTime(e['created_at']);
                          final detail = e['message'] as String?;
                          return Padding(
                            key: ValueKey('event-${e['id']}'),
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Icon(icon, size: 18, color: color),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                  Text(text, style: const TextStyle(fontSize: 14, height: 1.3)),
                                  if (when != null) Text(relativeTime(when, now), style: TextStyle(fontSize: 12, color: AppTheme.textFaint)),
                                  // The bank's own words stay available for anyone who needs to report the problem, but never lead.
                                  if (e['kind'] == 'failed' && detail != null && detail.isNotEmpty)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 2),
                                      child: Text(detail, style: TextStyle(fontSize: 11, color: AppTheme.textFaint), maxLines: 2, overflow: TextOverflow.ellipsis),
                                    ),
                                ]),
                              ),
                            ]),
                          );
                        }),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
