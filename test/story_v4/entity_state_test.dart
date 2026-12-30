import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v4/chapter_audit.dart';
import 'package:loremark/story_v4/chapter_request.dart';
import 'package:loremark/story_v4/context_retriever.dart';
import 'package:loremark/story_v4/era_timeline.dart';
import 'package:loremark/story_v4/series_merge.dart';
import 'package:loremark/story_v4/series_model.dart';
import 'package:loremark/story_v4/series_snapshot.dart';

import 'chapter_fixture.dart';

Json relation(
  Chapter c,
  String id,
  String from,
  String to,
  String label, {
  int at = 1,
  String category = 'hierarchy',
  String? speaker,
}) => c.add('relationships', at, {
  'local_id': id,
  'source_id': from,
  'target_id': to,
  'category': category,
  'label': label,
  'description': label,
  if (speaker != null) ...{
    'assertion': 'reported',
    'attributed_to_id': speaker,
  },
});

void change(Chapter c, String target, {String? replacement, int at = 1}) =>
    c.add('transitions', at, {
      'local_id': 'change',
      'action': replacement == null ? 'retract' : 'supersede',
      'target_record_id': target,
      'replacement_record_id': ?replacement,
      'description': c.lines[at - 1],
    });

void main() {
  late List<Json> log;
  setUp(() => log = []);
  ChapterAudit audit(Chapter c) => auditChapter(
    chapterRequest(sections: log, sectionId: c.id, paragraphs: c.paragraphs),
    answerOf(c),
  );
  Json card([String id = 'c001']) => timelineCard(seriesSnapshot(log), id);
  List<String> labels() => [
    for (final r in rowsOf(card(), 'relationships')) r['label'],
  ];

  test('E01 direct appointment, citizenship and a transfer have separate lifetimes', () {
    final first =
        Chapter('v1.section-001', [
            '小岚是青山邦公民，在远洋队任领航员，军衔上校。海风团是上级。',
          ], era: 'sea')
          ..era('sea', '远航', 1)
          ..person('lan', '小岚', 1)
          ..person('land', '青山邦', 1, kind: 'organization')
          ..person('fleet', '远洋队', 1, kind: 'organization')
          ..person('group', '海风团', 1, kind: 'organization')
          ..slot('lan', '上校', 1)
          ..slot('fleet', '海风团', 1, key: 'parent_org');
    first.slot('lan', '远洋队', 1, key: 'affiliation')['related_entity_ids'] = [
      'fleet',
    ];
    relation(first, 'citizen', 'lan', 'land', '公民');
    relation(first, 'job', 'lan', 'fleet', '领航员');
    final ids = first.commit(log).idMap;
    final promotion = Chapter('v1.section-002', ['小岚晋升远洋队船长兼领航员。'], era: 'port')
      ..era('port', '港口', 1, after: 'e001');
    relation(promotion, 'newJob', 'c001', 'g002', '船长兼领航员');
    expect(() => audit(promotion), throwsFormatException);
    change(promotion, ids['job']!);
    expect(() => audit(promotion), throwsFormatException);
    promotion.draft['transitions'].clear();
    change(promotion, ids['job']!, replacement: 'newJob');
    final next = audit(promotion).finish().merged;
    log.add(next.section);
    expect(labels(), ['公民', '船长兼领航员']);
    final transfer =
        Chapter('v1.section-003', ['小岚调离远洋队，外派白鹭社任顾问。', '老部下仍喊少校，请她临时代理指挥。'])
          ..person('newUnit', '白鹭社', 1, kind: 'organization')
          ..scene('c001', 2, 2);
    transfer.slot('c001', '白鹭社', 1, key: 'affiliation')['related_entity_ids'] =
        ['newUnit'];
    relation(transfer, 'adviser', 'c001', 'newUnit', '顾问');
    change(transfer, next.idMap['newJob']!, replacement: 'adviser');
    expect(
      () => audit(transfer),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'reason',
          contains('cross_target_relationship_supersede'),
        ),
      ),
    );
    transfer.draft['transitions'].clear();
    change(transfer, next.idMap['newJob']!);
    log.add(audit(transfer).finish().merged.section);
    expect(labels(), ['公民', '顾问']);
    expect(rowsOf(card(), 'state_slots').map((r) => r['value']), ['上校', '白鹭社']);
  });

  test('E01 five appointments only warn, even without an affiliation only both-present rows travel', () {
    const clubs = ['学生会', '茶道部', '摄影社', '航模组', '合唱团'];
    final c =
        Chapter('v1.section-001', [
            '小岚加入了${clubs.join('、')}。',
            '小岚离开茶道部。',
          ], era: 'term')
          ..era('term', '学期', 1)
          ..person('lan', '小岚', 1);
    for (final (i, name) in clubs.indexed) {
      c.person('club$i', name, 1, kind: 'organization');
      relation(c, 'job$i', 'lan', 'club$i', '成员');
      final a = audit(c);
      expect(a.plan['path'], 'A');
      expect(
        a.plan['warnings'],
        i < 4
            ? isEmpty
            : [
                {
                  'kind': 'hierarchy_over_four',
                  'entity_id': 'c001',
                  'count': 5,
                  'paragraph_id': p(1),
                },
              ],
      );
      if (i == 4) log.add(a.finish().merged.section);
    }
    expect(labels(), hasLength(5));
    final bg = chapterContext(
      sections: log,
      sectionId: 'v1.section-002',
      paragraphs: {p(1): '小岚在摄影社招募成员。'},
    );
    expect(jsonDecode(bg.text)['relationships'].single[4], 'g003');
    expect(
      bg.visibleIds.intersection({'g001', 'g002', 'g004', 'g005'}),
      isEmpty,
    );
    change(c, 'job1', at: 2);
    log.clear();
    expect(audit(c).plan['warnings'].single['count'], 5);
  });

  test('E01 canonical pairs are checked after reveals, with independent speakers and old replay', () {
    final c =
        Chapter('v1.section-001', [
            '小岚与青鸟都在远洋队，白帆说小岚是副手。',
            '小岚就是青鸟。',
          ], era: 'sea')
          ..era('sea', '远航', 1)
          ..person('lan', '小岚', 1)
          ..person('bird', '青鸟', 1)
          ..person('other', '白帆', 1)
          ..person('fleet', '远洋队', 1, kind: 'organization');
    relation(c, 'job', 'lan', 'fleet', '船长');
    relation(c, 'report', 'lan', 'fleet', '副手', speaker: 'other');
    relation(c, 'jobB', 'bird', 'fleet', '领航员');
    c.commit(log);
    expect(labels(), ['船长', '副手']);
    log.clear();
    c.add('identity_links', 2, {
      'local_id': 'reveal',
      'source_id': 'lan',
      'target_id': 'bird',
      'reveal_paragraph_id': p(2),
    });
    expect(() => c.commit(log), throwsFormatException);
    final legacy = mergeTimelineChapter(
      sections: log,
      sectionId: c.id,
      paragraphs: c.paragraphs,
      draft: c.draft,
      reviewVersion: 2,
      replay: true,
    );
    expect(
      rowsOf(
        legacy.snapshot,
        'records',
      ).where((r) => r['category'] == 'hierarchy'),
      hasLength(3),
    );
  });

  test('E06 official deaths cannot establish or override objective status', () {
    for (final alive in [false, true]) {
      final c = Chapter('v1.section-001', ['小岚生还。', '青山邦通报小岚阵亡。'], era: 'sea')
        ..era('sea', '远航', 1)
        ..person('lan', '小岚', 1)
        ..person('land', '青山邦', 2, kind: 'organization');
      if (alive) c.slot('lan', '存活', 1, key: 'vital_status');
      final report = c.slot('lan', '死亡（注销）', 2, key: 'vital_status')
        ..['assertion'] = 'reported'
        ..['attributed_to_id'] = 'land';
      expect(
        () => audit(c),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'reason',
            contains('Death requires explicit'),
          ),
        ),
      );
      report['value'] = '未知';
      final result = audit(c).finish().merged;
      final slots = rowsOf(
        timelineCard(result.snapshot, 'c001'),
        'state_slots',
      );
      expect(
        slots
            .where((r) => r['attributed_to_id'] == null)
            .map((r) => r['value']),
        alive ? ['存活'] : isEmpty,
      );
      expect(slots.last['attributed_to_id'], 'g001');
    }
  });

  test('E06 one-way beliefs coexist and supersede cannot swap speakers', () {
    final c =
        Chapter('v1.section-001', [
            '白帆和冬青以为小岚阵亡。白帆还指责小岚没有施救。',
            '冬青仍认为小岚失踪。',
            '白帆已知小岚生还。',
          ], era: 'sea')
          ..era('sea', '远航', 1)
          ..person('lan', '小岚', 1)
          ..person('fan', '白帆', 1)
          ..person('qing', '冬青', 1);
    void belief(String id, String who, String label, int at) => relation(
      c,
      id,
      who,
      'lan',
      label,
      category: 'belief_or_pact',
      speaker: who,
      at: at,
    );
    belief('dead', 'fan', '以为阵亡', 1);
    belief('blame', 'fan', '指责没有施救', 1);
    belief('missing', 'qing', '认为失踪', 2);
    // Same endpoints, only the attributed speaker differs.
    final missing = c.draft['relationships'].last;
    missing['source_id'] = 'fan';
    change(c, 'dead', replacement: 'missing', at: 2);
    expect(
      () => audit(c),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'reason',
          contains('cross_speaker_supersede'),
        ),
      ),
    );
    c.draft['transitions'].clear();
    missing['source_id'] = 'qing';
    change(c, 'dead', at: 3);
    log.add(audit(c).finish().merged.section);
    expect(labels(), ['指责没有施救', '认为失踪']);
    expect(rowsOf(card(), 'relationships').map((r) => r['source_id']), [
      'c002',
      'c003',
    ]);
    expect(rowsOf(card(), 'state_slots'), isEmpty);
  });

  for (final (subject, relic, rescue) in [
    ('星灯', '旧外壳残骸', '完好核心换装新机体'),
    ('海燕', '遗物与衣冠冢', '跳伞后生还'),
  ]) {
    test(
      'E02 $relic describes a place and does not date the death of $subject',
      () {
        final danger =
            Chapter('v1.section-001', ['$subject遇险失联。'], era: 'storm')
              ..era('storm', '风暴', 1)
              ..person('hero', subject, 1)
              ..slot('hero', '未知（失联）', 1, key: 'vital_status');
        final museum =
            Chapter('v1.section-002', ['白帆在纪念馆看到$subject的$relic。'], era: 'late')
              ..era('late', '纪念日', 1, after: 'e001')
              ..person('fan', '白帆', 1)
              ..person('hall', '纪念馆', 1, kind: 'location')
              ..slot('hall', '陈列$relic', 1, key: 'place_status');
        museum.scene('fan', 1, 1)['location_id'] = 'hall';
        final saved =
            Chapter('v2.section-001', [
                '风暴后、纪念日前，$subject$rescue。',
                '白帆的傀儡被毁。',
              ], era: 'mid')
              ..era('mid', '风暴后', 1, after: 'e001', before: 'e002')
              ..slot('c001', '存活（$rescue）', 1, key: 'vital_status')
              ..scene('c001', 1, 1)
              ..scene('c002', 2, 2)
              ..slot('c002', '无法远行', 2, key: 'limiting_condition');
        for (final c in [danger, museum, saved]) {
          log.add(audit(c).finish().merged.section);
        }
        final atMuseum = seriesSnapshot(
          log,
          sectionId: museum.id,
          paragraphId: p(1),
        );
        expect(jsonEncode(atMuseum), isNot(contains(rescue)));
        final early = rowsOf(
          timelineCard(atMuseum, 'c001'),
          'state_slots',
        ).single;
        expect(recordedVital(early), '未知');
        expect(early['era_id'], 'e001');
        expect(
          rowsOf(card('l001'), 'state_slots').single['value'],
          contains(relic),
        );
        expect(
          rowsOf(card('c002'), 'state_slots').single['slot'],
          'limiting_condition',
        );
        final alive = rowsOf(card(), 'state_slots').single;
        expect(recordedVital(alive), '存活');
        expect(alive['era_id'], 'e003');
        expect(rowsOf(card(), 'entities'), hasLength(1));
      },
    );
  }

  test('E03 objects stay searchable through scene hooks without new kinds or slots', () {
    expect(
      entityPrefixes.keys,
      unorderedEquals(['character', 'organization', 'location']),
    );
    expect(stateKeys['character'], isNot(contains('nationality')));
    final c =
        Chapter('v1.section-001', [
            '星灯有自己的意志，随身带着蓝领巾和铭牌，在长明堡垒收好合照。',
            '神秘骑士递来绘本。',
            '星灯操控闪蝶。',
            '骑士的座驾损毁。',
            '大雨落下。',
          ], era: 'early')
          ..era('early', '冬季', 1)
          ..person('lamp', '星灯', 1)
          ..person('fort', '长明堡垒', 1, kind: 'location')
          ..person('rider', '神秘骑士', 2);
    for (final (i, trait) in ['蓝领巾', '铭牌'].indexed) {
      c.add('core_traits', 1, {
        'local_id': 'trait$i',
        'entity_id': 'lamp',
        'value': trait,
      });
    }
    for (final (i, hook) in ['合照', '绘本', '闪蝶'].indexed) {
      c.scene(i == 1 ? 'rider' : 'lamp', i + 1, i + 1)['hooks'] = [hook];
    }
    c.draft['scenes'].first['location_id'] = 'fort';
    c.scene('rider', 4, 4);
    c.scene('lamp', 5, 5);
    final merged = audit(c).finish().merged;
    log.add(merged.section);
    expect(rowsOf(merged.snapshot, 'entities').map((e) => e['kind']), [
      'character',
      'location',
      'character',
    ]);
    expect(rowsOf(card(), 'core_traits'), hasLength(2));
    expect(rowsOf(card('c002'), 'state_slots'), isEmpty);
    for (final (i, word) in ['照片', '绘本', '闪蝶'].indexed) {
      final bg = chapterContext(
        sections: log,
        sectionId: 'v2.section-001',
        paragraphs: {p(1): '找到了$word。'},
      );
      expect(
        jsonDecode(bg.text)['scenes'].single.first,
        merged.idMap['scene${i + 1}'],
      );
    }
    c.person('item', '闪蝶', 3, kind: 'item');
    expect(() => audit(c), throwsFormatException);
  });

  test(
    'E06 reader identity reveal does not grant knowledge to a bystander',
    () {
      final c =
          Chapter('v1.section-001', [
              '小岚向白帆告别。',
              '陌生骑士出现。',
              '骑士正是小岚。',
              '白帆仍不知骑士的身份。',
            ], era: 'sea')
            ..era('sea', '远航', 1)
            ..person('lan', '小岚', 1)
            ..person('fan', '白帆', 1)
            ..person('rider', '骑士', 2)
            ..add('identity_links', 3, {
              'local_id': 'reveal',
              'source_id': 'lan',
              'target_id': 'rider',
              'reveal_paragraph_id': p(3),
            })
            ..scene('fan', 4, 4);
      relation(
        c,
        'belief',
        'fan',
        'rider',
        '不知骑士的身份',
        category: 'belief_or_pact',
        speaker: 'fan',
        at: 4,
      );
      log.add(audit(c).finish().merged.section);
      expect(
        seriesSnapshot(
          log,
          sectionId: c.id,
          paragraphId: p(2),
        )['identity_groups'],
        isEmpty,
      );
      expect(rowsOf(card(), 'entities').map((e) => e['id']), ['c001', 'c003']);
      expect(
        rowsOf(card(), 'relationships').single['attributed_to_id'],
        'c002',
      );
      expect(rowsOf(card('c002'), 'scenes').single['summary'], contains('仍不知'));
    },
  );
}
