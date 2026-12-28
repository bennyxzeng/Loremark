import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v3/conflict_auditor.dart';
import 'package:loremark/story_v3/context_retriever.dart';
import 'package:loremark/story_v3/draft_quotes.dart';
import 'package:loremark/story_v3/series_merge.dart';
import 'package:loremark/story_v3/series_model.dart';
import 'package:loremark/story_v3/series_snapshot.dart';

import 'context_fixture.dart';

List<V3Json> _prior(Archive a) => [
  {
    'section_id': 'v1.section-001',
    'records': a.records,
    'entities': a.entities,
    'transitions': a.transitions,
  },
];

List<V3Json> _answers(DraftAudit plan, List Function(V3Json) choose) => [
  for (final p in plan.packets)
    {
      'decisions': [
        for (final i in v3Rows(p, 'issues')) [i['id'], ...choose(i)],
      ],
    },
];

const _keep = ['keep', null];
const _source = '小梅在晴朗的清晨加入了晨星调查队。';
const _typo = '小梅在晴朗的清晨加入了辰星调查队。';
List _tail(int n, String text) => [
  'explicit',
  null,
  'current',
  [
    [pid(n), text],
  ],
];

void main() {
  test('004: both citations corrected before review, cutoff still uses the last evidence', () {
    final a = Archive()
      ..entity('c001', '小梅')
      ..entity('c002', '小青');
    final old = a.slot('c001', 'affiliation', '旧队');
    final text = {...paragraphs, pid(5): _source};
    final data = draft({
      'state_slots': [
        for (final (n, entity) in ['c001', 'c002'].indexed)
          [
            's${n + 1}',
            entity,
            'affiliation',
            '晨星调查队',
            [],
            'explicit',
            null,
            'current',
            [
              [pid(4), _source],
              [pid(8), text[pid(8)]],
            ],
          ],
      ],
    });
    final before = jsonEncode(data);
    final audit = auditDraft(
      snapshot: a.snapshot,
      sectionId: section,
      paragraphs: text,
      draft: data,
      visibleIds: {'c001', 'c002', old},
    );
    expect(jsonEncode(data), before);
    expect(audit.diagnostics.map((r) => r['kind']), ['moved', 'moved']);
    final issue = v3Rows(audit.packets.single, 'issues').single;
    expect(issue['paragraph_ids'], isNot(contains(pid(2))));
    expect(issue['paragraph_ids'], contains(pid(3)));
    expect(
      audit.packets.single['request'],
      contains('"citations":["p0005","p0008"]'),
    );
    List use(int n, String value) => [
      'transition',
      [
        'supersede',
        '调任',
        'explicit',
        [
          [pid(n), value],
        ],
      ],
    ];
    for (final decision in [
      use(4, _source),
      use(5, _typo),
      use(2, text[pid(2)]!),
    ]) {
      expect(
        () => reconcileDraft(
          audit: audit,
          answers: _answers(audit, (_) => decision),
        ),
        throwsFormatException,
      );
    }
    final patch = reconcileDraft(
      audit: audit,
      answers: _answers(audit, (_) => use(5, _source)),
    );
    final result = mergeChapter(
      sections: _prior(a),
      sectionId: section,
      paragraphs: text,
      draft: patch.draft,
      visibleIds: {'c001', 'c002', old},
    );
    expect(
      v3Rows(
        result.section,
        'records',
      ).map((r) => r['visible_from_paragraph_id']),
      [pid(8), pid(8)],
    );
    expect(result.repairs, isEmpty);
    expect(
      () => mergeChapter(
        sections: _prior(a),
        sectionId: section,
        paragraphs: text,
        draft: data,
        visibleIds: {'c001', 'c002', old},
      ),
      throwsFormatException,
    );
  });

  test('quote switches are independent and reject ambiguous, earlier, unknown, distant, scene and identity repairs', () {
    final a = Archive()
      ..entity('c001', '小梅')
      ..entity('c002', '梅');
    DraftAudit run(
      int n,
      String quote, {
      bool moved = true,
      bool snapped = true,
      Map<String, String> other = const {},
      V3Json? extra,
    }) {
      return auditDraft(
        snapshot: a.snapshot,
        sectionId: section,
        paragraphs: {...paragraphs, pid(5): _source, ...other},
        draft: draft({
          'state_slots': [
            ['s', 'c001', 'affiliation', '晨星', [], ..._tail(n, quote)],
          ],
          ...?extra,
        }),
        visibleIds: {'c001', 'c002'},
        quoteRepair: QuoteRepairOptions(moved: moved, snapped: snapped),
      );
    }

    expect(run(4, _source, snapped: false).diagnostics.single['kind'], 'moved');
    expect(run(5, _typo, moved: false).diagnostics.single['kind'], 'snapped');
    for (final value in [
      _typo,
      _source.replaceAll('清', ''),
      _source.replaceAll('。', '！'),
    ]) {
      final d = run(4, value).diagnostics.single;
      expect(d['snapped'], true);
      expect(d['moved'], true);
      expect(d['from'], value);
      expect(d['to'], _source);
      expect(d['distance'], 1);
    }
    for (final invalid in [
      () => run(4, _source, moved: false),
      () => run(4, _typo, moved: false),
      () => run(4, _typo, snapped: false),
      () => run(5, _typo, snapped: false),
      () => run(6, _source),
      () => run(10, _source),
      () => run(3, _source),
      () => run(4, '小梅'),
      () => run(4, _source, other: {pid(8): _source}),
      () => run(4, _source, other: {pid(5): _source + _source}),
      () => run(4, _typo, other: {pid(3): _source}),
      () => run(4, _typo, other: {pid(5): _source + _source}),
      () => run(
        4,
        _source,
        extra: {
          'scenes': [
            [
              'b',
              1,
              pid(5),
              pid(6),
              [],
              null,
              '新场',
              'closed',
              [],
              ..._tail(5, _source),
            ],
          ],
        },
      ),
      () => run(
        4,
        _source,
        extra: {
          'identity_links': [
            ['i', 'c001', 'c002', pid(5), ..._tail(5, _source)],
          ],
        },
      ),
      () => run(
        5,
        _source,
        extra: {
          'identity_links': [
            ['i', 'c001', 'c002', pid(5), ..._tail(5, _typo)],
          ],
        },
      ),
      () => run(
        5,
        _source,
        extra: {
          'aliases': [
            ['a', 'c001', '花名', ..._tail(5, _typo)],
          ],
        },
      ),
    ]) {
      expect(invalid, throwsFormatException);
    }
    final tail = _tail(4, _typo);
    final plan = run(
      5,
      _source,
      extra: {
        'core_traits': [
          ['trait', 'c001', '勇敢', ...tail],
        ],
        'relationships': [
          ['r', 'c001', 'c002', 'kinship', '姐妹', '姐妹', [], ...tail],
        ],
        'scenes': [
          ['b', 1, pid(4), pid(6), [], null, '开始调查', 'closed', [], ...tail],
        ],
        'mysteries': [
          ['m', '为何加入？', [], ...tail],
        ],
      },
    );
    expect(plan.diagnostics.map((r) => r['local_id']), [
      'trait',
      'r',
      'b',
      'm',
    ]);
  });

  test('003: noncurrent change rejected, independent end and appointment can share the earliest cutoff', () {
    final a = Archive()
      ..entity('c001', '小梅')
      ..entity('g001', '第三战队')
      ..entity('g002', '第一战队');
    final old = a.fact('relationships', {
      'source_id': 'c001',
      'target_id': 'g001',
      'category': 'hierarchy',
      'label': '队长',
      'description': '第三队',
      'related_entity_ids': <String>[],
    });
    final visible = {'c001', 'g001', 'g002', old};
    const transfer = '小梅今日卸任第三战队队长，改任第一战队队长。';
    final t = _tail(5, transfer);
    final text = {...paragraphs, pid(5): transfer};
    final data = draft({
      'relationships': [
        ['r', 'c001', 'g002', 'hierarchy', '队长', '第一队', [], ...t],
      ],
      'transitions': [
        ['u', 'supersede', old, 'r', '调任', ...t],
      ],
    });
    DraftAudit run() => auditDraft(
      snapshot: a.snapshot,
      sectionId: section,
      paragraphs: text,
      draft: data,
      visibleIds: visible,
    );
    data['transitions'].single['temporal_context'] = 'past';
    expect(run, throwsFormatException);
    data['transitions'].single['temporal_context'] = 'current';
    final audit = run();
    final patch = reconcileDraft(
      audit: audit,
      answers: _answers(
        audit,
        (_) => [
          'transition',
          ['retract', '卸任', 'explicit', t.last],
        ],
      ),
    );
    final result = mergeChapter(
      sections: _prior(a),
      sectionId: section,
      paragraphs: text,
      draft: patch.draft,
      visibleIds: visible,
    );
    for (final n in [4, 5]) {
      final snap = seriesSnapshot(
        [..._prior(a), result.section],
        sectionId: section,
        paragraphId: pid(n),
      );
      expect(
        v3Rows(
          snap,
          'records',
        ).singleWhere((r) => r['type'] == 'relationships')['target_id'],
        n == 4 ? 'g001' : 'g002',
      );
    }
  });

  test('coexisting sisters and concurrent jobs survive mistaken supersede even with an inferred new relationship', () {
    final a = Archive()
      ..entity('c001', '小李')
      ..entity('c002', '小红')
      ..entity('c003', '小蓝');
    for (final category in [
      'kinship',
      'hierarchy',
      'bond_or_stance',
      'belief_or_pact',
    ]) {
      for (final assertion in ['explicit', 'inferred']) {
        final data = draft({
          'relationships': [
            ['r1', 'c001', 'c002', category, '关系', '小红', [], ...tail],
            [
              'r2',
              'c001',
              'c003',
              category,
              '关系',
              '小蓝',
              [],
              assertion,
              null,
              'current',
              tail.last,
            ],
          ],
          'transitions': [
            ['u', 'supersede', 'r1', 'r2', '另有小蓝', ...tail],
          ],
        });
        final visible = {'c001', 'c002', 'c003'};
        final audit = auditDraft(
          snapshot: a.snapshot,
          sectionId: section,
          paragraphs: paragraphs,
          draft: data,
          visibleIds: visible,
        );
        final patch = reconcileDraft(
          audit: audit,
          answers: _answers(audit, (_) => _keep),
        );
        expect(patch.draft['transitions'], isEmpty);
        final result = mergeChapter(
          sections: _prior(a),
          sectionId: section,
          paragraphs: paragraphs,
          draft: patch.draft,
          visibleIds: visible,
        );
        expect(
          v3Rows(
            result.snapshot,
            'records',
          ).where((r) => r['type'] == 'relationships'),
          hasLength(2),
        );
      }
    }
  });

  test('009: narrator coexists with an isolated report, dependent replacement fails closed', () {
    final a = Archive()
      ..entity('c001', '小李')
      ..entity('c002', '小红')
      ..entity('c003', '小蓝');
    final old = a.fact('relationships', {
      'source_id': 'c001',
      'target_id': 'c002',
      'category': 'bond_or_stance',
      'label': '队友',
      'description': '队友',
      'related_entity_ids': <String>[],
      'assertion': 'reported',
      'attributed_to_id': 'c003',
    });
    final visible = {'c001', 'c002', 'c003', old};
    final data = draft({
      'relationships': [
        ['r4', 'c001', 'c002', 'bond_or_stance', '密友', '密友', [], ...tail],
      ],
      'transitions': [
        ['u4', 'supersede', old, 'r4', '更新', ...tail],
      ],
    });
    DraftAudit run() => auditDraft(
      snapshot: a.snapshot,
      sectionId: section,
      paragraphs: paragraphs,
      draft: data,
      visibleIds: visible,
    );
    final plan = run();
    expect(plan.diagnostics.single['reason'], 'cross_speaker_supersede');
    final patch = reconcileDraft(audit: plan, answers: []);
    expect(patch.draft['transitions'], isEmpty);
    final result = mergeChapter(
      sections: _prior(a),
      sectionId: section,
      paragraphs: paragraphs,
      draft: patch.draft,
      visibleIds: visible,
    );
    expect(
      v3Rows(result.snapshot, 'records')
          .where((r) => r['type'] == 'relationships')
          .map((r) => r['attributed_to_id']),
      ['c003', null],
    );
    data['transitions'].add(<String, dynamic>{
      ...data['transitions'].single,
      'local_id': 'u5',
      'action': 'retract',
      'target_record_id': 'r4',
      'replacement_record_id': null,
    });
    expect(run, throwsFormatException);
  });
  test('prior title/location protected, earlier title becomes history and explicit answer closes only at evidence', () {
    final a = Archive()..entity('c001', '小李');
    final title = a.slot('c001', 'role_or_title', '上校');
    final location = a.slot('c001', 'location', '北城');
    final mystery = a.mystery('受到什么处分？', ['c001']);
    final visible = {'c001', title, location, mystery};
    final text = {...paragraphs, pid(5): '违令被降为上尉。'};
    final t = _tail(5, text[pid(5)]!);
    final data = draft({
      'state_slots': [
        ['s', 'c001', 'role_or_title', '上尉', [], ...t],
      ],
      'transitions': [
        ['x', 'supersede', title, 's', '降级', ...t],
        ['u', 'resolve', mystery, null, '降级', ...t],
        ['v', 'retract', location, null, '声称已离开', ...t],
      ],
    });
    final briefing = <String, dynamic>{
      for (final key in v3BriefingKeys) key: [],
      'core_cast_anchors': [
        {
          'text': '两年后成为上校',
          'supporting_record_ids': [title],
        },
      ],
    };
    DraftAudit run() => auditDraft(
      snapshot: a.snapshot,
      sectionId: section,
      paragraphs: text,
      draft: data,
      visibleIds: visible,
      briefing: briefing,
    );
    final audit = run();
    final packet = audit.packets.single;
    expect(packet['request'], contains('两年后成为上校'));
    expect(v3Rows(packet, 'issues').map((r) => r['kind']), [
      'chronology',
      'chronology',
    ]);
    expect(
      () => reconcileDraft(
        audit: audit,
        answers: _answers(audit, (_) => ['past', null]),
      ),
      throwsFormatException,
    );
    final patch = reconcileDraft(
      audit: audit,
      answers: _answers(
        audit,
        (i) => i['target'] == title ? ['past', null] : _keep,
      ),
    );
    expect(patch.draft['transitions'].single['action'], 'resolve');
    final result = mergeChapter(
      sections: _prior(a),
      sectionId: section,
      paragraphs: text,
      draft: patch.draft,
      visibleIds: visible,
    );
    for (final n in [4, 5]) {
      final view = seriesSnapshot(
        [..._prior(a), result.section],
        sectionId: section,
        paragraphId: pid(n),
      );
      final live = v3Rows(view, 'records').map((r) => r['id']);
      expect(live, containsAll([title, location]));
      expect(live.contains(mystery), n < 5);
      final past = v3Rows(
        view,
        'history',
      ).where((r) => r['temporal_context'] == 'past');
      expect(past.map((r) => r['value']), n == 5 ? ['上尉'] : []);
    }
    data['transitions'].removeAt(0);
    expect(
      v3Rows(run().packets.single, 'issues').map((i) => i['target']),
      contains(title),
    );
    data['state_slots'].single['temporal_context'] = 'past';
    data['transitions'].removeLast();
    expect(run().packets, isEmpty);
  });

  test('only the last two chapters are shown, cold clues survive and full changes still invalidate and refresh handoff', () {
    final a = Archive()..entity('c001', '小梅');
    final m = a.mystery('谁在跟踪？', ['c001']);
    void change(int n, String action, String desc) {
      a.transitions.add({
        'id': 't$n',
        'section_id': 'v3.section-00$n',
        'action': action,
        'target_record_id': m,
        'description': desc,
      });
    }

    change(1, 'update_clue', '旧线索');
    change(2, 'retract', '早期变更');
    a.transitions.last['target_record_id'] = 'f000009';
    change(3, 'retract', '近期变更');
    a.transitions.last['target_record_id'] = 'f000010';
    change(4, 'update_clue', '最新线索');
    a.records.last['latest_clue'] = a.transitions.last;
    final br = <String, dynamic>{
      for (final key in v3BriefingKeys) key: [],
      'open_mysteries_focus': [
        {
          'text': '无人跟踪',
          'supporting_record_ids': [m],
        },
      ],
    };
    final original = jsonEncode(a.snapshot);
    ChapterRequest run() => chapterRequest(
      snapshot: a.snapshot,
      sectionId: 'v3.section-005',
      volumeId: 'v3',
      paragraphs: paragraphs,
      briefing: br,
    );
    final r = run();
    expect(r.request, contains('近期变更'));
    expect(r.request, isNot(contains('早期变更')));
    expect(r.request, isNot(contains('旧线索')));
    expect(r.request, isNot(contains('无人跟踪')));
    expect(r.request, contains('最新线索'));
    expect(r.coldMysteryIds, {m});
    expect(r.visibleIds, {m});
    expect(r.metrics['by_class']['transitions']['selected_count'], 1);
    final end = briefingRequest(
      snapshot: a.snapshot,
      volumeId: 'v3',
      briefing: br,
    );
    expect(end.request, contains('旧线索'));
    expect(end.request, contains('早期变更'));
    expect(end.request, contains('最新线索'));
    expect(jsonEncode(a.snapshot), original);
    a.transitions.removeLast();
    expect(run().request, isNot(contains('无人跟踪')));
  });

  test('weak names need corroboration, number spellings match and last confirmed survival is qualified only in context', () {
    final a = Archive()
      ..entity('c001', '雷')
      ..entity('c002', '队长')
      ..entity('c003', '辛')
      ..entity('c004', '云朵', alias: '白云')
      ..entity('l001', '第八十六区')
      ..entity('g001', '第一战队');
    final alive = a.slot('c004', 'vital_status', '存活');
    final q = a.mystery('白云知道队长的下落吗？', ['c002', 'c004']);
    final r = chapterRequest(
      snapshot: a.snapshot,
      sectionId: section,
      volumeId: 'v3',
      paragraphs: {pid(1): '队长的雷达发现地雷区。白云在第86区。第三战队。', pid(2): '辛说话。辛答应。'},
    );
    expect(
      r.metrics['matched_entities']['exact'],
      unorderedEquals(['c004', 'l001']),
    );
    expect(
      r.metrics['weak_name_mentions'],
      containsAll(['c001', 'c002', 'c003']),
    );
    expect(r.visibleIds, containsAll(['c003', 'c004', 'l001', alive, q]));
    expect(r.visibleIds.intersection({'c001', 'g001'}), isEmpty);
    expect(r.metrics['last_known_vital_ids'], [alive]);
    expect(r.request, contains('请核对$q'));
    expect(a.records.firstWhere((r) => r['id'] == alive)['value'], '存活');
  });

  test('shadow thresholds measure best topical score without changing packet, evidence or accepted decisions', () {
    final a = Archive()..entity('c001', '小梅');
    final open = a.mystery('谁带来晨星？', ['c001']);
    final hidden = a.mystery('谁带来晨星？', ['c001']);
    final data = draft({
      'scenes': [
        [
          'b',
          1,
          pid(5),
          pid(5),
          ['c001'],
          null,
          '晨星',
          'closed',
          [],
          ...tail,
        ],
      ],
    });
    final audit = auditDraft(
      snapshot: a.snapshot,
      sectionId: section,
      paragraphs: paragraphs,
      draft: data,
      visibleIds: {'c001', open},
    );
    final before = jsonEncode(audit.packets);
    final patch = reconcileDraft(
      audit: audit,
      answers: _answers(
        audit,
        (_) => [
          'transition',
          ['update_clue', '发现晨星', 'explicit', tail.last],
        ],
      ),
    );
    expect(jsonEncode(audit.packets), before);
    expect(patch.draft['transitions'], hasLength(2));
    final stats = patch.topical;
    expect(stats['issues'].first['topical'], 4);
    expect(stats['thresholds']['4']['issue_count'], 2);
    expect(stats['thresholds']['4']['request_bytes'], stats['request_bytes']);
    expect(stats['thresholds']['5']['issue_count'], 1);
    expect(stats['thresholds']['5']['missed_targets'], [open]);
    expect(
      stats['thresholds']['5']['request_bytes'],
      lessThan(stats['request_bytes']),
    );
    expect(stats['issues'].last['target'], hidden);
  });
}
