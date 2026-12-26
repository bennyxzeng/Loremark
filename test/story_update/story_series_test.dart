import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_model/story_model.dart';
import 'package:loremark/story_model/story_snapshot.dart';
import 'package:loremark/story_update/story_api_client.dart';
import 'package:loremark/story_update/story_book.dart';
import 'package:loremark/story_update/story_merge.dart';
import 'package:loremark/story_update/story_seed.dart';
import 'package:loremark/story_update/story_paragraphs.dart';
import 'package:loremark/story_update/story_store.dart';
import 'package:loremark/story_update/story_updater.dart';

import '../../tool/story_update/offline.dart' as offline;
import '../../tool/story_update/replay_prefix.dart' show replayPrefix;
import 'golden.dart';

const _first = '$goldenDir/story.epub';

/// Different books with the same section IDs and hrefs.
String _volume(Directory root, String title, {String language = 'en'}) {
  final archive = ZipDecoder().decodeBytes(File(_first).readAsBytesSync());
  const path = 'OEBPS/content.opf';
  final opf = utf8
      .decode(archive.findFile(path)!.content)
      .replaceFirst('Synthetic Story', title)
      .replaceFirst('>en<', '>$language<');
  archive.addFile(ArchiveFile.string(path, opf));
  return (File(
    '${root.path}/$title.epub',
  )..writeAsBytesSync(ZipEncoder().encodeBytes(archive))).path;
}

