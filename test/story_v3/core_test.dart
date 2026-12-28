import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v3/series_merge.dart';
import 'package:loremark/story_v3/series_model.dart';
import 'package:loremark/story_v3/series_snapshot.dart';
import 'package:loremark/story_v3/series_validation.dart';

String pid(int n) => 'p${n.toString().padLeft(4, '0')}';
String sid(int n) => 'v$n.section-001';
List<V3Json> ofType(V3Json snapshot, String type, {String key = 'records'}) =>
    v3Rows(snapshot, key).where((r) => r['type'] == type).toList();

class Draft {
  Draft(this.volume);
  final int volume;
  final data = <String, dynamic>{
    for (final key in v3DraftTables) key: <V3Json>[],
  };
  final paragraphs = {for (var n = 1; n <= 220; n++) pid(n): '第$n段。'};

  V3Json quote(int n) => {
    'section_id': sid(volume),
    'paragraph_id': pid(n),
    'quote': paragraphs[pid(n)],
  };
  V3Json add(String table, String local, V3Json fields, {int at = 1}) {
    final row = <String, dynamic>{
      'local_id': local,
      'temporal_context': 'current',
      'assertion': 'explicit',
      'attributed_to_id': null,
      'evidence': [quote(at)],
      ...fields,
    };
    (data[table] as List).add(row);
    return row;
  }

  void entity(
    String local,
    String name, {
    int at = 1,
    String kind = 'character',
  }) {
    data['new_entities'].add({'local_id': local, 'kind': kind});
    add('names', 'name$local', {'entity_id': local, 'value': name}, at: at);
    add('disambiguators', 'tag$local', {
      'entity_id': local,
      'value': '档案$name',
    }, at: at);
  }

  V3Json slot(
    String local,
    String subject,
    String value, {
    String key = 'role_or_title',
    int at = 1,
  }) => add('state_slots', local, {
    'entity_id': subject,
    'slot': key,
    'value': value,
  }, at: at);
  V3Json change(
    String local,
    String action,
    String target, {
    String? replacement,
    int at = 1,
  }) => add('transitions', local, {
    'action': action,
    'target_record_id': target,
    'replacement_record_id': replacement,
    'description': '变更$local',
  }, at: at);
  V3Json scene(String local, String who, {int at = 1, int end = 3}) =>
      add('scenes', local, {
        'scene_order': 1,
        'participant_ids': [who],
        'location_id': null,
        'start_paragraph_id': pid(at),
        'end_paragraph_id': pid(end),
        'summary': '重逢的承诺',
        'carryover_status': 'ongoing',
        'hooks': ['重逢'],
      }, at: at);
  V3Json link(String a, String b, {int at = 219}) => add(
    'identity_links',
    'link',
    {'source_id': a, 'target_id': b, 'reveal_paragraph_id': pid(at)},
    at: at,
  );
  V3Json relation(
    String local,
    String a,
    String b,
    String label, {
    int at = 1,
  }) => add('relationships', local, {
    'source_id': a,
    'target_id': b,
    'label': label,
    'description': label,
    'category': 'belief_or_pact',
  }, at: at);

  V3MergeResult commit({
    List<V3MergeResult> prior = const [],
    Set<String>? visible,
    Map<String, String> remap = const {},
  }) => mergeChapter(
    sections: [for (final result in prior) result.section],
    sectionId: sid(volume),
    paragraphs: paragraphs,
    draft: data,
    visibleIds: visible ?? {for (final result in prior) ...result.idMap.values},
    entityRemap: remap,
  );
}

