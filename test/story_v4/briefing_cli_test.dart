import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v4/series_files.dart';
import 'package:loremark/story_v4/series_model.dart';

import '../../tool/story_v4/series_bundle.dart';
import '../../tool/story_v4/timeline.dart';

const fixture = 'test/fixtures/story_v4';

void main() {
  late Directory temp;
  late File archive;
  late String root;
  void build(String input) {
    runTimeline(['build', '--input=$input', '--out=${archive.path}']);
  }

  setUp(() {
    temp = Directory.systemTemp.createTempSync('handoff ');
    root = temp.path;
    archive = File('$root/timeline.json');
    build('$fixture/timeline.json');
  });
  tearDown(() => temp.deleteSync(recursive: true));

  Json volume(int v, {String? answer, String? backfill}) => runBundle([
    answer == null ? 'export-briefing' : 'commit-briefing',
    '--volume=v$v',
    '--archive=${archive.path}',
    '--out=$root/request$v',
    if (v > 1) '--memory=$root/memory${v - 1}.json',
    if (backfill != null) '--backfill=$backfill',
    if (answer != null) ...['--answer=$answer', '--save=$root/memory$v.json'],
  ]);
  Json commit(int v) => volume(v, answer: '$fixture/briefing_v$v.json');
  Json inspect(String at, {int v = 2, bool card = false}) => runTimeline([
    'inspect',
    '--input=${archive.path}',
    '--at=$at',
    '--memory=$root/memory$v.json',
    if (card) '--entity=c001',
  ]);
  Json replay() => runTimeline([
    'replay',
    '--input=${archive.path}',
    '--memory=$root/memory2.json',
  ]);

  test('M05/M08 offline export, commit, chapter export, paragraph rollback and deterministic replay', () {
    final original = archive.readAsStringSync();
    final first = volume(1);
    expect(first['coverage'], ['v1.section-001', 'v1.section-002']);
    final request = File('$root/request1/request.txt');
    expect(first['request_bytes'], request.lengthSync());
    expect(request.readAsStringSync(), isNot(contains('船厂')));
    final schema = readObject(File('$root/request1/schema.json'));
    expect(schema['properties']['section_id']['const'], 'v1.section-002');
    expect(commit(1)['stats']['marks'], 1);
    final old = File('$root/memory1.json').readAsStringSync();
    volume(2);
    commit(2);
    expect(File('$root/memory1.json').readAsStringSync(), old);
    final entries = rowsOf(readObject(File('$root/memory2.json')), 'handoffs');
    expect(entries, hasLength(2));
    expect(entries.first, jsonDecode(old)['handoffs'].first);
    expect(entries.first['visible_from'], 'v1.section-002:p0002');
    expect(entries.last['coverage'], ['v2.section-001', 'v2.section-002']);
    expect(entries.last['baseline_sha256'], hasLength(64));
    expect(replay(), {
      'ok': true,
      'replayed_sections': 4,
      'replayed_handoffs': 2,
    });
    expect(archive.readAsStringSync(), original);
    expect(inspect('v1.section-002:p0001')['effective_briefing'], isEmpty);
    expect(
      inspect('v1.section-002:p0001', card: true)['card']['key_experiences'],
      isEmpty,
    );
    expect(
      inspect(
        'v1.section-002:p0002',
        card: true,
      )['card']['key_experiences'].single['record_id'],
      'f000005',
    );
    const back = 'v2.section-002:p0001';
    final before = inspect(back);
    expect(before, inspect(back, v: 1));
    expect(jsonEncode(before['effective_briefing']), contains('下落不明'));
    final after = inspect('v2.section-002:p0002');
    expect(jsonEncode(after['effective_briefing']), contains('已获救'));
    expect(jsonEncode(after['effective_briefing']), isNot(contains('下落不明')));
    expect(
      inspect(
        'v2.section-002:p0002',
        v: 1,
      )['effective_briefing']['core_cast_anchors'],
      hasLength(1),
    );
    expect(inspect(back), before);
    runBundle([
      'export',
      '--archive=${archive.path}',
      '--out=$root/chapter',
      '--section=v2.section-002',
      '--memory=$root/memory2.json',
    ]);
    final prompt = File('$root/chapter/request.txt').readAsStringSync();
    expect(prompt, contains('风暴后小岚下落不明'));
    expect(prompt, isNot(contains('小岚已获救')));
    expect(prompt, isNot(contains('supporting_record_ids')));
    expect(prompt, isNot(contains('baseline_sha256')));
    expect(() => commit(2), throwsFormatException);
    expect(replay()['ok'], true);
  });

  test('M07 reject once, retaining original bytes, request and error, without committing', () {
    volume(1);
    final prior = File('$root/request1/request.txt').readAsStringSync();
    final valid = readObject(File('$fixture/briefing_v1.json'));
    final answers = [
      [0xff, 0xfe],
      utf8.encode('{"broken": '),
      for (final bad in [
        {
          ...valid,
          'active_commitments': [
            {
              'text': '越' * 3001,
              'supporting_record_ids': ['f000005'],
            },
          ],
        },
        {
          ...valid,
          'key_experiences': [
            {'entity_id': 'c001', 'record_id': 'f000003'},
          ],
        },
        {
          ...valid,
          'core_cast_anchors': [
            {
              'text': '小岚安然无恙。',
              'supporting_record_ids': ['f000006'],
            },
          ],
        },
      ])
        utf8.encode(jsonEncode(bad)),
    ];
    for (final (i, bytes) in answers.indexed) {
      final reply = File('$root/answer')..writeAsBytesSync(bytes);
      expect(() => volume(1, answer: reply.path), throwsFormatException);
      final failures = Directory('$root/request1')
          .listSync()
          .whereType<Directory>();
      expect(failures, hasLength(i + 1));
      final dir = failures.singleWhere(
        (d) =>
            jsonEncode(File('${d.path}/answer.raw').readAsBytesSync()) ==
            jsonEncode(bytes),
      );
      final error = readObject(File('${dir.path}/error.json'));
      expect(error['automatic_retries'], 0);
      expect(error['error'], isNotEmpty);
      expect(File('$root/request1/request.txt').readAsStringSync(), prior);
      expect(File('$root/memory1.json').existsSync(), false);
    }
  });

  test('M08 bind original source and earlier versions, refuse stale exports and corrupt archives', () {
    volume(1);
    final source = archive.readAsStringSync();
    void changeSource() {
      final data = readObject(archive)..remove('sha256');
      data['chapters'].first['paragraphs']['p0001'] += '未引用文字。';
      archive.writeAsStringSync(
        jsonEncode({...data, 'sha256': jsonHash(data)}),
      );
    }

    changeSource();
    expect(() => commit(1), throwsFormatException);
    archive.writeAsStringSync(source);
    commit(1);
    changeSource();
    expect(() => volume(2), throwsFormatException);
    archive.writeAsStringSync(source);
    volume(2);
    commit(2);
    final file = File('$root/memory2.json');
    final content = readObject(file)..remove('sha256');
    content['handoffs'].last['projection_sha256'] = 'bad';
    file.writeAsStringSync(jsonEncode(content));
    expect(() => inspect('v2.section-002'), throwsFormatException);
    file.writeAsStringSync(
      jsonEncode({...content, 'sha256': jsonHash(content)}),
    );
    expect(replay, throwsFormatException);
  });

  test('M04 a late pointer appears at the marking volume’s last paragraph, even with no fact there', () {
    final input = readObject(File('$fixture/timeline.json'));
    final chapter = input['chapters'][1];
    chapter['draft']['scenes'] = [
      {
        'local_id': 'storm',
        'scene_order': 1,
        'start_paragraph_id': 'p0002',
        'end_paragraph_id': 'p0002',
        'participant_ids': ['c001'],
        'summary': '遇上风暴。',
        'carryover_status': 'closed',
        'evidence': [
          ['p0002', '船遇风暴'],
        ],
      },
    ];
    input['chapters'].last['paragraphs']['p0003'] = '未写入事件的尾句。';
    archive = File('$root/extended.json');
    build(
      (File('$root/extended-input')..writeAsStringSync(jsonEncode(input))).path,
    );
    final scene = rowsOf(
      checkedSections(readObject(archive))[1],
      'records',
    ).singleWhere((r) => r['type'] == 'scenes')['id'];
    final first = readObject(File('$fixture/briefing_v1.json'))
      ..['key_experiences'] = []
      ..['core_cast_anchors'] = [];
    final second = {
      ...first,
      'section_id': 'v2.section-002',
      'key_experiences': [
        {'entity_id': 'c001', 'record_id': scene},
      ],
    };
    final reply = File('$root/reply');
    volume(1);
    volume(1, answer: (reply..writeAsStringSync(jsonEncode(first))).path);
    volume(2, backfill: scene);
    volume(
      2,
      backfill: scene,
      answer: (reply..writeAsStringSync(jsonEncode(second))).path,
    );
    const back = 'v2.section-002:p0002';
    final before = inspect(back, card: true)['card'];
    expect(before['scenes'].single['id'], scene);
    expect(before['key_experiences'], isEmpty);
    final mark = inspect(
      'v2.section-002:p0003',
      card: true,
    )['card']['key_experiences'].single;
    expect(mark['record_id'], scene);
    expect(mark['visible_from'], 'v2.section-002:p0003');
    expect(mark['record']['summary'], '遇上风暴。');
    expect(inspect(back, card: true)['card'], before);
    expect(replay()['replayed_handoffs'], 2);
  });
}
