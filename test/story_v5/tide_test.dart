import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v4/series_model.dart';
import 'package:loremark/story_v5/ledger.dart';
import 'package:loremark/story_v5/memory.dart';

import '../../tool/story_v5/archive.dart';

// A real model's unedited archive of an original story. Test the boundaries
// and the evidence paths, not the correctness of every generated assertion.
void main() {
  final story = readArchive(File('test/fixtures/story_v5/tide.json'));
  final entries = rowsOf(story, 'entries');
  const last = 'v14.section-001';

  test('rereading a past appointment does not erase a later one', () {
    final view = ReadingView.at(entries, 'v4.section-001', 'p0003');
    final changes = rowsOf(view.snapshot(entity: 'E4'), 'changes');
    final jobs = changes.where((c) => c['kind'] == '身份职责');
    expect(jobs.map((r) => r['period']), ['灯历二十年', '灯历九年深秋']);
    expect(
      ReadingView.at(
        entries,
        last,
        'p0006',
      ).names.where((n) => n['name'] == '邵川').map((n) => n['ref']).toSet(),
      {'E6', 'E11'},
    );
    final groups = ReadingView.at(entries, last, 'p0006').groups;
    expect(groups.canonical('E6'), isNot(groups.canonical('E11')));
  });

  test(
    'old scene, clipped source, confirmation and rollback stay distinct',
    () {
      final w = readingWindow(entries, last, 'p0004');
      final history = w['background']['旧场'] as List;
      const locator = 'v1.section-001/p0001';
      expect(history.map((r) => r.first), contains(locator));
      final original = sceneSource(entries, last, 'p0004', locator);
      expect(original['paragraphs']['p0003'], contains('等我本人回来取'));
      expect(w['paragraphs'], isNot(contains('p0005')));
      final cut = readerPrefix(story, last, 'p0005');
      expect(rowsOf(cut.base, 'entries'), hasLength(13));
      expect(cut.pending!['paragraphs']['p0005'], contains('认出了她'));
      expect(cut.pending!['paragraphs'], isNot(contains('p0006')));

      Json card(String at, String id) =>
          ReadingView.at(entries, last, at).snapshot(entity: id);
      final before = card('p0004', 'E2');
      expect(jsonEncode(before), isNot(contains('唐素')));
      expect(card('p0005', 'E2'), before);
      final after = card('p0006', 'E2');
      expect(after, card('p0006', 'E19'));
      expect(rowsOf(after, 'links').single['at'], 'p0005');
      expect(
        rowsOf(after, 'scenes').map((s) => s['section']),
        containsAll(['v1.section-001', last]),
      );
      expect(card('p0004', 'E2'), before);
    },
  );
}
