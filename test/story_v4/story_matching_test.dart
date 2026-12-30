import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v4/series_model.dart';
import 'package:loremark/story_v4/series_snapshot.dart';
import 'package:loremark/story_v4/story_matching.dart';

import 'chapter_fixture.dart';

void main() {
  final log = <Json>[];
  final first =
      Chapter('v1.section-001', [
          '小岚和闻舟在渡口拍下合照。',
          '老船长在图书馆归还绘本。',
          '小岚与闻舟勾起幼年往事。',
          for (var i = 0; i < 20; i++) '小岚说部队重返战场。',
        ], era: 'port')
        ..era('port', '旧港', 1)
        ..person('lan', '小岚', 1)
        ..person('zhou', '闻舟', 1)
        ..person('old', '老船长', 2);
  first.scene('lan', 1, 1)['participant_ids'] = ['lan', 'zhou'];
  first.scene('old', 2, 2);
  first.scene('lan', 3, 3, time: 'flashback')['participant_ids'] = [
    'lan',
    'zhou',
  ];
  for (var i = 4; i <= first.lines.length; i++) {
    first.scene('lan', i, i, open: true)['hooks'] = ['战场'];
  }
  final ids = first.commit(log).idMap;
  final index = StoryIndex(seriesSnapshot(log));
  List<String> search(String text) => [
    for (final hit in index.search([text]).scenes) hit.id,
  ];

  test('RL06 rare words recover closed scenes without a matching name', () {
    expect(search('信里只有一张照片。'), [ids['scene1']]);
    expect(search('那本绘本在哪里？'), [ids['scene2']]);
    expect(search('八六部队重返战场。'), isEmpty);
    expect(search('小岚'), isEmpty);
    expect(
      search('小岚、闻舟再次见面。'),
      unorderedEquals([ids['scene1'], ids['scene3']]),
    );
  });

  test('RL06 future terms, names and scenes do not affect a prefix index', () {
    final early = StoryIndex(
      seriesSnapshot(log, sectionId: first.id, paragraphId: p(1)),
    );
    final query = early.search(['老船长正在翻阅绘本。']);
    expect(query.direct, isEmpty);
    expect(query.scenes, isEmpty);
    expect(early.search(['照片']).scenes.single.id, ids['scene1']);
  });

  test(
    'a one-character actor is distinct from the same letter within a word',
    () {
      final chapters = <Json>[];
      (Chapter('v1.section-001', ['岚在码头。'], era: 'sea')
            ..era('sea', '远洋', 1)
            ..person('lan', '岚', 1))
          .commit(chapters);
      final cast = StoryIndex(seriesSnapshot(chapters));
      final actor = cast.search(['十二岁的岚回想起哥哥。']);
      expect(actor.direct, isEmpty);
      expect(actor.hints, {'c001'});
      expect(cast.search(['山岚在山谷中飘散。']).hints, isEmpty);
      expect(cast.search(['山岚在山谷中飘散。']).direct, isEmpty);
    },
  );
}
