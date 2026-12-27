import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_update/story_api_client.dart';
import 'package:loremark/story_update/story_book.dart';
import 'package:loremark/story_update/story_merge.dart';
import 'package:loremark/story_update/story_seed.dart';
import 'package:loremark/story_update/story_store.dart';
import 'package:loremark/story_update/story_updater.dart';

import '../../tool/story_update/offline.dart';
import 'golden.dart';

const _book = '$goldenDir/story.epub';

String _message(PreparedStoryUpdate update, int index) =>
    jsonDecode(update.body)['input'][index]['content'] as String;

/// Check the actual serialized data against the uncompressed, visible history.
void _checkHistory(PreparedStoryUpdate update) {
  final state = update.state;
  final visible = state.seed?.forPrompt(state.model) ?? state.model;
  final original = buildUpdateContext(
    visible,
    update.chapter,
    sectionOrder: update.sectionOrder,
  );
  final text = _message(update, 1);
  final prior = jsonDecode(text.split('\n')[1]) as JsonMap;
  final tables = prior.remove('records') as JsonMap;
  final expected = original['PRIOR_STORY_MODEL'] as JsonMap;
  final records = expected.remove('records') as JsonMap;
  expected['transitions'] = [
    for (final t in (expected['transitions'] as List).cast<JsonMap>())
      Map.of(t)..remove('evidence'),
  ];
  expect(prior, expected);
  expect(tables.keys, unorderedEquals(storyCollections));
  for (final name in storyCollections) {
    final table = tables[name] as JsonMap;
    final columns = (table['columns'] as List).cast<String>();
    expect(columns, isNot(contains('evidence')));
    final rows = table['rows'] as List;
    final items = (records[name] as List).cast<JsonMap>();
    expect(rows, hasLength(items.length));
    for (final (i, item) in items.indexed) {
      final cells = Map<String, dynamic>.fromIterables(
        columns,
        rows[i] as List,
      );
      expect(cells, {
        'id': item['id'],
        'learned_in_section_id': item['learned_in_section_id'],
        ...item['payload'] as JsonMap,
        if (item.containsKey('introduced_revision') ||
            columns.contains('introduced_revision'))
          'introduced_revision': item['introduced_revision'],
      });
    }
  }
  expect(
    text.split('\n').skip(2),
    serializeUpdateContext(original).split('\n').skip(2),
  );
  if (state.seed?.selectedRecordIds != null) {
    expect(
      update.visibleTargets,
      unorderedEquals(prior['current']['active_record_ids']),
    );
  }
}

