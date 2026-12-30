import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v4/chapter_audit.dart';
import 'package:loremark/story_v4/chapter_request.dart';
import 'package:loremark/story_v4/series_model.dart';
import 'package:loremark/story_v4/series_snapshot.dart';
import 'package:loremark/story_v4/story_matching.dart';

import 'chapter_fixture.dart';

void main() {
  late List<Json> log;
  setUp(() => log = []);
  StoryIndex seed(List<String> names, {String kind = 'organization'}) {
    final c = Chapter('v1.section-001', names, era: 'port')
      ..era('port', '旧港', 1);
    for (final (i, name) in names.indexed) {
      c.person('key$i', name, i + 1, kind: kind);
    }
    c.commit(log);
    return StoryIndex(seriesSnapshot(log));
  }

  ChapterRequest request(Chapter c) =>
      chapterRequest(sections: log, sectionId: c.id, paragraphs: c.paragraphs);
  ChapterAudit audit(Chapter c) => auditChapter(request(c), answerOf(c));
  Chapter propose(String name, {String kind = 'organization'}) =>
      Chapter('v2.section-001', ['$name发来消息。'])
        ..person('candidate', name, 1, kind: kind);

  for (final kind in ['organization', 'location']) {
    test('E04 $kind ordered abbreviations are candidates in both stages', () {
      final index = seed(['先进技术研究局', '特别士官学校', '第八六独立机动打击群'], kind: kind);
      for (final (i, word) in ['先技研', '特士校', '打击群'].indexed) {
        final id = index.names.keys.elementAt(i);
        final c = propose(word, kind: kind);
        final matches = index.search(c.lines);
        expect(matches.direct, isEmpty);
        expect(matches.hints, {id}, reason: word);
        final bg = jsonDecode(request(c).context.text);
        expect(bg['roster'].single[2], index.names[id]);
        expect(audit(c).issues.single['target'], id);
      }
      for (final word in ['研技先', '进技研', '先。技研']) {
        expect(index.search([word]).hints, isEmpty, reason: word);
      }
    });
  }

  test('E04 shared tails cannot bypass uniqueness through fuzzy matching', () {
    final index = seed(['东岸共和国', '西岸共和国', '甲研究局', '乙研究局', '云海魔法学院', '龙城魔法学院']);
    for (final word in ['共和国', '研究局', '魔法学院']) {
      expect(index.search(['欢迎来到$word。']).hints, isEmpty, reason: word);
      expect(audit(propose(word)).issues, isEmpty, reason: word);
    }
    final early = StoryIndex(
      seriesSnapshot(
        log,
        sectionId: log.single['section_id'],
        paragraphId: p(1),
      ),
    );
    expect(early.search(['共和国']).hints, {'g001'});
  });

  for (final (full, alias, other) in [
    ('FOB一三', 'FOB13', 'FOB一五'),
    ('FOB十三', 'fob１３', 'FOB130'),
    ('Area八六', 'Area86', 'Area85'),
    ('第一八中队', '第十八中队', '第一七中队'),
    ('第八五区', '第85区', '第八六区'),
  ]) {
    test('E04 $full matches $alias but never $other', () {
      final index = seed([full]);
      expect(index.search(['到达$alias。']).direct, {'g001'});
      expect(audit(propose(alias)).issues.single['kind'], 'name_collision');
      final miss = index.search(['到达$other。']);
      expect({...miss.hints, ...miss.direct}, isEmpty);
      expect(audit(propose(other)).issues, isEmpty);
    });
  }

  test(
    'E04 neither numeric nor structural normalization applies to people',
    () {
      final index = seed([
        '一郎',
        '千夏',
        '百合',
        '先进技术研究局',
        'FOB一三',
      ], kind: 'character');
      for (final (i, name) in ['一郎', '千夏', '百合'].indexed) {
        expect(index.search([name]).direct, {index.names.keys.elementAt(i)});
      }
      for (final word in ['先技研', '研究局', '1郎', '1000夏', '100合', 'FOB13']) {
        expect(index.search([word]).direct, isEmpty);
        expect(audit(propose(word, kind: 'character')).issues, isEmpty);
      }
    },
  );

  test(
    'E05 isolated names and titles never identify a person or trigger review',
    () {
      const weak = [
        '雷',
        '哥哥',
        '队长',
        '医生',
        '少校',
        '上校',
        '中尉',
        '少尉',
        '大尉',
        '司令',
        '殿下',
        '陛下',
      ];
      final index = seed(weak, kind: 'character');
      for (final word in weak) {
        expect(index.search(['$word说话了。']).direct, isEmpty, reason: word);
        expect(
          audit(propose(word, kind: 'character')).issues,
          isEmpty,
          reason: word,
        );
      }
    },
  );

  test('E04 ordinal prefixes, canonical alias counts and separate kinds', () {
    final c =
        Chapter('v1.section-001', [
            '第九特别士官学校',
            '北风研究局',
            '北风研究局又称海边研究局。',
            '东岸研究局',
          ], era: 'port')
          ..era('port', '秋季', 1)
          ..person('school', '第九特别士官学校', 1, kind: 'organization')
          ..person('lab', '北风研究局', 2, kind: 'organization')
          ..add('aliases', 3, {
            'local_id': 'alt',
            'entity_id': 'lab',
            'value': '海边研究局',
          })
          ..person('place', '东岸研究局', 4, kind: 'location');
    final index = StoryIndex(c.commit(log).snapshot);
    expect(index.search(['研究局']).hints, {'g002', 'l001'});
    expect(audit(propose('研究局')).issues.single['target'], 'g002');
    expect(index.search(['特士校']).hints, {'g001'});
    expect(audit(propose('特士校')).issues.single['target'], 'g001');
  });
}
