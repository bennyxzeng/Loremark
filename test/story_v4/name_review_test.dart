import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v4/chapter_audit.dart';
import 'package:loremark/story_v4/chapter_request.dart';
import 'package:loremark/story_v4/series_files.dart';
import 'package:loremark/story_v4/series_model.dart';
import 'package:loremark/story_v4/series_snapshot.dart';
import 'package:loremark/story_v4/story_matching.dart';

import '../../tool/story_v4/series_bundle.dart';
import '../../tool/story_v4/timeline.dart';
import 'chapter_fixture.dart';

void main() {
  late List<Json> log;
  setUp(() => log = []);
  ChapterRequest request(Chapter c) =>
      chapterRequest(sections: log, sectionId: c.id, paragraphs: c.paragraphs);
  ChapterAudit audit(Chapter c) => auditChapter(request(c), compact(c));
  Json decide(String action, [Object? payload]) => {
    'decisions': [
      ['i1', action, payload],
    ],
  };

  test('E04 only a scoped remap converts the proposed short name and references into an alias', () {
    final lab = Chapter('v1.section-001', ['先进技术研究局负责测试。'], era: 'lab')
      ..era('lab', '试验期', 1)
      ..person('old', '先进技术研究局', 1, kind: 'organization', tag: '负责测试');
    lab.commit(log);
    final c = Chapter('v2.section-001', ['开始试验。', '先技研负责测试。', '测试继续。'])
      ..person('short', '先技研', 2, kind: 'organization')
      ..person('other', '云海学院', 2, kind: 'organization')
      ..slot('short', '测试', 2, key: 'active_mission')
      ..scene('short', 2, 2);
    c.slot('other', '先技研', 2, key: 'parent_org')['related_entity_ids'] = [
      'short',
    ];
    final a = audit(c);
    expect(a.issues.single['actions'], contains('remap'));
    expect(a.finish, throwsFormatException);
    for (final i in [1, 3]) {
      expect(
        () => a.finish(
          decide('remap', [
            [p(i), c.lines[i - 1]],
          ]),
        ),
        throwsFormatException,
      );
    }
    final result = a.finish(
      decide('remap', [
        [p(2), '先技研负责测试'],
      ]),
    );
    final merged = result.merged;
    log.add(merged.section);
    expect(merged.section['entities'], hasLength(1));
    expect(merged.idMap['other'], 'g002');
    expect(merged.snapshot['identity_groups'], isEmpty);
    final index = StoryIndex(merged.snapshot);
    expect(index.names, {'g001': '先进技术研究局', 'g002': '云海学院'});
    expect(index.labels['g001']!.map((r) => r['value']), [
      '先进技术研究局',
      '负责测试',
      '先技研',
    ]);
    expect(index.scenes.single['participant_ids'], ['g001']);
    expect(index.records[merged.idMap['s0']]!['entity_id'], 'g001');
    expect(index.records[merged.idMap['s1']]!['related_entity_ids'], ['g001']);
    expect(index.search(['先技研']).direct, {'g001'});
    expect(
      jsonEncode(seriesSnapshot(log, sectionId: c.id, paragraphId: p(1))),
      isNot(contains('先技研')),
    );
    expect(jsonEncode(result.chapter['draft']), isNot(contains('"short"')));
    expect(a.finish(decide('keep')).merged.section['entities'], hasLength(2));
  });

  test('E04 a later reveal can link two dossiers but cannot rewrite earlier appearances', () {
    (Chapter('v1.section-001', ['特别士官学校'], era: 'port')
          ..era('port', '开学', 1)
          ..person('school', '特别士官学校', 1, kind: 'organization'))
        .commit(log);
    final c = Chapter('v2.section-001', ['特士校开学。', '特士校就是特别士官学校。'])
      ..person('short', '特士校', 1, kind: 'organization');
    final a = audit(c);
    expect(a.issues.single['actions'], isNot(contains('remap')));
    log.add(
      a
          .finish(
            decide('link', [
              [p(2), c.lines.last],
            ]),
          )
          .merged
          .section,
    );
    expect(
      seriesSnapshot(
        log,
        sectionId: c.id,
        paragraphId: p(1),
      )['identity_groups'],
      isEmpty,
    );
    expect(seriesSnapshot(log)['identity_groups'], [
      ['g001', 'g002'],
    ]);
  });

  test(
    'E04/E05 a remap cannot redirect a simultaneous keep to a provisional ID',
    () {
      final old = Chapter('v1.section-001', ['先进技术研究局与北极星签约。'], era: 'start')
        ..era('start', '开端', 1)
        ..person('lab', '先进技术研究局', 1, kind: 'organization')
        ..person('star', '北极星', 1, kind: 'organization');
      old.commit(log);
      final next = Chapter('v2.section-001', ['先技研来信。', '另一家北极星成立。'])
        ..person('newLab', '先技研', 1, kind: 'organization')
        ..person('other', '北极星', 2, kind: 'organization');
      final a = audit(next);
      expect(a.issues.map((q) => q['target']), ['g001', 'g002']);
      final checked = a.finish({
        'decisions': [
          [
            'i1',
            'remap',
            [
              [p(1), '先技研'],
            ],
          ],
          ['i2', 'keep', null],
        ],
      });
      final pair = checked.merged.section['distinct_pairs'].single;
      expect(pair['source_id'], 'g003');
      expect(pair['target_id'], 'g002');
      expect(checked.merged.idMap['other'], pair['source_id']);
      expect(checked.merged.snapshot['entities'], hasLength(3));
      final dir = Directory.systemTemp.createTempSync('mixed-review-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final input = File('${dir.path}/chapters');
      input.writeAsStringSync(
        jsonEncode({
          'schema_version': timelineVersion,
          'chapters': [
            {
              'section_id': old.id,
              'paragraphs': old.paragraphs,
              'draft': old.draft,
            },
            checked.chapter,
          ],
        }),
      );
      final out = '${dir.path}/archive';
      runTimeline(['build', '--input=${input.path}', '--out=$out']);
      expect(
        checkedSections(readObject(File(out))).last,
        checked.merged.section,
      );
      expect(runTimeline(['replay', '--input=$out'])['ok'], true);
    },
  );

  test('E05 keep is bound to the reviewed label pair and survives CLI recovery and replay', () {
    final first =
        Chapter('v1.section-001', ['白帆代号黑狗，是东岸领航员，属于远洋队，已死亡。'], era: 'port')
          ..era('port', '旧港', 1)
          ..person('fan', '白帆', 1, tag: '东岸领航员')
          ..add('aliases', 1, {
            'local_id': 'dog',
            'entity_id': 'fan',
            'value': '黑狗',
          })
          ..slot('fan', '远洋队', 1, key: 'affiliation')
          ..slot('fan', '死亡', 1, key: 'vital_status');
    final second =
        Chapter('v2.section-001', [
            '十年后，小岚是西岸船长。',
            '小岚也叫黑狗，属于潜水队，仍然存活。',
          ], era: 'sea')
          ..era('sea', '外海', 1, after: 'e001')
          ..person('lan', '小岚', 1, tag: '西岸船长')
          ..add('aliases', 2, {
            'local_id': 'dog',
            'entity_id': 'lan',
            'value': '黑狗',
          })
          ..slot('lan', '潜水队', 2, key: 'affiliation')
          ..slot('lan', '存活', 2, key: 'vital_status');
    final dir = Directory.systemTemp.createTempSync('name-review-');
    addTearDown(() => dir.deleteSync(recursive: true));
    String path(String name) => '${dir.path}/$name';
    void write(String name, Json data) =>
        File(path(name)).writeAsStringSync(jsonEncode(data));
    for (final (i, c) in [first, second].indexed) {
      write('source', {
        'schema_version': timelineVersion,
        'section_id': c.id,
        'paragraphs': c.paragraphs,
      });
      write('answer', compact(c));
      final args = [
        'advance',
        if (i == 1) '--archive=${path("base")}',
        '--chapter=${path("source")}',
        '--out=${path("work$i")}',
        '--save=${path(i == 0 ? "base" : "new")}',
      ];
      expect(runBundle(args)['next'], 'draft');
      final step = runBundle([...args, '--answer=${path("answer")}']);
      if (i == 0) {
        expect(step['next'], 'done');
        continue;
      }
      expect(step['next'], 'review');
      final plan = readObject(File(path('work1/audit_plan.json')));
      final question = plan['issues'].single;
      expect(question['actions'], ['keep', 'link']);
      expect(jsonEncode(question['dossier']), contains('死亡'));
      expect(jsonEncode(question['dossier']), contains('远洋队'));
      write('review', decide('keep'));
      expect(
        runBundle([...args, '--review=${path("review")}'])['next'],
        'done',
      );
      expect(runBundle(args)['next'], 'done');
    }
    final input = '--input=${path("new")}';
    Json at(int n) =>
        runTimeline(['inspect', input, '--at=${second.id}:${p(n)}']);
    expect(at(1).containsKey('distinct_pairs'), isFalse);
    final pair = at(2)['distinct_pairs'].single;
    expect({pair['source_id'], pair['target_id']}, {'c001', 'c002'});
    expect(pair['visible_from_paragraph_id'], p(2));
    expect(at(2)['identity_groups'], isEmpty);
    expect(runTimeline(['replay', input])['replayed_sections'], 2);
    runTimeline(['rebuild', input, '--out=${path("rebuilt")}']);
    expect(
      File(path('rebuilt')).readAsBytesSync(),
      File(path('new')).readAsBytesSync(),
    );
    log = checkedSections(readObject(File(path('rebuilt'))));
    final c = Chapter('v3.section-001', ['黑狗又被提起。']);
    final context = request(c).context;
    final roster = jsonDecode(context.text)['roster'];
    expect(roster, hasLength(2));
    expect(
      roster[0].last,
      allOf(
        contains('黑狗'),
        contains('东岸领航员'),
        contains('[e001]'),
        contains('远洋队'),
        contains('死亡'),
      ),
    );
    expect(
      roster[1].last,
      allOf(
        contains('黑狗'),
        contains('西岸船长'),
        contains('[e002]'),
        contains('潜水队'),
        contains('存活'),
      ),
    );
    expect(context.visibleIds.where((s) => s.startsWith('f')), isEmpty);
    c.add('aliases', 1, {
      'local_id': 'again',
      'entity_id': 'c001',
      'value': '黑狗',
    });
    expect(audit(c).issues, isEmpty);
    final extra = Chapter(c.id, ['第三位黑狗出现了。'])..person('newDog', '黑狗', 1);
    expect(
      audit(extra).issues.map((q) => q['target']),
      unorderedEquals(['c001', 'c002']),
    );
  });
}