void main() {
  final golden = readValidationGolden();
  final first = golden['first']['candidate'] as JsonMap;
  final second =
      (golden['cases'] as List).firstWhere(
            (item) => item['name'] == 'clean',
          )['candidate']
          as JsonMap;
  late Directory temp;
  late StoryStore store;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('offline-chapter-');
    store = StoryStore(Directory('${temp.path}/one'));
  });
  tearDown(() => temp.deleteSync(recursive: true));

  PreparedStoryUpdate prepare(
    String section, {
    String epub = _book,
    StorySeed? seed,
  }) => prepareStoryUpdate(
    offlineRequest(epub, store.root.path, section),
    offline: true,
    previous: seed,
  )!;

  void commit(PreparedStoryUpdate update, JsonMap delta) {
    final prompt = _message(update, 0);
    expect(prompt, contains('review every visible active uncertainty'));
    expect(prompt, contains('emit a resolve transition'));
    expect(prompt, contains('Leave it open if the evidence is partial'));
    final outcome = finishStoryUpdate(
      update,
      StoryCallResult('completed')..candidate = delta,
    );
    expect(outcome.committed, isTrue, reason: '${outcome.issues}');
    final file = File(
      '${update.request.storePath}/provenance/${update.runId}/commit.json',
    );
    final data = jsonDecode(file.readAsStringSync()) as JsonMap;
    final suffix = update.state.seed == null ? '' : '+series-v1';
    expect(data['prompt_source'], 'builtin:$offlineUpdatePromptName$suffix');
    expect(
      data['hashes']['prompt_sha256'],
      sha256OfBytes(utf8.encode(_message(update, 0))),
    );
  }

  test(
    'offline state changes follow the validator’s subject and time rules',
    () {
      commit(prepare('section-002'), first);
      final update = prepare('section-003');
      final prompt = _message(update, 0);
      expect(prompt, contains('durable trait or consequential ongoing state'));
      expect(prompt, contains('lasting features of appearance'));
      expect(prompt, contains('injuries that limit later action'));
      expect(prompt, contains('one-off battle damage'));
      expect(prompt, contains('posts, length of service, ranks and goals'));
      expect(prompt, contains('Concurrent roles'));
      expect(prompt, contains('corrects the account of the same occurrence'));
      expect(prompt, contains('reuse the exact entity_id and label'));
      expect(prompt, contains('all members of current.identity_groups'));
      expect(prompt, contains('retract believes_alive and add believes_dead'));
      expect(prompt, contains('Attributes have no temporal_context field'));
      commit(update, second);
      final model = store.load().model;
      final active = model['current']['active_record_ids'] as List;
      final relationships = (model['records']['relationships'] as List)
          .where((item) => active.contains(item['id']))
          .map((item) => item['payload']['label']);
      expect(
        relationships,
        containsAll(['relationship_status', 'allied_with', 'rivals_with']),
      );
      expect(relationships, isNot(contains('opposes')));
      expect(active, isNot(contains('f000008')));
    },
  );

  test(
    'standalone history includes inactive rows and all local transitions',
    () {
      final start = prepare('section-002');
      _checkHistory(start);
      expect(_message(start, 0), contains('columns and rows'));
      expect(_message(start, 0), contains('omits evidence'));
      expect(_message(start, 0), isNot(contains("prior record's quote")));
      commit(start, first);
      commit(prepare('section-003'), second);
      final end = prepare('section-005');
      _checkHistory(end);
      expect(end.state.model['transitions'], hasLength(4));
      for (final (_, _, record) in iterRecords(end.state.model)) {
        expect(record['evidence'], isNotEmpty);
      }
      for (final transition in end.state.model['transitions'] as List) {
        expect(transition['evidence'], isNotEmpty);
      }
      expect(end.state.model['current']['resolved_uncertainty_ids'], [
        'f000021',
      ]);
      final online = prepareStoryUpdate(end.request)!;
      final prior = jsonDecode(_message(online, 1).split('\n')[1]) as JsonMap;
      expect(prior['records'], end.state.model['records']);
      expect(prior['transitions'], end.state.model['transitions']);
    },
  );

  test(
    'offline deltas still require current evidence for records and changes',
    () {
      commit(prepare('section-002'), first);
      final update = prepare('section-003');
      final bad = jsonDecode(jsonEncode(second)) as JsonMap;
      final record = (bad['new_records']['attributes'] as List).first;
      final change = (bad['transitions'] as List).first;
      for (final item in [record, change]) {
        item['evidence'][0]['section_id'] = 'section-002';
      }
      final outcome = finishStoryUpdate(
        update,
        StoryCallResult('completed')..candidate = bad,
      );
      expect(outcome.status, 'validation_failed');
      expect(
        outcome.issues.where(
          (issue) => issue.code == 'evidence_outside_section',
        ),
        hasLength(2),
      );
      expect(store.load().latestSha256, update.state.latestSha256);
    },
  );

  test('answered and open questions about the same person stay distinct', () {
    commit(prepare('section-002'), first);
    final update = prepare('section-003');
    final prompt = _message(update, 0);
    expect(prompt, contains('Split independently answerable questions'));
    expect(prompt, contains('direct narration, reports and inference'));
    expect(prompt, contains('keep the original open until every part'));
    expect(prompt, contains('Match the certainty of the answer'));
    commit(update, second);
    final end = prepare('section-005');
    final prior = jsonDecode(_message(end, 1).split('\n')[1]) as JsonMap;
    final active = prior['current']['active_record_ids'] as List;
    expect(active, isNot(contains('f000021')));
    expect(active, contains('f000022'));
    final answer = (prior['transitions'] as List).singleWhere(
      (item) => item['action'] == 'resolve',
    );
    expect(answer['target_record_id'], 'f000021');
    expect(answer['resolution'], 'The Grey Fox is Petr Lask.');
  });

  test(
    'selected history and new rows share tables without exposing hidden IDs',
    () {
      commit(prepare('section-002'), first);
      final seed = freezePreviousVolume(
        store,
        openBook(_book),
        select: (model) => {
          for (final (_, _, item) in iterRecords(model))
            if (item['id'] != 'f000022') item['id'] as String,
        },
      );
      final archive = ZipDecoder().decodeBytes(File(_book).readAsBytesSync())
        ..addFile(ArchiveFile.string('volume.txt', 'II'));
      final sequel = File('${temp.path}/two.epub')
        ..writeAsBytesSync(ZipEncoder().encodeBytes(archive));
      store = StoryStore(Directory('${temp.path}/two'));
      final opening = prepare('section-003', epub: sequel.path, seed: seed);
      _checkHistory(opening);
      expect(_message(opening, 1), isNot(contains('f000022')));
      commit(opening, second);
      final end = prepare('section-005', epub: sequel.path);
      _checkHistory(end);
      expect(end.visibleTargets, isNot(contains('f000008')));
      expect(end.visibleTargets, contains('f000023'));
    },
  );
}
