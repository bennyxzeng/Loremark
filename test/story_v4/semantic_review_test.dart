import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v4/chapter_audit.dart';
import 'package:loremark/story_v4/chapter_request.dart';
import 'package:loremark/story_v4/era_timeline.dart';
import 'package:loremark/story_v4/series_model.dart';
import 'package:loremark/story_v4/series_snapshot.dart';
import 'package:loremark/story_v4/story_matching.dart';

import 'chapter_fixture.dart';

const vital = 'vital_status';
const next = 'v2.section-001';
ChapterAudit audit(Chapter c, [List<Json> log = const []]) => auditChapter(
  chapterRequest(sections: log, sectionId: c.id, paragraphs: c.paragraphs),
  answerOf(c),
);

Json decisions(ChapterAudit audit, List Function(Json) decide) =>
    reviewOf(audit.issues, decide);

List<Json> base({String? status}) {
  final old = Chapter('v1.section-001', ['小岚与阿哲登船。', '港口失去了消息。'])
    ..era('port', '港口', 1)
    ..person('lan', '小岚', 1)
    ..person('zhe', '阿哲', 1)
    ..add('aliases', 1, {
      'local_id': 'alias',
      'entity_id': 'lan',
      'value': '船长',
    });
  if (status != null) old.slot('lan', status, 2, key: vital);
  return [old.commit([]).section];
}

Json at(List<Json> log, int n) =>
    seriesSnapshot(log, sectionId: next, paragraphId: p(n));
List<String> states(Json view) => [
  for (final r in rowsOf(view, 'records'))
    if (r['slot'] == vital) r['value'],
];

