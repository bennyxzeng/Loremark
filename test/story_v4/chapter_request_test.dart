import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v4/chapter_audit.dart';
import 'package:loremark/story_v4/chapter_request.dart';
import 'package:loremark/story_v4/compact_codec.dart';
import 'package:loremark/story_v4/context_retriever.dart';
import 'package:loremark/story_v4/request_window.dart';
import 'package:loremark/story_v4/series_files.dart';
import 'package:loremark/story_v4/series_model.dart';

import '../../tool/story_v4/series_bundle.dart';
import '../../tool/story_v4/timeline.dart';
import 'chapter_fixture.dart';

const _fixture = 'test/fixtures/story_v4';
const _answer = '$_fixture/rescue_answer.json';

void main() {
  late Directory temp;
  late File archive;
  late Directory output;
  late List<Json> log;
  setUp(() {
    temp = Directory.systemTemp.createTempSync('chapter bundle ');
    archive = File('${temp.path}/timeline.json');
    output = Directory('${temp.path}/export');
    runTimeline([
      'build',
      '--input=$_fixture/timeline.json',
      '--out=${archive.path}',
    ]);
    log = checkedSections(readObject(archive));
  });
  tearDown(() => temp.deleteSync(recursive: true));
  test('V03 all 25 questions stay in one packet or stop together', () {
    final chapter =
        Chapter('v1.section-001', [
            for (var i = 1; i <= 25; i++) '来客翻开第$i页。',
            '来客叫青禾。',
          ])
          ..era('study', '书房', 1)
          ..person('guest', '来客', 1)
          ..add('aliases', 26, {
            'local_id': 'pen',
            'entity_id': 'guest',
            'value': '青禾',
          });
    for (var i = 1; i <= 25; i++) {
      chapter.scene('guest', i, i)['summary'] = '青禾翻开第$i页';
    }
    ChapterAudit make(int reserve) => auditChapter(
      chapterRequest(
        sections: [],
        sectionId: chapter.id,
        paragraphs: chapter.paragraphs,
        window: RequestWindow(tokens: 200000, reviewReserve: reserve),
      ),
      answerOf(chapter),
    );
    final audit = make(12000);
    final packet = jsonDecode(audit.request.split('\nREVIEW\n').last);
    expect(packet['questions'], hasLength(25));
    expect(packet['paragraphs'], hasLength(25));
    expect(audit.plan['review_window']['warnings'], ['oversized_review']);
    expect(() => make(199000).request, throwsFormatException);
    expect(() => audit.finish(), throwsFormatException);
  });
  test(
    'V03 full input estimate, output reserves and separate packet limits',
    () {
      const w = RequestWindow(
        tokens: 100000,
        tokensPerByte: 0.5,
        bufferPercent: 10,
      );
      expect(w.limit('draft'), 61200);
      expect(w.limit('review'), 79200);
      expect(w.limit('briefing'), 75600);
      final schema = byteCount(jsonEncode(chapterSchema));
      expect(w.fits('draft', 122400 - schema), true);
      expect(w.fits('draft', 122401 - schema), false);
      expect(w.check('review', 40000, questions: 20)['warnings'], isEmpty);
      for (final (n, size) in [(25, 1024), (1, 45000)]) {
        expect(w.check('review', size, questions: n)['warnings'], [
          'oversized_review',
        ]);
      }
      expect(() => w.check('review', 200000), throwsFormatException);
      expect(
        () => runBundle([
          'export-briefing',
          '--archive=${archive.path}',
          '--volume=v1',
          '--out=${output.path}',
          '--window-tokens=16001',
        ]),
        throwsFormatException,
      );
      expect(output.existsSync(), false);
    },
  );
  Json answer() => readObject(File(_answer));
  Json change(String action, String target, String at, String quote) => {
    'local_id': 'drop',
    'action': action,
    'target_record_id': target,
    'replacement_record_id': null,
    'description': '撤回旧标签',
    'era_id': null,
    'assertion': 'explicit',
    'attributed_to_id': null,
    'evidence': cite([
      [at, quote],
    ]),
  };
  ChapterRequest rescue() => chapterRequest(
    sections: log,
    sectionId: 'v2.section-002',
    paragraphs: {p(1): '梦里她仍是学徒。', p(2): '风暴过后，小岚获救了。'},
  );

  test(
    'V4 prompt, schema and validated mock answer agree with 10-1 replay',
    () {
      final request = rescue();
      expect(request.metrics['request_bytes'], byteCount(request.request));
      expect(request.request, contains('未知（'));
      expect(request.request, contains('存活'));
      expect(request.request, isNot(contains('selected_bytes')));
      expect(request.request, isNot(contains('f000009')));
      for (final forbidden in ['mysteries', 'update_clue', 'cold_mysteries']) {
        expect(request.request, isNot(contains(forbidden)));
        expect(jsonEncode(chapterSchema), isNot(contains(forbidden)));
      }
      for (final entry in chapterColumns.entries) {
        expect(
          request.request,
          contains('${entry.key}=[{${entry.value.join(",")}}]'),
        );
      }
      final result = request.validate(answer());
      expect(result.section, log.last);
      expect(
        rowsOf(
          result.snapshot,
          'records',
        ).where((r) => r['slot'] == 'vital_status').single['value'],
        '存活',
      );
      expect(
        rowsOf(
          result.snapshot,
          'history',
        ).where((r) => r['value'] == '学徒').single['temporal_context'],
        'hypothetical',
      );
      expect(rescue().request, request.request);
    },
  );

  test(
    'invalid protocol, hidden targets and citations fail without mutating log',
    () {
      final request = rescue();
      final original = jsonEncode(log);
      for (final bad in [
        answer()..['schema_version'] = '3.0',
        answer()..['section_id'] = 'v1.section-001',
        answer()..['mysteries'] = [],
        answer()..remove('eras'),
        answer()..['scenes'].first.remove('evidence'),
        answer()..['scenes'].first['note'] = '',
        answer()..['scenes'].first = answer()['scenes'].first.values.toList(),
        answer()..['state_slots'].last.remove('era_id'),
        answer()..['state_slots'].last['related_entity_ids'] = null,
        answer()..['state_slots'].last['evidence'][0]['quote'] = '无此引文',
        answer()..['state_slots'].last['evidence'][0].remove('quote'),
        answer()
          ..['transitions'] = [change('update_clue', 'f000006', p(2), '获救')],
      ]) {
        expect(() => request.validate(bad), throwsFormatException);
      }
      final noName = chapterRequest(
        sections: log,
        sectionId: 'v2.section-001',
        paragraphs: {p(1): '他平安了。'},
      );
      final hidden = answer()
        ..['section_id'] = 'v2.section-001'
        ..['scenes'] = []
        ..['state_slots'] = []
        ..['transitions'] = [change('retract', 'f000002', p(1), '平安')];
      expect(noName.context.visibleIds, isNot(contains('f000002')));
      expect(
        () => noName.validate(hidden),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'hidden',
            contains('hidden target'),
          ),
        ),
      );
      expect(jsonEncode(log), original);
    },
  );

  test(
    'full-window check trims optional rows before refusing an oversized prompt',
    () {
      final first = Chapter('v3.section-001', ['小岚和白帆说好修船。'])
        ..person('fan', '白帆', 1)
        ..add('relationships', 1, {
          'local_id': 'pact',
          'source_id': 'c001',
          'target_id': 'fan',
          'category': 'belief_or_pact',
          'label': '同修',
          'description': '船厂约好修船',
        });
      final ids = first.commit(log).idMap;
      final source = {p(1): '小岚启航。' * 500, p(2): 'END'};
      ChapterRequest make({int? bytes, bool Function(String)? fits}) =>
          chapterRequest(
            sections: log,
            sectionId: 'v3.section-002',
            paragraphs: source,
            maxRequestBytes: bytes,
            fitsWindow: fits,
          );
      final full = make();
      final limit = byteCount(full.request) - 1;
      final reduced = make(bytes: limit);
      expect(full.context.visibleIds, contains(ids['pact']));
      expect(reduced.context.visibleIds, isNot(contains(ids['pact'])));
      expect(reduced.context.visibleIds, isNot(contains(ids['fan'])));
      expect(reduced.request, endsWith('${jsonEncode(source)}\n'));
      expect(make(fits: (s) => byteCount(s) <= limit).request, reduced.request);
      expect(() => make(fits: (s) => false), throwsFormatException);
      expect(
        () => make(bytes: byteCount(reduced.request) - 1),
        throwsFormatException,
      );
    },
  );

  test('CLI separates diagnostics, verifies fresh exports and refuses changed permissions', () {
    final args = [
      '--archive=${archive.path}',
      '--section=v2.section-002',
      '--out=${output.path}',
    ];
    final original = archive.readAsStringSync();
    expect(
      () => runBundle(['export', ...args, '--max-request-bytes=10']),
      throwsFormatException,
    );
    expect(output.existsSync(), false);
    final result = runBundle(['export', ...args]);
    final request = File('${output.path}/request.txt');
    expect(result['request_bytes'], request.lengthSync());
    expect(request.readAsStringSync(), rescue().request);
    final stored = File('${output.path}/manifest.json');
    final manifest = readObject(stored);
    expect(
      manifest['visible_ids'],
      unorderedEquals(rescue().context.visibleIds),
    );
    expect(
      manifest['metrics']['selected_bytes'],
      byteCount(rescue().context.text),
    );
    expect(() => runBundle(['export', ...args]), throwsFormatException);
    Json check() => runBundle(['check', ...args, '--answer=$_answer']);
    expect(check()['ok'], true);
    (manifest['visible_ids'] as List).add('f999999');
    stored.writeAsStringSync(jsonEncode(manifest));
    expect(check, throwsFormatException);
    expect(archive.readAsStringSync(), original);
  });

  test('CLI accepts a fresh first chapter, emits no archive data and guards versions', () {
    final input = File('${temp.path}/new.json');
    final args = ['--chapter=${input.path}', '--out=${output.path}'];
    final source = {
      'schema_version': '3.0',
      'section_id': 'v1.section-001',
      'paragraphs': {p(1): '天亮了。'},
    };
    input.writeAsStringSync(jsonEncode(source));
    expect(() => runBundle(['export', ...args]), throwsFormatException);
    source['schema_version'] = '4.0';
    input.writeAsStringSync(jsonEncode(source));
    runBundle(['export', ...args]);
    expect(
      readObject(File('${output.path}/manifest.json'))['visible_ids'],
      isEmpty,
    );
    final request = File('${output.path}/request.txt').readAsStringSync();
    expect(request, contains('BACKGROUND\n{"eras":[]}\nNEW_SECTION'));
    expect(request, contains('天亮了。'));
  });
}
