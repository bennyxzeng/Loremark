import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v4/era_timeline.dart';
import 'package:loremark/story_v4/series_merge.dart';
import 'package:loremark/story_v4/series_model.dart';
import 'package:loremark/story_v4/series_snapshot.dart';
import 'package:loremark/story_v4/story_matching.dart';

import 'chapter_fixture.dart';

List<String> values(Json view, [String who = 'c001']) => [
  for (final r in rowsOf(timelineCard(view, who), 'state_slots'))
    "${r['value']} [${r['era_label']}]",
];

Json at(List<Json> log, String id, int paragraph) =>
    seriesSnapshot(log, sectionId: id, paragraphId: p(paragraph));

void checkBoundary(
  List<Json> log,
  String id,
  int paragraph,
  void Function(Json) before,
  void Function(Json) after,
) {
  final later = at(log, id, paragraph);
  after(later);
  before(at(log, id, paragraph - 1));
  expect(at(log, id, paragraph), later);
}

void main() {
  late List<Json> log;
  setUp(() => log = []);

  void start() {
    (Chapter('v1.section-001', ['旧港的见习生小岚。'], era: 'harbor')
          ..era('harbor', '旧港', 1)
          ..person('lan', '小岚', 1)
          ..slot('lan', '见习生', 1))
        .commit(log);
  }

  test(
    'L01 ordinary chapters inherit the default and update within one era',
    () {
      start();
      final chapter = Chapter('v1.section-002', ['小岚上班。', '她成为水手。'])
        ..slot('c001', '水手', 2);
      final result = chapter.commit(log);
      expect(result.section['eras'], isEmpty);
      expect(result.section['era_id'], 'e001');
      checkBoundary(
        log,
        chapter.id,
        2,
        (s) => expect(values(s), ['见习生 [旧港]']),
        (s) => expect(values(s), ['水手 [旧港]']),
      );
      expect(rowsOf(result.snapshot, 'history').last['value'], '水手');
    },
  );

  test('L02 late epilogue and an intermediate era affect different people', () {
    start();
    final end =
        Chapter('v1.section-002', ['潮水退了。', '两年后，新港的船长小秋出航。'], era: 'newPort')
          ..era('newPort', '新港', 2, after: 'e001')
          ..person('qiu', '小秋', 2)
          ..slot('qiu', '船长', 2);
    end.commit(log);
    (Chapter('v2.section-001', ['迁港途中，小岚成为水手，小秋还只是领航员。'], era: 'voyage')
          ..era('voyage', '迁港', 1, after: 'e001', before: 'e002')
          ..slot('c001', '水手', 1)
          ..slot('c002', '领航员', 1))
        .commit(log);
    final now = seriesSnapshot(log);
    expect(values(now), ['水手 [迁港]']);
    expect(values(now, 'c002'), ['船长 [新港]']);
    expect(jsonEncode(timelineCard(now, 'c002')['history']), contains('领航员'));
    checkBoundary(log, end.id, 2, (s) {
      expect(jsonEncode(s), isNot(contains('新港')));
      expect(jsonEncode(s), isNot(contains('e002')));
      expect(timelineCard(s, 'c002')['entities'], isEmpty);
    }, (s) => expect(values(s, 'c002'), ['船长 [新港]']));
  });

  test('L03 a long rewind does not undo a death, return reuses the front', () {
    start();
    final battle = Chapter('v2.section-003', ['外海开战。', '小岚阵亡。'], era: 'sea')
      ..era('sea', '外海', 1, after: 'e001')
      ..slot('c001', '死亡', 2, key: 'vital_status');
    battle.commit(log);
    (Chapter('v2.section-004', ['那是出海之前，小岚还在船厂。'], era: 'yard')
          ..era('yard', '船厂', 1, after: 'e001', before: 'e002')
          ..slot('c001', '存活', 1, key: 'vital_status'))
        .commit(log);
    (Chapter('v2.section-005', [
      '小岚在船厂报名。',
    ])..slot('c001', '报名者', 1)).commit(log);
    (Chapter('v2.section-006', [
      '回到外海，搜救结束。',
    ], era: 'e002')..scene('c001', 1, 1)).commit(log);
    final now = seriesSnapshot(log);
    expect(now['eras'], hasLength(3));
    expect(now['era_id'], 'e002');
    expect(values(now), unorderedEquals(['死亡 [外海]', '报名者 [船厂]']));
    expect(jsonEncode(now['history']), contains('存活'));
    checkBoundary(
      log,
      battle.id,
      2,
      (s) => expect(jsonEncode(s), isNot(contains('死亡'))),
      (s) => expect(values(s), contains('死亡 [外海]')),
    );
  });

  test(
    'L04 scene inheritance, row overrides and non-real states are bounded',
    () {
      start();
      final c =
          Chapter('v1.section-002', [
              '到了新岛。',
              '小岚现在是向导。',
              '想起幼年。',
              '小时候是学徒。',
              '她梦见自己当了船长。',
              '据说十年前她还是学生。',
              '旧港当时是水手。',
            ])
            ..era('island', '新岛', 1, after: 'e001')
            ..scene('c001', 1, 2, era: 'island')
            ..scene('c001', 3, 4, time: 'flashback')
            ..scene('c001', 5, 5, time: 'hypothetical')
            ..slot('c001', '向导', 2)
            ..slot('c001', '学徒', 4)
            ..slot('c001', '船长', 5)
            ..slot('c001', '学生', 6, time: 'flashback')
            ..slot('c001', '水手', 7, era: 'e001');
      final view = c.commit(log).snapshot;
      expect(values(view), ['向导 [新岛]']);
      expect(view['eras'], hasLength(2));
      expect(
        rowsOf(
          view,
          'history',
        ).where((r) => r['temporal_context'] == 'flashback'),
        hasLength(3),
      );
      checkBoundary(
        log,
        c.id,
        4,
        (s) => expect(jsonEncode(s), isNot(contains('学徒'))),
        (s) => expect(jsonEncode(s['history']), contains('学徒')),
      );
    },
  );

  test('L05 a late edge closes a transitive path only at its evidence', () {
    start();
    (Chapter('v1.section-002', ['岛上的向导小岚。'], era: 'island')
          ..era('island', '新岛', 1)
          ..slot('c001', '向导', 1))
        .commit(log);
    final link = Chapter('v1.section-003', ['中途经过小镇。', '离开旧港后经过小镇才到新岛。'])
      ..era('town', '小镇', 1, after: 'e001')
      ..era('e002', null, 2, after: 'town');
    link.commit(log);
    checkBoundary(log, link.id, 2, (s) {
      expect(values(s), ['见习生 [旧港]', '向导 [新岛]']);
      expect(jsonEncode(s), isNot(contains('才到新岛')));
    }, (s) => expect(values(s), ['向导 [新岛]']));
    final before = jsonEncode(log);
    final bad = Chapter('v1.section-004', ['旧港又在新岛之后？'])
      ..era('e001', null, 1, after: 'e002');
    expect(
      () => bad.commit(log),
      throwsA(
        isA<TimelineReview>().having(
          (e) => e.issues.first['kind'],
          'issue',
          'era_cycle',
        ),
      ),
    );
    expect(jsonEncode(log), before);
  });

  test('L06 a second visit links two identities only at the reveal', () {
    start();
    (Chapter('v1.section-002', ['两年后，新港出现一位蒙面人。'], era: 'newPort')
          ..era('newPort', '新港', 1, after: 'e001')
          ..person('mask', '蒙面人', 1)
          ..slot('mask', '船长', 1))
        .commit(log);
    (Chapter('v2.section-001', [
      '回到旧港。',
    ], era: 'e001')..scene('c001', 1, 1)).commit(log);
    final c =
        Chapter('v3.section-008', ['又到新港。', '是她！', '蒙面人就是小岚。'], era: 'e002')
          ..add('identity_links', 2, {
            'local_id': 'reveal',
            'source_id': 'c001',
            'target_id': 'c002',
            'reveal_paragraph_id': p(3),
          });
    c.commit(log);
    checkBoundary(
      log,
      c.id,
      3,
      (s) {
        expect(values(s), ['见习生 [旧港]']);
        expect(s['identity_groups'], isEmpty);
      },
      (s) {
        expect(values(s), ['船长 [新港]']);
        expect(s['eras'], hasLength(2));
        expect(timelineCard(s, 'c002')['entities'], hasLength(2));
      },
    );
    expect(at(log, 'v1.section-002', 1)['identity_groups'], isEmpty);
    expect(seriesSnapshot(log)['identity_groups'], hasLength(1));
    final correction = Chapter('v3.section-009', ['再核对画像。', '认错人了。'])
      ..add('transitions', 2, {
        'local_id': 'correct',
        'action': 'retract',
        'target_record_id': rowsOf(log.last, 'records').single['id'],
        'description': '并非同一个人',
      });
    correction.commit(log);
    checkBoundary(
      log,
      correction.id,
      2,
      (s) => expect(values(s), ['船长 [新港]']),
      (s) {
        expect(values(s), ['见习生 [旧港]']);
        expect(values(s, 'c002'), ['船长 [新港]']);
      },
    );
  });

  test('an opening flashback requires no invented default era', () {
    final c = Chapter('v1.section-001', ['童年时的小岚。', '她那年是学徒。'])
      ..person('lan', '小岚', 1)
      ..scene('lan', 1, 2, time: 'flashback')
      ..slot('lan', '学徒', 2);
    final view = c.commit(log).snapshot;
    expect(view['eras'], isEmpty);
    expect(view['era_id'], isNull);
    expect(values(view), isEmpty);
    expect(jsonEncode(view['history']), contains('学徒'));
    log.removeLast();
    c.era('child', '学徒期', 1);
    expect(() => c.commit(log), throwsFormatException);
  });

  test('dreamed identities cannot indirectly replace current states', () {
    start();
    final chapter = Chapter('v1.section-002', ['小秋是船长。', '梦里小岚竟是小秋。'])
      ..person('qiu', '小秋', 1)
      ..slot('qiu', '船长', 1)
      ..scene('c001', 2, 2, time: 'hypothetical')
      ..add('identity_links', 2, {
        'local_id': 'dream',
        'source_id': 'c001',
        'target_id': 'qiu',
        'reveal_paragraph_id': p(2),
      });
    final view = chapter.commit(log).snapshot;
    expect(view['identity_groups'], isEmpty);
    expect(values(view), ['见习生 [旧港]']);
    expect(values(view, 'c002'), ['船长 [旧港]']);
  });

  test(
    'late evidence cannot revive a goal already withdrawn in a later era',
    () {
      start();
      final request = Chapter('v1.section-002', ['去看灯塔。'])
        ..slot('c001', '看灯塔', 1, key: 'active_goal');
      final goal = request.commit(log).idMap['s0'];
      final end = Chapter('v1.section-003', ['十年后。', '不再去看灯塔。'], era: 'island')
        ..era('island', '新岛', 1, after: 'e001')
        ..add('transitions', 2, {
          'local_id': 'cancel',
          'action': 'retract',
          'target_record_id': goal,
          'description': '取消行程',
        });
      end.commit(log);
      (Chapter('v2.section-001', [
        '她在旧港时还想看灯塔。',
      ], era: 'e001')..slot('c001', '再看灯塔', 1, key: 'active_goal')).commit(log);
      expect(values(seriesSnapshot(log)), ['见习生 [旧港]']);
      checkBoundary(
        log,
        end.id,
        2,
        (s) => expect(values(s), contains('看灯塔 [旧港]')),
        (s) => expect(values(s), ['见习生 [旧港]']),
      );
    },
  );

  test(
    'a new era does not change the chapter default through a scene override',
    () {
      start();
      final c = Chapter('v1.section-002', ['后来她在新岛任船长。', '她此前是领航员。'])
        ..era('island', '新岛', 1, after: 'e001')
        ..scene('c001', 1, 2, era: 'island')
        ..slot('c001', '船长', 1)
        ..slot('c001', '领航员', 2, era: 'e001');
      c.commit(log);
      final next = Chapter('v1.section-003', ['旧港时仍是水手。'])
        ..slot('c001', '水手', 1);
      final snapshot = next.commit(log).snapshot;
      expect(snapshot['era_id'], 'e001');
      expect(values(snapshot), ['船长 [新岛]']);
      expect(rowsOf(snapshot, 'history').last['era_id'], 'e001');
    },
  );
  test('a later same-era vital update prompts review, never closes a whole scene by itself', () {
    start();
    final c = Chapter('v1.section-002', ['小岚约好明天再聊。', '出发了。', '小岚阵亡。'])
      ..scene('c001', 1, 1, open: true)
      ..slot('c001', '死亡', 3, key: 'vital_status');
    expect(
      () => c.commit(log),
      throwsA(
        isA<TimelineReview>().having(
          (e) => e.issues.single['key'],
          'item',
          'scene1/s0',
        ),
      ),
    );
    expect(log, hasLength(1));
    final kept = mergeTimelineChapter(
      sections: log,
      sectionId: c.id,
      paragraphs: c.paragraphs,
      draft: c.draft,
      keepOpen: {'scene1/s0'},
    );
    expect(
      rowsOf(
        timelineCard(kept.snapshot, 'c001'),
        'scenes',
      ).single['carryover_status'],
      'ongoing',
    );
    c.add('transitions', 3, {
      'local_id': 'cancel',
      'action': 'resolve',
      'target_record_id': 'scene1',
      'description': '再聊的约定失效',
    });
    c.commit(log);
    String status(Json s) =>
        rowsOf(timelineCard(s, 'c001'), 'scenes').single['carryover_status'];
    checkBoundary(
      log,
      c.id,
      3,
      (s) => expect(status(s), 'ongoing'),
      (s) => expect(status(s), 'closed'),
    );
  });

  test(
    'a flashback or unrelated era cannot close or review a current commitment',
    () {
      start();
      final c =
          Chapter('v1.section-002', ['小岚约好明天再聊。', '梦见小岚失踪。', '更早的童年，小岚还活着。'])
            ..scene('c001', 1, 1, open: true)
            ..scene('c001', 2, 2, time: 'hypothetical')
            ..slot('c001', '未知', 2, key: 'vital_status')
            ..era('childhood', '童年', 3, before: 'e001')
            ..slot('c001', '存活', 3, era: 'childhood', key: 'vital_status');
      c.commit(log);
      expect(values(seriesSnapshot(log)), contains('存活 [童年]'));
      log.removeLast();
      c.add('transitions', 2, {
        'local_id': 'end',
        'action': 'resolve',
        'target_record_id': 'scene1',
        'description': '误关',
      });
      expect(() => c.commit(log), throwsFormatException);
    },
  );

  test(
    'neither an earlier nor an unordered explicit action can erase a state',
    () {
      start();
      final old = rowsOf(log.single, 'records').last['id'];
      for (final before in [null, 'e001']) {
        for (final action in ['retract', 'supersede']) {
          final c = Chapter('v1.section-002', ['在小岛时小岚还是学徒。'], era: 'island')
            ..era('island', '小岛', 1, before: before)
            ..slot('c001', '学徒', 1)
            ..add('transitions', 1, {
              'local_id': 'bad',
              'action': action,
              'target_record_id': old,
              if (action == 'supersede') 'replacement_record_id': 's0',
              'description': '错误变更',
            });
          expect(
            () => c.commit(log),
            throwsA(
              isA<TimelineReview>().having(
                (e) => e.issues.single['kind'],
                'issue',
                'era_conflict',
              ),
            ),
          );
          expect(values(seriesSnapshot(log)), ['见习生 [旧港]']);
        }
      }
    },
  );

  test(
    'a declaration gates dependent states and no future edge or label leaks',
    () {
      start();
      final c =
          Chapter('v1.section-002', [
              '小岚是水手。',
              '这里是新岛。',
              '前一年还在旧港。',
            ], era: 'island')
            ..era('island', '新岛', 2)
            ..era('island', null, 3, after: 'e001')
            ..slot('c001', '水手', 1);
      c.commit(log);
      checkBoundary(
        log,
        c.id,
        2,
        (s) {
          expect(jsonEncode(s), isNot(contains('e002')));
          expect(jsonEncode(s), isNot(contains('水手')));
        },
        (s) {
          expect(values(s), hasLength(2));
          expect(jsonEncode(s), isNot(contains('前一年')));
        },
      );
      checkBoundary(
        log,
        c.id,
        3,
        (s) => expect(values(s), hasLength(2)),
        (s) => expect(values(s), ['水手 [新岛]']),
      );
    },
  );

  test('explicit same-era supersession is atomic and respects speaker/evidence strength', () {
    start();
    final c = Chapter('v1.section-002', ['小岚据说当了向导。', '小岚被任命为水手。', '任命正式生效。'])
      ..slot(
        'c001',
        '向导',
        1,
      ).addAll({'assertion': 'reported', 'attributed_to_id': 'c001'})
      ..slot('c001', '水手', 2)
      ..add('transitions', 3, {
        'local_id': 'change',
        'action': 'supersede',
        'target_record_id': rowsOf(log.single, 'records').last['id'],
        'replacement_record_id': 's1',
        'description': '任命生效',
      });
    c.commit(log);
    checkBoundary(
      log,
      c.id,
      3,
      (s) => expect(values(s), ['见习生 [旧港]', '向导 [旧港]']),
      (s) => expect(values(s), ['向导 [旧港]', '水手 [旧港]']),
    );
    final weak = Chapter('v1.section-003', ['她可能是船长。'])
      ..slot('c001', '船长', 1)['assertion'] = 'inferred';
    expect(() => weak.commit(log), throwsA(isA<TimelineReview>()));
  });

  test('invalid evidence, duplicate declarations, unresolved IDs and mixed protocols fail closed', () {
    start();
    for (final c in [
      Chapter('v1.section-002', ['原句'])..add('eras', 1, {
        'era_id': 'bad',
        'label': '错引',
        'evidence': [
          ['p0001', '不存在'],
        ],
      }),
      Chapter('v1.section-002', ['晚年'])
        ..era('old', '晚年', 1)
        ..era('old', '晚年', 1),
      Chapter('v1.section-002', ['旧港'])..era('e001', '改名', 1),
      Chapter('v1.section-002', ['未知'])..era('newEra', '新时期', 1, after: 'e999'),
      Chapter('v1.section-002', ['误标'])..slot('c001', '船长', 1, era: 'e999'),
      Chapter('v1.section-002', ['矛盾'])
        ..slot('c001', '水手', 1)
        ..slot('c001', '船长', 1),
      Chapter('v1.section-002', ['旧表'])..draft['mysteries'] = [],
      Chapter('v1.section-002', ['旧行为'])
        ..add('transitions', 1, {'action': 'update_clue', 'local_id': 'bad'}),
    ]) {
      expect(() => c.commit(log), throwsFormatException, reason: c.lines.first);
    }
    expect(log, hasLength(1));
    expect(
      () => seriesSnapshot([
        ...log,
        {'section_id': 'v1.section-002'},
      ]),
      throwsFormatException,
    );
  });

  test(
    'non-current facts keep null era_id instead of inheriting mainline era, while legacy v3 replays unchanged',
    () {
      start();
      final c =
          Chapter('v1.section-002', [
              '卷首语摘自多年后的回忆录。',
              '作者署名小岚。',
              '她曾闪回旧港的学徒时光。',
              '梦中她驾驶飞艇。',
              '预兆指向终局。',
              '战场上，小岚已是船长。',
            ], era: 'front')
            ..era('front', '前线', 6, after: 'e001')
            ..scene('c001', 1, 2, time: 'unknown')
            ..slot('c001', '学徒', 3, time: 'flashback')
            ..slot('c001', '旧港学徒', 3, time: 'flashback', era: 'e001')
            ..scene('c001', 4, 4, time: 'hypothetical')
            ..slot('c001', '终局征兆', 5, time: 'future')
            ..slot('c001', '船长', 6);
      final legacy = mergeTimelineChapter(
        sections: log,
        sectionId: c.id,
        paragraphs: c.paragraphs,
        draft: c.draft,
        reviewVersion: 3,
      );
      final legacyEpigraph = rowsOf(
        legacy.section,
        'records',
      ).singleWhere((r) => r['temporal_context'] == 'unknown');
      expect(legacyEpigraph['era_id'], 'e002');
      expect(legacyEpigraph['visible_from_paragraph_id'], p(6));

      final merged = c.commit(log);
      final epigraph = rowsOf(
        merged.section,
        'records',
      ).singleWhere((r) => r['temporal_context'] == 'unknown');
      expect(epigraph['era_id'], isNull);
      expect(epigraph['visible_from_paragraph_id'], p(2));
      final flashbacks = rowsOf(
        merged.section,
        'records',
      ).where((r) => r['temporal_context'] == 'flashback').toList();
      expect(
        flashbacks.singleWhere((r) => r['value'] == '学徒')['era_id'],
        isNull,
      );
      expect(
        flashbacks.singleWhere((r) => r['value'] == '旧港学徒')['era_id'],
        'e001',
      );
      expect(
        rowsOf(
          merged.section,
          'records',
        ).singleWhere((r) => r['temporal_context'] == 'hypothetical')['era_id'],
        isNull,
      );
      expect(
        rowsOf(
          merged.section,
          'records',
        ).singleWhere((r) => r['temporal_context'] == 'future')['era_id'],
        isNull,
      );
      checkBoundary(
        log,
        c.id,
        2,
        (s) => expect(jsonEncode(s['history']), isNot(contains('回忆录'))),
        (s) {
          expect(jsonEncode(s['history']), contains('回忆录'));
          expect(jsonEncode(s), isNot(contains('前线')));
        },
      );
    },
  );

  test(
    'new entities debut on their earliest alias with computed display_name and safe rollback',
    () {
      final lines = List.generate(35, (i) => '第${i + 1}段。');
      lines[0] = '战区开战。';
      lines[9] = '送葬者收到。';
      lines[17] = '管制一号已转交指挥权，由送葬者负责现场指挥。';
      lines[18] = '这次还是老样子啊，「死神」。';
      lines[33] = '喂，辛。送葬者。';
      final c = Chapter('v1.section-001', lines, era: 'front')
        ..era('front', '前线', 1)
        ..draft['new_entities'] = [
          {'local_id': 'shin', 'kind': 'character'},
        ]
        ..add('aliases', 10, {
          'local_id': 'a_undertaker',
          'entity_id': 'shin',
          'value': '送葬者',
        })
        ..add('disambiguators', 18, {
          'local_id': 'd_shin',
          'entity_id': 'shin',
          'value': '接掌战队现场指挥的驾驶员',
        })
        ..add('aliases', 19, {
          'local_id': 'a_reaper',
          'entity_id': 'shin',
          'value': '死神',
        })
        ..add('names', 34, {
          'local_id': 'n_shin',
          'entity_id': 'shin',
          'value': '辛',
        });

      final legacy = mergeTimelineChapter(
        sections: log,
        sectionId: c.id,
        paragraphs: c.paragraphs,
        draft: c.draft,
        reviewVersion: 3,
      );
      expect(
        timelineCard(
          seriesSnapshot([legacy.section], sectionId: c.id, paragraphId: p(10)),
          'c001',
        )['entities'],
        isEmpty,
      );

      c.commit(log);
      final p9 = at(log, c.id, 9);
      final p10 = at(log, c.id, 10);
      final p18 = at(log, c.id, 18);
      final p19 = at(log, c.id, 19);
      final p33 = at(log, c.id, 33);
      final p34 = at(log, c.id, 34);

      expect(timelineCard(p9, 'c001')['entities'], isEmpty);
      expect(timelineCard(p9, 'c001')['display_name'], isNull);

      final card10 = timelineCard(p10, 'c001');
      expect(card10['entities'], hasLength(1));
      expect(card10['display_name'], '送葬者');
      expect(card10['names'], isEmpty);
      expect(rowsOf(card10, 'aliases').map((r) => r['value']), ['送葬者']);
      final midIndex = StoryIndex(p10);
      expect(midIndex.names['c001'], '送葬者');
      expect(midIndex.search(['送葬者回应呼叫。']).direct, {'c001'});

      final card18 = timelineCard(p18, 'c001');
      expect(card18['display_name'], '送葬者');
      expect(
        rowsOf(card18, 'disambiguators').single['value'],
        '接掌战队现场指挥的驾驶员',
      );

      final card19 = timelineCard(p19, 'c001');
      expect(card19['display_name'], '送葬者');
      expect(rowsOf(card19, 'aliases').map((r) => r['value']), ['送葬者', '死神']);

      expect(jsonEncode(p33), isNot(contains('辛')));
      expect(timelineCard(p33, 'c001')['display_name'], '送葬者');

      final card34 = timelineCard(p34, 'c001');
      expect(card34['display_name'], '辛');
      expect(rowsOf(card34, 'names').single['value'], '辛');
      expect(rowsOf(card34, 'aliases').map((r) => r['value']), ['送葬者', '死神']);

      expect(jsonEncode(at(log, c.id, 33)), jsonEncode(p33));
      expect(jsonEncode(at(log, c.id, 9)), jsonEncode(p9));

      // Existing entities gaining a late alias keep early facts unblocked.
      final follow = Chapter('v1.section-002', ['辛出击。', '外号白骑士。'])
        ..slot('c001', '出击队员', 1)
        ..add('aliases', 2, {
          'local_id': 'a_knight',
          'entity_id': 'c001',
          'value': '白骑士',
        });
      follow.commit(log);
      expect(
        rowsOf(timelineCard(at(log, follow.id, 1), 'c001'), 'state_slots')
            .single['value'],
        '出击队员',
      );

      // Unreviewed build still shields an early row that leaks a late primary name.
      final leaky = Chapter('v1.section-001', lines, era: 'front')
        ..era('front', '前线', 1)
        ..draft['new_entities'] = [
          {'local_id': 'shin', 'kind': 'character'},
        ]
        ..add('aliases', 10, {
          'local_id': 'a_undertaker',
          'entity_id': 'shin',
          'value': '送葬者',
        })
        ..add('disambiguators', 18, {
          'local_id': 'd_shin',
          'entity_id': 'shin',
          'value': '辛接掌现场指挥',
        })
        ..add('names', 34, {
          'local_id': 'n_shin',
          'entity_id': 'shin',
          'value': '辛',
        });
      final shielded = leaky.commit([]);
      expect(
        jsonEncode(
          seriesSnapshot(
            [shielded.section],
            sectionId: leaky.id,
            paragraphId: p(18),
          ),
        ),
        isNot(contains('辛')),
      );
    },
  );
}
