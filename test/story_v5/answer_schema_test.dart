import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v5/ledger.dart';
import 'package:loremark/story_v5/passage.dart';
import 'package:loremark/story_v5/series_model.dart';

import 'ledger_test.dart' show draft, sample;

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
    default:
      fail('Unexpected schema at $at: $schema');
  }
}

void main() {
  test('every answer schema stays inside the strict subset', () {
    checkSchema(passageSchema, 'passage');
  });

  test(
    'missing nullable fields and unexpected keys reject the whole answer',
    () {
      for (final answer in [
        draft()..remove('links'),
        draft()..['extra'] = [],
        draft()..['changes'].single.remove('other'),
        draft()..['scenes'].first['extra'] = 'unknown',
      ]) {
        final log = Ledger();
        expect(() => log.append(sample, answer, {}), throwsFormatException);
        expect(log.entries, isEmpty);
      }
    },
  );
}