void main() {
  final golden = readValidationGolden();
  final first = (golden['first'] as JsonMap)['candidate'] as JsonMap;
  final second =
      (golden['cases'] as List).cast<JsonMap>().firstWhere(
            (item) => item['name'] == 'clean',
          )['candidate']
          as JsonMap;
  final empty = {
    'new_entities': [],
    'new_records': {for (final name in storyCollections) name: []},
    'transitions': [],
  };
  late Directory root;
  late StoryStore one, two, three;
  late String v2, v3;

  PreparedStoryUpdate prepare(
    StoryStore store,
    String epub,
    String section, [
    StorySeed? previous,
  ]) => prepareStoryUpdate(
    offline.offlineRequest(epub, store.root.path, section),
    offline: true,
    previous: previous,
  )!;
  StoryUpdateOutcome apply(PreparedStoryUpdate prepared, Object delta) =>
      finishStoryUpdate(
        prepared,
        StoryCallResult('completed')..candidate = delta,
      );
  void commit(PreparedStoryUpdate prepared, Object delta) {
    final result = apply(prepared, delta);
    expect(
      result.committed,
      isTrue,
      reason: '${result.message} ${result.issues}',
    );
  }

  StorySeed seed() => freezePreviousVolume(one, offline.openBook(_first));
  StoryStoreState load(StoryStore store) => store.load(allowSeries: true);

  setUp(() {
    root = Directory.systemTemp.createTempSync('series-');
    one = StoryStore(Directory('${root.path}/one'));
    two = StoryStore(Directory('${root.path}/two'));
    three = StoryStore(Directory('${root.path}/three'));
    v2 = _volume(root, 'Book II');
    v3 = _volume(root, 'Book III');
    commit(prepare(one, _first, 'section-002'), first);
  });
  tearDown(() => root.deleteSync(recursive: true));

  test(
    'the same two deltas across books and in one book give the same snapshots',
    () {
      final before = one.load().latestSha256;
      final frozen = seed();
      expect(frozen.volumes.single['missing_story_sections'], isNotEmpty);
      final start = prepare(two, v2, 'section-003', frozen);
      expect(start.body, contains('SERIES CONTINUITY'));
      final input = (jsonDecode(start.body) as JsonMap)['input'] as List;
      expect((input.last as JsonMap)['content'], isNot(contains('"evidence"')));
      commit(start, second);
      expect(one.load().latestSha256, before);
      expect(one.readLatest()!['schema_version'], '2.0');
      expect(two.readLatest()!['schema_version'], '2.1');
      expect(two.load, throwsA(isA<StoryStoreError>()));
      expect((two.readLatest()!['processed_sections'] as List), hasLength(1));
      final state = load(two);
      expect(state.inputs.keys, ['section-003']);
      expect(state.seed!.join(two.readLatest()!), state.model);
      final split = StoryModel.fromJson(state.model);
      expect(split.sections.first.href, isNull);
      expect(split.names.first.evidence.first.sectionId, 'v1.section-002');
      expect(split.sections.last.href, isNotNull);
      commit(prepare(one, _first, 'section-003'), second);
      final continuous = StoryModel.fromJson(one.load().model);
      expect(state.model['current'], one.load().model['current']);
      for (var i = 0; i < 2; i++) {
        final a = StorySnapshot(split, split.sections[i]);
        final b = StorySnapshot(continuous, continuous.sections[i]);
        expect(
          split.allRecords.where(a.isActive).map((r) => r.id),
          continuous.allRecords.where(b.isActive).map((r) => r.id),
        );
        expect(
          a
              .attributesOf('c001')
              .singleWhere((r) => r.payload.label == 'rank')
              .payload
              .value,
          i == 0 ? 'Lieutenant' : 'Captain',
        );
        expect(a.questions.first.resolution == null, i == 0);
        expect(a.canonicalId('c004'), i == 0 ? 'c004' : 'c002');
      }
      expect(load(two).latestSha256, state.latestSha256);
    },
  );

  test('a new name replaces the previous designation on the same ID', () {
    final start = prepare(two, v2, 'section-003', seed());
    final evidence = [
      {
        'section_id': 'section-003',
        'paragraph_id': 'p0002',
        'quote': 'Captain Ilse Varga',
      },
    ];
    final delta = jsonDecode(jsonEncode(empty)) as JsonMap;
    (delta['new_records'] as JsonMap)['names'] = [
      {
        'local_id': 'new_record_001',
        'payload': {'entity_id': 'c001', 'text': 'Captain Ilse Varga'},
        'evidence': evidence,
      },
    ];
    final transition = {
      'target_record_id': 'f000002',
      'action': 'supersede',
      'replacement_local_id': 'new_record_001',
      'resolution': null,
      'reason': 'The title has changed.',
      'evidence': evidence,
    };
    delta['transitions'] = [transition];
    expect(apply(start, delta).status, 'validation_failed');
    transition['target_record_id'] = 'f000001';
    commit(start, delta);
    final model = StoryModel.fromJson(load(two).model);
    expect(model.entities, hasLength(6));
    expect(
      StorySnapshot(model, model.sections.first).displayName('c001'),
      'Ilse Varga',
    );
    expect(
      StorySnapshot(model, model.sections.last).displayName('c001'),
      'Captain Ilse Varga',
    );
  });

  test('Ask uses only local paragraphs up to the reader, even with identical hrefs', () {
    commit(prepare(two, v2, 'section-002', seed()), empty);
    commit(prepare(two, v2, 'section-003'), second);
    StoryParagraphs read(StoryReadingProgress progress) => readStoryParagraphs(
      two.root.path,
      v2,
      progress,
      inheritedSections: load(two).seed!.length,
    );
    expect(
      read(const StoryReadingProgress(1)).ofSection('section-002'),
      isEmpty,
    );
    final part = read(
      const StoryReadingProgress(1, hiddenInNext: {}, paragraphsReadInNext: 3),
    );
    expect(part.ofSection('v1.section-002'), isEmpty);
    expect(part.ofSection('section-002'), hasLength(3));
    expect(part.ofSection('section-003'), isEmpty);
  });

  test('carry history twice without old books, preserve local evidence and filter stale facts', () {
    commit(prepare(two, v2, 'section-003', seed()), second);
    one.root.deleteSync(recursive: true);
    final next = prepare(two, v2, 'section-004');
    final prior = next.state.seed!.forPrompt(next.state.model);
    final entries = {for (final (_, _, r) in iterRecords(prior)) r['id']: r};
    expect(entries['f000001']!.containsKey('evidence'), isFalse);
    expect(entries['f000008'], isNull);
    expect(entries['f000023']!['evidence'], isNotEmpty);
    expect(prior['transitions'], hasLength(4));
    commit(next, empty);
    final frozen = freezePreviousVolume(two, offline.openBook(v2));
    final opening = prepare(three, v3, 'section-002', frozen);
    final compact = frozen.forPrompt(opening.state.model);
    expect(compact['transitions'], isEmpty);
    expect(
      iterRecords(compact).any((r) => r.$3.containsKey('evidence')),
      isFalse,
    );
    expect(
      iterRecords(compact).map((r) => r.$3['id']),
      isNot(contains('f000008')),
    );
    commit(opening, empty);
    two.root.deleteSync(recursive: true);
    File(v2).deleteSync();
    final model = StoryModel.fromJson(load(three).model);
    expect(model.sections.map((s) => s.id), [
      'v1.section-002',
      'v2.section-003',
      'v2.section-004',
      'section-002',
    ]);
    expect(model.transitions.first.evidence.first.sectionId, 'v2.section-003');
    expect(model.recordsById['f000008']!.learnedInSectionId, 'v1.section-002');
    expect(
      StorySnapshot(
        model,
        model.sections.last,
      ).questions.first.resolution!.resolution,
      'The Grey Fox is Petr Lask.',
    );
  });

  test('the selector only changes the prompt, never the seed history', () {
    final frozen = freezePreviousVolume(
      one,
      offline.openBook(_first),
      select: (_) => {'f000001'},
    );
    final start = prepare(two, v2, 'section-002', frozen);
    final prior = frozen.forPrompt(start.state.model);
    expect(iterRecords(prior).single.$3['id'], 'f000001');
    expect((prior['current'] as JsonMap)['active_record_ids'], ['f000001']);
    commit(start, empty);
    expect(iterRecords(load(two).model), hasLength(22));
  });

  test('reject cycles, mismatched books, languages, and retroactive links', () {
    expect(
      () => freezePreviousVolume(one, offline.openBook(v2)),
      throwsA(isA<StoryEpubError>()),
    );
    expect(
      () => prepare(two, _first, 'section-002', seed()),
      throwsFormatException,
    );
    expect(
      () => prepare(
        two,
        _volume(root, 'Other', language: 'ja'),
        'section-002',
        seed(),
      ),
      throwsFormatException,
    );
    commit(prepare(two, v2, 'section-002', seed()), empty);
    expect(
      () => prepare(two, v2, 'section-003', seed()),
      throwsA(isA<StoryStoreError>()),
    );
    final next = freezePreviousVolume(two, offline.openBook(v2));
    expect(
      () => prepare(three, _first, 'section-002', next),
      throwsFormatException,
    );
  });

  test(
    'foreign evidence and invalid targets never publish a first revision',
    () {
      final start = prepare(two, v2, 'section-003', seed());
      final delta = jsonDecode(jsonEncode(second)) as JsonMap;
      final t = (delta['transitions'] as List).first as JsonMap;
      final e = (t['evidence'] as List).first as JsonMap;
      e['section_id'] = 'v1.section-002';
      expect(
        apply(start, delta).issues.map((i) => i.code),
        contains('evidence_outside_section'),
      );
      e['section_id'] = 'section-003';
      t['target_record_id'] = 'f999999';
      expect(
        apply(start, delta).issues.map((i) => i.code),
        contains('dangling_reference'),
      );
      expect(two.root.existsSync(), isFalse);
      commit(start, second);
      expect(apply(start, second).status, 'stale_base');
    },
  );

  test('corrupt and missing seeds fail closed, including a change during validation', () {
    commit(prepare(two, v2, 'section-003', seed()), second);
    final next = prepare(two, v2, 'section-004');
    final file = File('${two.root.path}/seed.json');
    file.writeAsStringSync('bad');
    expect(apply(next, empty).status, 'stale_base');
    expect(() => load(two), throwsA(isA<StoryStoreError>()));
    file.deleteSync();
    expect(() => load(two), throwsA(isA<StoryStoreError>()));
  });

  test('offline bundle validates the request and answer before committing', () {
    final bundle = '${root.path}/bundle';
    final args = [
      '--previous=${one.root.path}',
      '--previous-epub=$_first',
      '--epub=$v2',
      '--section=section-003',
      '--store=${two.root.path}',
      '--bundle=$bundle',
    ];
    offline.runOffline(['export', ...args]);
    final request = File('$bundle/request.txt');
    final text = request.readAsStringSync();
    expect(text, contains('PRIOR_STORY_MODEL'));
    expect(text, contains('Captain Ilse Varga'));
    expect(text, contains(r'"$defs"'));
    final answer = File('$bundle/answer.json')..writeAsStringSync('{}');
    void run() =>
        offline.runOffline(['apply', ...args, '--answer=${answer.path}']);
    expect(run, throwsFormatException);
    answer.writeAsStringSync(jsonEncode(second));
    request.writeAsStringSync('modified');
    expect(run, throwsFormatException);
    expect(two.exists, isFalse);
    request.writeAsStringSync(text);
    run();
    expect(load(two).seed!.length, 1);
    final book = ['--store=${two.root.path}', '--epub=$v2'];
    final status = offline.runOffline(['status', ...book, '--json']);
    expect(status['series'], isTrue);
    expect(status['revision'], 2);
    expect(status['processed_count'], 1);
    expect(status['next_section_id'], 'section-004');
    final zip = File('${root.path}/series.zip');
    expect(
      () => offline.runOffline(['pack', ...book, '--output=${zip.path}']),
      throwsA(isA<StoryStoreError>()),
    );
    expect(zip.existsSync(), isFalse);
  });

  test('a stale first-volume bundle cannot apply against a newer source', () {
    final args = [
      '--previous=${one.root.path}',
      '--previous-epub=$_first',
      '--epub=$v2',
      '--section=section-003',
      '--store=${two.root.path}',
      '--bundle=${root.path}/bundle',
    ];
    offline.runOffline(['export', ...args]);
    commit(prepare(one, _first, 'section-003'), second);
    final answer = File('${root.path}/answer.json')
      ..writeAsStringSync(jsonEncode(empty));
    expect(
      () => offline.runOffline(['apply', ...args, '--answer=${answer.path}']),
      throwsFormatException,
    );
    expect(two.exists, isFalse);
  });

  test('replay checks the exact source paragraphs and stops at the requested boundary', () {
    commit(prepare(one, _first, 'section-003'), second);
    expect(
      () => replayPrefix(one.root, v2, two.root, ['section-003']),
      throwsFormatException,
    );
    expect(two.exists, isFalse);
    replayPrefix(one.root, v2, two.root, ['section-002']);
    expect(one.load().model['current'], isNot(two.load().model['current']));
    expect(
      two.load().model['current'],
      (golden['first'] as JsonMap)['after']['current'],
    );
  });
}
