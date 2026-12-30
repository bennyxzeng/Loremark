import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v4/cost.dart';
import 'package:loremark/story_v4/series_files.dart';
import 'package:loremark/story_v4/series_model.dart';

import '../../tool/story_v4/series_bundle.dart';
import '../../tool/story_v4/timeline.dart';
import 'chapter_fixture.dart';

void main() {
  late Directory root;
  late String work;
  String? archive, memory;
  File write(String name, Json data) =>
      File('$work/$name')..writeAsStringSync(jsonEncode(data));
  setUp(() {
    root = Directory.systemTemp.createTempSync('volume-report ');
    work = root.path;
    archive = memory = null;
  });
  tearDown(() => root.deleteSync(recursive: true));

  Json advance(Chapter c, {int? soft, Tokens? bill, Json? review}) {
    final id = c.id;
    final next = '$work/$id.json';
    final input = write('input', {
      'schema_version': timelineVersion,
      'section_id': id,
      'paragraphs': c.paragraphs,
    });
    final options = [
      'advance',
      '--chapter=${input.path}',
      '--out=$work/bundles/$id',
      '--save=$next',
      if (archive != null) '--archive=$archive',
      if (memory != null) '--memory=$memory',
      if (soft != null) '--soft-bytes=$soft',
    ];
    expect(runBundle(options)['next'], 'draft');
    Json answer(String arg, Json raw) => runBundle([
      ...options,
      '--$arg=${write('answer', raw).path}',
      if (bill != null) '--usage=${write('usage', bill.counts).path}',
    ]);
    var status = answer('answer', compact(c));
    if (review != null) {
      expect(status['next'], 'review');
      status = answer('review', review);
    }
    expect(status['next'], 'done', reason: jsonEncode(status));
    archive = next;
    return status;
  }

  void handoff(String id, {String? support, Tokens? bill}) {
    final volume = id.split('.').first;
    final next = '$work/$volume-memory.json';
    final options = [
      '--volume=$volume',
      '--archive=$archive',
      '--out=$work/$volume-briefing',
      if (memory != null) '--memory=$memory',
    ];
    runBundle(['export-briefing', ...options]);
    final answer = write('handoff', {
      'schema_version': timelineVersion,
      'section_id': id,
      'macro_situation': [
        if (support != null)
          {
            'text': '海图' * 901,
            'supporting_record_ids': [support],
          },
      ],
      'core_cast_anchors': [],
      'active_commitments': [],
      if (support != null)
        'key_experiences': [
          {'entity_id': 'c001', 'record_id': support},
        ],
    });
    runBundle([
      'commit-briefing',
      ...options,
      '--answer=${answer.path}',
      '--save=$next',
      if (bill != null) '--usage=${write('usage', bill.counts).path}',
    ]);
    memory = next;
  }

  Json report(String v, {String? preview}) => runBundle([
    'volume-report',
    '--archive=$archive',
    '--memory=$memory',
    '--volume=$v',
    '--work=$work',
    '--briefing-dir=$work/$v-briefing',
    if (preview != null) '--next-chapter=$preview',
  ]);
  Map<String, String> files() => {
    for (final f in root.listSync(recursive: true).whereType<File>())
      f.path: bytesHash(f.readAsBytesSync()),
  };

  test('V02/V04 5 posts, a recalled trimmed scene, 1802 runes and 108K survive replay and reporting', () {
    final intro = Chapter('v1.section-001', ['小兰在海港拾到琥珀罗盘。', '天黑了。', '又是一天。'])
      ..era('sea', '海港', 1)
      ..person('lan', '小兰', 1)
      ..scene('lan', 1, 1, open: true)['hooks'] = ['琥珀罗盘']
      ..scene('lan', 2, 2)
      ..scene('lan', 3, 3);
    advance(intro);
    handoff(intro.id);
    final clubs = ['海图社', '贸易行', '机械厂', '议事厅', '联络处'];
    final c = Chapter('v2.section-001', [
      '小兰加入${clubs.join('、')}。',
      '小兰拿出琥珀罗盘。',
    ])..scene('c001', 2, 2)['hooks'] = ['琥珀罗盘'];
    for (final (i, name) in clubs.indexed) {
      c
        ..person('org$i', name, 1, kind: 'organization')
        ..add('relationships', 1, {
          'local_id': 'post$i',
          'source_id': 'c001',
          'target_id': 'org$i',
          'category': 'hierarchy',
          'label': '成员',
          'description': '加入$name',
        });
    }
    final status = advance(
      c,
      soft: 1,
      bill: const Tokens(30000, 10000, 2000, 12000),
      review: {
        'decisions': [
          ['i1', 'keep', null],
        ],
      },
    );
    expect(status['tokens']['total_tokens'], 108000);
    final last = checkedSections(readObject(File(archive!))).last;
    final scene = rowsOf(
      last,
      'records',
    ).singleWhere((r) => r['type'] == 'scenes');
    handoff(
      c.id,
      support: scene['id'],
      bill: const Tokens(80000, 12000, 10000, 2000),
    );
    final before = files();
    final result = report('v2');
    expect(result['ok'], true);
    expect(result['replay']['replayed_handoffs'], 2);
    expect(result['calls'], {'draft': 1, 'review': 1, 'briefing': 1});
    expect(
      result['known_tokens'],
      const Tokens(140000, 32000, 14000, 26000).counts,
    );
    expect(result['total_tokens'], 212000);
    expect(result['briefing']['runes'], 1802);
    expect(result['briefing']['key_experiences_added'], 1);
    expect(result['recalled_count'], 1);
    expect(result['chapters'].single['trimming']['recalled'], ['f000003']);
    expect(
      rowsOf(result, 'warnings').map((r) => r['kind']),
      containsAll([
        'hierarchy_over_four',
        'over_1800_runes',
        'token_observation_exceeded',
        'background_trimmed',
      ]),
    );
    expect(result['review_categories'], hasLength(5));
    expect(result['review_categories']['coldScene']['change_rate'], 0);
    expect(report('v2'), result);
    expect(files(), before);
    write('bundles/${c.id}/stopped.json', {});
    expect(report('v2')['ok'], false);
    write('bundles/${c.id}/audit_plan.json', {});
    expect(() => report('v2'), throwsFormatException);
  });

  for (final conflict in [true, false]) {
    test(
      'V04 preview isolates speakers and flags incomparable roles ($conflict)',
      () {
        final c =
            Chapter('v1.section-001', [
                '小兰是领航员。',
                '遥远的南岸，小兰是船长。',
                '小舟说小兰是水手。',
              ], era: 'port')
              ..era('port', '旧港', 1)
              ..person('lan', '小兰', 1)
              ..slot('lan', '领航员', 1)
              ..era('south', '南岸', 2, after: conflict ? null : 'port')
              ..slot('lan', '船长', 2, era: 'south')
              ..person('zhou', '小舟', 3);
        c.slot('lan', '水手', 3)
          ..['assertion'] = 'reported'
          ..['attributed_to_id'] = 'zhou';
        advance(c);
        handoff(c.id);
        final next = write('next', {
          'schema_version': timelineVersion,
          'section_id': 'v2.section-002',
          'paragraphs': {p(1): '小兰上船。'},
        });
        final before = files();
        final result = report('v1', preview: next.path);
        expect(result['cost_complete'], false);
        expect(result['total_tokens'], isNull);
        expect(result['preview']['red'], conflict);
        expect(result['ok'], !conflict);
        expect(
          result['preview']['state_conflicts'],
          hasLength(conflict ? 1 : 0),
        );
        if (conflict) {
          expect(
            result['preview']['state_conflicts'].single['states'],
            hasLength(2),
          );
        }
        expect(files(), before);
      },
    );
  }

  test('V06 14 successive handoffs, reports and immutable archives rebuild byte-for-byte', () {
    for (var v = 1; v <= 14; v++) {
      final c = Chapter('v$v.section-001', ['小兰第$v次出航。']);
      if (v == 1) {
        c
          ..era('sea', '远洋', 1)
          ..person('lan', '小兰', 1);
      }
      c.scene(v == 1 ? 'lan' : 'c001', 1, 1);
      advance(c, bill: const Tokens(10, 1, 2, 3));
      handoff(c.id, bill: const Tokens(9, 4, 1, 2));
      expect(report('v$v')['replay']['replayed_handoffs'], v);
      final rebuilt = '$work/rebuilt$v';
      runTimeline([
        'rebuild',
        '--input=$archive',
        '--memory=$memory',
        '--out=$rebuilt',
      ]);
      expect(File(rebuilt).readAsBytesSync(), File(archive!).readAsBytesSync());
    }
  });
}
