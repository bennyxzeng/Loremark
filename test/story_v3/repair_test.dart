import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v3/conflict_auditor.dart';
import 'package:loremark/story_v3/context_retriever.dart';
import 'package:loremark/story_v3/series_merge.dart';
import 'package:loremark/story_v3/series_model.dart';
import 'package:loremark/story_v3/story_matching.dart';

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

  test('cross-target relationships require explicit independent review to withdraw', () {
    final a = Archive()
      ..entity('c001', '蕾娜')
      ..entity('c002', '管制一号')
      ..entity('c003', '前任管制官')
      ..entity('g001', '旧部队')
      ..entity('g002', '新部队');
    a.groups.add(['c001', 'c002']);
    final priorRel = a.fact('relationships', {
      'source_id': 'c001',
      'target_id': 'g001',
      'category': 'hierarchy',
      'label': '指挥管制官',
      'description': '负责旧部队',
      'related_entity_ids': <String>[],
    });
    final text = {
      ...paragraphs,
      pid(2): '蕾娜负责第三战队。',
      pid(5): '蕾娜改任先锋战队指挥管制官。',
      pid(6): '蕾娜不再负责第三战队。',
    };
    List at(int i, {String assertion = 'explicit', String? speaker}) => [
      assertion,
      speaker,
      'current',
      [
        [pid(i), text[pid(i)]],
      ],
    ];

    // 1. Same-chapter cross-target relationship supersede (same source, new target).
    final sameChapter = draft({
      'new_entities': [
        ['o1', 'organization'],
        ['o2', 'organization'],
      ],
      'names': [
        ['n1', 'o1', '先锋战队', null, ...at(5)],
        ['n2', 'o2', '第三战队', null, ...at(2)],
      ],
      'disambiguators': [
        ['d1', 'o1', '新接管的精锐部队', ...at(5)],
        ['d2', 'o2', '原先负责的战队', ...at(2)],
      ],
      'relationships': [
        ['r1', 'c001', 'o2', 'hierarchy', '指挥管制官', '负责第三战队', [], ...at(2)],
        ['r2', 'c001', 'o1', 'hierarchy', '指挥管制官', '负责先锋战队', [], ...at(5)],
      ],
      'transitions': [
        ['x1', 'supersede', 'r1', 'r2', '调任新部队，不再负责旧战队', ...at(5)],
      ],
    });
    final plan1 = auditDraft(
      snapshot: a.snapshot,
      sectionId: section,
      paragraphs: text,
      draft: sameChapter,
      visibleIds: {'c001', 'c002', 'c003', 'g001', 'g002', priorRel},
    );
    expect(_issues(plan1).single['kind'], 'relationship_change');
    expect(plan1.packets.single['request'], contains('本章关系名册'));
    expect(plan1.diagnostics, hasLength(1));
    expect(
      plan1.diagnostics.single['reason'],
      'cross_target_relationship_supersede',
    );
    expect(plan1.diagnostics.single['outcome'], 'review');
    expect(plan1.diagnostics.single['local_id'], 'x1');
    expect(plan1.diagnostics.single['target'], 'r1');
    expect(plan1.diagnostics.single['replacement_record_id'], 'r2');
    // Original draft must not be mutated.
    expect(sameChapter['transitions'][0]['action'], 'supersede');
    expect(sameChapter['transitions'][0]['replacement_record_id'], 'r2');
    final patch1 = reconcileDraft(
      audit: plan1,
      answers: _answer(
        plan1,
        (_) => _transition('retract', pid(6), text[pid(6)]!),
      ),
    );
    for (final decision in [
      _transition('retract', pid(6), text[pid(6)]!, assertion: 'inferred'),
      _transition('retract', pid(6), '伪造'),
      _transition('retract', pid(2), text[pid(2)]!),
    ]) {
      expect(
        () => reconcileDraft(
          audit: plan1,
          answers: _answer(plan1, (_) => decision),
        ),
        throwsFormatException,
      );
    }
    expect(patch1.draft['transitions'][0]['action'], 'retract');
    expect(patch1.draft['transitions'][0]['replacement_record_id'], isNull);
    final merged1 = mergeChapter(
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
      draft: patch1.draft,
      visibleIds: {'c001', 'c002', 'c003', 'g001', 'g002', priorRel},
    );
    final activeLabels = v3Rows(merged1.snapshot, 'records')
        .where((r) => r['type'] == 'relationships')
        .map((r) => r['description'])
        .toList();
    expect(activeLabels, contains('负责先锋战队'));
    expect(activeLabels, isNot(contains('负责第三战队')));

    // 2. Prior-chapter relationship with canonicalized same source (c001 == c002), new target.
    final priorChange = draft({
      'relationships': [
        ['r2', 'c002', 'g002', 'hierarchy', '指挥管制官', '调任新部队', [], ...at(5)],
      ],
      'transitions': [
        ['x1', 'supersede', priorRel, 'r2', '离任旧部队', ...at(5)],
      ],
    });
    final plan2 = auditDraft(
      snapshot: a.snapshot,
      sectionId: section,
      paragraphs: text,
      draft: priorChange,
      visibleIds: {'c001', 'c002', 'g001', 'g002', priorRel},
    );
    expect(_issues(plan2).single['kind'], 'relationship_change');
    expect(
      plan2.diagnostics.single['reason'],
      'cross_target_relationship_supersede',
    );
    expect(
      reconcileDraft(
        audit: plan2,
        answers: _answer(plan2, (_) => _keep),
      ).draft['transitions'],
      isEmpty,
    );

    // 3. Same target, different source (e.g. commander replaced on same unit).
    final swapSource = draft({
      'relationships': [
        ['r2', 'c003', 'g001', 'hierarchy', '指挥管制官', '接任旧部队', [], ...at(6)],
      ],
      'transitions': [
        ['x1', 'supersede', priorRel, 'r2', '更换负责管制官', ...at(6)],
      ],
    });
    final plan3 = auditDraft(
      snapshot: a.snapshot,
      sectionId: section,
      paragraphs: text,
      draft: swapSource,
      visibleIds: {'c001', 'c003', 'g001', priorRel},
    );
    expect(_issues(plan3).single['kind'], 'relationship_change');
    expect(
      plan3.diagnostics.single['reason'],
      'cross_target_relationship_supersede',
    );

    // 4. Proper retract + new relationship passes cleanly with 0 diagnostics.
    final cleanRetract = draft({
      'relationships': [
        ['r2', 'c001', 'g002', 'hierarchy', '指挥管制官', '调任新部队', [], ...at(5)],
      ],
      'transitions': [
        ['x1', 'retract', priorRel, null, '离任旧部队', ...at(5)],
      ],
    });
    final planClean = auditDraft(
      snapshot: a.snapshot,
      sectionId: section,
      paragraphs: text,
      draft: cleanRetract,
      visibleIds: {'c001', 'g001', 'g002', priorRel},
    );
    expect(planClean.packets, isEmpty);
    expect(planClean.diagnostics, isEmpty);

    // 5. Same canonical pair stays a normal supersede (no cross-target rewrite).
    final samePair = draft({
      'relationships': [
        ['r2', 'c002', 'g001', 'hierarchy', '总指挥官', '升职', [], ...at(5)],
      ],
      'transitions': [
        ['x1', 'supersede', priorRel, 'r2', '同部队升职', ...at(5)],
      ],
    });
    final planSame = auditDraft(
      snapshot: a.snapshot,
      sectionId: section,
      paragraphs: text,
      draft: samePair,
      visibleIds: {'c001', 'c002', 'g001', priorRel},
    );
    expect(planSame.packets, isEmpty);
    expect(planSame.diagnostics, isEmpty);
    expect(
      reconcileDraft(
        audit: planSame,
        answers: [],
      ).draft['transitions'][0]['action'],
      'supersede',
    );

    // 6. Strict rejections: wrong category, disjoint endpoints, different speaker,
    // extra transition reference, cross-entity slot.
    final slotId = a.slot('c001', 'role_or_title', '少校');
    final invalidCases = <String, V3Json>{
      'different category': draft({
        'relationships': [
          ['r2', 'c001', 'g002', 'bond_or_stance', '友善', '换类', [], ...at(5)],
        ],
        'transitions': [
          ['x1', 'supersede', priorRel, 'r2', '换类', ...at(5)],
        ],
      }),
      'disjoint endpoints': draft({
        'relationships': [
          ['r2', 'c003', 'g002', 'hierarchy', '指挥管制官', '无关双方', [], ...at(5)],
        ],
        'transitions': [
          ['x1', 'supersede', priorRel, 'r2', '无关双方', ...at(5)],
        ],
      }),
      'different speaker': draft({
        'relationships': [
          [
            'r2',
            'c001',
            'g002',
            'hierarchy',
            '指挥管制官',
            '转述',
            [],
            ...at(5, assertion: 'reported', speaker: 'c003'),
          ],
        ],
        'transitions': [
          ['x1', 'supersede', priorRel, 'r2', '不同说话人', ...at(5)],
        ],
      }),
      'replacement referenced again': draft({
        'relationships': [
          ['r2', 'c001', 'g002', 'hierarchy', '指挥管制官', '新部队', [], ...at(5)],
        ],
        'transitions': [
          ['x1', 'supersede', priorRel, 'r2', '换队', ...at(5)],
          ['x2', 'retract', 'r2', null, '又撤回', ...at(6)],
        ],
      }),
      'target referenced twice': draft({
        'relationships': [
          ['r2', 'c001', 'g002', 'hierarchy', '指挥管制官', '新部队', [], ...at(5)],
        ],
        'transitions': [
          ['x1', 'supersede', priorRel, 'r2', '换队', ...at(5)],
          ['x2', 'retract', priorRel, null, '重复撤回', ...at(6)],
        ],
      }),
      'cross-entity state_slots': draft({
        'state_slots': [
          ['s2', 'c003', 'role_or_title', '上校', [], ...at(5)],
        ],
        'transitions': [
          ['x1', 'supersede', slotId, 's2', '跨人替换槽位', ...at(5)],
        ],
      }),
    };
    for (final entry in invalidCases.entries) {
      expect(
        () => auditDraft(
          snapshot: a.snapshot,
          sectionId: section,
          paragraphs: text,
          draft: entry.value,
          visibleIds: {
            'c001',
            'c002',
            'c003',
            'g001',
            'g002',
            priorRel,
            slotId,
          },
        ),
        throwsFormatException,
        reason: entry.key,
      );
    }
  });

  test('archived entity disambiguator update passes with supersede and flags missing_supersede without it', () {
    final a = Archive()..entity('c001', '芙拉蒂蕾娜');
    final oldTag =
        a.records.singleWhere((r) => r['type'] == 'disambiguators')['id']
            as String;
    final withSupersede = draft({
      'disambiguators': [
        ['d1', 'c001', '银发银瞳的十六岁少校管制官', ...tail],
      ],
      'transitions': [
        ['x1', 'supersede', oldTag, 'd1', '正式登场后补全认人标签', ...tail],
      ],
    });
    final clean = auditDraft(
      snapshot: a.snapshot,
      sectionId: section,
      paragraphs: paragraphs,
      draft: withSupersede,
      visibleIds: {'c001', oldTag},
    );
    expect(clean.packets, isEmpty);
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
      paragraphs: paragraphs,
      draft: reconcileDraft(audit: clean, answers: []).draft,
      visibleIds: {'c001', oldTag},
    );
    expect(
      v3Rows(
        merged.snapshot,
        'records',
      ).where((r) => r['type'] == 'disambiguators').single['value'],
      '银发银瞳的十六岁少校管制官',
    );

    final withoutSupersede = draft({
      'disambiguators': [
        ['d1', 'c001', '银发银瞳的十六岁少校管制官', ...tail],
      ],
    });
    final flagged = auditDraft(
      snapshot: a.snapshot,
      sectionId: section,
      paragraphs: paragraphs,
      draft: withoutSupersede,
      visibleIds: {'c001', oldTag},
    );
    expect(_issues(flagged).single['kind'], 'missing_supersede');
    expect(_issues(flagged).single['target'], oldTag);
  });

  test('similarNames rejects distinct numbered entities while preserving same-number and non-numbered recall', () {
    for (final (a, b) in [
      ('第一战队', '第三战队'),
      ('第一区', '第二区'),
      ('第一区', '第八十六区'),
      ('第二战区', '第九战区'),
      ('东部第一七战区', '南部第一八战区'),
      ('第一战区第一防卫战队', '第九战区第三防卫战队'),
      ('第1战队', '第3战队'),
      ('第１战队', '第３战队'),
      ('1st Squadron', '3rd Squadron'),
      ('Squad 1', 'Squad 3'),
      ('三年一班', '三年二班'),
      ('10万大军', '20万大军'),
      ('一百零五师', '一百五师'),
    ]) {
      expect(similarNames(a, b), isFalse, reason: '$a vs $b');
    }

    for (final (a, b) in [
      ('第八军团', '第八机甲军团'),
      ('第一战队', '第1战队'),
      ('第一七战区', '第十七战区'),
      ('第八十六区', '第八六区'),
      ('第八十六区', '第86区'),
      ('第十一区', '第11区'),
      ('第八十六战区', '第８６战区'),
      ('千叶一郎', '千叶二郎'),
      ('三浦百合子', '三浦千合子'),
      ('第一战区第一防卫战队', '第一防卫战队'),
      ('10万大军', '十万大军'),
      ('Squad 01', 'Squad 1'),
      ('西部方面军', '西方方面军'),
      ('国家公墓', '国立公墓'),
    ]) {
      expect(similarNames(a, b), isTrue, reason: '$a vs $b');
    }

    final archive = Archive()
      ..entity('g001', '第一战队')
      ..entity('g002', '第八军团')
      ..entity('l001', '第一区');
    final data = draft({
      'new_entities': [
        ['o1', 'organization'],
        ['o2', 'organization'],
        ['p1', 'location'],
      ],
      'names': [
        ['n1', 'o1', '第三战队', null, ...tail],
        ['n2', 'o2', '第八机甲军团', null, ...tail],
        ['n3', 'p1', '第二区', null, ...tail],
      ],
      'disambiguators': [
        ['d1', 'o1', '第九战区战队', ...tail],
        ['d2', 'o2', '重装军团', ...tail],
        ['d3', 'p1', '首都相邻行政区', ...tail],
      ],
    });
    final plan = auditDraft(
      snapshot: archive.snapshot,
      sectionId: section,
      paragraphs: paragraphs,
      draft: data,
      visibleIds: {'g001', 'g002', 'l001'},
    );
    expect(_issues(plan).map((i) => i['target']), ['g002']);
  });
}
