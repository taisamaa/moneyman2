/// Percentage caps for routing rules, mirroring the server (services/bucket_service.py: validate_percent_caps) so the app can warn
/// before a save is refused.
///
/// A deposit recorded as income source S is split by S's rules plus the rules that name no source; a deposit that names none is split
/// by the no-source rules only. So the most any one deposit could be asked to send out is: the no-source total, plus the largest total
/// for any single source.
library;

/// A rule's income source id (null = every deposit) and its percentage (0 for a fixed-amount rule).
typedef PercentRow = ({int? sourceId, int pct});

int worstPercent(Iterable<PercentRow> rows) {
  var noSource = 0;
  final perSource = <int, int>{};
  for (final r in rows) {
    if (r.sourceId == null) {
      noSource += r.pct;
    } else {
      perSource[r.sourceId!] = (perSource[r.sourceId!] ?? 0) + r.pct;
    }
  }
  var worst = noSource;
  for (final v in perSource.values) {
    if (noSource + v > worst) worst = noSource + v;
  }
  return worst;
}

/// Percent still free for one more rule on [sourceId] (null = a rule for every deposit) given the rules already in place on the
/// account. A rule for one source only uses that source's room; a rule for every deposit must fit under the fullest source.
int percentAvailable(Iterable<PercentRow> existing, int? sourceId) {
  if (sourceId == null) return (100 - worstPercent(existing)).clamp(0, 100);
  var noSource = 0;
  var inGroup = 0;
  for (final r in existing) {
    if (r.sourceId == null) {
      noSource += r.pct;
    } else if (r.sourceId == sourceId) {
      inGroup += r.pct;
    }
  }
  return (100 - noSource - inGroup).clamp(0, 100);
}
