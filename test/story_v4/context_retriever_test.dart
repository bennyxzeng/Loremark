import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v4/context_retriever.dart';
import 'package:loremark/story_v4/series_merge.dart';
import 'package:loremark/story_v4/series_model.dart';

import 'chapter_fixture.dart';

Json note(String text, List<String> refs) => {
  'text': text,
  'supporting_record_ids': refs,
};

void main() {
  late List<Json> log;
  late List<Json> memory;
  setUp(() {
    log = [];
    memory = [];
  });
  ChapterContext read(String section, String text, {int? budget = 45000}) =>
      chapterContext(
        sections: log,
        sectionId: section,
        paragraphs: {p(1): text},
        handoffs: memory,
        softBytes: budget,
      );

  test('RL01 use only current briefing text without recursively expanding its support', () {
    final old =
        Chapter('v1.section-001', [
            '小岚是学徒。',
            '石叔保管过钥匙。',
            '港口还等援军。',
            '守夜。',
            '听潮。',
          ], era: 'port')
          ..era('port', '旧港', 1)
          ..person('lan', '小岚', 1)
          ..person('shi', '石叔', 2)
          ..slot('lan', '学徒', 1)
          ..scene('shi', 2, 2)
          ..scene('lan', 3, 3, open: true)
          ..scene('lan', 4, 4)
          ..scene('lan', 5, 5);
    final a = old.commit(log).idMap;
    memory.add({
      'section_id': old.id,
      'macro_situation': [
        note('曾有保管人。', [a['scene1']!]),
        note('援军未到。', [a['scene2']!]),
        note('学徒和保管人。', [a['s0']!, a['scene1']!]),
      ],
    });
    final second = Chapter('v2.section-001', ['援军抵达。', '小岚升任船长。'])
      ..slot('c001', '船长', 2)
      ..add('transitions', 1, {
        'local_id': 'done',
        'action': 'resolve',
        'target_record_id': a['scene2'],
        'description': '援军抵达',
      })
      ..scene('c001', 2, 2);
    final b = second.commit(log).idMap;
    final before = read(second.id, '出门。');
    expect(before.text, contains('学徒和保管人。'));
    expect(before.text, isNot(contains('石叔')));
    final after = read('v2.section-002', '小岚升任船长。');
    expect(jsonDecode(after.text)['prior_briefing'], [
      ['macro_situation', '曾有保管人。'],
    ]);
    expect(after.metrics['stale_briefing'], hasLength(2));
    expect(after.visibleIds, isNot(contains(a['scene1'])));
    expect(after.text, isNot(contains('钥匙')));
    expect(after.text, isNot(contains('石叔')));
    expect(after.text, isNot(contains('supporting_record_ids')));
    for (final id in [b['s0']!, b['scene1']!]) {
      expect(id.allMatches(after.text), hasLength(1));
      expect(after.metrics['candidates'][id]['sources'].length, greaterThan(1));
    }
    expect(read(second.id, '出门。').text, before.text);
    expect(read('v3.section-001', '出门。').text, isNot(contains('保管人')));
    memory.single['macro_situation'] = [
      note('石叔曾任保管人。', [a['scene1']!]),
    ];
    final named = read('v2.section-002', '出门。');
    expect(jsonDecode(named.text)['roster'], [
      [a['shi'], 'character', '石叔'],
      [a['lan'], 'character', '小岚'],
    ]);
    expect(named.visibleIds, isNot(contains(a['namesshi'])));
    expect(named.visibleIds, isNot(contains(a['scene1'])));
  });

  test('RL06 a hook restores a closed scene with a roster only, excluding withdrawn facts', () {
    final first =
        Chapter('v1.section-001', ['守塔人独自值班。', '钟响。', '天亮。'], era: 'port')
          ..era('port', '旧港', 1)
          ..person('guard', '守塔人', 1, tag: '藏有旧钥匙')
          ..slot('guard', '巡查灯塔', 1, key: 'active_goal');
    first.scene('guard', 1, 1, open: true)['hooks'] = ['晨星徽章'];
    first.scene('guard', 2, 2)['hooks'] = ['水晶信封'];
    first.scene('guard', 3, 3);
    final a = first.commit(log).idMap;
    final next = Chapter('v1.section-002', ['换班。'])
      ..add('transitions', 1, {
        'local_id': 'done',
        'action': 'resolve',
        'target_record_id': a['scene1'],
        'description': '换班',
      })
      ..add('transitions', 1, {
        'local_id': 'withdraw',
        'action': 'retract',
        'target_record_id': a['scene2'],
        'description': '纠正',
      });
    next.commit(log);
    final ctx = read('v1.section-003', '有人拿出晨星徽章和水晶信封。');
    final data = jsonDecode(ctx.text);
    expect(data['scenes'].single.sublist(7), [
      '守塔人独自值班。',
      'closed',
      ['晨星徽章'],
    ]);
    expect(ctx.metrics['candidates'][a['scene1']]['sources'], contains('hook'));
    expect(data['roster'], [
      [a['guard'], 'character', '守塔人'],
    ]);
    expect(ctx.text, isNot(contains('巡查灯塔')));
    expect(ctx.text, isNot(contains('旧钥匙')));
    expect(ctx.visibleIds, isNot(contains(a['scene2'])));
    expect(ctx.visibleIds, isNot(contains(a['s0'])));
  });

  test('RL02 two tiers, exact aliases, one organization step and no implicit name merges', () {
    final first =
        Chapter('v1.section-001', [
            '小岚在远洋队和老钟同船，号称蓝羽。',
            '两名黑狗各有来历。',
            '小岚与海燕修好旧船。',
          ], era: 'sea')
          ..era('sea', '远洋', 1)
          ..person('lan', '小岚', 1)
          ..person('fleet', '远洋队', 1, kind: 'organization')
          ..person('other', '老钟', 1)
          ..person('dogA', '黑狗', 2, tag: '东岸领航员')
          ..person('dogB', '黑狗', 2, tag: '西岸船长')
          ..person('yan', '海燕', 3, tag: '不应传出的辨识标签')
          ..add('aliases', 1, {
            'local_id': 'alias',
            'entity_id': 'lan',
            'value': '蓝羽',
          })
          ..slot('yan', '厨师', 3)
          ..slot('fleet', '搜救', 1, key: 'active_mission')
          ..add('core_traits', 1, {
            'local_id': 'skill',
            'entity_id': 'lan',
            'value': '通晓星图',
          });
    for (final member in ['lan', 'other']) {
      first.slot(member, '远洋队', 1, key: 'affiliation')['related_entity_ids'] = [
        'fleet',
      ];
    }
    first.scene('yan', 3, 3)['participant_ids'] = ['lan', 'yan'];
    final a = first.commit(log).idMap;
    final ctx = read('v1.section-002', '蓝羽听见黑狗的叫声。');
    final data = jsonDecode(ctx.text);
    expect(data['cards'], hasLength(1));
    expect(ctx.text, contains('搜救'));
    expect(ctx.text, contains('通晓星图'));
    expect(ctx.text, isNot(contains('老钟')));
    expect(ctx.text, isNot(contains('厨师')));
    expect(ctx.text, isNot(contains('不应传出')));
    expect(
      data['roster'],
      unorderedEquals([
        [a['fleet'], 'organization', '远洋队'],
        [a['yan'], 'character', '海燕'],
        [a['dogA'], 'character', '黑狗', '东岸领航员'],
        [a['dogB'], 'character', '黑狗', '西岸船长'],
      ]),
    );
    expect(
      ctx.visibleIds,
      containsAll([a['yan'], a['lan'], a['alias'], a['skill'], a['s1']]),
    );
    for (final key in [
      'namesyan',
      'disambiguatorsyan',
      'disambiguatorsdogA',
      'other',
      's0',
      's3',
    ]) {
      expect(ctx.visibleIds, isNot(contains(a[key])));
    }
    final direct = read('v1.section-002', '海燕');
    expect(direct.text, contains('厨师'));
    expect(direct.visibleIds, contains(a['disambiguatorsyan']));
    final illegal = Chapter('v1.section-002', ['蓝羽听见黑狗的叫声。'])
      ..add('transitions', 1, {
        'local_id': 'change',
        'action': 'retract',
        'target_record_id': a['disambiguatorsyan'],
        'description': '撤下标签',
      });
    expect(
      () => mergeTimelineChapter(
        sections: log,
        sectionId: illegal.id,
        paragraphs: illegal.paragraphs,
        draft: illegal.draft,
        visibleIds: ctx.visibleIds,
      ),
      throwsFormatException,
    );
  });

  test('RL03–05 latest tagged risk, two closing scenes, historical states and rollback', () {
    final port =
        Chapter('v1.section-001', [
            '小岚是见习生，哥哥留下领巾。',
            '小岚和陆明约好吃饭。',
            '小岚为何苦笑？',
          ], era: 'port')
          ..era('port', '旧港', 1)
          ..person('lan', '小岚', 1)
          ..person('lu', '陆明', 2)
          ..slot('lan', '见习生', 1)
          ..slot('lan', '存活', 1, key: 'vital_status')
          ..scene('lan', 1, 1)
          ..scene('lan', 2, 2, open: true)
          ..scene('lan', 3, 3);
    final a = port.commit(log).idMap;
    final sea =
        Chapter('v2.section-001', [
            '几年后，小岚当了船长。',
            '雾散。',
            '码头守卫在岗。',
            '炮击码头，小岚安危未明。',
          ], era: 'sea')
          ..era('sea', '远洋', 1, after: 'e001')
          ..person('guard', '守卫甲', 3, tag: '隐藏身份标签')
          ..slot('c001', '船长', 1)
          ..slot('c001', '安危未明（遭炮击）', 4, key: 'vital_status')
          ..scene('c001', 2, 2)
          ..scene('guard', 3, 3)
          ..scene('c001', 4, 4);
    final b = sea.commit(log).idMap;
    const next = 'v3.section-001';
    final rescued = Chapter(next, ['小岚从瓦砾里爬出来。'])
      ..slot('c001', '存活', 1, key: 'vital_status');
    final c = rescued.commit(log).idMap;
    final back = read(sea.id, '小岚');
    expect(back.text, contains('存活'));
    expect(back.text, isNot(contains('远洋')));
    for (final body in ['她从瓦砾里爬出来。', '小岚十二岁时，哥哥留下了领巾。']) {
      final ctx = read(next, body);
      final data = jsonDecode(ctx.text);
      expect(data['recent_scenes'], hasLength(2));
      expect(
        ctx.visibleIds,
        containsAll([b['scene2'], b['scene3'], 'e001', 'e002']),
      );
      expect(ctx.text, isNot(contains('隐藏身份')));
      expect(ctx.text, isNot(contains('苦笑')));
      expect(ctx.text, isNot(contains('吃饭')));
      expect(ctx.visibleIds, isNot(contains(c['s0'])));
      if (body.startsWith('她')) {
        expect(data.containsKey('cards'), isFalse);
        expect(ctx.text, contains('炮击码头'));
      } else {
        expect(ctx.visibleIds, containsAll([a['scene1'], b['s1']]));
        expect(ctx.text, contains('安危未明（遭炮击）'));
        expect(data['historical_states'].first.sublist(2, 6), [
          'e001',
          'c001',
          'role_or_title',
          '见习生',
        ]);
        expect(data['state_slots'].last.sublist(2, 5), [
          'e002',
          'c001',
          'vital_status',
        ]);
      }
    }
    final after = read('v3.section-002', '小岚');
    expect(after.visibleIds, contains(c['s0']));
    expect(after.text, isNot(contains('安危未明')));
    expect(read(next, '小岚').visibleIds, contains(b['s1']));
    expect(read('v3.section-002', '小岚').text, after.text);
  });

  test(
    'only revealed identities expand, invalidating an old anonymous briefing',
    () {
      final old = Chapter('v1.section-001', ['船客上岸。', '小岚是水手。'], era: 'port')
        ..era('port', '旧港', 1)
        ..person('visitor', '船客', 1)
        ..person('lan', '小岚', 2)
        ..slot('lan', '水手', 2);
      final a = old.commit(log).idMap;
      final reveal = Chapter('v2.section-001', ['船客就是小岚。'])
        ..add('identity_links', 1, {
          'local_id': 'found',
          'source_id': 'c001',
          'target_id': 'c002',
          'reveal_paragraph_id': p(1),
        });
      final b = reveal.commit(log).idMap;
      memory.addAll([
        {
          'section_id': old.id,
          'core_cast_anchors': [
            note('身份未明', [a['namesvisitor']!]),
          ],
        },
        {
          'section_id': reveal.id,
          'core_cast_anchors': [
            note('未来提要', [b['found']!]),
          ],
        },
      ]);
      final before = read(reveal.id, '船客');
      expect(before.text, contains('身份未明'));
      expect(before.text, isNot(contains('小岚')));
      final after = read('v2.section-002', '船客');
      expect(after.text, contains('水手'));
      expect(after.text, isNot(contains('身份未明')));
      expect(after.text, isNot(contains('未来提要')));
      expect(after.visibleIds, contains(b['found']));
      expect(read(reveal.id, '船客').text, before.text);
    },
  );
}
