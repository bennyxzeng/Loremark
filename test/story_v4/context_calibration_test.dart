import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v4/chapter_audit.dart';
import 'package:loremark/story_v4/chapter_request.dart';
import 'package:loremark/story_v4/context_retriever.dart';
import 'package:loremark/story_v4/series_model.dart';

import 'chapter_fixture.dart';

void pact(Chapter chapter, String local, String target, String label) {
  chapter.add('relationships', 1, {
    'local_id': local,
    'source_id': 'c001',
    'target_id': target,
    'category': 'belief_or_pact',
    'label': label,
    'description': '许下$label',
  });
}

void main() {
  test(
    'RL07 14 volumes of unrelated scenes and one-sided pacts stay local',
    () {
      final log = <Json>[];
      final reports = <Json>[];
      final old = Chapter('v1.section-001', ['小岚与闻舟加入远洋队。'], era: 'sea')
        ..era('sea', '远洋', 1)
        ..person('lan', '小岚', 1)
        ..person('zhou', '闻舟', 1)
        ..person('fleet', '远洋队', 1, kind: 'organization')
        ..slot('lan', '船长', 1)
        ..slot('fleet', '守卫码头', 1, key: 'active_mission')
        ..add('core_traits', 1, {
          'local_id': 'trait',
          'entity_id': 'lan',
          'value': '识别星图',
        });
      old.slot('lan', '远洋队', 1, key: 'affiliation')['related_entity_ids'] = [
        'fleet',
      ];
      final base = old.commit(log).idMap;
      for (var v = 1; v <= 14; v++) {
        final filler = Chapter('v$v.section-002', [
          for (var i = 0; i < 24; i++) '小岚到河畔看望第$v批访客中的第$i人。',
        ]);
        for (var i = 0; i < 24; i++) {
          final id = 'guest$i';
          filler.person(
            id,
            String.fromCharCodes([0x5000 + v * 64 + i, 0x6000 + v * 64 + i]),
            i + 1,
          );
          filler.scene('c001', i + 1, i + 1, open: true)['participant_ids'] = [
            'c001',
            id,
          ];
          pact(filler, 'pact$i', id, '旧约$v-$i');
        }
        final term = '琥珀罗盘${String.fromCharCode(0x5100 + v)}';
        filler.draft['scenes'].first['hooks'] = [term];
        final scene = filler.commit(log).idMap['scene1']!;
        final ctx = chapterContext(
          sections: log,
          sectionId: 'v${v + 1}.section-001',
          paragraphs: {p(1): '小岚起航。'},
          softBytes: null,
        );
        expect(
          ctx.visibleIds,
          containsAll([base['fleet'], base['s0'], base['s1'], base['trait']]),
        );
        expect(jsonDecode(ctx.text)['recent_scenes'], hasLength(2));
        expect(ctx.text, isNot(contains('旧约')));
        expect(ctx.metrics['selected_bytes'], byteCount(ctx.text));
        final probe = Chapter('v${v + 1}.section-001', ['小岚取出$term。'])
          ..scene('c001', 1, 1)['hooks'] = [term];
        final tight = chapterRequest(
          sections: log,
          sectionId: probe.id,
          paragraphs: probe.paragraphs,
          softBytes: 1,
        );
        expect(tight.context.visibleIds, containsAll(ctx.visibleIds));
        final audit = auditChapter(tight, compact(probe));
        final trimming = audit.plan['trimming'];
        expect(trimming['removed'], contains(scene));
        expect(trimming['recalled'], contains(scene));
        expect(trimming['recalled_count'], trimming['recalled'].length);
        expect(trimming['recalled'], [
          for (final q in audit.issues)
            if (q['kind'] == 'cold_scene' &&
                trimming['removed'].containsKey(q['target']))
              q['target'],
        ]);
        expect(trimming['recalled_count'], lessThanOrEqualTo(2));
        audit.finish({
          'decisions': [
            for (final q in audit.issues) [q['id'], 'keep', null],
          ],
        });
        reports.add({
          'volumes': v,
          'old_scenes': v * 24,
          'old_relationships': v * 24,
          'bytes': byteCount(ctx.text),
          'visible': ctx.visibleIds.length,
          'trimming': trimming,
        });
      }
      expect(reports.last['bytes'], lessThan(reports.first['bytes'] + 50));
      expect(reports.map((r) => r['visible']).toSet(), hasLength(1));
      if (const bool.fromEnvironment('SAVE_V4_CALIBRATION')) {
        final file = File('$calibrationDir/context-v4-calibration.json');
        file.parent.createSync(recursive: true);
        file.writeAsStringSync(jsonEncode(reports));
      }
    },
  );

  test('RL07 remove weak history, distant ongoing, then one-sided relationships with dependencies', () {
    final log = <Json>[];
    final past =
        Chapter('v1.section-001', [
            for (var i = 0; i < 10; i++) '小岚、闻舟与老友$i见面。',
          ], era: 'port')
          ..era('port', '旧港', 1)
          ..person('lan', '小岚', 1)
          ..person('zhou', '闻舟', 1)
          ..person('fleet', '远洋队', 1, kind: 'organization')
          ..slot('lan', '船长', 1)
          ..slot('fleet', '等待反攻', 1, key: 'active_mission')
          ..add('core_traits', 1, {
            'local_id': 'skill',
            'entity_id': 'lan',
            'value': '辨星',
          });
    past.slot('lan', '远洋队', 1, key: 'affiliation')['related_entity_ids'] = [
      'fleet',
    ];
    for (var i = 1; i <= 10; i++) {
      final guest = 'guest$i';
      past.person(guest, '宾客$i', i);
      past.scene('lan', i, i, open: true)['participant_ids'] = [
        'lan',
        'zhou',
        guest,
      ];
    }
    final a = past.commit(log).idMap;
    final opening = Chapter('v2.section-001', ['小岚待命反攻。'])
      ..person('other', '海燕', 1)
      ..scene('c001', 1, 1, open: true);
    pact(opening, 'both', 'c002', '共同进退');
    pact(opening, 'one', 'other', '看烟花');
    final b = opening.commit(log).idMap;
    for (final i in [2, 3]) {
      (Chapter('v2.section-00$i', ['日出。'])..scene('c001', 1, 1)).commit(log);
    }
    final handoff = {
      'section_id': past.id,
      'macro_situation': [
        {
          'text': '旧港易主。',
          'supporting_record_ids': [a['s0']],
        },
      ],
      'key_experiences': [
        for (var i = 1; i <= 10; i++)
          {'entity_id': 'c001', 'record_id': a['scene$i']},
      ],
    };
    ChapterContext read(int? budget, {bool experiences = false}) =>
        chapterContext(
          sections: log,
          sectionId: 'v2.section-004',
          paragraphs: {p(1): '小岚和闻舟出发。'},
          handoffs: [if (experiences) handoff],
          softBytes: budget,
        );
    final all = read(null);
    expect(
      jsonDecode(all.text)['scenes'],
      hasLength(6),
    ); // 5 ranked + recent open
    expect(all.visibleIds, containsAll([b['other'], b['one']]));
    final partial = read(byteCount(all.text) - 1);
    expect(partial.metrics['trimmed'], ['weakHistory']);
    expect(jsonDecode(partial.text)['scenes'], hasLength(3));
    final tight = read(1);
    expect(tight.metrics['trimmed'], [
      'weakHistory',
      'crossVolumeOpen',
      'oneSided',
    ]);
    expect(tight.metrics['over_budget_bytes'], byteCount(tight.text) - 1);
    expect(
      tight.visibleIds,
      containsAll([
        a['s0'],
        a['s1'],
        a['skill'],
        a['fleet'],
        b['scene1'],
        b['both'],
        'e001',
      ]),
    );
    expect(tight.text, contains('日出'));
    expect(tight.text, isNot(contains('宾客')));
    expect(tight.visibleIds, isNot(contains(b['other'])));
    expect(tight.visibleIds, isNot(contains(b['one'])));
    for (var i = 1; i <= 10; i++) {
      expect(tight.visibleIds, isNot(contains(a['scene$i'])));
      expect(tight.metrics['candidates'][a['scene$i']]['bytes'], 0);
    }
    final marked = read(null, experiences: true);
    expect(jsonDecode(marked.text)['key_experiences'], hasLength(3));
    expect(read(1, experiences: true).text, contains('旧港易主'));
    for (var i = 1; i <= 10; i++) {
      expect(
        a['scene$i']!.allMatches(marked.text).length,
        lessThanOrEqualTo(1),
      );
    }
  });
}
