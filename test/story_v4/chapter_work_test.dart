import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v4/series_files.dart';
import 'package:loremark/story_v4/series_model.dart';

import '../../tool/story_v4/series_bundle.dart';
import '../../tool/story_v4/timeline.dart';
import 'chapter_fixture.dart';

const fixtures = 'test/fixtures/story_v4';

void main() {
  late Directory temp;
  File file(String name) => File('${temp.path}/$name');
  File write(String name, Json data) =>
      file(name)..writeAsStringSync(jsonEncode(data));
  late Chapter chapter;
  late List<String> args;
  Json advance([List<String> extra = const []]) =>
      runBundle([...args, ...extra]);
  List<String> submit([String key = 'answer']) => ['--$key=${file(key).path}'];
  Json answer() => compact(chapter);
  setUp(() {
    temp = Directory.systemTemp.createTempSync('chapter-work ');
    runTimeline([
      'build',
      '--input=$fixtures/timeline.json',
      '--out=${file('base').path}',
    ]);
    runBundle([
      'export-briefing',
      '--volume=v2',
      '--archive=${file('base').path}',
      '--out=${file('handoff').path}',
    ]);
    runBundle([
      'commit-briefing',
      '--volume=v2',
      '--archive=${file('base').path}',
      '--out=${file('handoff').path}',
      '--answer=$fixtures/briefing_v2.json',
      '--save=${file('memory').path}',
    ]);
    chapter = Chapter('v3.section-001', ['小岚约好明天去海岛。', '小岚在风暴中去世。'])
      ..scene('c001', 1, 1, open: true)
      ..slot('c001', '死亡', 2, key: 'vital_status');
    write('source', {
      'schema_version': timelineVersion,
      'section_id': chapter.id,
      'paragraphs': chapter.paragraphs,
    });
    write('answer', answer());
    write('review', {
      'decisions': [
        [
          'i1',
          'resolve',
          [
            [p(2), '去世'],
          ],
        ],
      ],
    });
    args = [
      'advance',
      '--archive=${file('base').path}',
      '--memory=${file('memory').path}',
      '--chapter=${file('source').path}',
      '--out=${file('work').path}',
      '--save=${file('new').path}',
    ];
  });
  tearDown(() => temp.deleteSync(recursive: true));

  test('C06 pinned A+ resumes each stage, inspection and offline rebuild preserve memory', () {
    final draft = advance();
    expect(draft['next'], 'draft');
    expect(advance(), draft);
    final review = advance([
      ...submit(),
      '--stage-sha256=${draft['stage_sha256']}',
    ]);
    expect(review['next'], 'review');
    expect(review['issues'], 1);
    expect(review['stage_sha256'], isNot(draft['stage_sha256']));
    expect(advance(), review);
    expect(file('new').existsSync(), false);
    final result = advance([
      ...submit('review'),
      '--stage-sha256=${review['stage_sha256']}',
    ]);
    expect(result['next'], 'done');
    expect(result['path'], 'A+');
    final bytes = file('new').readAsBytesSync();
    expect(advance(), result);
    expect(file('new').readAsBytesSync(), bytes);
    expect(
      readObject(file('new')).keys,
      unorderedEquals([
        'schema_version',
        'chapters',
        'sections',
        'snapshot_sha256',
        'sha256',
      ]),
    );
    expect(
      readObject(file('work/final/receipt.json'))['review_sha256'],
      bytesHash(file('review').readAsBytesSync()),
    );
    final base = [
      '--input=${file('new').path}',
      '--memory=${file('memory').path}',
    ];
    Json inspect(int n) =>
        runTimeline(['inspect', ...base, '--at=${chapter.id}:${p(n)}']);
    expect(inspect(1)['effective_briefing']['core_cast_anchors'], hasLength(2));
    expect(inspect(2)['effective_briefing']['core_cast_anchors'], hasLength(1));
    expect(inspect(1)['transitions'], isEmpty);
    expect(inspect(2)['transitions'], hasLength(1));
    expect(
      () => runTimeline(['inspect', ...base, '--at=v2.section-004']),
      throwsFormatException,
    );
    expect(runTimeline(['replay', ...base])['replayed_sections'], 5);
    expect(
      runTimeline([
        'rebuild',
        ...base,
        '--out=${file('rebuilt').path}',
      ])['replayed_handoffs'],
      1,
    );
    expect(file('rebuilt').readAsBytesSync(), bytes);
  });

  test('C05 hard stops retain malformed draft bytes and cannot accept a replacement', () {
    advance();
    file('answer').writeAsBytesSync([255, 0]);
    expect(() => advance(submit()), throwsFormatException);
    expect(file('work/reply/answer.raw').readAsBytesSync(), [255, 0]);
    expect(readObject(file('work/stopped.json'))['automatic_retries'], 0);
    write('answer', answer());
    expect(() => advance(submit()), throwsFormatException);
    expect(file('new').existsSync(), false);
  });

  for (final target in [
    'audit_plan.json',
    'review/manifest.json',
    'review/request.txt',
    'reply/answer.raw',
    'reply/receipt.json',
  ]) {
    test('C05/C06 edited $target cannot redirect a commit', () {
      advance();
      advance(submit());
      file('work/$target').writeAsStringSync('{}');
      expect(() => advance(submit('review')), throwsFormatException);
      expect(file('new').existsSync(), false);
    });
  }
  test('C05 invalid review never commits the original draft', () {
    advance();
    advance(submit());
    write('review', {
      'decisions': [
        ['i1', 'keep', null],
        ['i1', 'keep', null],
      ],
    });
    expect(() => advance(submit('review')), throwsFormatException);
    expect(
      file('work/review/reply/answer.raw').readAsBytesSync(),
      file('review').readAsBytesSync(),
    );
    expect(file('new').existsSync(), false);
  });
  test('C06 prior-stage answer hash is invalid for A+', () {
    final draft = advance();
    advance(submit());
    expect(
      () => advance([
        ...submit('review'),
        '--stage-sha256=${draft['stage_sha256']}',
      ]),
      throwsFormatException,
    );
    expect(file('new').existsSync(), false);
  });
  test('C06 byte-level input drift and a changed prefix with identical visible background both stop', () {
    args.removeWhere((a) => a.startsWith('--memory='));
    advance();
    final initial = file('source').readAsBytesSync();
    file('source').writeAsStringSync(' ', mode: FileMode.append);
    expect(() => advance(submit()), throwsFormatException);
    file('source').writeAsBytesSync(initial);
    final other = readObject(File('$fixtures/timeline.json'));
    other['chapters'][0]['paragraphs'][p(1)] += '后来。';
    write('other', other);
    runTimeline([
      'build',
      '--input=${file('other').path}',
      '--out=${file('changed').path}',
    ]);
    args[1] = '--archive=${file('changed').path}';
    expect(() => advance(submit()), throwsFormatException);
    expect(file('new').existsSync(), false);
  });
  test('C01 ordinary A and A+ review-only hidden ID both replay in the same archive', () {
    final first = Chapter('v1.section-001', ['水手白帆翻开翡翠铃铛绘本。'], era: 'ocean')
      ..era('ocean', '海上', 1)
      ..person('fan', '白帆', 1)
      ..scene('fan', 1, 1);
    first.draft['scenes'].first['hooks'] = ['翡翠铃铛'];
    final second = Chapter('v1.section-002', ['白帆启程。'])..slot('c001', '船长', 1);
    final third = Chapter('v1.section-003', ['白帆取出旧书。', '确实是那一本。'])
      ..scene('c001', 1, 1);
    third.draft['scenes'].first['hooks'] = ['翡翠铃铛'];
    for (final (i, c) in [first, second, third].indexed) {
      write('source', {
        'schema_version': timelineVersion,
        'section_id': c.id,
        'paragraphs': c.paragraphs,
      });
      write('answer', compact(c));
      args = [
        'advance',
        if (i > 0) '--archive=${file("base$i").path}',
        '--out=${file("w$i").path}',
        '--chapter=${file('source').path}',
        '--save=${file("base${i + 1}").path}',
      ];
      advance();
      final status = advance(submit());
      if (i < 2) {
        expect(status['path'], 'A');
        expect(status['next'], 'done');
      } else {
        expect(status['path'], 'A+');
        expect(
          readObject(file('w2/manifest.json'))['visible_ids'],
          isNot(contains('f000003')),
        );
        write('review', {
          'decisions': [
            [
              'i1',
              'associate',
              [
                [p(2), '那一本'],
              ],
            ],
          ],
        });
        expect(advance(submit('review'))['next'], 'done');
      }
    }
    final input = '--input=${file('base3').path}';
    expect(runTimeline(['replay', input])['replayed_sections'], 3);
    expect(
      runTimeline(['inspect', input, '--at=${third.id}:${p(1)}'])
          .containsKey('scene_links'),
      false,
    );
    expect(
      runTimeline(['inspect', input])['scene_links'].single['target_id'],
      'f000003',
    );
  });
  test('C05 duplicate object keys cannot hide an invalid decision table', () {
    advance();
    advance(submit());
    file('review')
        .writeAsStringSync('{"decisions":[],"decisions":[["i1","keep",null]]}');
    expect(() => advance(submit('review')), throwsFormatException);
    expect(file('new').existsSync(), false);
  });
  test(
    'C06 unversioned 10-1 keep keys still replay for a nonfatal safety change',
    () {
      chapter.draft['state_slots'].first['value'] = '下落不明';
      final story = readObject(File('$fixtures/timeline.json'));
      story['chapters'].add({
        'section_id': chapter.id,
        'paragraphs': chapter.paragraphs,
        'draft': chapter.draft,
        'keep_open': ['scene1/s0'],
      });
      write('hand', story);
      runTimeline([
        'build',
        '--input=${file('hand').path}',
        '--out=${file('old').path}',
      ]);
      expect(
        runTimeline([
          'replay',
          '--input=${file('old').path}',
        ])['replayed_sections'],
        5,
      );
    },
  );
}
