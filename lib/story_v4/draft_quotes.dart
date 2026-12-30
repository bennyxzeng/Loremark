import 'series_model.dart';

/// Restore a unique literal span for typographic differences in a draft.
/// No edit distance, paragraph moves, identity changes or review repairs.
/// The ordinary exact citation validator still runs on the resulting draft.
List<Json> restoreDraftQuotes(Json draft, Map<String, String> paragraphs) {
  final changes = <Json>[];
  for (final table in [
    'scenes',
    'core_traits',
    'relationships',
    'state_slots',
  ]) {
    for (final row in rowsOf(draft, table)) {
      if (row['slot'] == 'vital_status' || row['evidence'] is! List) continue;
      final pairs = List.of(row['evidence'] as List);
      for (final (i, pair) in pairs.indexed) {
        if (pair is! List || pair.length != 2 || pair.last is! String) continue;
        final text = paragraphs[pair.first];
        final raw = pair.last as String;
        if (text == null || raw.runes.length > 300 || text.contains(raw)) {
          continue;
        }
        final span = _literal(text, raw);
        if (span == null) continue;
        pairs[i] = [pair.first, span];
        changes.add({
          'kind': 'quote_normalized',
          'table': table,
          'local_id': row['local_id'],
          'paragraph_id': pair.first,
          'evidence_index': i,
        });
      }
      row['evidence'] = pairs;
    }
  }
  return changes;
}

String? _literal(String text, String raw) {
  // Keep a UTF-16 index for each retained code unit, including surrogate pairs.
  String fold(String s, [List<int>? positions]) {
    final out = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      final c = s[i];
      if (c.trim().isEmpty) continue;
      positions?.add(i);
      out.write(switch (c) {
        '“' || '”' || '「' || '」' => '"',
        '‘' || '’' || '『' || '』' => "'",
        _ => c,
      });
    }
    return out.toString();
  }

  final needle = fold(raw);
  if (needle.runes.length < 6) return null;
  final positions = <int>[];
  final source = fold(text, positions);
  final at = source.indexOf(needle);
  if (at < 0 || source.indexOf(needle, at + 1) >= 0) return null;
  final span = text.substring(
    positions[at],
    positions[at + needle.length - 1] + 1,
  );
  return span.runes.length <= 300 ? span : null;
}
