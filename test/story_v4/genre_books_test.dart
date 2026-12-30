import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v4/briefing_request.dart';
import 'package:loremark/story_v4/chapter_audit.dart';
import 'package:loremark/story_v4/chapter_request.dart';
import 'package:loremark/story_v4/era_timeline.dart';
import 'package:loremark/story_v4/series_model.dart';
import 'package:loremark/story_v4/series_snapshot.dart';

import 'chapter_fixture.dart';

/// Three short original books. The only model inputs are the chapter texts
/// and retrieved facts. Handwritten answers follow the positional protocol.
class _Book {
  final log = <Json>[];
  Json get view => seriesSnapshot(log);
  ChapterRequest request(Chapter chapter) => chapterRequest(
    sections: log,
    sectionId: chapter.id,
    paragraphs: chapter.paragraphs,
  );
  ChapterAudit inspect(Chapter chapter) =>
      auditChapter(request(chapter), answerOf(chapter));
  void append(Chapter chapter, [List Function(Json q)? choose]) {
    final audit = inspect(chapter);
    if (choose == null) expect(audit.issues, isEmpty);
    final checked = audit.finish(
      choose == null ? null : reviewOf(audit.issues, choose),
    );
    log.add(checked.merged.section);
  }

  Json at(int n) =>
      seriesSnapshot(log, sectionId: log.last['section_id'], paragraphId: p(n));
}

void join(Chapter chapter, String person, List<String> groups) {
  for (final (i, g) in groups.indexed) {
    chapter
      ..person('org$i', g, 1, kind: 'organization')
      ..add('relationships', 1, {
        'local_id': 'job$i',
        'category': 'hierarchy',
        'label': '成员',
        'source_id': person,
        'target_id': 'org$i',
        'description': '加入$g',
      });
  }
}