void main() {
  test(
    'two independent identities remain searchable on both sides of the reveal',
    () {
      final first = (Draft(1)..entity('girl', '书店女孩')).commit();
      final next = Draft(2)
        ..entity('yu', '小糸侑', at: 30)
        ..entity('friend', '同学', at: 30)
        ..relation('knows', 'yu', 'friend', '同班', at: 30)
        ..scene('met', 'yu', at: 30, end: 34)
        ..add('aliases', 'alias', {'entity_id': 'yu', 'value': '侑'}, at: 30)
        ..add('aliases', 'cross', {'entity_id': 'c001', 'value': '小糸侑'}, at: 30)
        ..link('c001', 'yu');
      final second = next.commit(prior: [first]);
      final sections = [first.section, second.section];
      V3Json read(int p) =>
          seriesSnapshot(sections, sectionId: sid(2), paragraphId: pid(p));
      expect(
        seriesSnapshot(sections, sectionId: sid(1)),
        equals(first.snapshot),
      );
      expect(read(24), equals(first.snapshot));
      expect(ofType(read(30), 'scenes'), isEmpty);
      for (final p in [30, 34, 218, 219, 218]) {
        final snapshot = read(p);
        if (p == 219) {
          expect(snapshot['identity_groups'], [
            ['c001', 'c002'],
          ]);
          expect(ofType(snapshot, 'aliases'), hasLength(2));
        } else {
          expect(snapshot['identity_groups'], isEmpty);
          expect(ofType(snapshot, 'aliases').single['entity_id'], 'c002');
          expect(ofType(snapshot, 'relationships').single['source_id'], 'c002');
          expect(ofType(snapshot, 'names').map((r) => r['value']), [
            '书店女孩',
            '小糸侑',
            '同学',
          ]);
          expect(ofType(snapshot, 'scenes'), hasLength(p == 30 ? 0 : 1));
          for (final row in v3Rows(snapshot, 'history')) {
            if (referencedEntities(row).contains('c001')) {
              expect(jsonEncode(row), isNot(contains('小糸侑')));
            }
            if (referencedEntities(row).contains('c002')) {
              expect(jsonEncode(row), isNot(contains('书店女孩')));
            }
          }
        }
      }
      expect(
        () => next.commit(prior: [first], remap: {'yu': 'c001'}),
        throwsFormatException,
      );
      next.data['identity_links'].single['assertion'] = 'inferred';
      expect(next.commit(prior: [first]).snapshot['identity_groups'], isEmpty);
    },
  );

  test('direct name completion holds aliases, tags, relationships, scenes and both halves of the change', () {
    final first =
        (Draft(1)
              ..entity('girl', '书店女孩')
              ..entity('friend', '同学'))
            .commit();
    final next = Draft(2)
      ..add('names', 'full', {
        'entity_id': 'c001',
        'value': '小糸侑',
        'evidence': [
          {'section_id': sid(2), 'paragraph_id': pid(219), 'quote': '第219段。'},
          {'section_id': sid(2), 'paragraph_id': pid(30), 'quote': '第30段。'},
        ],
      })
      ..add('aliases', 'alias', {'entity_id': 'c001', 'value': '侑'}, at: 30)
      ..add('disambiguators', 'tag', {
        'entity_id': 'c001',
        'value': '小糸侑的标签',
      }, at: 30)
      ..scene('met', 'c001', at: 30, end: 34)
      ..relation('knows', 'c001', 'c002', '小糸侑的关系', at: 30)
      ..change(
        'rename',
        'supersede',
        first.idMap['namegirl']!,
        replacement: 'full',
        at: 30,
      )
      ..change(
        'retag',
        'supersede',
        first.idMap['taggirl']!,
        replacement: 'tag',
        at: 30,
      );
    final second = next.commit(prior: [first]);
    final sections = [first.section, second.section];
    expect(
      seriesSnapshot(sections, sectionId: sid(2), paragraphId: pid(218)),
      equals(first.snapshot),
    );
    expect(ofType(second.snapshot, 'names').last['value'], '小糸侑');
    expect(ofType(second.snapshot, 'scenes'), hasLength(1));
    expect(ofType(second.snapshot, 'names', key: 'history'), hasLength(3));
  });

  test('an independent old-slot withdrawal precedes a rename but never exposes a new name or identity', () {
    final first =
        (Draft(1)
              ..entity('student', '阿青')
              ..slot('loc', 'student', '东校', key: 'location'))
            .commit();
    Draft chapter() {
      final next = Draft(2)
        ..add('names', 'full', {'entity_id': 'c001', 'value': '白青'}, at: 123)
        ..change(
          'rename',
          'supersede',
          first.idMap['namestudent']!,
          replacement: 'full',
          at: 123,
        )
        ..add('aliases', 'old', {'entity_id': 'c001', 'value': '阿青'}, at: 131)
        ..change('away', 'retract', first.idMap['loc']!, at: 42);
      next.data['transitions'].last['description'] = '阿青已离开东校';
      return next;
    }

    V3Json read(V3MergeResult chapter, int at) => seriesSnapshot(
      [first.section, chapter.section],
      sectionId: sid(2),
      paragraphId: pid(at),
    );
    final next = chapter();
    final now = next.commit(prior: [first]);
    expect(ofType(read(now, 41), 'state_slots'), hasLength(1));
    for (final at in [42, 122]) {
      final view = read(now, at);
      expect(ofType(view, 'state_slots'), isEmpty);
      expect(ofType(view, 'names').single['value'], '阿青');
      expect(jsonEncode(view), isNot(contains('白青')));
    }
    expect(ofType(read(now, 123), 'names').single['value'], '白青');
    final legacy = mergeChapter(
      sections: [first.section],
      sectionId: sid(2),
      paragraphs: next.paragraphs,
      draft: next.data,
      visibleIds: first.idMap.values.toSet(),
      mergeVersion: 1,
    );
    expect(ofType(read(legacy, 122), 'state_slots'), hasLength(1));
    expect(ofType(read(legacy, 123), 'state_slots'), isEmpty);
    for (final dependency in ['description', 'quote', 'link', 'new entity']) {
      final altered = chapter();
      final change = altered.data['transitions'].last;
      switch (dependency) {
        case 'description':
          change['description'] = '白青已经离开';
        case 'quote':
          altered.paragraphs[pid(42)] = '白青已经离开';
          change['evidence'] = [altered.quote(42)];
        case 'link':
          altered.entity('other', '来客', at: 100);
          altered.link('other', 'c001', at: 150);
        case 'new entity':
          altered.entity('other', '来客', at: 150);
          change['description'] = '阿青跟来客离开了';
      }
      final checked = altered.commit(prior: [first]);
      final threshold = dependency == 'link' || dependency == 'new entity'
          ? 150
          : 123;
      expect(
        ofType(read(checked, threshold - 1), 'state_slots'),
        hasLength(1),
        reason: dependency,
      );
      expect(ofType(read(checked, threshold), 'state_slots'), isEmpty);
    }
  });

  test('single slots, independent organization relationship, reports, withdrawal and prediction history', () {
    final start = Draft(1)
      ..entity('student', '学生')
      ..entity('council', '学生会', kind: 'organization')
      ..slot('grade', 'student', '二年级')
      ..slot('injury', 'student', '暂停活动', key: 'limiting_condition');
    start.relation('role', 'student', 'council', '会长')['category'] =
        'hierarchy';
    final previous = start.commit();
    final next = Draft(2)..slot('grade', 'c001', '三年级');
    expect(() => next.commit(prior: [previous]), throwsFormatException);
    next.change(
      'promote',
      'supersede',
      previous.idMap['grade']!,
      replacement: 'grade',
      at: 5,
    );
    next.change('recover', 'retract', previous.idMap['injury']!, at: 6);
    for (final context in ['past', 'future', 'hypothetical', 'unknown']) {
      next.slot(context, 'c001', context)['temporal_context'] = context;
    }
    next.slot('story', 'c001', '一年级').addAll({
      'assertion': 'reported',
      'attributed_to_id': 'c001',
    });
    final current = next.commit(prior: [previous]);
    final rows = ofType(current.snapshot, 'state_slots');
    expect(rows.map((r) => r['value']), unorderedEquals(['三年级', '一年级']));
    expect(ofType(current.snapshot, 'relationships').single['label'], '会长');
    expect(
      ofType(current.snapshot, 'state_slots', key: 'history'),
      hasLength(8),
    );
    final before = seriesSnapshot(
      [previous.section, current.section],
      sectionId: sid(2),
      paragraphId: pid(4),
    );
    expect(
      ofType(before, 'state_slots').map((r) => r['value']),
      containsAll(['二年级', '暂停活动']),
    );
    expect(jsonEncode(before), isNot(contains('三年级')));
    next.data['state_slots'].first['temporal_context'] = 'past';
    expect(() => next.commit(prior: [previous]), throwsFormatException);
  });

  test('group-level conflicts are checked at each boundary, including transitive links', () {
    final draft = Draft(1)
      ..entity('a', '甲')
      ..entity('b', '乙')
      ..entity('d', '丙')
      ..slot('aa', 'a', '学生')
      ..slot('bb', 'b', '老师')
      ..link('a', 'b', at: 12);
    expect(() => draft.commit(), throwsFormatException);
    draft.change('late', 'retract', 'bb', at: 13);
    expect(() => draft.commit(), throwsFormatException);
    draft.data['transitions'].clear();
    draft.change('correct', 'retract', 'bb', at: 12);
    draft.add('identity_links', 'another', {
      'source_id': 'b',
      'target_id': 'd',
      'reveal_paragraph_id': pid(15),
    }, at: 15);
    for (final i in [1, 2, 3]) {
      draft.add('core_traits', 'trait$i', {'entity_id': 'a', 'value': '核心$i'});
    }
    expect(draft.commit().snapshot['identity_groups'], [
      ['c001', 'c002', 'c003'],
    ]);
    draft.add('core_traits', 'trait4', {'entity_id': 'd', 'value': '核心4'});
    expect(() => draft.commit(), throwsFormatException);
  });

  test('distinct beliefs and commitments coexist. Invisible references and invalid related IDs fail', () {
    final draft = Draft(1)
      ..entity('a', '甲')
      ..entity('b', '乙')
      ..entity('unit', '组织', kind: 'organization')
      ..relation('pact', 'a', 'b', '约定见面')
      ..relation('belief', 'a', 'b', '以为已死');
    draft.slot(
      'mission',
      'unit',
      '找到甲',
      key: 'active_mission',
    )['related_entity_ids'] = [
      'a',
    ];
    final first = draft.commit();
    expect(ofType(first.snapshot, 'relationships'), hasLength(2));
    expect(ofType(first.snapshot, 'state_slots').single['related_entity_ids'], [
      'c001',
    ]);
    final next = Draft(2)..change('done', 'retract', first.idMap['mission']!);
    expect(
      () => next.commit(prior: [first], visible: {}),
      throwsFormatException,
    );
    expect(
      ofType(next.commit(prior: [first]).snapshot, 'state_slots'),
      isEmpty,
    );
    for (final table in ['relationships', 'state_slots', 'mysteries']) {
      if (table == 'mysteries') {
        draft.add(table, 'mystery', {'question': '为何失踪？'});
      }
      final row = draft.data[table].first;
      row['related_entity_ids'] = ['c999'];
      expect(() => draft.commit(), throwsFormatException);
      row['related_entity_ids'] = ['a'];
    }
  });

  test('clues survive replay, explicit resolution closes carryover without deleting the scene', () {
    final first =
        (Draft(1)
              ..entity('a', '甲')
              ..scene('promise', 'a')
              ..add('mysteries', 'mystery', {
                'question': '到底是谁？',
                'related_entity_ids': ['a'],
              }))
            .commit();
    final question = first.idMap['mystery']!;
    final scene = first.idMap['promise']!;
    final next = Draft(2)
      ..change('second', 'update_clue', question, at: 10)
      ..change('first', 'update_clue', question, at: 5)
      ..change('answer', 'resolve', question, at: 20)
      ..change('met', 'resolve', scene, at: 25);
    next.data['transitions'][2]['assertion'] = 'inferred';
    expect(() => next.commit(prior: [first]), throwsFormatException);
    next.data['transitions'][2]['assertion'] = 'explicit';
    final second = next.commit(prior: [first]);
    V3Json read(int n) => seriesSnapshot(
      [first.section, second.section],
      sectionId: sid(2),
      paragraphId: pid(n),
    );
    expect(ofType(read(4), 'mysteries').single['latest_clue'], isNull);
    expect(
      ofType(read(5), 'mysteries').single['latest_clue']['description'],
      '变更first',
    );
    expect(
      ofType(read(19), 'mysteries').single['latest_clue']['description'],
      '变更second',
    );
    expect(ofType(read(20), 'mysteries'), isEmpty);
    expect(ofType(read(24), 'scenes').single['carryover_status'], 'ongoing');
    final closed = ofType(read(25), 'scenes').single;
    expect(closed['resolved_by'], second.idMap['met']);
    expect(closed['carryover_status'], 'closed');
    expect(
      ofType(read(25), 'scenes', key: 'history').single['carryover_status'],
      'ongoing',
    );
    for (final id in [question, scene]) {
      expect(
        () => (Draft(
          3,
        )..change('again', 'resolve', id)).commit(prior: [first, second]),
        throwsFormatException,
      );
    }
    final briefing = <String, dynamic>{for (final k in v3BriefingKeys) k: []};
    briefing['open_mysteries_focus'] = [
      {
        'text': '谁？',
        'supporting_record_ids': [question],
      },
    ];
    validateBriefing(briefing, read(19), visibleIds: {question});
    expect(
      () => validateBriefing(briefing, read(19), visibleIds: {}),
      throwsFormatException,
    );
    expect(() => validateBriefing(briefing, read(20)), throwsFormatException);
    briefing['open_mysteries_focus'].single['text'] = '人' * 3001;
    expect(() => validateBriefing(briefing, read(19)), throwsFormatException);
  });

  test(
    'strict evidence and safe quote repair, without modifying the input',
    () {
      final draft = Draft(1);
      draft.paragraphs[pid(1)] = '他说“你好 世界”。';
      draft.entity('a', '甲');
      draft.data['names'].single['evidence'].single['quote'] = '"你好世界"';
      final before = jsonEncode(draft.data);
      final stored = draft.commit();
      expect(stored.repairs.single['to'], '“你好 世界”');
      expect(jsonEncode(draft.data), before);
      final citation = draft.data['names'].single['evidence'].single;
      for (final fake in ['"你好世间"', '第2段。', ' ']) {
        citation['quote'] = fake;
        expect(() => draft.commit(), throwsFormatException);
      }
      citation['quote'] = '他说';
      citation['section_id'] = sid(2);
      expect(() => draft.commit(), throwsFormatException);
      citation['section_id'] = sid(1);
      draft.data['names'].single['extra'] = 1;
      expect(() => draft.commit(), throwsFormatException);
    },
  );

  test('invalid scene intervals, hooks, kinds, unsupported slots and oversized tags fail closed', () {
    final draft = Draft(1)..entity('a', '甲');
    final scene = draft.scene('event', 'a', at: 3, end: 6);
    for (final entry in <String, dynamic>{
      'start_paragraph_id': pid(4),
      'end_paragraph_id': pid(221),
      'location_id': 'a',
      'scene_order': 2,
      'hooks': ['甲', '乙', '丙'],
    }.entries) {
      final old = scene[entry.key];
      scene[entry.key] = entry.value;
      expect(() => draft.commit(), throwsFormatException);
      scene[entry.key] = old;
    }
    final slot = draft.slot('r', 'a', '职员');
    for (final key in ['rank', 'org_status']) {
      slot['slot'] = key;
      expect(() => draft.commit(), throwsFormatException);
    }
    slot['slot'] = 'role_or_title';
    draft.data['disambiguators'].single['value'] = '人' * 29;
    expect(() => draft.commit(), throwsFormatException);
  });

  test('explicit duplicate spelling correction keeps old name and tag, with stable assignment', () {
    final first = (Draft(1)..entity('a', '甲')).commit();
    final second = Draft(2)
      ..entity('b', '甲君')
      ..entity('d', '乙')
      ..relation('knows', 'b', 'd', '约定');
    final result = second.commit(prior: [first], remap: {'b': 'c001'});
    expect(result.idMap['d'], 'c002');
    expect(ofType(result.snapshot, 'aliases').single['value'], '甲君');
    expect(
      ofType(result.snapshot, 'relationships').single['source_id'],
      'c001',
    );
    expect(ofType(result.snapshot, 'disambiguators'), hasLength(2));
    expect(
      second.commit(prior: [first], remap: {'b': 'c001'}).section,
      result.section,
    );
    expect(
      () => second.commit(prior: [first], remap: {'b': 'c001'}, visible: {}),
      throwsFormatException,
    );
  });
  test(
    'no empty revisions or evidence downgrades of confirmed current facts',
    () {
      expect(() => Draft(1).commit(), throwsFormatException);
      final prior =
          (Draft(1)
                ..entity('a', '甲')
                ..entity('b', '乙')
                ..slot('old', 'a', '队长')
                ..link('a', 'b')
                ..scene('event', 'a'))
              .commit();
      for (final table in ['state_slots', 'identity_links', 'scenes']) {
        final next = Draft(2);
        final row = switch (table) {
          'state_slots' => next.slot('new', 'c001', '前队长'),
          'identity_links' => next.link('c001', 'c002'),
          _ => next.scene('new', 'c001'),
        };
        next.change(
          'edit',
          'supersede',
          ofType(prior.snapshot, table).single['id'],
          replacement: row['local_id'],
        );
        for (final mode in ['past', 'future', 'hypothetical', 'unknown']) {
          row['temporal_context'] = mode;
          expect(() => next.commit(prior: [prior]), throwsFormatException);
        }
        row['temporal_context'] = 'current';
        row['assertion'] = 'inferred';
        expect(() => next.commit(prior: [prior]), throwsFormatException);
      }
    },
  );
}
