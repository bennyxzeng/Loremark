import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v4/briefing_store.dart';
import 'package:loremark/story_v4/context_retriever.dart';
import 'package:loremark/story_v4/series_model.dart';
import 'package:loremark/story_v4/series_snapshot.dart';

import 'chapter_fixture.dart';

void main() {
  test('S06 an old mark crosses identities only at reveal, a backfill only at the later volume end', () {
    final log = <Json>[];
    final chapters = <Json>[];
    final archive = <String, dynamic>{'chapters': chapters};
    Map<String, String> append(Chapter c) {
      chapters.add({
        'section_id': c.id,
        'paragraphs': c.paragraphs,
        'draft': c.draft,
      });
      return c.commit(log).idMap;
    }

    final initial =
        Chapter('v1.section-001', ['小岚到达码头。', '无名军官走进玻璃屋。', '无名军官让出绘本。'])
          ..era('harbor', '港口', 1)
          ..person('lan', '小岚', 1)
          ..person('visitor', '无名军官', 2)
          ..scene('visitor', 2, 2)
          ..scene('visitor', 3, 3);
    final ids = append(initial);
    final bytes = jsonEncode(log.single);
    append(Chapter('v2.section-001', ['城里下雨。'])..scene('c001', 1, 1));
    final reveal = Chapter('v3.section-001', ['小岚收到一封信。', '无名军官就是小岚。', '卷终。'])
      ..add('identity_links', 2, {
        'local_id': 'join',
        'source_id': 'c001',
        'target_id': 'c002',
        'reveal_paragraph_id': p(2),
      });
    append(reveal);
    final first = HandoffPlan(
      archive: archive,
      sections: log,
      volume: 'v1',
      earlier: [],
    );
    Json answer(String at, String owner, String scene) => {
      'schema_version': timelineVersion,
      'section_id': at,
      'core_cast_anchors': [],
      'active_commitments': [],
      'macro_situation': [],
      'key_experiences': [
        {'entity_id': owner, 'record_id': ids[scene]},
      ],
    };
    final v1 = first.accept(answer(initial.id, 'c002', 'scene1'));
    final third = HandoffPlan(
      archive: archive,
      sections: log,
      volume: 'v3',
      earlier: [v1],
      backfill: [ids['scene1']!, ids['scene2']!],
    );
    expect(
      () => third.accept(answer(reveal.id, 'c001', 'scene1')),
      throwsFormatException,
    );
    final reply = answer(reveal.id, 'c001', 'scene2');
    final saved = third.commit(reply);
    final entries = checkedHandoffs(saved, archive, log, replay: true);
    expect(entries.last['key_experiences'].single, {
      'entity_id': 'c001',
      'record_id': ids['scene2'],
      'tagged_at': 'v3.section-001:p0003',
    });
    expect(reply['key_experiences'].single, hasLength(2));
    Map<String, Json> marks(int n) {
      final view = seriesSnapshot(log, sectionId: reveal.id, paragraphId: p(n));
      final memory = memoryAt(view, log, entries, reveal.id, p(n));
      return memory.experiences['c001'] ?? {};
    }

    expect(marks(1), isEmpty);
    expect(marks(2).keys, [ids['scene1']]);
    expect(marks(2).values.single['visible_from'], 'v3.section-001:p0002');
    expect(marks(3)[ids['scene2']]!['visible_from'], 'v3.section-001:p0003');
    expect(marks(1), isEmpty);
    expect(jsonEncode(log.first), bytes);
    expect(jsonEncode(third.commit(reply)), jsonEncode(saved));
    Json background(String id) => jsonDecode(
      chapterContext(
        sections: log,
        sectionId: id,
        paragraphs: {p(1): '小岚起身。'},
        handoffs: entries,
      ).text,
    );
    expect(background(reveal.id).containsKey('key_experiences'), isFalse);
    final slots = background('v4.section-001')['key_experiences'] as List;
    expect(
      slots.map((r) => r[2].first),
      containsAll([ids['scene1'], ids['scene2']]),
    );
    expect(jsonEncode(slots), isNot(contains('tagged_at')));
    expect(jsonEncode(slots), contains('让出绘本'));
  });
}
