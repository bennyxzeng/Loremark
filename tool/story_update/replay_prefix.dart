import 'dart:convert';
import 'dart:io';

import 'package:loremark/story_update/story_api_client.dart';
import 'package:loremark/story_update/story_book.dart';
import 'package:loremark/story_update/story_store.dart';
import 'package:loremark/story_update/story_merge.dart';
import 'package:loremark/story_update/story_updater.dart';
import 'package:loremark/story_update/story_validation.dart';

import 'offline.dart' show offlineRequest;

/// Reuse the first N validated deltas of an omnibus on an identical first
/// volume. Replay in order so the new snapshots, provenance and inputs agree.
void main(List<String> args) {
  if (args.length < 4) {
    stderr.writeln(
      'replay_prefix.dart OMNIBUS_STORE FIRST.epub NEW_STORE SECTION [SECTION ...]',
    );
    exitCode = 1;
    return;
  }
  try {
    replayPrefix(
      Directory(args[0]),
      args[1],
      Directory(args[2]),
      args.skip(3).toList(),
    );
  } on Object catch (error) {
    stderr.writeln('Replay failed: $error');
    exitCode = 1;
  }
}

void replayPrefix(
  Directory source,
  String epub,
  Directory target,
  List<String> ids,
) {
  final state = StoryStore(source).load();
  final sections = (state.model['processed_sections'] as List).cast<JsonMap>();
  if (ids.isEmpty || ids.length > sections.length) {
    throw const FormatException('Invalid prefix length.');
  }
  JsonMap read(String path) =>
      jsonDecode(File('${source.path}/$path').readAsStringSync()) as JsonMap;
  final revisions = <JsonMap>[];
  var snapshot = state.model;
  while (true) {
    final revision = snapshot['revision'] as JsonMap;
    revisions.insert(0, revision);
    if (revision['parent_snapshot_path'] == null) break;
    snapshot = read(revision['parent_snapshot_path'] as String);
  }
  StoryStore(target).ensureNew();
  target.parent.createSync(recursive: true);
  final staging = target.parent.createTempSync('.replay-');
  try {
    final mapped = <String, String>{};
    for (final (i, id) in ids.indexed) {
      final old = sections[i];
      final oldId = old['section_id'] as String;
      mapped[oldId] = id;
      final prepared = prepareStoryUpdate(
        offlineRequest(
          epub,
          staging.path,
          id,
          checkQuotes: old['quotes_checked'] != false,
        ),
        offline: true,
      )!;
      if (old['text_sha256'] != prepared.chapter['text_sha256'] ||
          !jsonEquals(
            state.inputs[oldId]!['paragraphs'],
            prepared.chapter['paragraphs'],
          )) {
        throw FormatException('Paragraphs do not match for $oldId and $id.');
      }
      final run = revisions[i]['source_run_id'];
      final delta = read('provenance/$run/delta.json');
      for (final group in [
        ...(delta['new_records'] as JsonMap).values,
        delta['transitions'],
      ]) {
        for (final item in (group as List).cast<JsonMap>()) {
          for (final e in (item['evidence'] as List).cast<JsonMap>()) {
            if (e['section_id'] != oldId) {
              throw const FormatException('Wrong evidence section');
            }
            e['section_id'] = id;
          }
        }
      }
      final call = StoryCallResult('completed')..candidate = delta;
      final result = finishStoryUpdate(prepared, call);
      if (!result.committed) {
        throw FormatException(
          '${result.status}: ${result.message} ${result.issues.take(5)}',
        );
      }
      final model = StoryStore(staging).load().model;
      final original = read(snapshotRelpath(revisions[i]));
      for (final item in [
        for (final (_, _, record) in iterRecords(original)) record,
        ...(original['transitions'] as List).cast<JsonMap>(),
      ]) {
        item['learned_in_section_id'] = mapped[item['learned_in_section_id']];
        for (final e in (item['evidence'] as List).cast<JsonMap>()) {
          e['section_id'] = mapped[e['section_id']];
        }
      }
      for (final key in ['current', 'entities', 'records', 'transitions']) {
        if (!jsonEquals(model[key], original[key])) {
          throw FormatException('Replayed $key differ from the source at $id.');
        }
      }
    }
    StoryStore(target).ensureNew();
    staging.renameSync(target.path);
    stdout.writeln('Replayed ${ids.length} sections into ${target.path}.');
  } finally {
    if (staging.existsSync()) staging.deleteSync(recursive: true);
  }
}
