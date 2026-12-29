import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v4/era_timeline.dart';
import 'package:loremark/story_v4/series_files.dart';
import 'package:loremark/story_v4/series_model.dart';

import '../../tool/story_v4/timeline.dart';

void main() {
  const source = 'test/fixtures/story_v4/timeline.json';
  late Directory temp;
  late String out;
  setUp(() {
    temp = Directory.systemTemp.createTempSync('timeline ');
    out = '${temp.path}/timeline.json';
  });
  tearDown(() => temp.deleteSync(recursive: true));

  Json inspect(String at, {bool history = false}) => runTimeline([
    'inspect',
    '--input=$out',
    '--entity=c001',
    '--at=$at',
    if (history) '--history',
  ]);
  List<String> states(String at) => [
    for (final r in rowsOf(inspect(at)['card'], 'state_slots'))
      "${r['value']} [${r['era_label']}]",
  ];

  test('only native V4 sources can build, inspect or replay', () {
    final file = File('${temp.path}/old.json');
    final old = readObject(File(source))..['schema_version'] = '3.0';
    file.writeAsStringSync(jsonEncode(old));
    for (final cmd in ['build', 'inspect', 'replay']) {
      expect(
        () => runTimeline([
          cmd,
          '--input=${file.path}',
          if (cmd == 'build') '--out=$out',
        ]),
        throwsFormatException,
      );
    }
    expect(File(out).existsSync(), false);
    old['schema_version'] = '4.0';
    old['chapters'].first['draft']['state_slots'].first['temporal_context'] =
        'past';
    file.writeAsStringSync(jsonEncode(old));
    expect(
      () => runTimeline(['build', '--input=${file.path}', '--out=$out']),
      throwsFormatException,
    );
  });

  test(
    'build, replay, progress-bounded card, risk, rewind and confirmed rescue',
    () {
      runTimeline(['build', '--input=$source', '--out=$out']);
      final original = File(out).readAsStringSync();
      expect(runTimeline(['replay', '--input=$out'])['replayed_sections'], 4);
      expect(states('v1.section-002:p0002'), ['船长 [远洋]', '下落不明（风暴） [远洋]']);
      expect(states('v1.section-002:p0001'), contains('存活 [旧港]'));
      expect(
        jsonEncode(inspect('v1.section-002:p0001', history: true)),
        isNot(contains('风暴')),
      );
      expect(states('v1.section-002:p0002'), contains('下落不明（风暴） [远洋]'));
      final earlier = inspect('v2.section-001:p0001');
      expect(earlier['card']['state_slots'], hasLength(4));
      expect(states('v2.section-001:p0002'), ['船长 [远洋]', '下落不明（风暴） [远洋]']);
      expect(inspect('v2.section-001:p0001'), earlier);
      expect(states('v2.section-002:p0002'), ['船长 [远洋]', '存活 [远洋]']);
      expect(states('v2.section-002:p0001'), ['船长 [远洋]', '下落不明（风暴） [远洋]']);
      expect(states('v2.section-002:p0002'), contains('存活 [远洋]'));
      expect(inspect('v2.section-002')['card'].containsKey('history'), false);
      expect(
        jsonEncode(inspect('v2.section-002', history: true)['card']['history']),
        contains('学徒'),
      );
      expect(() => inspect('v2.section-002:p9999'), throwsFormatException);
      expect(() => inspect('v3.section-001'), throwsFormatException);
      expect(File(out).readAsStringSync(), original);
    },
  );

  test(
    'cycle goes to review before writing, input and archive stay separate',
    () {
      final data = readObject(File(source));
      final input = File('${temp.path}/draft.json');
      data['chapters'].last['draft']['eras'] = [
        {
          'era_id': 'e001',
          'after': ['e002'],
          'evidence': [
            ['p0002', '风暴过后'],
          ],
        },
      ];
      input.writeAsStringSync(jsonEncode(data));
      expect(
        () => runTimeline(['build', '--input=${input.path}', '--out=$out']),
        throwsA(
          isA<TimelineReview>().having(
            (e) => e.issues.single['kind'],
            'kind',
            'era_cycle',
          ),
        ),
      );
      expect(File(out).existsSync(), false);
      runTimeline(['build', '--input=$source', '--out=$out']);
      final archive = readObject(File(out));
      archive['sections'].last['era_id'] = 'e999';
      File(out).writeAsStringSync(jsonEncode(archive));
      expect(
        () => runTimeline(['replay', '--input=$out']),
        throwsFormatException,
      );
      expect(() => inspect('v1.section-001'), throwsFormatException);
      expect(
        () => runTimeline(['build', '--input=$source', '--out=$out']),
        throwsFormatException,
      );
    },
  );
}
