import 'dart:io';

import 'series_model.dart';

/// The AI wire format is positional. Never infer a missing cell, infer field
/// order from JSON maps or silently discard an unknown field on export.
const _tail = ['assertion', 'attributed_to_id', 'temporal_context', 'evidence'];
const chapterColumns = <String, List<String>>{
  'new_entities': ['local_id', 'kind'],
  'names': ['local_id', 'entity_id', 'value', 'reveal_paragraph_id', ..._tail],
  'aliases': ['local_id', 'entity_id', 'value', ..._tail],
  'disambiguators': ['local_id', 'entity_id', 'value', ..._tail],
  'identity_links': [
    'local_id',
    'source_id',
    'target_id',
    'reveal_paragraph_id',
    ..._tail,
  ],
  'state_slots': [
    'local_id',
    'entity_id',
    'slot',
    'value',
    'related_entity_ids',
    ..._tail,
  ],
  'core_traits': ['local_id', 'entity_id', 'value', ..._tail],
  'relationships': [
    'local_id',
    'source_id',
    'target_id',
    'category',
    'label',
    'description',
    'related_entity_ids',
    ..._tail,
  ],
  'scenes': [
    'local_id',
    'scene_order',
    'start_paragraph_id',
    'end_paragraph_id',
    'participant_ids',
    'location_id',
    'summary',
    'carryover_status',
    'hooks',
    ..._tail,
  ],
  'mysteries': ['local_id', 'question', 'related_entity_ids', ..._tail],
  'transitions': [
    'local_id',
    'action',
    'target_record_id',
    'replacement_record_id',
    'description',
    ..._tail,
  ],
};

String get chapterHeaders => chapterColumns.entries
    .map((entry) => '${entry.key}=[${entry.value.join(",")}]')
    .join('\n');

void checkKeys(V3Json object, Iterable<String> fields, String path) {
  final extras = object.keys.toSet().difference(fields.toSet());
  final missing = fields.toSet().difference(object.keys.toSet());
  if (extras.isNotEmpty || missing.isNotEmpty) {
    throw FormatException('$path: unexpected $extras, missing $missing');
  }
}

const _nullable = {'attributed_to_id', 'replacement_record_id', 'location_id'};

final _choices = <String, Set<String>>{
  'kind': EntityKind.values.map((v) => v.name).toSet(),
  'assertion': Assertion.values.map((v) => v.name).toSet(),
  'temporal_context': TemporalContext.values.map((v) => v.name).toSet(),
  'slot': SlotKey.values.map((v) => v.key).toSet(),
  'action': TransitionAction.values.map((v) => v.key).toSet(),
  'category': RelationshipCategory.values.map((v) => v.key).toSet(),
  'carryover_status': {'ongoing', 'closed'},
};

dynamic _cell(String table, String key, dynamic value) {
  if (value == null &&
      (_nullable.contains(key) ||
          (key == 'reveal_paragraph_id' && table == 'names'))) {
    return null;
  }
  if (key == 'scene_order') {
    if (value is int && value > 0) return value;
  } else if (const {
    'related_entity_ids',
    'participant_ids',
    'hooks',
  }.contains(key)) {
    if (value is List &&
        value.every((v) => v is String && v.trim().isNotEmpty) &&
        value.length == value.toSet().length &&
        (key != 'hooks' || value.length <= 2)) {
      return List<String>.from(value);
    }
  } else if (value is String &&
      value.trim().isNotEmpty &&
      (_choices[key]?.contains(value) ?? true)) {
    if (key.endsWith('paragraph_id')) paragraphNumber(value);
    if (key == 'quote' && value.runes.length > 300) {
      throw const FormatException('Quote too long');
    }
    return value;
  }
  throw FormatException('$table.$key: invalid cell $value');
}

List<V3Json> _decodeEvidence(dynamic value, String sectionId) {
  if (value is! List || value.isEmpty || value.length > 2) {
    throw const FormatException(
      'evidence requires one or two [paragraph_id,quote] pairs',
    );
  }
  return [
    for (final pair in value)
      if (pair is List && pair.length == 2)
        {
          'section_id': sectionId,
          'paragraph_id': _cell('evidence', 'paragraph_id', pair[0]),
          'quote': _cell('evidence', 'quote', pair[1]),
        }
      else
        throw const FormatException('expected [paragraph_id,quote]'),
  ];
}

V3Json decodeChapterRow(String table, dynamic row, String sectionId) {
  final columns = chapterColumns[table]!;
  if (row is! List || row.length != columns.length) {
    throw FormatException('$table expects ${columns.length} columns: $columns');
  }
  return {
    for (final (index, key) in columns.indexed)
      key: key == 'evidence'
          ? _decodeEvidence(row[index], sectionId)
          : _cell(table, key, row[index]),
  };
}

V3Json decodeChapter(V3Json answer, String sectionId) {
  checkKeys(answer, chapterColumns.keys, 'chapter');
  return {
    for (final table in chapterColumns.keys)
      table: [
        for (final row in _rows(answer[table], table))
          decodeChapterRow(table, row, sectionId),
      ],
  };
}

List _rows(dynamic value, String table) {
  if (value is! List) throw FormatException('$table must be an array');
  return value;
}

List<dynamic> _encodeRow(String table, dynamic row, String sectionId) {
  if (row is! V3Json) throw FormatException('$table expects objects');
  final columns = chapterColumns[table]!;
  checkKeys(row, columns, table);
  final result = <dynamic>[];
  for (final key in columns) {
    if (key != 'evidence') {
      result.add(_cell(table, key, row[key]));
      continue;
    }
    final pairs = <List<String>>[];
    for (final e in _rows(row[key], key)) {
      if (e is! V3Json) throw const FormatException('expected evidence object');
      checkKeys(e, const ['section_id', 'paragraph_id', 'quote'], 'evidence');
      if (e['section_id'] != sectionId) {
        throw FormatException('expected evidence in $sectionId');
      }
      pairs.add([
        _cell(key, 'paragraph_id', e['paragraph_id']),
        _cell(key, 'quote', e['quote']),
      ]);
    }
    _decodeEvidence(pairs, sectionId);
    result.add(pairs);
  }
  return result;
}

V3Json encodeChapter(V3Json draft, String sectionId) {
  checkKeys(draft, chapterColumns.keys, 'draft');
  return {
    for (final table in chapterColumns.keys)
      table: [
        for (final row in _rows(draft[table], table))
          _encodeRow(table, row, sectionId),
      ],
  };
}

/// CLI assets work from the repository root or when called by absolute path.
String storyPrompt(String file) {
  for (final root in [
    Directory.current,
    File.fromUri(Platform.script).parent.parent.parent,
  ]) {
    final asset = File('${root.path}/assets/story_v3/$file.txt');
    if (asset.existsSync()) return asset.readAsStringSync().trim();
  }
  throw FormatException('missing assets/story_v3/$file.txt');
}
