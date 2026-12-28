import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_update/story_book.dart';
import 'package:loremark/story_v3/series_inputs.dart';

void main() {
  const path = 'test/fixtures/story_update';
  test(
    'bonus selection preserves original section IDs and reports omissions',
    () {
      final archive = ZipDecoder().decodeBytes(
        File('$path/story.epub').readAsBytesSync(),
      );
      const nav = 'OEBPS/nav.xhtml';
      final toc = utf8
          .decode(archive.findFile(nav)!.content)
          .replaceFirst('Prologue', '书店特典')
          .replaceFirst('Chapter 3: Aftermath', 'Bonus chapter');
      archive.addFile(ArchiveFile.string(nav, toc));
      final book = SeriesInputs(
        StoryBook.open(ZipEncoder().encodeBytes(archive)),
      );
      final main = book.select('v2');
      expect(main['targets'], [
        'v2.section-002',
        'v2.section-003',
        'v2.section-004',
      ]);
      expect(main['coverage']['partial'], isFalse);
      expect(main['coverage']['omitted_bonus'], [
        'v2.section-001',
        'v2.section-005',
      ]);
      expect(book.select('v2', includeBonus: true)['targets'], hasLength(5));
      expect(book.select('v2', through: 'section-002')['targets'], [
        'v2.section-002',
      ]);
      final sample = book.select('v2', sections: ['1', '005']);
      expect(sample['targets'], ['v2.section-001', 'v2.section-005']);
      expect(sample['coverage']['omitted_main'], main['targets']);
      expect(sample['coverage']['partial'], isTrue);
      for (final ids in [
        ['002', '002'],
        ['003', '002'],
        ['999'],
      ]) {
        expect(() => book.select('v2', sections: ids), throwsFormatException);
      }
    },
  );

  test('blocked main section cannot silently disappear from an ingest', () {
    final book = SeriesInputs(
      StoryBook.open(File('$path/blocked_later.epub').readAsBytesSync()),
    );
    expect(() => book.select('v1'), throwsFormatException);
    expect(book.select('v1', through: '001')['coverage']['partial'], isTrue);
  });
}
