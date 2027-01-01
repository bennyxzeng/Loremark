import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v5/passage.dart';
import 'package:loremark/story_v5/series_model.dart';

void main() {
  Iterable<Passage> cut(Json paragraphs) => Passage.split({
    'section_id': 'v14.section-010',
    'paragraphs': paragraphs,
  });

  test(
    'long chapters include all paragraphs exactly once, in reading order',
    () {
      final source = {
        for (var i = 2200; i > 0; i--) paragraphId(i): '第$i段 "雪"\n🌲' * 5,
      };
      final pieces = cut(source).toList();
      expect(pieces.length, greaterThan(10));
      expect(
        pieces.every((p) => utf8.encode(p.body).length <= sourceLimit),
        isTrue,
      );
      final rebuilt = {for (final p in pieces) ...p.source};
      expect(rebuilt, source);
      expect(rebuilt.keys, source.keys.toList().reversed);
      expect(pieces.last.last, 'p2200');
    },
  );
  test(
    'prefer a scene break, keep the divider and never split a paragraph',
    () {
      final pieces = cut({
        'p0001': '雨' * 1800,
        'p0002': '※※※',
        'p0003': '雪' * 1600,
        'p0004': '风' * 1800,
      });
      expect(pieces.first.last, 'p0001');
      expect(pieces.last.first, 'p0002');
      expect(pieces.last.last, 'p0004');
    },
  );
  test('fail before sending an incomplete or unsplittable source', () {
    for (final input in <Json>[
      {},
      {'p0002': '断篇'},
      {'p0001': '一' * sourceLimit},
    ]) {
      expect(() => cut(input).toList(), throwsFormatException);
    }
  });
}