void main() {
  test(
    'S01/S02 late name hits every surface, one directional scope per issue',
    () {
      final c =
          Chapter(next, [
              '门口。',
              '汽笛。',
              '嘉纳制止驾驶员争辩。',
              '驾驶员叫马塞尔。',
              '交班。',
              '马塞尔离开。',
            ])
            ..era('port', '马塞尔离开期', 1)
            ..person('chief', '嘉纳', 3, tag: '制止马塞尔的车长')
            ..person('other', '驾驶员', 3)
            ..person('driver', '马塞尔', 4)
            ..scene('chief', 1, 3)['summary'] = '嘉纳制止马塞尔争辩'
            ..slot('chief', '马塞尔的上司', 3)
            ..add('core_traits', 3, {
              'local_id': 'trait',
              'entity_id': 'chief',
              'value': '爱护马塞尔',
            })
            ..add('relationships', 3, {
              'local_id': 'bond',
              'source_id': 'chief',
              'target_id': 'other',
              'category': 'bond_or_stance',
              'label': '同事',
              'description': '认识马塞尔',
            });
      final a = audit(c);
      expect(
        a.issues.map((q) => q['table']),
        unorderedEquals([
          'eras',
          'disambiguators',
          'relationships',
          'state_slots',
          'core_traits',
          'scenes',
        ]),
      );
      for (final q in a.issues) {
        expect(q['forbidden'], contains('马塞尔'));
        expect(q['actions'], containsAll(['rewrite_neutral', 'drop', 'keep']));
        expect(
          q['paragraph_ids'],
          q['table'] == 'eras' ? [p(1)] : [p(1), p(2), p(3)],
        );
        expect(jsonEncode(q['roster']), isNot(contains('马塞尔')));
      }
      expect(a.request, isNot(contains('驾驶员叫马塞尔。')));
      final result = a.finish(
        decisions(
          a,
          (q) => switch (q['table']) {
            'eras' => ['rewrite_neutral', '门口'],
            'scenes' || 'disambiguators' => ['rewrite_neutral', '制止驾驶员争辩'],
            _ => ['drop', null],
          },
        ),
      );
      final early = at([result.merged.section], 3);
      expect(jsonEncode(early), isNot(contains('马塞尔')));
      expect(
        rowsOf(early, 'records').where((r) => r['value'] == '制止驾驶员争辩'),
        hasLength(1),
      );
      expect(rowsOf(early, 'eras').single['label'], '门口');
    },
  );

  test(
    'S01 a later outcome sends only the paraphrased tag to the reviewer',
    () {
      final c = Chapter(next, ['黑狗重伤后按下按钮。', '远处化作火海。'])
        ..era('bridge', '桥头', 1)
        ..person('dog', '黑狗', 1, tag: '同归于尽的队长')
        ..slot('dog', '死亡（桥头）', 2, key: vital);
      final a = audit(c);
      expect(a.issues.single['forbidden'], isEmpty);
      expect(a.request, isNot(contains('化作火海')));
      final good = a.finish(
        decisions(a, (_) => ['rewrite_neutral', '重伤后按下按钮']),
      );
      expect(jsonEncode(at([good.merged.section], 1)), isNot(contains('同归于尽')));
      c.draft['disambiguators'].first['value'] = '重伤后按下按钮';
      expect(audit(c).issues, isEmpty);
      // Words shared with the later status stay a question for the reviewer.
      c.draft['disambiguators'].first['value'] = '炸桥的队长';
      c.draft['state_slots'].single['value'] = '未知（炸桥）';
      final shared = audit(c).issues.single;
      expect(shared['forbidden'], isEmpty);
      expect(shared['check_paraphrase'], isTrue);
    },
  );

  test(
    'S01 ordinary words shared with later prose or drafts are never forbidden',
    () {
      final c =
          Chapter(next, [
              '阿衡说前方有暗礁，把船舵交给阿芦。',
              '阿芦笑他是胆小鬼。',
              '阿芦通报暗礁已过。',
              '小艇失去讯号。',
            ])
            ..era('sea', '海上', 1)
            ..person('heng', '阿衡', 1, tag: '通报暗礁并移交船舵者')
            ..person('lu', '阿芦', 2, tag: '取笑阿衡的舵手')
            ..scene('heng', 1, 2)['summary'] = '阿衡通报暗礁后移交船舵，阿芦取笑他'
            ..add('relationships', 3, {
              'local_id': 'tease',
              'source_id': 'lu',
              'target_id': 'heng',
              'category': 'bond_or_stance',
              'label': '取笑',
              'description': '移交船舵后通报平安，称其胆小',
            })
            ..slot('lu', '未知（失去讯号）', 4, key: vital);
      final a = audit(c);
      final q = a.issues.single;
      expect(q['target'], 'disambiguatorslu');
      expect(q['forbidden'], isEmpty);
      expect(q['check_paraphrase'], isTrue);
      String tag(ChapterAudit a, List answer) =>
          rowsOf(
            a.finish(decisions(a, (_) => answer)).merged.section,
            'records',
          ).singleWhere(
            (r) => r['type'] == 'disambiguators' && r['entity_id'] == 'c002',
          )['value'];
      expect(tag(a, ['keep', null]), '取笑阿衡的舵手');
      // The reviewer cannot see that a later row also says 称其.
      final rewrite = [
        '笑阿衡，称其胆小鬼',
        [
          [p(2), '笑他是胆小鬼'],
        ],
      ];
      expect(tag(a, ['rewrite_neutral', rewrite]), '笑阿衡，称其胆小鬼');
    },
  );

  test(
    'S03 two known names stay separate until the link, even in free text',
    () {
      final log = base();
      final c = Chapter(next, ['小岚在玻璃屋。', '阿哲在街角。', '小岚就是阿哲。'])
        ..add('core_traits', 1, {
          'local_id': 'a',
          'entity_id': 'c001',
          'value': '阿哲的另一身份',
        })
        ..add('core_traits', 2, {
          'local_id': 'b',
          'entity_id': 'c002',
          'value': '小岚的另一身份',
        })
        ..add('identity_links', 3, {
          'local_id': 'join',
          'source_id': 'c001',
          'target_id': 'c002',
          'reveal_paragraph_id': p(3),
        });
      final a = audit(c, log);
      expect(a.issues.map((q) => q['through']), [p(1), p(2)]);
      expect(a.issues.first['forbidden'], contains('阿哲'));
      expect(a.issues.last['forbidden'], contains('小岚'));
      final checked = a.finish(
        decisions(
          a,
          (q) => ['rewrite_neutral', q['target'] == 'a' ? '玻璃屋' : '街角'],
        ),
      );
      log.add(checked.merged.section);
      final early = jsonEncode(at(log, 2));
      expect(at(log, 2)['identity_groups'], isEmpty);
      expect(at(log, 3)['identity_groups'], hasLength(1));
      expect(jsonEncode(at(log, 2)), early);
      expect(
        rowsOf(timelineCard(at(log, 2), 'c001'), 'core_traits').single['value'],
        '玻璃屋',
      );
      c.draft['identity_links'].single['assertion'] = 'inferred';
      expect(() => audit(c, base()), throwsFormatException);
    },
  );

  test('S04 only three main values, explicit death, no inferred overwrite', () {
    for (final value in ['阵亡', '下落不明', '安危未明', '死亡未定', '存活（）', '未知（失联）尾注']) {
      final c = Chapter(next, ['小岚负伤。'])..slot('c001', value, 1, key: vital);
      expect(() => audit(c, base()), throwsFormatException, reason: value);
    }
    for (final assertion in ['inferred', 'reported']) {
      final c = Chapter(next, ['阿哲以为小岚死了。']);
      final r = c.slot('c001', '死亡（坠崖）', 1, key: vital)
        ..['assertion'] = assertion;
      if (assertion == 'reported') r['attributed_to_id'] = 'c002';
      expect(() => audit(c, base()), throwsFormatException);
    }
    final c = Chapter(next, ['小岚负伤。'])..scene('c001', 1, 1);
    final log = base(status: '存活');
    expect(states(audit(c, log).finish().merged.snapshot), ['存活']);
    c.slot('c001', '未知', 1, key: vital)['assertion'] = 'inferred';
    expect(() => audit(c, log), throwsFormatException);
  });

  test(
    'S04 same chapter disappearance and recovery preserve both boundaries',
    () {
      final log = base(status: '存活');
      final c = Chapter(next, ['小岚坠崖失联。', '小岚在木屋醒来。'])
        ..slot('c001', '未知（坠崖失联）', 1, key: vital)
        ..slot('c001', '存活', 2, key: vital);
      log.add(audit(c, log).finish().merged.section);
      expect(states(at(log, 1)), ['未知（坠崖失联）']);
      expect(states(at(log, 2)), ['存活']);
      expect(jsonEncode(at(log, 1)), isNot(contains('木屋')));
    },
  );

  test('S05 death to life requires positive review even across eras', () {
    for (final era in ['before', 'same', 'after']) {
      final c = Chapter(next, ['小岚复活了。'], era: era == 'same' ? null : 'other');
      if (era != 'same') {
        c.era(
          'other',
          '山谷',
          1,
          before: era == 'before' ? 'e001' : null,
          after: era == 'after' ? 'e001' : null,
        );
      }
      c.slot('c001', '存活', 1, key: vital);
      final a = audit(c, base(status: '死亡（失足）'));
      expect(a.issues.single['kind'], 'vital_reversal');
      expect(a.finish, throwsFormatException);
      expect(
        () => a.finish(decisions(a, (_) => ['keep', null])),
        throwsFormatException,
      );
      final result = a.finish(
        decisions(
          a,
          (_) => [
            'confirm',
            [
              [p(1), '复活了'],
            ],
          ],
        ),
      );
      expect(states(result.merged.snapshot), [
        era == 'before' ? '死亡（失足）' : '存活',
      ]);
    }
    final c = Chapter(next, ['小岚已经死了。', '小岚醒来。'])
      ..slot('c001', '死亡', 1, key: vital)
      ..slot('c001', '存活', 2, key: vital);
    expect(audit(c, base()).issues.single['kind'], 'vital_reversal');
  });

  test('S05 unknown recheck needs a real appearance and a scoped quote', () {
    final log = base(status: '未知（坠崖）');
    for (final c in [
      Chapter(next, ['小岚曾在旧港。'])..scene('c001', 1, 1, time: 'flashback'),
      Chapter(next, ['小岚曾在旧港。'], era: 'past')
        ..era('past', '旧港', 1, before: 'e001')
        ..scene('c001', 1, 1),
      Chapter(next, ['阿哲谈起小岚。'])..scene('c002', 1, 1),
      Chapter(next, ['小岚获救。'])
        ..scene('c001', 1, 1)
        ..slot('c001', '存活', 1, key: vital),
    ]) {
      expect(audit(c, log).issues, isEmpty);
    }
    final c = Chapter(next, [
      '小岚的往事。',
      '夜。',
      '船长睁眼。',
      '脱险了。',
      '天亮。',
      '走远。',
      '阿哲来了。',
    ])..scene('c001', 2, 6);
    final a = audit(c, log);
    final q = a.issues.single;
    expect(q['kind'], 'vital_status_recheck');
    expect(q['paragraph_ids'], [p(2), p(3), p(4), p(5)]);
    expect(
      states(a.finish(decisions(a, (_) => ['keep', null])).merged.snapshot),
      ['未知（坠崖）'],
    );
    Json update(String value, int n) => decisions(
      a,
      (_) => [
        'update_vital',
        [
          value,
          [
            [p(n), c.lines[n - 1]],
          ],
        ],
      ],
    );
    for (final bad in [update('存活', 1), update('死亡', 6), update('未知', 3)]) {
      expect(() => a.finish(bad), throwsFormatException);
    }
    final checked = a.finish(update('存活', 4));
    log.add(checked.merged.section);
    expect(states(at(log, 3)), ['未知（坠崖）']);
    expect(states(at(log, 4)), ['存活']);
  });

  test('S07 close one scene and retract one pact, keep the historical scene searchable', () {
    final log = base();
    final setup = Chapter('v1.section-002', ['小岚与阿哲约定战后在餐厅聊妹妹的绘本。', '阿哲明天去值班。'])
      ..scene('c001', 1, 1, open: true)
      ..scene('c002', 2, 2, open: true)
      ..add('relationships', 1, {
        'local_id': 'pact',
        'source_id': 'c001',
        'target_id': 'c002',
        'label': '约定',
        'category': 'belief_or_pact',
        'description': '战后去餐厅',
      });
    setup.draft['scenes'].first['participant_ids'] = ['c001', 'c002'];
    setup.draft['scenes'].first['hooks'] = ['餐厅', '绘本'];
    final ids = setup.commit(log).idMap;
    for (final c in [
      Chapter(next, ['小岚出门。'])..scene('c001', 1, 1),
      Chapter(next, ['小岚去世。'])
        ..slot('c001', '死亡', 1, key: vital, time: 'flashback'),
      Chapter(next, ['小岚当年去世。'], era: 'past')
        ..era('past', '早年', 1, before: 'e001')
        ..slot('c001', '死亡', 1, key: vital),
    ]) {
      expect(audit(c, log).issues, isEmpty);
    }
    final c = Chapter(next, ['夜里起风。', '小岚去世了。'], era: 'later')
      ..era('later', '后来', 1, after: 'e001')
      ..slot('c001', '死亡', 2, key: vital);
    final a = audit(c, log);
    expect(
      a.issues.map((q) => q['target']),
      unorderedEquals([ids['scene1'], ids['pact']]),
    );
    final result = a.finish(
      decisions(
        a,
        (q) => [
          q['actions'].last,
          [
            [p(2), '去世'],
          ],
        ],
      ),
    );
    log.add(result.merged.section);
    expect(
      result.merged.section['transitions'].map((t) => t['action']),
      unorderedEquals(['resolve', 'retract']),
    );
    final before = StoryIndex(at(log, 1)), after = StoryIndex(at(log, 2));
    expect(before.records[ids['scene1']]!['carryover_status'], 'ongoing');
    expect(after.records[ids['scene1']]!['carryover_status'], 'closed');
    expect(after.records[ids['scene2']]!['carryover_status'], 'ongoing');
    expect(after.records.containsKey(ids['pact']), isFalse);
    expect(after.search(['妹妹提起餐厅的绘本。']).scenes.first.id, ids['scene1']);
  });
  test(
    'S07 only the shared objective triggers on replacement or withdrawal',
    () {
      final log = base();
      final old = Chapter('v1.section-002', ['小岚要修复灯塔。', '小岚要买渔网。'])
        ..scene('c001', 1, 1, open: true)
        ..scene('c001', 2, 2, open: true)
        ..slot('c001', '修复灯塔', 1, key: 'active_goal');
      final ids = old.commit(log).idMap;
      for (final c in [
        Chapter(next, ['小岚改为返航。'])..slot('c001', '返航', 1, key: 'active_goal'),
        Chapter(next, ['小岚放弃修复灯塔。'])..add('transitions', 1, {
          'local_id': 'cancel',
          'action': 'retract',
          'target_record_id': ids['s0'],
          'description': '不再继续',
        }),
      ]) {
        final a = audit(c, log);
        expect(a.issues.single['target'], ids['scene1']);
        expect(
          a.finish(decisions(a, (_) => ['keep', null])).chapter['keep_open'],
          hasLength(1),
        );
      }
    },
  );

  test(
    'S02 re-scan catches another late name even with an authorized citation',
    () {
      final c = Chapter(next, ['水手按下按钮。', '那人名叫阿海。', '阿福冲进船舱。'])
        ..era('now', '码头', 1)
        ..person('sailor', '水手', 1, tag: '按下按钮的阿海')
        ..person('visitor', '阿海', 2)
        ..person('mate', '阿福', 3);
      final a = audit(c);
      expect(a.issues.single['forbidden'], ['阿海']);
      Json rewrite(String value, int n, String quote) => decisions(
        a,
        (_) => [
          'rewrite_neutral',
          [
            value,
            [
              [p(n), quote],
            ],
          ],
        ],
      );
      expect(
        () => a.finish(rewrite('按下按钮等阿福', 1, '按下按钮')),
        throwsFormatException,
      );
      expect(() => a.finish(rewrite('船舱水手', 3, '船舱')), throwsFormatException);
      expect(
        () => a.finish(decisions(a, (_) => ['keep', null])),
        throwsFormatException,
      );
      final good = a.finish(rewrite('按下按钮的水手', 1, '按下按钮'));
      expect(jsonEncode(at([good.merged.section], 1)), contains('按下按钮的水手'));
      final dropped = a.finish(decisions(a, (_) => ['drop', null]));
      expect(dropped.chapter['dropped_tags'], ['sailor']);
      expect(
        rowsOf(
          at([dropped.merged.section], 1),
          'records',
        ).where((r) => r['type'] == 'disambiguators'),
        isEmpty,
      );
    },
  );

  test('S03 rename does not delay a neutral early fact or an independent withdrawal', () {
    final log = base(status: '存活');
    final index = StoryIndex(seriesSnapshot(log));
    final name = index.records.values.firstWhere(
      (r) => r['type'] == 'names',
    )['id'];
    final old = index.records.values.firstWhere(
      (r) => r['slot'] == vital,
    )['id'];
    final c = Chapter(next, ['小岚仍是船长。', '他原来叫阿远。'])
      ..slot('c001', '阿远船长', 1)
      ..add('names', 2, {
        'local_id': 'newName',
        'entity_id': 'c001',
        'value': '阿远',
        'reveal_paragraph_id': p(2),
      })
      ..add('transitions', 1, {
        'local_id': 'remove',
        'action': 'retract',
        'target_record_id': old,
        'description': '纠正旧记录',
      })
      ..add('transitions', 2, {
        'local_id': 'rename',
        'action': 'supersede',
        'target_record_id': name,
        'replacement_record_id': 'newName',
        'description': '更名',
      });
    final a = audit(c, log);
    expect(a.issues.single['through'], p(1));
    expect(a.issues.single['roster'], isNot(contains('阿远')));
    log.add(
      a.finish(decisions(a, (_) => ['rewrite_neutral', '船长'])).merged.section,
    );
    expect(states(at(log, 1)), isEmpty);
    expect(jsonEncode(at(log, 1)), isNot(contains('阿远')));
    expect(StoryIndex(at(log, 1)).names['c001'], '小岚');
    expect(StoryIndex(at(log, 2)).names['c001'], '阿远');
  });

  test('S05 early appearance on another identity cannot authorize recovery before a reveal', () {
    final log = base(status: '未知（失联）');
    final c = Chapter(next, ['阿哲上船。', '原来阿哲就是小岚。', '阿哲清醒了。'])
      ..scene('c002', 1, 1)
      ..add('identity_links', 2, {
        'local_id': 'link',
        'source_id': 'c001',
        'target_id': 'c002',
        'reveal_paragraph_id': p(2),
      });
    expect(audit(c, log).issues, isEmpty);
    c.scene('c002', 3, 3);
    final a = audit(c, log);
    expect(a.issues.single['paragraph_ids'], [p(3)]);
    final r = a.finish(
      decisions(
        a,
        (_) => [
          'update_vital',
          [
            '存活',
            [
              [p(3), '清醒了'],
            ],
          ],
        ],
      ),
    );
    log.add(r.merged.section);
    expect(states(at(log, 1)), ['未知（失联）']);
    expect(states(at(log, 3)), ['存活']);
  });

  test(
    'S05 losing the name anchor allows only keep, death needs scoped evidence',
    () {
      final log = base(status: '未知');
      final c = Chapter(next, ['阿哲提起小岚。', '她还在抢救。'])..scene('c001', 2, 2);
      final a = audit(c, log);
      expect(a.issues.single['paragraph_ids'], isEmpty);
      expect(a.issues.single['actions'], ['keep']);
      expect(
        states(a.finish(decisions(a, (_) => ['keep', null])).merged.snapshot),
        ['未知'],
      );
      final b = audit(Chapter(next, ['找到小岚的遗体。'])..scene('c001', 1, 1), log);
      final result = b.finish(
        decisions(
          b,
          (_) => [
            'update_vital',
            [
              '死亡',
              [
                [p(1), '小岚的遗体'],
              ],
            ],
          ],
        ),
      );
      expect(states(result.merged.snapshot), ['死亡']);
    },
  );

  test('S01 rows spelling out a newcomer\'s later label wait for it, the rest debut early', () {
    final lines = List.generate(12, (i) => '过场第${i + 1}段。');
    // An unrelated earlier use of the character must not lift the guard.
    lines[0] = '辛苦了，战区开战。';
    lines[2] = '送葬者收到指令，与搭档并肩出击。';
    lines[4] = '搭档说，不要忘了约定。';
    lines[7] = '老样子啊，死神。';
    lines[9] = '喂，辛。送葬者。';
    Json bond(String id, String label) => {
      'local_id': id,
      'source_id': 'mate',
      'target_id': 'shin',
      'category': 'belief_or_pact',
      'label': label,
      'description': '不要忘了约定',
    };
    final c = Chapter(next, lines, era: 'front')
      ..era('front', '前线', 1)
      ..person('mate', '搭档', 3)
      ..draft['new_entities'].add({'local_id': 'shin', 'kind': 'character'})
      ..add('aliases', 3, {
        'local_id': 'a_undertaker',
        'entity_id': 'shin',
        'value': '送葬者',
      })
      ..add('aliases', 8, {
        'local_id': 'a_reaper',
        'entity_id': 'shin',
        'value': '死神',
      })
      ..add('names', 10, {
        'local_id': 'n_shin',
        'entity_id': 'shin',
        'value': '辛',
      })
      ..add('disambiguators', 3, {
        'local_id': 'd_shin',
        'entity_id': 'shin',
        'value': '辛收到指令',
      })
      ..slot('shin', '出击队员', 3)
      ..add('relationships', 5, bond('r_plain', '约定'))
      ..add('relationships', 5, bond('r_named', '辛的约定'));
    (c.scene('shin', 3, 5)..['summary'] = '送葬者收到指令')['hooks'] = ['死神的约定'];
    final a = audit(c);
    expect(a.issues, isEmpty);
    final log = [a.finish().merged.section];
    Set<String> visible(int n) => {
      for (final r in rowsOf(timelineCard(at(log, n), 'c002'), 'aliases'))
        r['value'],
      for (final r in rowsOf(at(log, n), 'records'))
        if (r['type'] case 'relationships' || 'state_slots')
          r['label'] ?? r['value']
        else if (r['type'] == 'scenes')
          r['hooks'].single
        else if (r['type'] == 'disambiguators')
          r['value'],
    };
    expect(timelineCard(at(log, 3), 'c002')['display_name'], '送葬者');
    expect(visible(5), containsAll(['送葬者', '出击队员', '约定']));
    expect(jsonEncode(at(log, 7)), isNot(contains('死神')));
    expect(visible(8), containsAll(['死神', '死神的约定']));
    expect(visible(9), isNot(contains(startsWith('辛'))));
    expect(visible(10), containsAll(['辛收到指令', '辛的约定']));
    expect(timelineCard(at(log, 10), 'c002')['display_name'], '辛');
  });

  test(
    'S02 a scene question authorizes the whole scene and nothing outside',
    () {
      final c =
          Chapter(next, [
              '前一晚无事。',
              '阿衡清点小艇。',
              '雾气漫上甲板。',
              '有人敲响铜钟。',
              '铜钟停了。',
              '众人各自回舱。',
              '阿衡锁上舱门。',
              '敲钟的人叫阿芦。',
            ])
            ..era('sea', '海上', 1)
            ..person('heng', '阿衡', 2)
            ..person('lu', '阿芦', 8);
      c.scene('heng', 2, 7)
        ..['summary'] = '阿衡清点小艇，阿芦敲响铜钟，阿衡锁上舱门'
        ..['evidence'] = [
          [p(7), '阿衡锁上舱门'],
        ];
      final a = audit(c);
      expect(a.issues.single['forbidden'], ['阿芦']);
      expect(a.issues.single['paragraph_ids'], [
        for (var i = 2; i <= 7; i++) p(i),
      ]);
      final rewrite = [
        '阿衡清点小艇，有人敲响铜钟，阿衡锁上舱门',
        [
          [p(2), '阿衡清点小艇'],
          [p(4), '有人敲响铜钟'],
        ],
      ];
      final scene = rowsOf(
        a
            .finish(decisions(a, (_) => ['rewrite_neutral', rewrite]))
            .merged
            .section,
        'records',
      ).singleWhere((r) => r['type'] == 'scenes');
      expect(scene['summary'], rewrite.first);
      expect(scene['visible_from_paragraph_id'], p(7));
    },
  );

  test('S02 premature_text includes earlier cited paragraphs, syncs rewritten evidence and bounds scenes', () {
    final lines = List.generate(16, (i) => '过场第${i + 1}段。');
    lines[0] = 'Alpha leader进入战区开战。';
    lines[1] = '把我们赶到前线，自己躲在后方。';
    lines[3] = '上一场留下的联络口令。';
    lines[4] = '小队展开防线。';
    lines[5] = '队员互相掩护推进。';
    lines[6] = '推进暂时稳住。';
    lines[10] = 'Alpha leader呼叫Alpha three，过去救援。';
    lines[11] = '由Alpha one接手指挥。';
    lines[13] = '黑鹰小队赶来增援。';
    final c = Chapter(next, lines, era: 'front')
      ..era('front', '前线', 1)
      ..person('alpha', 'Alpha leader', 1, tag: '黑鹰小队之前的指挥官')
      ..person('hawk', '黑鹰小队', 14, kind: 'organization')
      ..scene('alpha', 5, 7)['summary'] = '黑鹰小队展开防线';
    c.draft['disambiguators'].first['evidence'] = [
      [p(2), '把我们赶到前线'],
      [p(12), '由Alpha one接手指挥'],
    ];
    final a = audit(c);
    expect(a.issues, hasLength(2));
    final tagQ = a.issues.singleWhere(
      (q) => q['target'] == 'disambiguatorsalpha',
    );
    final sceneQ = a.issues.singleWhere((q) => q['table'] == 'scenes');
    expect(tagQ['through'], p(12));
    expect(tagQ['paragraph_ids'], containsAll([p(2), p(11), p(12)]));
    expect(tagQ['paragraph_ids'], isNot(contains(p(13))));
    expect(tagQ['paragraph_ids'], isNot(contains(p(14))));
    expect(sceneQ['paragraph_ids'], [p(5), p(6), p(7)]);
    expect(sceneQ['paragraph_ids'], isNot(contains(p(4))));
    expect(sceneQ['paragraph_ids'], isNot(contains(p(8))));

    // Scene rewrite cannot cite the preceding paragraph outside start..end.
    expect(
      () => a.finish(
        decisions(
          a,
          (q) => q == sceneQ
              ? ['rewrite_neutral', '上一场留下的联络口令']
              : ['rewrite_neutral', '呼叫Alpha three'],
        ),
      ),
      throwsFormatException,
    );

    // Disambiguator rewrite cannot cite paragraphs after through.
    expect(
      () => a.finish(
        decisions(
          a,
          (q) => q == tagQ
              ? [
                  'rewrite_neutral',
                  [
                    '过场第13段',
                    [
                      [p(13), '过场第13段'],
                    ],
                  ],
                ]
              : ['rewrite_neutral', '队员互相掩护推进'],
        ),
      ),
      throwsFormatException,
    );

    // A rewrite stores its own support. The original last citation stays
    // when that support is earlier, so the row cannot surface sooner.
    final composed = a.finish(
      decisions(
        a,
        (q) => q == tagQ
            ? [
                'rewrite_neutral',
                [
                  '呼叫Alpha three并过去救援',
                  [
                    [p(11), '呼叫Alpha three，过去救援'],
                  ],
                ],
              ]
            : [
                'rewrite_neutral',
                [
                  '队员互相掩护推进防线',
                  [
                    [p(6), '队员互相掩护推进'],
                  ],
                ],
              ],
      ),
    );
    final tagRow = rowsOf(composed.merged.section, 'records').singleWhere(
      (r) => r['type'] == 'disambiguators' && r['entity_id'] == 'c001',
    );
    expect(tagRow['value'], '呼叫Alpha three并过去救援');
    expect(tagRow['visible_from_paragraph_id'], p(12));
    expect(
      rowsOf(tagRow, 'evidence').map((e) => [e['paragraph_id'], e['quote']]),
      [
        [p(11), '呼叫Alpha three，过去救援'],
        [p(12), '由Alpha one接手指挥'],
      ],
    );
    final sceneRow = rowsOf(
      composed.merged.section,
      'records',
    ).singleWhere((r) => r['type'] == 'scenes');
    expect(
      rowsOf(sceneRow, 'evidence').map((e) => [e['paragraph_id'], e['quote']]),
      [
        [p(6), '队员互相掩护推进'],
      ],
    );

    // Plain string outside original quotes syncs to the matching paragraph;
    // plain string already inside original quotes preserves them.
    final plainNew = a.finish(
      decisions(
        a,
        (q) => q == tagQ
            ? ['rewrite_neutral', '呼叫Alpha three']
            : ['rewrite_neutral', '队员互相掩护推进'],
      ),
    );
    final plainNewTag = rowsOf(plainNew.merged.section, 'records').singleWhere(
      (r) => r['type'] == 'disambiguators' && r['entity_id'] == 'c001',
    );
    expect(
      rowsOf(
        plainNewTag,
        'evidence',
      ).map((e) => [e['paragraph_id'], e['quote']]),
      [
        [p(11), '呼叫Alpha three'],
        [p(12), '由Alpha one接手指挥'],
      ],
    );
    final plainExisting = a.finish(
      decisions(
        a,
        (q) => q == tagQ
            ? ['rewrite_neutral', '赶到前线']
            : ['rewrite_neutral', '小队展开防线'],
      ),
    );
    final plainExistingTag = rowsOf(plainExisting.merged.section, 'records')
        .singleWhere(
          (r) => r['type'] == 'disambiguators' && r['entity_id'] == 'c001',
        );
    expect(
      rowsOf(
        plainExistingTag,
        'evidence',
      ).map((e) => [e['paragraph_id'], e['quote']]),
      [
        [p(2), '把我们赶到前线'],
        [p(12), '由Alpha one接手指挥'],
      ],
    );
  });
}
