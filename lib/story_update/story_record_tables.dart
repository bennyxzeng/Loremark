import 'story_book.dart';
import 'story_merge.dart';

// The required payload fields in story_delta.schema.json, including nullable
// ones. Even a collection with no rows has its own header.
const _payloadColumns = {
  'names': ['entity_id', 'text'],
  'aliases': ['entity_id', 'text'],
  'attributes': [
    'entity_id',
    'label',
    'value',
    'assertion',
    'attributed_to_id',
  ],
  'relationships': [
    'source_id',
    'target_id',
    'label',
    'description',
    'assertion',
    'attributed_to_id',
    'temporal_context',
  ],
  'events': [
    'description',
    'participant_ids',
    'location_id',
    'narrative_order',
    'temporal_context',
    'story_time',
    'assertion',
    'attributed_to_id',
  ],
  'uncertainties': ['question', 'related_entity_ids'],
  'identity_links': [
    'left_entity_id',
    'right_entity_id',
    'assertion',
    'explanation',
  ],
};

/// Prompt-only encoding of validated story records. Keep record order and
/// nested values. In a mixed table, absent metadata occupies a null cell.
JsonMap storyRecordTables(JsonMap records, {bool includeEvidence = true}) => {
  for (final name in storyCollections)
    name: _table(
      (records[name] as List).cast<JsonMap>(),
      _payloadColumns[name]!,
      includeEvidence: includeEvidence,
    ),
};

JsonMap _table(
  List<JsonMap> records,
  List<String> payloadColumns, {
  required bool includeEvidence,
}) {
  final metadata = [
    for (final key in ['introduced_revision', if (includeEvidence) 'evidence'])
      if (records.any((record) => record.containsKey(key))) key,
  ];
  return {
    'columns': ['id', 'learned_in_section_id', ...payloadColumns, ...metadata],
    'rows': [
      for (final record in records)
        [
          record['id'],
          record['learned_in_section_id'],
          for (final key in payloadColumns) record['payload'][key],
          for (final key in metadata) record[key],
        ],
    ],
  };
}
