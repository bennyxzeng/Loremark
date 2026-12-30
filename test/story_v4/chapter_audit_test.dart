import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v4/chapter_audit.dart';
import 'package:loremark/story_v4/chapter_request.dart';
import 'package:loremark/story_v4/series_model.dart';
import 'package:loremark/story_v4/series_snapshot.dart';

import 'chapter_fixture.dart';

void main() {
  late List<Json> log;
  late Chapter next;
  late Map<String, String> ids;
  const words = ['琥珀罗盘', '海鸥绘本', '翡翠铃铛'];
  setUp(() {
    log = [];
    final old =
        Chapter('v1.section-001', [
            '白帆代号海鸟，曾在先进技术研究局工作。',
            '白帆借走琥珀罗盘。',
            '白帆借走海鸥绘本。',
            '白帆借走翡翠铃铛。',
            '白帆准备启程。',
          ], era: 'port')
          ..era('port', '港口', 1)
          ..person('sailor', '白帆', 1)
          ..person('lab', '先进技术研究局', 1, kind: 'organization')
          ..add('aliases', 1, {
            'local_id': 'bird',
            'entity_id': 'sailor',
            'value': '海鸟',
          });
    for (final (i, w) in words.indexed) {
      old.scene('sailor', i + 2, i + 2)['hooks'] = [w];
    }
    old.scene('sailor', 5, 5, open: true);
    ids = old.commit(log).idMap;
    (Chapter('v1.section-002', ['多年后，白帆抵达外海。'], era: 'sea')
          ..era('sea', '外海', 1, after: 'e001')
          ..scene('c001', 1, 1)
          ..slot('c001', '船长', 1))
        .commit(log);
    next = Chapter('v2.section-001', [
      '白帆和阿黎约好在明天见面。',
      '白帆去世了。',
      '海鸟是另一位水手的代号。',
      '先技研就是先进技术研究局。',
      '阿黎翻开了旧书。',
      '记述把港口排在外海之后。',
      '他叫阿澈。',
      '海鸟原来就是白帆。',
    ]);
  });
  ChapterRequest request() => chapterRequest(
    sections: log,
    sectionId: next.id,
    paragraphs: next.paragraphs,
  );
  ChapterAudit audit() => auditChapter(request(), answerOf(next));
  test(
    'V02 restore only a unique literal quote in the cited draft paragraph',
    () {
      next = Chapter(next.id, ['白帆说「今天  要去远航」。', '白帆留在码头。'])
        ..scene('c001', 1, 2);
      final pair = next.draft['scenes'].single['evidence'].single;
      pair[1] = '白帆说“今天要去远航”';
      final checked = audit();
      expect(checked.plan['quote_corrections'], hasLength(1));
      expect(
        checked
            .finish()
            .chapter['draft']['scenes']
            .single['evidence']
            .single
            .last,
        '白帆说「今天  要去远航」',
      );
      expect(pair[1], '白帆说“今天要去远航”');
      pair[0] = p(2);
      expect(audit, throwsFormatException);
      pair[0] = p(1);
      pair[1] = '白帆说“今天不要去远航”';
      expect(audit, throwsFormatException);
      pair[1] = '白帆说“今天要去远航”';
      next.lines[0] *= 2;
      expect(audit, throwsFormatException);
    },
  );
  void disputes() {
    next
      ..person('li', '阿黎', 1)
      ..scene('c001', 1, 1, open: true)
      ..add('relationships', 1, {
        'local_id': 'pact',
        'category': 'belief_or_pact',
        'source_id': 'c001',
        'target_id': 'li',
        'label': '约定',
        'description': '明天再见',
      })
      ..slot('c001', '死亡', 2, key: 'vital_status')
      ..person('bird', '海鸟', 3)
      ..person('short', '先技研', 4, kind: 'organization')
      ..scene('li', 5, 5)
      ..era('e001', null, 6, after: 'e002');
    next.draft['scenes'].last['hooks'] = [words[1]];
  }

  Json decide(ChapterAudit a, List Function(Json) choose) =>
      reviewOf(a.issues, choose);
  List keep(Json q) => [
    switch (q['kind']) {
      'era_cycle' => 'drop_edge',
      'era_conflict' => 'drop_change',
      _ => 'keep',
    },
    null,
  ];

  test(
    'C01 earlier, non-real, unrelated, ordinary safety do not close old plans',
    () {
      for (final c in [
        Chapter(next.id, ['白帆在港口出生。'], era: 'e001')
          ..slot('c001', '存活', 1, key: 'vital_status'),
        Chapter(next.id, ['白帆梦见自己死了。'])
          ..slot('c001', '死亡', 1, key: 'vital_status', time: 'flashback'),
        Chapter(next.id, ['白帆平安。'])..slot('c001', '存活', 1, key: 'vital_status'),
        Chapter(next.id, ['白帆在更早时期身亡。'], era: 'ancient')
          ..era('ancient', '早年', 1, before: 'e001')
          ..slot('c001', '死亡', 1, key: 'vital_status'),
      ]) {
        next = c;
        final a = audit();
        expect(a.plan['path'], 'A');
        expect(a.finish().merged.section['section_id'], next.id);
        expect(request().request, isNot(contains('context_requests')));
      }
    },
  );
  test(
    'C02 visible scenes, weak overlaps and searches without support stay local',
    () {
      next = Chapter(next.id, ['白帆取出海鸥绘本。', '阿澈挥手。'])
        ..scene('c001', 1, 1)
        ..person('visitor', '阿澈', 2)
        ..scene('visitor', 2, 2);
      final a = audit();
      expect(a.issues, isEmpty);
      expect(jsonEncode(a.plan['cold_search']), contains('already_sent'));
      expect(jsonEncode(a.plan['cold_search']), contains('no_match'));
      expect(a.plan['suspect_large_gap'], false);
    },
  );
  test('C03 all disputes share one packet, scoped decisions, one revalidated delta', () {
    disputes();
    final a = audit();
    expect(a.plan['path'], 'A+');
    expect(
      a.issues.map((q) => q['kind']),
      unorderedEquals([
        'related_open',
        'related_open',
        'related_open',
        'name_collision',
        'name_collision',
        'cold_scene',
        'era_cycle',
      ]),
    );
    expect(a.request, contains('先进技术研究局'));
    expect(a.request, isNot(contains('context_requests')));
    expect(
      a.issues.singleWhere((q) => q['kind'] == 'cold_scene')['visible_ids'],
      contains(ids['scene2']),
    );
    expect(a.finish, throwsFormatException);
    final answer = decide(a, (q) {
      if (q['kind'] == 'related_open') {
        return [
          q['actions'].last,
          [
            [p(2), '去世'],
          ],
        ];
      }
      if (q['source'] == 'short') {
        return [
          'link',
          [
            [p(4), '就是先进技术研究局'],
          ],
        ];
      }
      if (q['kind'] == 'cold_scene') {
        return [
          'associate',
          [
            [p(5), '旧书'],
          ],
        ];
      }
      return keep(q);
    });
    final result = a.finish(answer);
    expect(result.merged.snapshot['identity_groups'], [
      ['g001', 'g002'],
    ]);
    expect(result.merged.section['transitions'], hasLength(3));
    expect(result.merged.section['eras'], isEmpty);
    expect(
      result.merged.snapshot['records'].where(
        (r) => r['category'] == 'belief_or_pact',
      ),
      isEmpty,
    );
    final before = seriesSnapshot(
      [...log, result.merged.section],
      sectionId: next.id,
      paragraphId: p(1),
    );
    expect(
      rowsOf(
        before,
        'records',
      ).where((r) => r['carryover_status'] == 'ongoing'),
      hasLength(2),
    );
    expect(log, hasLength(2));
    expect(audit().request, a.request);
  });
  test('C04 cold text cannot serve as a quote or leak a late identity into the early tag', () {
    // End the old obligation first. A newly-created unresolved conflict
    // after an A+ link must stop instead of silently accepting it.
    (Chapter('v1.section-003', ['白帆已出发。'])..add('transitions', 1, {
          'local_id': 'done',
          'action': 'resolve',
          'target_record_id': ids['scene4'],
          'description': '已启程',
        }))
        .commit(log);
    next
      ..person('bird', '海鸟', 3, tag: '阿澈的同伴')
      ..person('visitor', '阿澈', 7)
      ..scene('bird', 5, 5);
    next.draft['scenes'].last['hooks'] = [words[1]];
    final a = audit();
    final guard = a.issues.singleWhere((q) => q['kind'] == 'premature_text');
    expect(guard['paragraph_ids'], isNot(contains(p(4))));
    expect(
      a.issues.singleWhere((q) => q['kind'] == 'name_collision')['from'],
      p(8),
    );
    expect(
      () => a.finish(
        decide(a, (q) => q == guard ? ['rewrite_neutral', '阿澈的同伴'] : keep(q)),
      ),
      throwsFormatException,
    );
    expect(
      () => a.finish(
        decide(
          a,
          (q) => q['kind'] == 'cold_scene'
              ? [
                  'associate',
                  [
                    [p(5), '海鸥绘本'],
                  ],
                ]
              : keep(q),
        ),
      ),
      throwsFormatException,
    );
    final result = a.finish(
      decide(a, (q) {
        if (q == guard) return ['rewrite_neutral', '另一位水手'];
        if (q['kind'] == 'name_collision') {
          return [
            'link',
            [
              [p(8), '就是白帆'],
            ],
          ];
        }
        return keep(q);
      }),
    );
    final before = seriesSnapshot(
      [...log, result.merged.section],
      sectionId: next.id,
      paragraphId: p(6),
    );
    expect(before['identity_groups'], isEmpty);
    expect(
      rowsOf(before, 'records').where((r) => r['value'] == '另一位水手'),
      hasLength(1),
    );
    expect(jsonEncode(before), isNot(contains('阿澈')));
    expect(result.merged.snapshot['identity_groups'], [
      ['c001', 'c002'],
    ]);
  });
  test('C05 invalid input, cross-question evidence and unexpected actions fail closed', () {
    disputes();
    final a = audit();
    for (final raw in [
      answerOf(next)..remove('aliases'),
      answerOf(next)..['scenes'][0]['participant_ids'] = ['c999'],
      answerOf(next)..['scenes'][0]['evidence'][0]['quote'] = '不存在',
    ]) {
      expect(() => auditChapter(request(), raw), throwsFormatException);
    }
    for (final bad in [
      decide(a, keep)..['decisions'].removeLast(),
      decide(a, keep)..['decisions'].add(decision('i1', 'keep')),
      decide(a, keep)..['edits'] = ['f000001'],
      decide(
        a,
        (q) => q['kind'] == 'related_open'
            ? [
                q['actions'].last,
                [
                  [p(8), '白帆'],
                ],
              ]
            : keep(q),
      ),
      decide(a, keep)..['decisions'].first['evidence'] = {'target_id': 'c001'},
      decide(a, keep)..['decisions'].first['target_id'] = 'c001',
      decide(a, keep)..['decisions'].first['text'] = '保留',
      decide(a, keep)..['decisions'].first.remove('text'),
      decide(a, keep)
        ..['decisions'].first['evidence'] = cite([
          [p(8), '白帆'],
        ]),
      decide(a, (q) => q['kind'] == 'era_cycle' ? ['keep', null] : keep(q)),
    ]) {
      expect(() => a.finish(bad), throwsFormatException);
    }
  });
  test('C05 three omitted hits across scenes and actors warn, local questions stay bounded', () {
    next
      ..person('li', '阿黎', 1)
      ..scene('li', 1, 1)
      ..scene('c001', 2, 2);
    next.draft['scenes'][0]['hooks'] = words.take(2).toList();
    next.draft['scenes'][1]['hooks'] = [words.last];
    final a = audit();
    expect(a.plan['suspect_large_gap'], true);
    expect(a.issues, hasLength(2));
    expect(a.plan['gap']['records'], hasLength(3));
  });
  test('a newly disputed obligation after identity review stops without a third request', () {
    next.person('bird', '海鸟', 3);
    final a = audit();
    expect(a.issues.single['kind'], 'name_collision');
    expect(
      () => a.finish(
        decide(
          a,
          (_) => [
            'link',
            [
              [p(8), '就是白帆'],
            ],
          ],
        ),
      ),
      throwsFormatException,
    );
    expect(log, hasLength(2));
  });
  test('direct completion reviews only the matching active mission and its open scene', () {
    (Chapter('v1.section-003', ['先进技术研究局计划修复灯塔。'])
          ..slot('g001', '修复灯塔', 1, key: 'active_mission')
          ..scene('g001', 1, 1, open: true)['hooks'] = ['修复灯塔'])
        .commit(log);
    next = Chapter(next.id, ['先进技术研究局完成了修复灯塔的计划。'])..scene('g001', 1, 1);
    final a = audit();
    expect(a.issues.map((q) => q['kind']), ['related_open', 'related_open']);
    expect(a.finish(decide(a, keep)).chapter['keep_open'], hasLength(2));
  });
  test('C04 a later identity cannot authorize closing the other party’s scene early', () {
    next = Chapter(next.id, ['来客留下口信。', '来客去世。', '白帆与来客是同一人。'])
      ..person('bird', '来客', 1)
      ..slot('bird', '死亡', 2, key: 'vital_status')
      ..add('identity_links', 3, {
        'local_id': 'reveal',
        'source_id': 'bird',
        'target_id': 'c001',
        'reveal_paragraph_id': p(3),
      });
    final a = audit();
    expect(a.issues.single['key'], '${ids["scene4"]}/reveal');
    expect(
      () => a.finish(
        decide(
          a,
          (_) => [
            'resolve',
            [
              [p(2), '去世'],
            ],
          ],
        ),
      ),
      throwsFormatException,
    );
    final merged = a
        .finish(
          decide(
            a,
            (_) => [
              'resolve',
              [
                [p(3), '同一人'],
              ],
            ],
          ),
        )
        .merged;
    expect(
      merged.section['transitions'].single['visible_from_paragraph_id'],
      p(3),
    );
  });

  test(
    'C03 conflicting transition from an earlier era cannot erase a later scene',
    () {
      next = Chapter(next.id, ['白帆在出海以前生活在山里。'], era: 'child')
        ..era('child', '童年', 1, before: 'e001')
        ..slot('c001', '学徒', 1)
        ..add('transitions', 1, {
          'local_id': 'wrong',
          'action': 'resolve',
          'target_record_id': ids['scene4'],
          'description': '误判',
        });
      final a = audit();
      expect(a.issues.single['kind'], 'era_conflict');
      expect(a.finish(decide(a, keep)).merged.section['transitions'], isEmpty);
    },
  );
}
