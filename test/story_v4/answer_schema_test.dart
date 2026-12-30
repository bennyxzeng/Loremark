import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v4/answer_schema.dart';
import 'package:loremark/story_v4/briefing_validation.dart';
import 'package:loremark/story_v4/compact_codec.dart';
import 'package:loremark/story_v4/series_model.dart';

import 'chapter_fixture.dart';

/// The subset every provider takes. OpenAI rejects if/then, Claude rejects
/// item counts and number ranges, and neither documents positional items.
void checkSchema(Object? node, String at) {
  final schema = node as Json;
  if (schema['anyOf'] case final List options) {
    expect(schema.keys, ['anyOf'], reason: at);
    expect(options.last, {'type': 'null'}, reason: at);
    return checkSchema(options.first, at);
  }
  switch (schema['type']) {
    case 'object':
      expect(schema.keys, {
        'type',
        'additionalProperties',
        'required',
        'properties',
      }, reason: at);
      expect(schema['additionalProperties'], false, reason: at);
      final fields = schema['properties'] as Json;
      expect(schema['required'], fields.keys, reason: at);
      for (final e in fields.entries) {
        checkSchema(e.value, '$at.${e.key}');
      }
    case 'array':
      expect(schema.keys, {'type', 'items'}, reason: at);
      checkSchema(schema['items'], '$at[]');
    case 'string':
      expect({'type', 'enum'}, containsAll(schema.keys), reason: at);
    case 'integer':
      expect(schema.keys, {'type'}, reason: at);
    default:
      fail('Unexpected schema at $at: $schema');
  }
}

void main() {
  test('every answer schema stays inside the strict subset', () {
    checkSchema(chapterSchema, 'chapter');
    checkSchema(reviewSchema, 'review');
    checkSchema(briefingSchema, 'briefing');
  });

  test('a skipped or extra field is named instead of shifting its row', () {
    Json draft() => answerOf(
      Chapter('v1.section-001', ['小岚是水手。'])
        ..person('lan', '小岚', 1)
        ..add('core_traits', 1, {
          'local_id': 'trait',
          'entity_id': 'lan',
          'value': '水手',
        }),
    );
    final row = decodeChapter(draft(), 'v1.section-001')['core_traits'].single;
    expect(row, {
      'local_id': 'trait',
      'entity_id': 'lan',
      'value': '水手',
      'temporal_context': 'current',
      'assertion': 'explicit',
      'evidence': [
        [p(1), '小岚是水手。'],
      ],
    });
    void rejects(void Function(Json row) edit, String message) {
      final bad = draft();
      edit(bad['core_traits'].single);
      expect(
        () => decodeChapter(bad, 'v1.section-001'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains(message),
          ),
        ),
      );
    }

    // The four cells one real reply left out of an eight-cell row.
    rejects((r) {
      for (final key in [
        'era_id',
        'temporal_context',
        'assertion',
        'attributed_to_id',
      ]) {
        r.remove(key);
      }
    }, 'Missing fields (era_id, temporal_context, assertion,');
    rejects((r) => r['note'] = '', 'Unknown fields (note) at core_traits[0]');
    rejects((r) => r['assertion'] = null, 'Unexpected null');
    rejects((r) => r['evidence'] = [p(1), '小岚'], 'Expected an object');
  });
}
