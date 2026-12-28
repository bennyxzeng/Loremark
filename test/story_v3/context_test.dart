import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v3/context_retriever.dart';
import 'package:loremark/story_v3/series_model.dart';

import 'context_fixture.dart';

void main() {
  test(
    'one hop from an explicit member, no recursive organization cascade',
    () {
      final a = Archive()
        ..entity('c001', '春菜')
        ..entity('g001', '高二学生会')
        ..entity('g002', '校务委员会')
        ..entity('g003', '月刊编辑部')
        ..entity('g004', '合唱社');
      String relation(
        String src,
        String dst, {
        String assertion = 'explicit',
      }) => a.fact('relationships', {
        'source_id': src,
        'target_id': dst,
        'category': 'hierarchy',
        'label': '隶属',
        'description': '加入',
        'assertion': assertion,
        'related_entity_ids': <String>[],
      });
      final bridge = relation('c001', 'g001');
      relation('g001', 'g002');
      relation('c001', 'g004', assertion: 'inferred');
      final status = a.slot('g001', 'org_status', '改组中');
      final mission = a.slot('g001', 'active_mission', '举办校园祭');
      final affiliation = a.slot(
        'c001',
        'affiliation',
        '编辑部',
        related: ['g003'],
      );
      final club = a.slot('g003', 'org_status', '刚成立');
      final parent = a.slot('g002', 'org_status', '暂停运作');
      final inferred = a.slot('g004', 'org_status', '招募新人');
      final req = chapterRequest(
        snapshot: a.snapshot,
        volumeId: 'v3',
        sectionId: section,
        paragraphs: {'p0001': '春菜跑了。'},
      );
      expect(
        req.visibleIds,
        containsAll([bridge, status, mission, affiliation, club]),
      );
      expect(
        req.visibleIds.intersection({parent, inferred, 'g002', 'g004'}),
        isEmpty,
      );
      expect(
        req.metrics['organization_bridge_ids'],
        containsAll([bridge, affiliation]),
      );
    },
  );

  test('a distinctive echoed quotation recalls a closed inference only with a directly matched participant', () {
    final a = Archive()
      ..entity('c001', '夕月')
      ..entity('c002', '冬树');
    String scene(String actor, String text, {String assertion = 'inferred'}) {
      final id = a.scene([actor], status: 'closed', summary: '他说「$text」后离开。');
      a.records.last['assertion'] = assertion;
      return id;
    }

    final echoed = scene('c001', '石桥边，风向北吹');
    final stranger = scene('c002', '石桥边，风向北吹');
    final short = scene('c001', '风向北吹');
    final certain = scene('c001', '石桥边，风向北吹', assertion: 'explicit');
    final req = chapterRequest(
      snapshot: a.snapshot,
      volumeId: 'v3',
      sectionId: section,
      paragraphs: {'p0001': '夕月回头说：“石桥边，风向北吹。”'},
    );
    expect(req.visibleIds, contains(echoed));
    expect(req.visibleIds.intersection({stranger, short, certain}), isEmpty);
    expect(req.metrics['echoed_scene_ids'], [echoed]);
  });

  test('group expansion, ongoing, hooks, previous cast, near terms, cold questions, bytes', () {
    final a = Archive()
      ..entity('c001', '云', alias: '星野')
      ..entity('c002', '旅行者')
      ..entity('g001', '第八军团')
      ..entity('l001', '国家公墓')
      ..entity('c003', '本卷旧客')
      ..entity('c004', '灯塔主人')
      ..entity('c005', '山神');
    a.groups.add(['c001', 'c002']);
    final slot = a.slot('c002', 'active_goal', '前往郊外');
    final old = a.scene(['c002']);
    final cold = a.mystery('锁在哪里？', ['c005']);
    final closed = a.scene(['c001'], status: 'closed', summary: '已结束的试炼');
    final hook = a.scene(['c004'], status: 'closed', hooks: ['稀有徽章']);
    final recent = a.scene(['c003'], status: 'closed', at: 'v3.section-001');
    const body = '星野看见稀有徽章。第八机甲军团，国立公墓。';
    ChapterRequest run([int? bytes]) => chapterRequest(
      snapshot: a.snapshot,
      volumeId: 'v3',
      sectionId: section,
      paragraphs: {'p0001': body},
      budgetBytes: bytes,
    );
    final full = run();
    expect(
      full.visibleIds,
      containsAll([
        'c001',
        'c002',
        'c003',
        'c004',
        'g001',
        'l001',
        slot,
        old,
        cold,
        hook,
        recent,
      ]),
    );
    expect(full.visibleIds, isNot(contains('c005')));
    expect(full.visibleIds, isNot(contains(closed)));
    expect(full.metrics['selected_bytes'], full.metrics['candidate_bytes']);
    expect(full.metrics['request_bytes'], utf8.encode(full.request).length);
    final part = run(1);
    expect(part.request, contains(body));
    expect(
      part.visibleIds,
      containsAll(['c001', 'c002', 'c003', 'c004', slot, hook, recent]),
    );
    expect(
      part.metrics['omitted_ids'],
      containsAll([old, cold, 'g001', 'l001']),
    );
    expect(part.metrics['over_budget_bytes'], greaterThan(0));
    expect(part.metrics['candidate_bytes'], full.metrics['candidate_bytes']);
  });
  test('prior handoff is rechecked on each chapter, including resolved scene and updated clue', () {
    final a = Archive()..entity('c001', '沉默者');
    final f = a.scene(['c001']);
    final m = a.mystery('谁在跟踪？', ['c001']);
    final briefing = <String, dynamic>{
      for (final key in v3BriefingKeys) key: [],
      'active_commitments': [
        {
          'text': '等待重逢',
          'supporting_record_ids': [f],
        },
      ],
      'open_mysteries_focus': [
        {
          'text': '暂无进展',
          'supporting_record_ids': [m],
        },
      ],
    };
    ChapterRequest run() => chapterRequest(
      snapshot: a.snapshot,
      volumeId: 'v3',
      sectionId: section,
      paragraphs: paragraphs,
      briefing: briefing,
    );
    expect(run().request, contains('等待重逢'));
    for (final id in [f, m]) {
      a.transitions.add({
        'id': 't$id',
        'section_id': 'v3.section-001',
        'action': id == f ? 'resolve' : 'update_clue',
        'target_record_id': id,
        'description': '已变化',
      });
    }
    a.records.firstWhere((r) => r['id'] == f)['carryover_status'] = 'closed';
    a.records.firstWhere((r) => r['id'] == m)['latest_clue'] = {
      'description': '黑夜',
      'assertion': 'inferred',
    };
    final next = run();
    expect(next.request, isNot(contains('等待重逢')));
    expect(next.request, isNot(contains('暂无进展')));
    final refresh = briefingRequest(
      snapshot: a.snapshot,
      volumeId: 'v3',
      briefing: briefing,
    );
    expect(refresh.request, contains('"stale"'));
    expect(refresh.request, contains('等待重逢'));
    expect(refresh.request, contains('黑夜'));
    expect(refresh.visibleIds, contains(m));
  });
}
