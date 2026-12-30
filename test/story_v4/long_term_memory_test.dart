import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v4/context_retriever.dart';
import 'package:loremark/story_v4/series_model.dart';
import 'package:loremark/story_v4/series_snapshot.dart';

import 'chapter_fixture.dart';

void main() {
  final log = <Json>[];
  final old =
      Chapter('v1.section-001', [
          '林杉少尉曾叫林珊，在港口队。',
          '林杉指责阿哲迟到。',
          '黑狗来了。',
          '另一位黑狗也来了。',
          '女孩借出图书馆的旧绘本。',
          for (var i = 1; i <= 8; i++) '晓光第$i次踏上征途。',
        ], era: 'port')
        ..era('port', '旧港', 1)
        ..person('lin', '林杉', 1)
        ..add('aliases', 1, {
          'local_id': 'alias',
          'entity_id': 'lin',
          'value': '林珊',
        })
        ..slot('lin', '少尉', 1)
        ..slot('lin', '港口队', 1, key: 'affiliation')
        ..person('zhe', '阿哲', 2)
        ..add('relationships', 2, {
          'local_id': 'conflict',
          'source_id': 'lin',
          'target_id': 'zhe',
          'category': 'bond_or_stance',
          'label': '指责',
          'description': '救援迟到',
        })
        ..person('a', '东平', 3)
        ..person('b', '西平', 4)
        ..person('girl', '女孩', 5)
        ..person('xiao', '晓光', 6);
  old.scene('lin', 2, 2)['participant_ids'] = ['lin', 'zhe'];
  for (final (i, who) in ['a', 'b'].indexed) {
    old.add('aliases', i + 3, {
      'local_id': 'alias$who',
      'entity_id': who,
      'value': '黑狗',
    });
    old.slot(who, i == 0 ? '东岸队' : '西岸队', i + 3, key: 'affiliation');
  }
  old.scene('girl', 5, 5);
  for (var i = 6; i <= 13; i++) {
    old.scene('xiao', i, i);
  }
  final ids = old.commit(log).idMap;
  for (var v = 2; v <= 11; v++) {
    (Chapter('v$v.section-001', [
      '阿哲值夜。',
    ])..scene(ids['zhe']!, 1, 1)).commit(log);
  }

  ChapterContext read(
    String body, {
    int v = 12,
    List<Json> handoffs = const [],
  }) => chapterContext(
    sections: log,
    sectionId: 'v$v.section-001',
    paragraphs: {p(1): body},
    handoffs: handoffs,
  );

  test('M01 a returning minor character restores a closed scene without the co-star', () {
    for (final body in ['林珊来了。', '林杉上尉来了。']) {
      final ctx = read(body);
      expect(
        ctx.visibleIds,
        containsAll([ids['lin'], ids['s0'], ids['s1'], ids['scene1']]),
      );
      expect(ctx.text, isNot(contains('上尉')));
      expect(jsonDecode(ctx.text)['scenes'].single.first, ids['scene1']);
      expect(jsonDecode(ctx.text).containsKey('key_experiences'), isFalse);
      expect(ctx.visibleIds, isNot(contains(ids['conflict'])));
      expect(read(body, v: 1).visibleIds, isEmpty);
    }
    final both = read('阿哲与林珊见面。');
    expect(both.visibleIds, contains(ids['conflict']));
    expect(ids['scene1']!.allMatches(both.text), hasLength(1));
    expect(jsonDecode(both.text).containsKey('key_experiences'), isFalse);
  });

  test('M02 clues only bring a roster, shared aliases distinguish units without state permissions', () {
    final clue = read('图书馆的绘本。');
    expect(clue.visibleIds, containsAll([ids['girl'], ids['scene2']]));
    expect(clue.text, isNot(contains('"cards"')));
    final dogs = read('黑狗新来报到。');
    expect(dogs.text, isNot(contains('"cards"')));
    for (final unit in ['东岸队', '西岸队']) {
      expect(dogs.text, contains('e001'));
      expect(dogs.text, contains(unit));
    }
    expect(dogs.visibleIds, isNot(contains(ids['s2'])));
    expect(dogs.visibleIds, isNot(contains(ids['s3'])));
  });

  test(
    'M04 late backfill only helps the returning actor after the marking volume',
    () {
      final handoffs = <Json>[
        {
          'section_id': 'v10.section-001',
          'key_experiences': [
            for (var i = 3; i <= 10; i++)
              {'entity_id': ids['xiao'], 'record_id': ids['scene$i']},
          ],
        },
      ];
      const body = '晓光来到码头。';
      expect(
        read(body, v: 10, handoffs: handoffs).text,
        read(body, v: 10).text,
      );
      final ctx = read(body, v: 11, handoffs: handoffs);
      expect(jsonDecode(ctx.text)['key_experiences'], hasLength(2));
      expect(read('阿哲独自远行。', handoffs: handoffs).text, isNot(contains('征途')));
      final core = read(
        body,
        v: 11,
        handoffs: [
          {
            ...handoffs.first,
            'core_cast_anchors': [
              {
                'text': '晓光尚在路上。',
                'supporting_record_ids': [ids['scene3']],
              },
            ],
          },
        ],
      );
      expect(core.text, isNot(contains('征途')));
    },
  );

  test('M03 flashback mention keeps the old confirmed rank until an actual appointment', () {
    final sections = List<Json>.of(log);
    final visit =
        Chapter('v12.section-001', ['想起林杉当年还是学员。', '林杉今日任上尉。'], era: 'later')
          ..era('later', '重逢', 2, after: 'e001')
          ..slot(ids['lin']!, '学员', 1, time: 'flashback', era: 'e001')
          ..slot(ids['lin']!, '上尉', 2);
    final next = visit.commit(sections);
    final early = seriesSnapshot(
      sections,
      sectionId: visit.id,
      paragraphId: p(1),
    );
    expect(rowsOf(early, 'history').last['value'], '学员');
    expect(
      rowsOf(
        early,
        'records',
      ).where((r) => r['slot'] == 'role_or_title').single['id'],
      ids['s0'],
    );
    expect(next.snapshot['history'].last['value'], '上尉');
    expect(
      rowsOf(
        next.snapshot,
        'records',
      ).where((r) => r['slot'] == 'role_or_title').single['era_id'],
      'e002',
    );
    expect(read('林珊。').visibleIds, contains(ids['s0']));
  });
}
