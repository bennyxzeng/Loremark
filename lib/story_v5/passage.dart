import 'dart:convert';

import '../story_v4/answer_schema.dart';
import '../story_v4/series_model.dart';

const sourceLimit = 14000;
const backgroundLimit = 13000;
const outputReserve = 20000;
const contextLimit = 100000;
const kinds = ['人物', '组织', '地点'];
const modes = ['主线', '倒叙', '预叙', '设想', '未定'];
const changes = ['身份职责', '安危', '能力限制', '目标约定', '关系', '认知', '世界'];
const bases = ['事实', '认知', '转述', '打算'];

final passageSchema = objectSchema({
  'names': listSchema(
    objectSchema({
      'ref': textSchema,
      'kind': choiceSchema(kinds),
      'at': textSchema,
      'name': textSchema,
    }),
  ),
  'links': listSchema(
    objectSchema({
      'a': textSchema,
      'b': textSchema,
      'at': textSchema,
      'quote': textSchema,
    }),
  ),
  'scenes': listSchema(
    objectSchema({
      'end': textSchema,
      'period': textSchema,
      'mode': choiceSchema(modes),
      'present': listSchema(textSchema),
      'summary': textSchema,
    }),
  ),
  'changes': listSchema(
    objectSchema({
      'who': textSchema,
      'other': nullableText,
      'kind': choiceSchema(changes),
      'basis': choiceSchema(bases),
      'text': textSchema,
      'at': textSchema,
      'quote': textSchema,
    }),
  ),
});

int bytes(String value) => utf8.encode(value).length;

class Passage {
  Passage(this.section, this.source);
  final String section;
  final Map<String, String> source;
  String get first => source.keys.first;
  String get last => source.keys.last;
  String get id => '$section.$first-$last';
  String get body => jsonEncode(source);

  /// Bound the *encoded* map, including paragraph numbers and JSON escapes.
  /// A natural break is preferred when it won't leave a tiny leading piece.
  static Iterable<Passage> split(Json chapter, {int firstNumber = 1}) sync* {
    final section = textOf(chapter['section_id'], 'section_id');
    compareSeriesSections(section, section);
    final rows = (chapter['paragraphs'] as Json).entries.toList()
      ..sort(
        (a, b) => paragraphNumber(a.key).compareTo(paragraphNumber(b.key)),
      );
    require(rows.isNotEmpty, 'Empty section $section');
    final sizes = <int>[];
    for (final (i, row) in rows.indexed) {
      require(
        row.key == paragraphId(firstNumber + i),
        'Missing paragraph in $section before ${row.key}',
      );
      final text = textOf(row.value, row.key);
      final size = bytes(jsonEncode({row.key: text})) - 1;
      require(
        size + 1 <= sourceLimit,
        'Paragraph exceeds passage limit $section ${row.key}',
      );
      sizes.add(size);
    }
    for (var start = 0; start < rows.length;) {
      var end = start, size = 1, natural = start;
      while (end < rows.length && size + sizes[end] <= sourceLimit) {
        if (size >= sourceLimit ~/ 3 && _divider.hasMatch(rows[end].value)) {
          natural = end;
        }
        size += sizes[end++];
      }
      if (end < rows.length && natural > start) end = natural;
      yield Passage(section, {
        for (final row in rows.getRange(start, end))
          row.key: row.value as String,
      });
      start = end;
    }
  }

  static final _divider = RegExp(r'^\s*[†‡＊*◆◇■□●○★☆※✦✧]{1,8}\s*$');
}
