import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_update/story_book.dart';
import 'package:loremark/story_update/story_merge.dart';
import 'package:loremark/story_update/story_record_tables.dart';

import 'golden.dart';

void main() {
  test('even empty tables include every field in the payload schema', () {
    final tables = storyRecordTables({for (final k in storyCollections) k: []});
    final defs = readDeltaSchema().schema[r'$defs'] as JsonMap;
    JsonMap dereference(JsonMap ref) =>
        defs[(ref[r'$ref'] as String).split('/').last] as JsonMap;
    final fields = defs['DeltaRecordCollections']['properties'] as JsonMap;
    expect(tables.keys, fields.keys);
    for (final name in storyCollections) {
      final record = dereference(fields[name]['items']);
      final payload = dereference(record['properties']['payload']);
      expect(tables[name], {
        'columns': [
          'id',
          'learned_in_section_id',
          ...payload['required'] as List,
        ],
        'rows': [],
      });
    }
  });

  test('mixed rows keep metadata aligned without changing the model', () {
    final records =
        readValidationGolden()['first']['after']['records'] as JsonMap;
    final names = records['names'] as List;
    names[0].remove('introduced_revision');
    names[0].remove('evidence');
    names[1].remove('evidence');
    final before = jsonEncode(records);
    final table = storyRecordTables(records)['names'] as JsonMap;
    expect(jsonEncode(records), before);
    expect(table['columns'], [
      'id',
      'learned_in_section_id',
      'entity_id',
      'text',
      'introduced_revision',
      'evidence',
    ]);
    for (final (i, name) in names.indexed) {
      expect(table['rows'][i], [
        name['id'],
        name['learned_in_section_id'],
        name['payload']['entity_id'],
        name['payload']['text'],
        name['introduced_revision'],
        name['evidence'],
      ]);
    }
  });
}