void main() {
  test('V06 校园 · 留在琴房的纸条', () {
    final book = _Book();
    final first = Chapter('v1.section-001', ['阿梧兼任学生会和弦乐社的记录员。', '琴房门口压着一张纸条。'])
      ..era('autumn', '秋学期', 1)
      ..person('wu', '阿梧', 1)
      ..scene('wu', 1, 2);
    join(first, 'wu', ['学生会', '弦乐社']);
    expect(book.inspect(first).plan['warnings'], isEmpty);
    book.append(first);
    expect(timelineCard(book.view, 'c001')['relationships'], hasLength(2));
    final second = Chapter('v1.section-002', ['阿梧遇到琴房来客。', '来客开口告白，署名青禾。'])
      ..person('visitor', '琴房来客', 1, tag: '名叫青禾的来客')
      ..scene('visitor', 1, 1)['summary'] = '青禾走进琴房'
      ..add('aliases', 2, {
        'local_id': 'pen',
        'entity_id': 'visitor',
        'value': '青禾',
      });
    final risks = book.inspect(second).issues;
    expect(risks, hasLength(2));
    book.append(second, (q) {
      expect(q['kind'], 'premature_text');
      expect(q['paragraph_ids'], [p(1)]);
      return ['rewrite_neutral', '琴房来客'];
    });
    expect(jsonEncode(book.at(1)), isNot(contains('青禾')));
    expect(jsonEncode(book.at(2)), contains('青禾'));
    final third = Chapter('v1.section-003', ['阿梧和青禾约好下周合奏。'])
      ..scene('c001', 1, 1, open: true)['participant_ids'] = ['c001', 'c002'];
    book.append(third);
    final req = briefingRequest(sections: book.log, volume: 'v1');
    final stats = req.validate({
      'schema_version': timelineVersion,
      'section_id': third.id,
      'macro_situation': [],
      'core_cast_anchors': [],
      'active_commitments': [
        {
          'text': '阿梧和青禾下周合奏。',
          'supporting_record_ids': [book.log.last['records'].single['id']],
        },
      ],
    });
    expect(stats['entries'], 1);
    expect(stats['observations'], isEmpty);
  });

  test('V06 悬疑 · 雨中的陈列柜', () {
    final book = _Book();
    final first =
        Chapter('v1.section-001', ['林澈捡到一枚裂纹珐琅扣。', '门卫说林澈去了东门。', '画师却说林澈在西街。'])
          ..era('rain', '雨季', 1)
          ..person('lin', '林澈', 1)
          ..person('guard', '门卫', 2)
          ..person('artist', '画师', 3)
          ..slot('lin', '未知', 1, key: 'vital_status')
          ..scene('lin', 1, 1)['hooks'] = ['裂纹珐琅扣'];
    for (final (at, who, place) in [(2, 'guard', '东门'), (3, 'artist', '西街')]) {
      first.slot('lin', place, at, key: 'location')
        ..['assertion'] = 'reported'
        ..['attributed_to_id'] = who;
    }
    book.append(first);
    final places = rowsOf(
      book.view,
      'records',
    ).where((r) => r['slot'] == 'location');
    expect(places.map((r) => r['attributed_to_id']).toSet(), {'c002', 'c003'});
    final second = Chapter('v1.section-002', ['门卫在纪念馆看见林澈的遗物和一座衣冠冢。'])
      ..scene('c002', 1, 1);
    book.append(second);
    expect(
      rowsOf(
        book.view,
        'records',
      ).singleWhere((r) => r['slot'] == 'vital_status')['value'],
      '未知',
    );
    final third = Chapter('v1.section-003', ['画师在窗边发呆。', '画师承认真凶是自己，本名沈砚。'])
      ..scene('c003', 1, 1)['summary'] = '沈砚在窗边发呆'
      ..add('aliases', 2, {
        'local_id': 'real',
        'entity_id': 'c003',
        'value': '沈砚',
      })
      ..slot('c003', '真凶', 2);
    expect(book.inspect(third).issues.single['forbidden'], ['沈砚']);
    book.append(third, (_) => ['rewrite_neutral', '画师在窗边发呆']);
    expect(jsonEncode(book.at(1)), isNot(matches('真凶|沈砚')));
    expect(jsonEncode(book.at(2)), allOf(contains('真凶'), contains('沈砚')));
    final fourth = Chapter('v1.section-004', ['画师拿出裂纹珐琅扣。门卫猜测画师就是林澈。'])
      ..scene('c003', 1, 1);
    final clue = rowsOf(
      book.log.first,
      'records',
    ).singleWhere((r) => r['type'] == 'scenes')['id'];
    expect(
      book.request(fourth).context.metrics['candidates'][clue]['sources'],
      contains('hook'),
    );
    expect(book.request(fourth).context.visibleIds, contains(clue));
    fourth.add('identity_links', 1, {
      'local_id': 'guess',
      'source_id': 'c003',
      'target_id': 'c001',
      'reveal_paragraph_id': p(1),
      'assertion': 'inferred',
    });
    expect(() => book.inspect(fourth), throwsFormatException);
    fourth.draft.remove('identity_links');
    book.append(fourth);
    expect(book.view['identity_groups'], isEmpty);
  });

  test('V06 奇幻 · 五城的印玺', () {
    final book = _Book();
    const cities = ['雾岛议会', '长风骑团', '折桂商盟', '流砂学宫', '星塔教廷'];
    final first =
        Chapter('v1.section-001', ['白榆持有${cities.join('、')}的议席，仍然存活。'])
          ..era('empire', '帝国历', 1)
          ..person('king', '白榆', 1)
          ..slot('king', '存活', 1, key: 'vital_status');
    join(first, 'king', cities);
    final plan = book.inspect(first).plan;
    expect(plan['warnings'].single['count'], 5);
    expect(plan['path'], 'A');
    book.append(first);
    final shell =
        Chapter('v1.section-002', ['百年后，白榆的傀儡分身烧毁，本人坐在城中。'], era: 'ash')
          ..era('ash', '灰烬历', 1, after: 'e001')
          ..scene('c001', 1, 1);
    book.append(shell);
    String vital() => rowsOf(
      book.view,
      'records',
    ).singleWhere((r) => r['slot'] == 'vital_status')['value'];
    expect(vital(), '存活');
    final fall = Chapter('v1.section-003', ['白榆本体死在塔下。'])
      ..slot('c001', '死亡', 1, key: 'vital_status');
    book.append(fall);
    expect(vital(), '死亡');
    final returnOfKing =
        Chapter('v1.section-004', ['千年以后，白榆本体被法师复活。'], era: 'newAge')
          ..era('newAge', '新纪元', 1, after: 'e002')
          ..slot('c001', '存活', 1, key: 'vital_status');
    final review = book.inspect(returnOfKing);
    expect(review.issues.single['kind'], 'vital_reversal');
    expect(() => review.finish(), throwsFormatException);
    book.append(
      returnOfKing,
      (_) => [
        'confirm',
        [
          [p(1), '白榆本体被法师复活'],
        ],
      ],
    );
    expect(vital(), '存活');
    expect(book.view['eras'], hasLength(3));
    expect(
      timelineCard(book.view, 'c001')['state_slots'].single['era_id'],
      'e003',
    );
  });
}
