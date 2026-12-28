import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v3/conflict_auditor.dart';
import 'package:loremark/story_v3/context_retriever.dart';
import 'package:loremark/story_v3/series_merge.dart';
import 'package:loremark/story_v3/series_model.dart';

import 'context_fixture.dart';

List<V3Json> _issues(DraftAudit plan) => v3Rows(plan.packets.single, 'issues');

List<V3Json> _answer(DraftAudit plan, List Function(String target) choose) => [
  {
    'decisions': [
      for (final i in _issues(plan)) [i['id'], ...choose(i['target'])],
    ],
  },
];

List _transition(
  String action,
  String pid,
  String quote, {
  String assertion = 'explicit',
}) => [
  'transition',
  [
    action,
    '此事已有变化',
    assertion,
    [
      [pid, quote],
    ],
  ],
];

const _keep = ['keep', null];
const _inferred = [
  'inferred',
  null,
  'current',
  [
    ['p0005', quote],
  ],
];

void main() {
  test('campus visit does not establish enrollment, with or without a proposed transition', () {
    final a = Archive()
      ..entity('c001', '青')
      ..entity('c002', '学姐');
    a.groups.add(['c001', 'c002']);
    final school = a.slot('c001', 'affiliation', '东校');
    for (final mode in [
      'weak_fact',
      'weak_change',
      'both',
      'hidden',
      'visible',
    ]) {
      final paired = !{'hidden', 'visible'}.contains(mode);
      final data = draft({
        'state_slots': [
          [
            'visit',
            'c002',
            'affiliation',
            '西校',
            [],
            ...mode == 'weak_change' ? tail : _inferred,
          ],
        ],
        'scenes': [
          [
            'meet',
            1,
            'p0001',
            'p0009',
            ['c002'],
            null,
            '学姐到西校参加活动',
            'closed',
            [],
            ...tail,
          ],
        ],
        'transitions': [
          if (paired)
            [
              'move',
              'supersede',
              school,
              'visit',
              '可能转学',
              ...mode == 'weak_fact' ? tail : _inferred,
            ],
        ],
      });
      final plan = auditDraft(
        snapshot: a.snapshot,
        sectionId: section,
        paragraphs: paragraphs,
        draft: data,
        visibleIds: {'c002', if (mode != 'hidden') school},
      );
      final item = _issues(plan).single;
      expect(plan.packets.single['request'], isNot(contains('旧记录所写的临时位置')));
      expect(item['kind'], 'weak_replacement');
      expect(item['assertions'], {
        'retract': ['explicit'],
      });
      expect(item['discard_transition'], paired ? 'move' : null);
      final patch = reconcileDraft(
        audit: plan,
        answers: _answer(plan, (_) => _keep),
      );
      expect(patch.draft['state_slots'], isEmpty);
      expect(patch.draft['transitions'], isEmpty);
      expect(patch.draft['scenes'], hasLength(1));
      expect(patch.diagnostics.single['target'], school);
      expect(patch.diagnostics.single['outcome'], 'keep');
      expect(data['state_slots'], hasLength(1));
      expect(data['transitions'], hasLength(paired ? 1 : 0));
      expect(
        () => reconcileDraft(
          audit: plan,
          answers: _answer(
            plan,
            (_) => _transition('supersede', 'p0005', quote),
          ),
        ),
        throwsFormatException,
      );
    }
  });

  test('location review ties on-site actions and a new place to the current scene only', () {
    final a = Archive()..entity('c001', '小梅');
    final old = a.slot('c001', 'location', '东校操场');
    final text = {
      ...paragraphs,
      pid(2): '小梅站在旧操场的跑道边。',
      pid(3): '这次见面是在湖畔礼堂。',
      pid(4): '两人寒暄了几句。',
      pid(7): '同学谈到了小梅，随后转身离去。',
      pid(8): '他们已经抵达目的地。',
      pid(9): '小梅用双手握住了对方的手。',
    };
    List at(int i, {String assertion = 'explicit', String time = 'current'}) =>
        [
          assertion,
          null,
          time,
          [
            [pid(i), text[pid(i)]],
          ],
        ];
    final data = draft({
      'new_entities': [
        ['hall', 'location'],
      ],
      'names': [
        ['n', 'hall', '湖畔礼堂', null, ...at(3)],
      ],
      'disambiguators': [
        ['tag', 'hall', '建在山湖边的礼堂', ...at(3)],
      ],
      'state_slots': [
        [
          'visit',
          'c001',
          'location',
          '湖畔礼堂',
          ['hall'],
          ...at(4, assertion: 'inferred'),
        ],
      ],
      'scenes': [
        [
          'past',
          1,
          pid(1),
          pid(2),
          ['c001'],
          null,
          '从前的跑道',
          'closed',
          [],
          ...at(2, time: 'past'),
        ],
        [
          'meeting',
          2,
          pid(3),
          pid(9),
          ['c001'],
          'hall',
          '在礼堂会面',
          'closed',
          [],
          ...at(4),
        ],
      ],
    });
    final plan = auditDraft(
      snapshot: a.snapshot,
      sectionId: section,
      paragraphs: text,
      draft: data,
      visibleIds: {'c001', old},
    );
    final item = _issues(plan).single;
    expect(item['context_scenes'], ['meeting']);
    expect(item['paragraph_ids'], [pid(3), pid(4), pid(5), pid(6), pid(9)]);
    final request = plan.packets.single['request'] as String;
    expect(request, contains('本章地点名册'));
    expect(request, contains('建在山湖边的礼堂'));
    expect(request, contains('在礼堂会面'));
    expect(request, isNot(contains('从前的跑道')));
    expect(request, contains('旧记录所写的临时位置'));
    final result = reconcileDraft(
      audit: plan,
      answers: _answer(
        plan,
        (_) => [
          'transition',
          [
            'retract',
            '小梅已不在操场',
            'explicit',
            [
              [pid(3), text[pid(3)]],
              [pid(9), text[pid(9)]],
            ],
          ],
        ],
      ),
    );
    expect(result.draft['state_slots'], isEmpty);
    expect(result.draft['transitions'].single['target_record_id'], old);
    expect(result.draft['scenes'], hasLength(2));
  });

  test('unseen, wrong-kind, mismatched, malformed or depended-on weak rows fail before repair', () {
    final a = Archive()
      ..entity('c001', '学姐')
      ..entity('g001', '书社');
    final old = a.slot('c001', 'affiliation', '东校');
    for (final field in [
      'unseen',
      'wrong kind',
      'slot',
      'related',
      'quote',
      'dependent',
      'sibling',
      'reused',
      'target',
      'replacement',
    ]) {
      final data = draft({
        'state_slots': [
          [
            's',
            field == 'wrong kind' ? 'g001' : 'c001',
            field == 'slot' ? 'location' : 'affiliation',
            '西校',
            [if (field == 'related') 'c999'],
            ..._inferred,
          ],
          if (field == 'sibling')
            ['s2', 'c001', 'affiliation', '另一学校', [], ..._inferred],
        ],
        'transitions': [
          [
            'x',
            'supersede',
            field == 'target' ? 'c001' : old,
            field == 'replacement' ? 'c001' : 's',
            '转学',
            ..._inferred,
          ],
          if (field == 'dependent') ['y', 'retract', 's', null, '又离开', ...tail],
          if (field == 'reused') ['y', 'supersede', old, 's', '另一次', ...tail],
        ],
      });
      if (field == 'quote') {
        data['transitions'].first['evidence'].first['quote'] = '不存在';
      }
      expect(
        () => auditDraft(
          snapshot: a.snapshot,
          sectionId: section,
          paragraphs: paragraphs,
          draft: data,
          visibleIds: {if (field != 'unseen') old, 'c001', 'g001'},
        ),
        throwsFormatException,
        reason: field,
      );
    }
  });

  test('two independent withdrawals in one packet cannot borrow evidence, even if weak', () {
    final a = Archive()
      ..entity('c001', '小青')
      ..entity('c002', '小梅');
    final first = a.slot('c001', 'location', '东校');
    final second = a.slot('c002', 'location', '北校');
    final text = {
      for (var i = 1; i <= 24; i++) pid(i): '此处是第$i段。',
      'p0001': '小青正在校外。',
      'p0006': '小青离开东校。',
      'p0015': '小梅走出北校。',
    };
    List at(int i) => [
      'inferred',
      null,
      'current',
      [
        [pid(i), text[pid(i)]],
      ],
    ];
    final data = draft({
      'state_slots': [
        ['s1', 'c001', 'location', '西校', [], ...at(10)],
        ['s2', 'c002', 'location', '南校', [], ...at(23)],
      ],
      'transitions': [
        ['x', 'supersede', first, 's1', '移动', ...at(10)],
      ],
      'scenes': [
        [
          'b1',
          1,
          pid(1),
          pid(12),
          ['c001'],
          null,
          '参观',
          'closed',
          [],
          ...at(10),
        ],
        [
          'b2',
          2,
          pid(14),
          pid(24),
          ['c002'],
          null,
          '散步',
          'closed',
          [],
          ...at(23),
        ],
      ],
    });
    final plan = auditDraft(
      snapshot: a.snapshot,
      sectionId: section,
      paragraphs: text,
      draft: data,
      visibleIds: {'c001', 'c002', first},
    );
    final byTarget = {
      for (final issue in _issues(plan))
        issue['target']: issue['paragraph_ids'],
    };
    expect(byTarget[first], containsAll([pid(1), pid(6)]));
    expect(byTarget[first], isNot(contains(pid(15))));
    expect(byTarget[second], contains(pid(15)));
    expect(byTarget[second], isNot(contains(pid(6))));
    for (final bad in [
      _transition('retract', pid(15), text[pid(15)]!),
      _transition('retract', pid(15), text[pid(15)]!, assertion: 'inferred'),
      _transition('retract', pid(6), '伪造', assertion: 'inferred'),
      _transition('update_clue', pid(6), text[pid(6)]!),
    ]) {
      expect(
        () => reconcileDraft(
          audit: plan,
          answers: _answer(plan, (id) => id == first ? bad : _keep),
        ),
        throwsFormatException,
      );
    }
    final patch = reconcileDraft(
      audit: plan,
      answers: _answer(
        plan,
        (id) => id == first
            ? _transition('retract', pid(6), text[pid(6)]!)
            : _transition(
                'retract',
                pid(15),
                text[pid(15)]!,
                assertion: 'inferred',
              ),
      ),
    );
    expect(patch.draft['state_slots'], isEmpty);
    expect(patch.draft['transitions'].single['target_record_id'], first);
    expect(patch.diagnostics.last['reason'], 'weak_retract');
    final merged = mergeChapter(
      sections: [
        {
          'section_id': 'v1.section-001',
          'records': a.records,
          'entities': a.entities,
          'transitions': [],
        },
      ],
      sectionId: section,
      paragraphs: text,
      draft: patch.draft,
      visibleIds: {'c001', 'c002', ...patch.visibleIds},
    );
    expect(
      v3Rows(
        merged.snapshot,
        'records',
      ).where((r) => r['type'] == 'state_slots').single['id'],
      second,
    );
  });

  test(
    'standalone weak withdrawal keeps an explicit goal after validation',
    () {
      final a = Archive()..entity('c001', '小青');
      final goal = a.slot('c001', 'active_goal', '归还借书');
      final data = draft({
        'transitions': [
          ['x', 'retract', goal, null, '或许归还', ..._inferred],
        ],
        'state_slots': [
          ['s', 'c001', 'role_or_title', '班长', [], ...tail],
        ],
      });
      DraftAudit run() => auditDraft(
        snapshot: a.snapshot,
        sectionId: section,
        paragraphs: paragraphs,
        draft: data,
        visibleIds: {'c001', goal},
      );
      final plan = run();
      expect(plan.packets, isEmpty);
      final patch = reconcileDraft(audit: plan, answers: []);
      expect(patch.draft['transitions'], isEmpty);
      expect(patch.diagnostics.single['local_id'], 'x');
      expect(patch.diagnostics.single['target'], goal);
      expect(data['transitions'], hasLength(1));
      data['transitions'].first['evidence'].first['quote'] = '伪造';
      expect(run, throwsFormatException);
    },
  );

  test('tag mentions alone do not collide, visible aliases and omitted abbreviated names still do', () {
    final a = Archive()
      ..entity('c001', '北川花子', alias: '小花')
      ..entity('c002', '小梅')
      ..entity('c003', '青木雪乃子·海原千代子');
    final data = draft({
      'new_entities': [
        ['girl', 'character'],
        ['author', 'character'],
      ],
      'names': [
        ['n1', 'girl', '小花', null, ...tail],
        ['n2', 'author', '青木雪乃子', null, ...tail],
      ],
      'disambiguators': [
        ['d1', 'girl', '小梅的朋友', ...tail],
        ['d2', 'author', '小梅的母亲', ...tail],
      ],
    });
    final plan = auditDraft(
      snapshot: a.snapshot,
      sectionId: section,
      paragraphs: paragraphs,
      draft: data,
      visibleIds: {'c001', 'c002'},
    );
    expect(_issues(plan).map((i) => i['target']), ['c001', 'c003']);
  });

  test('specific witnesses beat unrelated status, joint appearances and ordinary word pairs', () {
    final a = Archive()
      ..entity('c001', '学姐')
      ..entity('g001', '文学社')
      ..entity('c002', '小梅');
    final goal = a.slot(
      'c002',
      'active_goal',
      '和学姐一同回到文学社',
      related: ['c001', 'g001'],
    );
    final scene = a.scene(['c001'], hooks: ['晨星']);
    final unrelated = a.mystery('学姐和文学社为何一起失踪？', ['c001', 'g001']);
    final clue = a.mystery('谁找到了晨星？', ['c001']);
    final data = draft({
      'state_slots': [
        [
          's',
          'c001',
          'vital_status',
          '仍然健在',
          ['g001'],
          'explicit',
          null,
          'current',
          [
            [pid(1), paragraphs[pid(1)]],
          ],
        ],
      ],
      'scenes': [
        [
          'b',
          1,
          pid(3),
          pid(5),
          ['c001', 'g001'],
          null,
          '学姐和文学社一起见到晨星',
          'closed',
          [],
          ...tail,
        ],
      ],
    });
    final plan = auditDraft(
      snapshot: a.snapshot,
      sectionId: section,
      paragraphs: paragraphs,
      draft: data,
      visibleIds: {'c001', 'g001', goal, scene, unrelated, clue},
    );
    expect(
      _issues(plan).map((i) => i['target']),
      unorderedEquals([scene, clue]),
    );
    expect(
      _issues(plan)
          .every((i) => i['local_id'] == 'b' && i['exposure'] == 'expanded'),
      isTrue,
    );
  });

  test('cold directory entries are distinct from full records and unshown questions', () {
    final a = Archive()
      ..entity('c001', '学姐')
      ..entity('c002', '小梅');
    final cold = a.mystery('谁拿走了晨星徽章？', ['c002']);
    final req = chapterRequest(
      snapshot: a.snapshot,
      sectionId: section,
      volumeId: 'v3',
      paragraphs: paragraphs,
    );
    expect(req.coldMysteryIds, {cold});
    expect(req.visibleIds, contains(cold));
    final data = draft({
      'scenes': [
        ['b', 1, pid(5), pid(5), [], null, '发现晨星徽章', 'closed', [], ...tail],
      ],
    });
    final plan = auditDraft(
      snapshot: a.snapshot,
      sectionId: section,
      paragraphs: paragraphs,
      draft: data,
      visibleIds: req.visibleIds,
      coldMysteryIds: req.coldMysteryIds,
    );
    expect(_issues(plan).single['exposure'], 'catalog');
  });

  test('expanded goal can be checked from a specific result involving its object alone', () {
    final a = Archive()
      ..entity('c001', '小青')
      ..entity('g001', '学生会');
    final mission = a.slot(
      'g001',
      'active_mission',
      '协助小青归还红色书包',
      related: ['c001'],
    );
    final data = draft({
      'scenes': [
        [
          'b',
          1,
          pid(5),
          pid(5),
          ['c001'],
          null,
          '小青归还红色书包',
          'closed',
          [],
          ...tail,
        ],
      ],
    });
    final plan = auditDraft(
      snapshot: a.snapshot,
      sectionId: section,
      paragraphs: paragraphs,
      draft: data,
      visibleIds: {'c001', 'g001', mission},
    );
    expect(_issues(plan).single['target'], mission);
  });
}
