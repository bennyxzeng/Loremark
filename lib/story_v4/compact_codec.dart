import 'series_model.dart';
import 'series_validation.dart';

/// Keep the schema, model-facing header and decoder on exactly the same
/// positional contract. Named rows are checked by the timeline merge.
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

String get chapterHeaders => chapterColumns.entries
    .map((e) => '${e.key}=[${e.value.join(",")}]')
    .join('\n');

const _text = {'type': 'string', 'minLength': 1};
const _nullable = {
  'type': ['string', 'null'],
  'minLength': 1,
};
const _paragraph = {'type': 'string', 'pattern': r'^p[0-9]{4,}$'};
Json _tuple(List<Json> cells) => {
  'type': 'array',
  'prefixItems': cells,
  'items': false,
  'minItems': cells.length,
};

Json _column(String table, String key) => switch (key) {
  'era_id' when table != 'eras' => _nullable,
  'label' when table == 'eras' => _nullable,
  'location_id' || 'attributed_to_id' || 'replacement_record_id' => _nullable,
  'reveal_paragraph_id' when table == 'names' => {
    ..._paragraph,
    'type': ['string', 'null'],
  },
  'reveal_paragraph_id' ||
  'start_paragraph_id' ||
  'end_paragraph_id' => _paragraph,
  'scene_order' => {'type': 'integer', 'minimum': 1},
  'kind' => {'enum': entityPrefixes.keys.toList()},
  'slot' => {'enum': stateKeys.values.expand((s) => s).toSet().toList()},
  'carryover_status' => {
    'enum': ['closed', 'ongoing'],
  },
  'category' => {
    'enum': ['kinship', 'hierarchy', 'bond_or_stance', 'belief_or_pact'],
  },
  'assertion' when table == 'identity_links' || table == 'names' => {
    'const': 'explicit',
  },
  'assertion' => {
    'enum': ['explicit', 'inferred', 'reported'],
  },
  'temporal_context' => {
    'enum': ['current', 'flashback', 'hypothetical', 'future', 'unknown'],
  },
  'action' => {
    'enum': ['retract', 'supersede', 'resolve'],
  },
  'after' ||
  'before' ||
  'hooks' ||
  'participant_ids' ||
  'related_entity_ids' => {
    'type': 'array',
    'items': _text,
    'uniqueItems': true,
    if (key == 'hooks') 'maxItems': 2,
  },
  'evidence' => {
    'type': 'array',
    'minItems': 1,
    'maxItems': 2,
    'items': _tuple([
      _paragraph,
      {..._text, 'maxLength': 300},
    ]),
  },
  _ => _text,
};

Json _stateCondition(List<String> fields) {
  Json cells(Json rules) => {
    'prefixItems': [
      for (final key in fields) rules[key] ?? <String, dynamic>{},
    ],
  };
  return {
    'if': cells({
      'slot': {'const': 'vital_status'},
    }),
    'then': {
      ...cells({
        'value': {'pattern': vitalPattern},
      }),
      'if': cells({
        'value': {'pattern': '^死亡'},
      }),
      'then': cells({
        'assertion': {'const': 'explicit'},
      }),
    },
  };
}

Json chapterSchema(String sectionId) => {
  r'$schema': 'https://json-schema.org/draft/2020-12/schema',
  'type': 'object',
  'additionalProperties': false,
  'required': [
    'schema_version',
    'section_id',
    'era_id',
    ...chapterColumns.keys,
  ],
  'properties': {
    'schema_version': {'const': timelineVersion},
    'section_id': {'const': sectionId},
    'era_id': _nullable,
    for (final entry in chapterColumns.entries)
      entry.key: {
        'type': 'array',
        'items': {
          ..._tuple([for (final key in entry.value) _column(entry.key, key)]),
          if (entry.key == 'state_slots') ..._stateCondition(entry.value),
        },
      },
  },
};

Json decodeChapter(Json answer, String sectionId) {
  checkFields(answer, [
    'schema_version',
    'section_id',
    'era_id',
    ...chapterColumns.keys,
  ]);
  require(
    answer['schema_version'] == timelineVersion &&
        answer['section_id'] == sectionId &&
        answer.containsKey('era_id'),
    'Expected a V4 draft for $sectionId',
  );
  final result = <String, dynamic>{'era_id': answer['era_id']};
  for (final entry in chapterColumns.entries) {
    final table = entry.key, fields = entry.value;
    final data = answer[table];
    if (data is! List) throw FormatException('Expected a table at $table');
    final rows = <Json>[];
    for (final row in data) {
      if (row is! List || row.length != fields.length) {
        throw FormatException('Expected ${fields.length} cells at $table');
      }
      final decoded = Map<String, dynamic>.fromIterables(fields, row);
      for (final key in fields) {
        final cell = decoded[key];
        if (cell == null && _column(table, key)['type'] is! List) {
          throw FormatException('Unexpected null in $table.$key');
        }
        if (key == 'scene_order' && cell is! int) {
          throw const FormatException('Invalid scene order');
        }
      }
      // Positional nulls stand for omitted optional fields in the named log.
      decoded.removeWhere((key, value) => value == null);
      rows.add(decoded);
    }
    result[table] = rows;
  }
  return result;
}
