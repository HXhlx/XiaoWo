/// Coerces legacy daily-summary decode input to the shape the generated
/// decoder accepts (D-B7b-3).
///
/// Before Q2 the backend persisted a day's recap with its list content
/// (`highlights`, `action_items`, ...) as plain `List<String>` of title text.
/// The generated `GeneratedDailySummaryResponse` decoder turns every
/// object-list item through `_readObjectList` and throws
/// `FormatException: Missing required field: list item` on a String item, so a
/// single stale stored recap would fail *every* list fetch — `getDailySummaries`
/// returned `ok:false` and every recap surface silently disappeared (logcat
/// `Error parsing daily summaries: FormatException: Missing required field: list
/// item`, 29 times). These pure helpers coerce a legacy row into the object shape
/// the decoder expects before it runs, so old rows render instead of breaking the
/// list. New rows are already objects and pass through untouched.
library;

/// Wire field -> the string key a legacy (string-list) item maps to, matching
/// the generated model's named field for that list.
const Map<String, String> _coerceFieldToKey = {
  'highlights': 'topic',
  'action_items': 'description',
  'decisions_made': 'decision',
  'knowledge_nuggets': 'insight',
  'unresolved_questions': 'question',
};

/// Coerces one daily-summary record's list fields to list-of-objects. A field
/// whose items are already all maps is left alone; otherwise each primitive
/// item is wrapped as `{key: item}` with the field's legacy key. Returns a new
/// map only when something changed, else the input as-is.
Map<String, dynamic> repairDailySummaryRecord(Object? json) {
  if (json is! Map) return const {};
  final out = Map<String, dynamic>.from(json);
  var changed = false;
  for (final MapEntry(key: key, value: legacyKey) in _coerceFieldToKey.entries) {
    final v = out[key];
    if (v is! List) continue;
    if (v.every((e) => e is Map)) continue;
    out[key] = [
      for (final e in v) e is Map ? e : {legacyKey: e}
    ];
    changed = true;
  }
  return changed ? out : json as Map<String, dynamic>;
}

/// Coerces a `{"summaries": [...]}` wire envelope by repairing each row.
/// Returns a new map only when a row changed, else the input as-is.
Map<String, dynamic> repairDailySummariesWire(Object? json) {
  if (json is! Map) return const {};
  final summaries = json['summaries'];
  if (summaries is! List) return json as Map<String, dynamic>;
  final repaired = [for (final row in summaries) repairDailySummaryRecord(row)];
  var changed = false;
  for (var i = 0; i < summaries.length; i++) {
    if (!identical(repaired[i], summaries[i])) {
      changed = true;
      break;
    }
  }
  if (!changed) return json as Map<String, dynamic>;
  return {...Map<String, dynamic>.from(json), 'summaries': repaired};
}
