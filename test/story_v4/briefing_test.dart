import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v4/briefing_request.dart';
import 'package:loremark/story_v4/chapter_memory.dart';
import 'package:loremark/story_v4/context_retriever.dart';
import 'package:loremark/story_v4/series_model.dart';

import 'chapter_fixture.dart';

Json item(String text, List<String> ids) => {
  'text': text,
  'supporting_record_ids': ids,
};
Json pointer(String who, String id) => {'entity_id': who, 'record_id': id};
Json answer(String at, List<Json> items) => {
  'schema_version': timelineVersion,
  'section_id': at,
  'macro_situation': [],
  'core_cast_anchors': items,
  'active_commitments': [],
};

void main() {
  late List<Json> log;
  late Map<String, String> a;
  late Json first;
  const end = 'v1.section-003';
  setUp(() {
    log = [];
    final old =
        Chapter('v1.section-001', [
            '小岚是船长。',
            '一位陌生人来访。',
            '守钟人布置了旧宅。',
            '小岚约好去垂钓。',
          ], era: 'port')
          ..era('port', '港口', 1)
          ..person('lan', '小岚', 1)
          ..slot('lan', '船长', 1)
          ..person('visitor', '陌生人', 2)
          ..person('guest', '守钟人', 3)
          ..slot('guest', '深山隐士', 3)
          ..scene('visitor', 2, 2)
          ..scene('guest', 3, 3)
          ..scene('lan', 4, 4, open: true);
    a = old.commit(log).idMap;
    final risk = Chapter(end, ['风暴中小岚下落不明。', '陌生人仍在等。'])
      ..slot('c001', '下落不明（风暴）', 1, key: 'vital_status')
      ..scene('c001', 1, 1);
    final b = risk.commit(log).idMap;
    first =
        answer(end, [
            item('小岚是船长。', [a['s0']!]),
            item('小岚下落不明。', [b['s0']!]),
            item('小岚是船长，下落不明。', [a['s0']!, b['s0']!]),
            item('港口的访客姓名未明。', [a['scene1']!]),
          ])
          ..['active_commitments'] = [
            item('垂钓之约。', [a['scene3']!]),
          ];
  });

  test('M05/06 old evidence expires atomically across rescue, reveal and resolution', () {
    final req = briefingRequest(sections: log, volume: 'v1');
    req.validate(first);
    expect(req.coverage, ['v1.section-001', end]);
    final change = Chapter('v2.section-001', ['小岚平安归来。', '陌生人就是阿哲。', '垂钓结束。'])
      ..slot('c001', '存活', 1, key: 'vital_status')
      ..person('zhe', '阿哲', 2)
      ..add('identity_links', 2, {
        'local_id': 'link',
        'source_id': 'c002',
        'target_id': 'zhe',
        'reveal_paragraph_id': p(2),
      })
      ..add('transitions', 3, {
        'local_id': 'done',
        'action': 'resolve',
        'target_record_id': a['scene3'],
        'description': '已兑现',
      });
    final c = change.commit(log).idMap;
    Json before(String at) => jsonDecode(
      chapterContext(
        sections: log,
        sectionId: at,
        paragraphs: {p(1): '小岚出发。'},
        handoffs: [first],
      ).text,
    );
    expect(before(change.id)['prior_briefing'], hasLength(5));
    expect(before('v2.section-002')['prior_briefing'], [
      ['core_cast_anchors', '小岚是船长。'],
    ]);
    expect(before(change.id)['prior_briefing'], hasLength(5));
    final refresh = briefingRequest(
      sections: log,
      volume: 'v2',
      handoffs: [first],
    );
    expect(
      refresh.input.keys,
      unorderedEquals(['prior_briefing', 'delta', 'scenes', 'cast']),
    );
    expect(refresh.request, isNot(contains('深山隐士')));
    expect(refresh.request, isNot(contains('布置了旧宅')));
    expect(refresh.request, isNot(contains('陌生人来访')));
    expect(refresh.request, contains('存活'));
    expect(refresh.request, contains(c['s0']));
    expect(
      refresh.input['prior_briefing']['core_cast_anchors'][1]['invalid'],
      isNotEmpty,
    );
    expect(
      () => refresh.validate({...first, 'section_id': change.id}),
      throwsFormatException,
    );
    expect(
      () => refresh.validate(
        answer(change.id, [
          item('还有约定。', [a['scene3']!]),
        ]),
      ),
      throwsFormatException,
    );
    final next = answer(change.id, [
      item('小岚是船长。', [a['s0']!]),
      item('小岚存活。', [c['s0']!]),
    ]);
    refresh.validate(next);
    final third = chapterContext(
      sections: log,
      sectionId: 'v3.section-001',
      paragraphs: {p(1): '天亮了。'},
      handoffs: [first, next],
    );
    expect(third.text, isNot(contains('垂钓')));
    expect(third.text, contains('小岚存活'));
    expect(briefingRequest(sections: log, volume: 'v1').request, req.request);
  });

  test('M07 limits count text runes alone and reject unsupported, contradictory or malformed answers', () {
    final req = briefingRequest(sections: log, volume: 'v1');
    final refs = [a['s0']!, a['scene1']!, a['scene2']!, a['scene3']!];
    Json draft(int length, int count) => answer(end, [
      item('🚢' * (length - count + 1), refs),
      for (var i = 1; i < count; i++) item('夜', [a['s0']!]),
    ])..['key_experiences'] = [pointer('c001', a['scene3']!)];
    final stats = req.validate(draft(1850, 32));
    expect(stats['runes'], 1850);
    expect(stats['entries'], 32);
    expect(
      stats['observations'],
      containsAll(['over_1800_runes', 'over_30_entries', 'over_3_supports']),
    );
    expect(req.validate(draft(3000, 1))['runes'], 3000);
    for (final bad in [
      draft(3001, 1),
      {...first, 'schema_version': '3.0'},
      {...first, 'section_id': 'v1.section-001'},
      {...first, 'open_mysteries_focus': []},
      {...first}..remove('active_commitments'),
      answer(end, [item('缺证', [])]),
      answer(end, [
        item('重复', [a['s0']!, a['s0']!]),
      ]),
      answer(end, [
        item('未读', ['f999999']),
      ]),
      answer(end, [
        item('小岚平安无事。', [a['s0']!]),
      ]),
      answer(end, [
        item('小岚已经阵亡。', [a['s0']!]),
      ]),
      for (final mark in [
        pointer('c999', a['scene1']!),
        pointer('c001', a['scene1']!),
        pointer('c001', 'f999999'),
        pointer('c001', a['nameslan']!),
        {...pointer('c001', a['s0']!), 'text': '额外文字'},
      ])
        {
          ...first,
          'key_experiences': [mark],
        },
    ]) {
      expect(
        () => req.validate(bad),
        throwsFormatException,
        reason: bad.keys.toString(),
      );
    }
  });

  test('M04 restrict backfills to known authorized scenes, with a real participant only', () {
    final next = Chapter('v2.section-001', ['陌生人回忆起那个夜晚。'])
      ..scene('c002', 1, 1);
    next.commit(log);
    final late = answer(next.id, [])
      ..['key_experiences'] = [pointer('c002', a['scene1']!)];
    final req = briefingRequest(
      sections: log,
      volume: 'v2',
      backfill: [a['scene1']!],
    );
    req.validate(late);
    expect(req.request, isNot(contains('陌生人来访')));
    expect(
      () => briefingRequest(sections: log, volume: 'v2').validate(late),
      throwsFormatException,
    );
    expect(
      () => briefingRequest(sections: log, volume: 'v2', backfill: [a['s0']!]),
      throwsFormatException,
    );
    expect(
      () => req.validate(
        answer(next.id, [
          item('不能拿补标当依据', [a['scene1']!]),
        ]),
      ),
      throwsFormatException,
    );
  });

  test('M08 fourteen volumes keep prior closed scenes, old cast and prior prompts out of the refresh', () {
    final memory = <Json>[first];
    final sizes = <int>[];
    for (var v = 2; v <= 14; v++) {
      final section = Chapter('v$v.section-001', ['小岚第$v次出海。', '游客$v点亮火把。'])
        ..person('visitor', '旅客$v', 2)
        ..scene('c001', 1, 1)
        ..scene('visitor', 2, 2);
      final ids = section.commit(log).idMap;
      final req = briefingRequest(
        sections: log,
        volume: 'v$v',
        handoffs: memory,
      );
      expect(req.input['scenes'], hasLength(2));
      expect(req.request, isNot(contains('深山隐士')));
      if (v > 2) {
        expect(req.request, isNot(contains('游客${v - 1}点亮火把')));
        sizes.add(byteCount(req.request));
      }
      final result = answer(section.id, [
        item('小岚是船长。', [a['s0']!]),
      ])..['key_experiences'] = [pointer('c001', ids['scene1']!)];
      req.validate(result);
      memory.add(result);
    }
    expect(sizes.last, lessThan(sizes.first + 80));
    expect(briefingKeys, hasLength(3));
  });
}
