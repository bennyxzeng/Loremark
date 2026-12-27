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
import 'package:loremark/story_update/story_selection.dart';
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

  group('core entity attributes', () {
    Set<String> openingAttributes(String coreId) {
      final selection = StorySelection(seed(), 'target', 'select');
      final selected = selection.apply({
        'selection_id': selection.id,
        'core_entity_ids': [coreId],
        'key_attribute_ids': [],
        'key_relationship_ids': [],
        'key_event_ids': [],
        'key_uncertainty_ids': [],
      });
      final start = prepare(two, v2, 'section-002', selected);
      final prior = selected.forPrompt(start.state.model);
      return {
        for (final (collection, _, record) in iterRecords(prior))
          if (collection == 'attributes') record['id'] as String,
      };
    }

    test('either member of an explicit identity carries both attributes', () {
      commit(prepare(one, _first, 'section-003'), second);
      // The Grey Fox (c002) and Petr Lask (c004) keep separate records.
      expect(openingAttributes('c002'), {'f000010', 'f000012'});
      expect(openingAttributes('c004'), {'f000010', 'f000012'});
    });

    for (final assertion in ['inferred', 'reported']) {
      test('$assertion identity links keep the attributes separate', () {
        final delta = jsonDecode(jsonEncode(second)) as JsonMap;
        delta['new_records']['identity_links'].single['payload']['assertion'] =
            assertion;
        commit(prepare(one, _first, 'section-003'), delta);
        expect(openingAttributes('c002'), {'f000010'});
        expect(openingAttributes('c004'), {'f000012'});
      });
    }

    test('expanding a group does not restore a retracted attribute', () {
      final delta = jsonDecode(jsonEncode(second)) as JsonMap;
      delta['transitions'].add({
        'target_record_id': 'f000012',
        'action': 'retract',
        'replacement_local_id': null,
        'resolution': null,
        'reason': 'The old occupation was a cover.',
        'evidence': delta['new_records']['identity_links'].single['evidence'],
      });
      commit(prepare(one, _first, 'section-003'), delta);
      expect(openingAttributes('c004'), {'f000010'});
    });
  });

  group('opening selection', () {
    late String selection;
    late List<String> books, chapter;
    late JsonMap answer;
    late File file;

    setUp(() {
      selection = '${root.path}/selection';
      books = [
        '--previous=${one.root.path}',
        '--previous-epub=$_first',
        '--epub=$v2',
        '--store=${two.root.path}',
      ];
      chapter = [
        ...books,
        '--section=section-003',
        '--selection=$selection',
        '--bundle=${root.path}/chapter',
      ];
      final exported = offline.runOffline([
        'select',
        ...books,
        '--bundle=$selection',
        '--json',
      ]);
      expect(exported['candidate_count'], 22);
      expect(exported['warnings'], isNotEmpty);
      answer = {
        'selection_id': exported['selection_id'],
        'core_entity_ids': ['c001'],
        'key_attribute_ids': ['f000010'],
        'key_relationship_ids': ['f000013', 'f000015'],
        'key_event_ids': ['f000017', 'f000017'],
        'key_uncertainty_ids': ['f000021'],
      };
      file = File('$selection/answer.json')
        ..writeAsStringSync(jsonEncode(answer));
    });

    test('opening tables reconstruct every active record in order', () {
      commit(prepare(one, _first, 'section-003'), second);
      final frozen = seed();
      final before = jsonEncode(frozen.data);
      final opening = StorySelection(frozen, 'target', 'select');
      final history = jsonDecode(opening.text.split('\n\n').last) as JsonMap;
      final current = projectCurrent(frozen.data);
      expect(history['identity_groups'], current['identity_groups']);
      expect(history['entities'], frozen.data['entities']);
      expect(history['sections'], [
        for (final section in frozen.sections)
          {'section_id': section['section_id'], 'title': section['title']},
      ]);
      final active = current['active_record_ids'] as List;
      expect(opening.activeCount, active.length);
      final tables = history['records'] as JsonMap;
      expect(tables.keys, storyCollections);
      for (final name in storyCollections) {
        final columns = (tables[name]['columns'] as List).cast<String>();
        final rows = (tables[name]['rows'] as List).cast<List>();
        expect(columns.take(2), ['id', 'learned_in_section_id']);
        expect(rows, isNotEmpty);
        expect(
          [
            for (final row in rows)
              {
                'id': row[0],
                'learned_in_section_id': row[1],
                'payload': JsonMap.fromIterables(columns.skip(2), row.skip(2)),
              },
          ],
          [
            for (final record in frozen.data['records'][name] as List)
              if (active.contains(record['id']))
                {
                  'id': record['id'],
                  'learned_in_section_id': record['learned_in_section_id'],
                  'payload': record['payload'],
                },
          ],
          reason: name,
        );
      }
      expect(jsonEncode(frozen.data), before);
    });

    test(
      'all attributes reuses selection, expands validation and binds apply',
      () {
        answer['core_entity_ids'] = [];
        file.writeAsStringSync(jsonEncode(answer));
        final expanded = [...chapter, '--attributes=all'];
        final exported = offline.runOffline(['export', ...expanded]);
        expect(exported['selection_id'], answer['selection_id']);
        expect(exported['selected_count'], 17);
        final text = File(exported['request']).readAsStringSync();
        for (final id in [
          'f000008',
          'f000009',
          'f000010',
          'f000011',
          'f000012',
        ]) {
          expect(text, contains(id));
        }
        expect(text, isNot(contains('f000018')));
        expect(text, isNot(contains('f000014')));
        final delta = File('${root.path}/chapter/answer.json')
          ..writeAsStringSync(jsonEncode(second));
        JsonMap run(List<String> options) =>
            offline.runOffline(['apply', ...options, '--answer=${delta.path}']);
        expect(() => run(chapter), throwsFormatException);
        // Expanding the attributes hides this edit in the chapter request,
        // but the answer that established the control still has to match.
        file.writeAsStringSync(
          jsonEncode({...answer, 'key_attribute_ids': []}),
        );
        expect(() => run(expanded), throwsFormatException);
        expect(two.exists, isFalse);
        file.writeAsStringSync(jsonEncode(answer));
        expect(run(expanded)['status'], 'committed');
        // The formerly hidden rank was eligible for supersede. It stays
        // superseded after continuing the experiment within the same volume.
        final next = prepare(two, v2, 'section-004');
        expect(next.visibleTargets, contains('f000011'));
        expect(next.visibleTargets, isNot(contains('f000008')));
        expect(next.visibleTargets, isNot(contains('f000014')));
      },
    );

    test('attributes requires a valid selection on a new volume', () {
      for (final args in [
        ['select', ...books, '--bundle=${root.path}/new', '--attributes=all'],
        ['export', ...chapter, '--attributes=other'],
        [
          'export',
          ...chapter.where((a) => !a.startsWith('--selection=')),
          '--attributes=all',
        ],
      ]) {
        expect(() => offline.runOffline(args), throwsFormatException);
      }
      file.writeAsStringSync(
        jsonEncode({
          ...answer,
          'key_attribute_ids': ['f000013'],
        }),
      );
      expect(
        () => offline.runOffline(['export', ...chapter, '--attributes=all']),
        throwsFormatException,
      );
      expect(two.exists, isFalse);
    });

    test('select once, reuse after retry and continue without the source', () {
      final request = File('$selection/request.txt').readAsStringSync();
      expect(request, contains('v1.section-002'));
      expect(request, contains('f000022'));
      for (final hidden in [
        'Book II',
        'Captain Ilse Varga',
        '"evidence"',
        'paragraph_id',
        'missing_story_sections',
      ]) {
        expect(request, isNot(contains(hidden)));
      }

      final exported = offline.runOffline(['export', ...chapter]);
      expect(exported['selected_count'], 15);
      final text = File(exported['request']).readAsStringSync();
      expect(text, contains('f000009')); // Automatically included for c001.
      expect(text, contains('f000017'));
      expect(text, isNot(contains('f000018')));
      expect(text, contains('f000022')); // Omitted but still open.
      final delta = File('${root.path}/chapter/answer.json')
        ..writeAsStringSync('{}');
      JsonMap run() =>
          offline.runOffline(['apply', ...chapter, '--answer=${delta.path}']);
      expect(run, throwsFormatException);
      expect(two.root.existsSync(), isFalse);
      delta.writeAsStringSync(jsonEncode(second));
      file.writeAsStringSync(jsonEncode({...answer, 'key_event_ids': []}));
      expect(run, throwsFormatException);
      expect(two.root.existsSync(), isFalse);
      file.writeAsStringSync(jsonEncode(answer));
      expect(run()['status'], 'committed');
      Directory(selection).deleteSync(recursive: true);
      one.root.deleteSync(recursive: true);
      final status = offline.runOffline([
        'status',
        '--store=${two.root.path}',
        '--epub=$v2',
      ]);
      expect(status['selection_id'], answer['selection_id']);
      expect(status['selected_count'], 15);
      final next = prepare(two, v2, 'section-004');
      final seed = next.state.seed!;
      expect(seed.selectedRecordIds, hasLength(15));
      expect(iterRecords(seed.data), hasLength(22));
      final prior = seed.forPrompt(next.state.model);
      final ids = iterRecords(prior).map((r) => r.$3['id']);
      expect(ids, containsAll(['f000007', 'f000017', 'f000022', 'f000023']));
      for (final hidden in ['f000008', 'f000018', 'f000021']) {
        expect(ids, isNot(contains(hidden)));
      }
      final before = offline.runOffline([
        'inspect',
        '--store=${two.root.path}',
        '--at=v1.section-002',
        '--entity=c003',
      ]);
      expect(
        (before['records'] as List).map((r) => r['id']),
        contains('f000011'),
      );

      // The third selection can recover a previously omitted event, but no
      // longer sees the superseded rank or the answered question.
      final third = offline.runOffline([
        'select',
        '--previous=${two.root.path}',
        '--previous-epub=$v2',
        '--epub=$v3',
        '--store=${three.root.path}',
        '--bundle=${root.path}/third',
      ]);
      final candidates = File(third['request']).readAsStringSync();
      expect(candidates, contains('f000018'));
      expect(candidates, contains('v2.section-003'));
      expect(candidates, isNot(contains('f000008')));
      expect(candidates, isNot(contains('f000021')));
      expect(candidates, contains('f000022'));
      File('${root.path}/third/answer.json').writeAsStringSync(
        jsonEncode({
          ...answer,
          'selection_id': third['selection_id'],
          'key_relationship_ids': [],
          'key_event_ids': ['f000018'],
        }),
      );
      expect(
        () => offline.runOffline([
          'export',
          '--previous=${two.root.path}',
          '--previous-epub=$v2',
          '--epub=$v3',
          '--store=${three.root.path}',
          '--section=section-002',
          '--selection=${root.path}/third',
          '--bundle=${root.path}/third-chapter',
        ]),
        throwsFormatException,
      );
    });

    test('an unlisted question can be resolved and stays resolved', () {
      final opening = StorySelection(seed(), 'target', 'select');
      final selected = opening.apply({
        ...answer,
        'selection_id': opening.id,
        'key_uncertainty_ids': [],
      });
      expect(selected.selectedRecordIds, containsAll(['f000021', 'f000022']));
      commit(prepare(two, v2, 'section-003', selected), second);
      final next = prepare(two, v2, 'section-004');
      final active = selected.forPrompt(
        next.state.model,
      )['current']['active_record_ids'];
      expect(active, isNot(contains('f000021')));
      expect(active, contains('f000022'));

      final third = StorySelection(
        freezePreviousVolume(two, offline.openBook(v2)),
        'third',
        'select',
      );
      final again = third.apply({
        for (final key in answer.keys)
          key: key == 'selection_id' ? third.id : [],
      });
      expect(again.selectedRecordIds, isNot(contains('f000021')));
      expect(again.selectedRecordIds, contains('f000022'));
    });

    test('clues for a group, person and place need no core entities', () {
      final opening = StorySelection(
        seed(),
        'target',
        File('assets/story_update/$selectionPromptName').readAsStringSync(),
      );
      final selected = opening.apply({
        'selection_id': opening.id,
        'core_entity_ids': [],
        'key_attribute_ids': ['f000009'], // Ilse's affiliation names the Watch.
        'key_relationship_ids': ['f000014'], // Tomas is Ilse's brother.
        'key_event_ids': ['f000017'], // Ilse's watch at Greyford.
        'key_uncertainty_ids': [],
      });
      final start = prepare(two, v2, 'section-002', selected);
      final prior = selected.forPrompt(start.state.model);
      final clues = {
        for (final (name, _, record) in iterRecords(prior))
          if (const {'attributes', 'relationships', 'events'}.contains(name))
            record['id']: record['payload'],
      };
      expect(clues.keys, ['f000009', 'f000014', 'f000017']);
      expect(clues['f000009']['value'], 'Harbor Watch');
      expect(clues['f000014']['source_id'], 'c003');
      expect(clues['f000017']['location_id'], 'l001');
    });

    test('reject malformed, invented, mistyped or foreign selections', () {
      for (final invalid in [
        null,
        {},
        {...answer, 'notes': 'made up'},
        {...answer, 'selection_id': 'foreign'},
        {
          ...answer,
          'core_entity_ids': ['c999'],
        },
        {
          ...answer,
          'key_attribute_ids': ['f000001'],
        },
        {
          ...answer,
          'key_event_ids': ['f000021'],
        },
        {
          ...answer,
          'key_relationship_ids': ['f999999'],
        },
        {
          ...answer,
          'key_uncertainty_ids': [1],
        },
        {
          ...answer,
          'key_uncertainty_ids': ['f000017'],
        },
      ]) {
        file.writeAsStringSync(jsonEncode(invalid));
        expect(
          () => offline.runOffline(['export', ...chapter]),
          throwsFormatException,
        );
        expect(two.root.existsSync(), isFalse);
      }
    });

    test('selection is bound to its exact history, target and request', () {
      final manifest = File('$selection/manifest.json');
      final original = manifest.readAsStringSync();
      final metadata = jsonDecode(original) as JsonMap;
      expect(metadata['version'], 2);
      manifest.writeAsBytesSync(storyJsonBytes({...metadata, 'version': 1}));
      expect(
        () => offline.runOffline(['export', ...chapter]),
        throwsFormatException,
      );
      manifest.writeAsStringSync(original);
      expect(
        () => offline.runOffline([
          'export',
          ...chapter.map((arg) => arg == '--epub=$v2' ? '--epub=$v3' : arg),
        ]),
        throwsFormatException,
      );
      final request = File('$selection/request.txt');
      final text = request.readAsStringSync();
      request.writeAsStringSync('$text ');
      expect(
        () => offline.runOffline(['export', ...chapter]),
        throwsFormatException,
      );
      request.writeAsStringSync(text);
      commit(prepare(one, _first, 'section-003'), second);
      expect(
        () => offline.runOffline(['export', ...chapter]),
        throwsFormatException,
      );
      expect(two.root.existsSync(), isFalse);
    });

    test('hidden active records cannot be changed by guessing their IDs', () {
      file.writeAsStringSync(
        jsonEncode({
          for (final key in answer.keys)
            key: key == 'selection_id' ? answer[key] : [],
        }),
      );
      final result = offline.runOffline(['export', ...chapter]);
      expect(result['selected_count'], 9); // Names, aliases and open questions.
      final request = File(result['request']).readAsStringSync();
      expect(request, contains('f000021'));
      expect(request, contains('f000022'));
      final delta = File('${root.path}/chapter/answer.json')
        ..writeAsStringSync(jsonEncode(second));
      final failed = offline.runOffline([
        'apply',
        ...chapter,
        '--answer=${delta.path}',
      ], captureErrors: true);
      expect(failed['ok'], isFalse);
      expect(
        (failed['issues'] as List).map((i) => i['code']),
        contains('target_not_in_prompt'),
      );
      expect(two.root.existsSync(), isFalse);
    });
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
