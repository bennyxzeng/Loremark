import 'answer_schema.dart';
import 'series_model.dart';
import 'series_validation.dart';

/// Keep the schema, model-facing field list and decoder on exactly the same
/// contract. Only the background sent to the model uses positional rows. The
/// answer names every field, so a provider can enforce it and a skipped cell
/// can't shift its neighbours. Values are checked by the timeline merge.
final chapterColumns = <String, List<String>>{
  'eras': ['era_id', 'label', 'after', 'before', 'evidence'],
  'new_entities': ['local_id', 'kind'],
  for (final entry in factFields.entries)
    entry.key: [
      'local_id',
      ...entry.value,
      if (!knowledge.contains(entry.key)) 'era_id',
      if (!knowledge.contains(entry.key) && entry.key != 'transitions')
        'temporal_context',
      'assertion',
      'attributed_to_id',
      'evidence',
    ],
};

String get chapterHeaders => [
  for (final e in chapterColumns.entries) '${e.key}=[{${e.value.join(",")}}]',
  'evidence=[{paragraph_id,quote}]',
].join('\n');

Json _column(String table, String key) => switch (key) {
  'era_id' when table != 'eras' => nullableText,
  'label' when table == 'eras' => nullableText,
  'reveal_paragraph_id' when table == 'names' => nullableText,
  'location_id' ||
  'attributed_to_id' ||
  'replacement_record_id' => nullableText,
  'scene_order' => {'type': 'integer'},
  'kind' => choiceSchema(entityPrefixes.keys),
  'slot' => choiceSchema(stateKeys.values.expand((s) => s).toSet()),
  'carryover_status' => choiceSchema(['closed', 'ongoing']),
  'category' => choiceSchema([
    'kinship',
    'hierarchy',
    'bond_or_stance',
    'belief_or_pact',
  ]),
  'assertion' when table == 'identity_links' || table == 'names' =>
    choiceSchema(['explicit']),
  'assertion' => choiceSchema(['explicit', 'inferred', 'reported']),
  'temporal_context' => choiceSchema([
    'current',
    'flashback',
    'hypothetical',
    'future',
    'unknown',
  ]),
  'action' => choiceSchema(['retract', 'supersede', 'resolve']),
  'after' ||
  'before' ||
  'hooks' ||
  'participant_ids' ||
  'related_entity_ids' => listSchema(textSchema),
  'evidence' => citationSchema,
  _ => textSchema,
};

/// The section is checked by [decodeChapter], not fixed in the schema.
final chapterSchema = objectSchema({
  'schema_version': choiceSchema([timelineVersion]),
  'section_id': textSchema,
  'era_id': nullableText,
  for (final entry in chapterColumns.entries)
    entry.key: listSchema(
      objectSchema({
        for (final key in entry.value) key: _column(entry.key, key),
      }),
    ),
});

Json decodeChapter(Json answer, String sectionId) {
  answerObject(answer, [
    'schema_version',
    'section_id',
    'era_id',
    ...chapterColumns.keys,
  ], sectionId);
  require(
    answer['schema_version'] == timelineVersion &&
        answer['section_id'] == sectionId,
    'Expected a V4 draft for $sectionId',
  );
  final result = <String, dynamic>{'era_id': answer['era_id']};
  for (final entry in chapterColumns.entries) {
    final table = entry.key, fields = entry.value;
    final data = answer[table];
    if (data is! List) throw FormatException('Expected a table at $table');
    final rows = <Json>[];
    for (final (i, item) in data.indexed) {
      final at = '$table[$i]';
      final row = answerObject(item, fields, at);
      final decoded = <String, dynamic>{};
      for (final key in fields) {
        final cell = row[key];
        if (cell == null) {
          // A null stands for an omitted optional field in the named log.
          require(
            identical(_column(table, key), nullableText),
            'Unexpected null in $at.$key',
          );
          continue;
        }
        if (key == 'scene_order' && cell is! int) {
          throw const FormatException('Invalid scene order');
        }
        decoded[key] = key == 'evidence'
            ? decodeCitations(cell, '$at.evidence')
            : cell;
      }
      rows.add(decoded);
    }
    result[table] = rows;
  }
  return result;
}
