import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v3/conflict_auditor.dart';
import 'package:loremark/story_v3/series_merge.dart';
import 'package:loremark/story_v3/series_model.dart';

import 'context_fixture.dart';

List<V3Json> audit(
  Archive a,
  V3Json data, {
  Set<String>? visible,
  V3Json? metrics,
}) => auditDraft(
  snapshot: a.snapshot,
  sectionId: section,
  paragraphs: paragraphs,
  draft: data,
  visibleIds: visible ?? {for (final e in a.entities) e['id'] as String},
  metrics: metrics,
);
List<V3Json> issues(List<V3Json> packets) => [
  for (final p in packets) ...v3Rows(p, 'issues'),
];
List<V3Json> answer(List<V3Json> packets, List Function(V3Json) decision) => [
  for (final p in packets)
    {
      'decisions': [
        for (final i in v3Rows(p, 'issues')) [i['id'], ...decision(i)],
      ],
    },
];
List change(String action, {String pid = 'p0005'}) => [
  'transition',
  [
    action,
    '有明确证据',
    'explicit',
    [
      [pid, quote],
    ],
  ],
];

void main() {
  test(
    'same-name, normalized near hits and separate identities never auto-merge',
    () {
      final a = Archive()
        ..entity('g001', '第八军团')
        ..entity('l001', '国家公墓')
        ..entity('c001', '黑狗')
        ..entity('c002', '一郎', alias: '黑狗');
      final d = draft({
        'new_entities': [
          ['army', 'organization'],
          ['park', 'location'],
          ['dog', 'character'],
        ],
        'names': [
          ['n1', 'army', '第八机甲军团', null, ...tail],
          ['n2', 'park', '国立公墓', null, ...tail],
          ['n3', 'dog', '黑狗', null, ...tail],
        ],
        'disambiguators': [
          ['d1', 'army', '先锋军团', ...tail],
          ['d2', 'park', '墓园', ...tail],
          ['d3', 'dog', '侦察队员', ...tail],
        ],
        'identity_links': [
          ['link', 'dog', 'c001', 'p0005', ...tail],
        ],
      });
      final packets = audit(a, d, visible: {'c001'});
      expect(
        issues(packets).map((r) => r['target']),
        containsAll(['g001', 'l001', 'c001', 'c002']),
      );
      for (final packet in packets) {
        expect(packet['characters'], lessThanOrEqualTo(3000));
        for (final k in [3, 4, 5, 6, 7]) {
          expect(packet['request'], contains(pid(k)));
        }
        expect(packet['request'], isNot(contains('p0002')));
        expect(packet['request'], isNot(contains('p0008')));
      }
      final ok = reconcileDraft(
        draft: d,
        packets: packets,
        sectionId: section,
        answers: answer(
          packets,
          (i) => [i['local_id'] == 'dog' ? 'keep' : 'remap', null],
        ),
      );
      expect(ok.entityRemap, {'army': 'g001', 'park': 'l001'});
      expect(
        () => reconcileDraft(
          draft: d,
          packets: packets,
          sectionId: section,
          answers: answer(packets, (i) => ['remap', null]),
        ),
        throwsFormatException,
      );
    },
  );
  test('hidden slot conflict, packet-bound supersede and exact merge', () {
    final a = Archive()..entity('c001', '春');
    final old = a.slot('c001', 'role_or_title', '一年级');
    final d = draft({
      'state_slots': [
        ['s', 'c001', 'role_or_title', '二年级', [], ...tail],
      ],
    });
    final packets = audit(a, d);
    expect(issues(packets).single['kind'], 'hidden_conflict');
    final patch = reconcileDraft(
      draft: d,
      packets: packets,
      sectionId: section,
      answers: answer(packets, (_) => change('supersede')),
    );
    expect(patch.visibleIds, {old});
    expect(d['transitions'], isEmpty);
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
      visibleIds: {'c001', ...patch.visibleIds},
      draft: patch.draft,
    );
    expect(
      v3Rows(
        merged.snapshot,
        'records',
      ).where((r) => r['type'] == 'state_slots').single['value'],
      '二年级',
    );
    for (final bad in [
      change('resolve'),
      change('supersede', pid: 'p0001'),
      [
        'transition',
        ['supersede', '任意ID', 'explicit', [], 'f999999'],
      ],
      ['keep', null],
      ['drop', 's'],
    ]) {
      expect(
        () => reconcileDraft(
          draft: d,
          packets: packets,
          sectionId: section,
          answers: answer(packets, (_) => bad),
        ),
        throwsFormatException,
      );
    }
    final hidden = draft({
      'transitions': [
        ['u', 'retract', old, null, '旧事', ...tail],
      ],
    });
    expect(() => audit(a, hidden), throwsFormatException);
  });
  test('identity-group reverse mission, pact and one-person clue with two-person ranking', () {
    final a = Archive()
      ..entity('g001', '极光战队')
      ..entity('c001', '五月')
      ..entity('c002', '西门')
      ..entity('c003', '代号十七');
    a.groups.add(['c001', 'c003']);
    final mission = a.slot('g001', 'active_mission', '带回目标', related: ['c003']);
    final pact = a.fact('relationships', {
      'source_id': 'c002',
      'target_id': 'g001',
      'category': 'belief_or_pact',
      'label': '约定',
      'description': '救出她',
      'related_entity_ids': ['c003'],
    });
    final one = a.mystery('谁收到了晨星？', ['c003']);
    final two = a.mystery('两人为何争执？', ['c001', 'c002']);
    final weak = a.mystery('谁送来银币？', ['c001']);
    final open = a.scene(['c002'], hooks: ['晨星']);
    final closed = a.scene(['c002'], hooks: ['晨星'], status: 'closed');
    final d = draft({
      'scenes': [
        [
          'beat',
          1,
          'p0004',
          'p0006',
          ['c001', 'c002'],
          null,
          '有人提及晨星',
          'closed',
          [],
          ...tail,
        ],
      ],
    });
    final stats = <String, dynamic>{};
    final packets = audit(a, d, metrics: stats);
    final targets = issues(packets).map((r) => r['target']).toList();
    expect(targets, containsAll([mission, pact, one, two, open]));
    expect(targets.indexOf(two), lessThan(targets.indexOf(one)));
    expect(targets, isNot(contains(closed)));
    expect(targets, isNot(contains(weak)));
    expect(stats['weak_ids'], [weak]);
    expect(stats['related_candidate_count'], 6);
    expect(stats['related_review_count'], 5);
    final merged = reconcileDraft(
      draft: d,
      packets: packets,
      sectionId: section,
      answers: answer(packets, (i) {
        if (i['target'] == mission) return change('retract');
        if (i['target'] == one) return change('update_clue');
        if (i['target'] == open) return change('resolve');
        return ['keep', null];
      }),
    );
    expect(merged.visibleIds, {mission, one, open});
    expect(v3Rows(merged.draft, 'transitions'), hasLength(3));
  });
  test(
    'inferred resolve is only permitted as clue, packet ids cannot be reused',
    () {
      final a = Archive()..entity('c001', '青');
      final m = a.mystery('访客是谁？', ['c001']);
      final d = draft({
        'transitions': [
          [
            'u',
            'resolve',
            m,
            null,
            '访客或许是青',
            'inferred',
            null,
            'current',
            tail.last,
          ],
        ],
      });
      final packets = audit(a, d, visible: {m});
      expect(issues(packets).single['actions'], ['downgrade']);
      expect(
        () => reconcileDraft(
          draft: d,
          packets: packets,
          sectionId: section,
          answers: [
            {'decisions': []},
          ],
        ),
        throwsFormatException,
      );
      final answer1 = answer(packets, (_) => ['downgrade', null]);
      final reviewed = reconcileDraft(
        draft: d,
        packets: packets,
        sectionId: section,
        answers: answer1,
      );
      expect(reviewed.draft['transitions'][0]['action'], 'update_clue');
      expect(d['transitions'][0]['action'], 'resolve');
      answer1.first['decisions'].add(['i1', 'downgrade', null]);
      expect(
        () => reconcileDraft(
          draft: d,
          packets: packets,
          sectionId: section,
          answers: answer1,
        ),
        throwsFormatException,
      );
    },
  );
  test('split independent review packets, disallow cross-packet choices', () {
    final a = Archive()..entity('c001', '梨');
    for (var i = 0; i < 24; i++) {
      a.mystery('晨星出现在什么地方$i？', ['c001']);
    }
    final d = draft({
      'scenes': [
        [
          's',
          1,
          'p0005',
          'p0005',
          ['c001'],
          null,
          '发现晨星',
          'closed',
          [],
          ...tail,
        ],
      ],
    });
    final packets = audit(a, d);
    expect(packets.length, greaterThan(1));
    expect(packets.every((p) => p['characters'] <= 3000), isTrue);
    expect(issues(packets), hasLength(24));
    expect(
      () => reconcileDraft(
        draft: d,
        packets: packets,
        sectionId: section,
        answers: answer(packets, (_) => ['keep', null]).reversed.toList(),
      ),
      throwsFormatException,
    );
  });
}
