/// The rules of a bucket (as the server returns them) in the shape `PUT /buckets/{id}` accepts. Updating a bucket always sends its rules,
/// so a change that is not about the rules (completing a goal, say) resends them unchanged.
List<Map<String, dynamic>> allocationsPayload(Map<String, dynamic> bucket) {
  return [
    for (final a in (bucket['allocations'] as List<dynamic>? ?? []))
      {
        'account_name': a['account_name'],
        if (a['percentage'] != null) 'percentage': a['percentage'],
        if (a['fixed_amount'] != null) 'fixed_amount': a['fixed_amount'],
        if (a['start_date'] != null) 'start_date': a['start_date'],
        if (a['end_date'] != null) 'end_date': a['end_date'],
        if (a['income_source_id'] != null) 'income_source_id': a['income_source_id'],
      }
  ];
}
