import 'dart:convert';
import 'dart:io';

import 'package:loremark/story_v4/briefing_store.dart';
import 'package:loremark/story_v4/chapter_memory.dart';
import 'package:loremark/story_v4/era_timeline.dart';
import 'package:loremark/story_v4/series_files.dart';
import 'package:loremark/story_v4/series_merge.dart';
import 'package:loremark/story_v4/series_model.dart';
import 'package:loremark/story_v4/series_snapshot.dart';
import 'package:loremark/story_v4/story_matching.dart';

const _usage = '''
dart tool/story_v4/timeline.dart build --input=CHAPTERS.json --out=ARCHIVE.json
dart tool/story_v4/timeline.dart inspect --input=ARCHIVE.json [--at=v1.section-002:p0002] [--entity=c001] [--history] [--memory=HANDOFFS.json]
dart tool/story_v4/timeline.dart replay --input=ARCHIVE.json [--memory=HANDOFFS.json]
dart tool/story_v4/timeline.dart rebuild --input=ARCHIVE.json --out=NEW.json [--memory=HANDOFFS.json]
''';

void main(List<String> args) {
  if (args.isEmpty || args.first == '--help') {
    stdout.write(_usage);
    return;
  }
  try {
    stdout.writeln(
      const JsonEncoder.withIndent('  ').convert(runTimeline(args)),
    );
  } on TimelineReview catch (e) {
    stdout.writeln(jsonEncode({'ok': false, 'review': e.issues}));
    exitCode = 2;
  } on Object catch (e) {
    stderr.writeln(jsonEncode({'ok': false, 'error': e.toString()}));
    exitCode = 1;
  }
}

List<Json> _build(List<Json> chapters, {bool replay = false}) {
  final log = <Json>[];
  for (final chapter in chapters) {
    final id = chapter['section_id'] as String;
    final keep = chapter['keep_open'] ?? [];
    if ((chapter.containsKey('review_version') &&
            !const {
              1,
              2,
              3,
              currentReviewVersion,
            }.contains(chapter['review_version'])) ||
        keep is! List ||
        keep.toSet().length != keep.length ||
        chapter.keys.any(
          (k) => !const {
            'section_id',
            'paragraphs',
            'draft',
            'keep_open',
            'scene_links',
            'distinct_pairs',
            'review_version',
            'dropped_tags',
          }.contains(k),
        )) {
      throw FormatException('Invalid timeline input at $id');
    }
    try {
      final merged = mergeTimelineChapter(
        sections: log,
        sectionId: id,
        paragraphs: Map<String, String>.from(chapter['paragraphs']),
        draft: chapter['draft'],
        keepOpen: keep.cast<String>().toSet(),
        reviewVersion: chapter['review_version'] ?? 0,
        replay: replay,
        droppedTags: stringsOf(
          chapter['dropped_tags'] ?? [],
          'dropped_tags',
        ).toSet(),
        distinctPairs: chapter.containsKey('distinct_pairs')
            ? rowsOf(chapter, 'distinct_pairs')
            : const [],
        sceneLinks: chapter.containsKey('scene_links')
            ? rowsOf(chapter, 'scene_links')
            : const [],
      );
      log.add(merged.section);
    } on TimelineReview catch (e) {
      throw TimelineReview([
        for (final issue in e.issues) {'section_id': id, ...issue},
      ]);
    }
  }
  return log;
}

/// The archive includes the hand-authored chapters for deterministic replay.
Json runTimeline(List<String> args) {
  final command = args.first;
  final allowed = switch (command) {
    'build' => {'input', 'out'},
    'inspect' => {'input', 'at', 'entity', 'history', 'memory'},
    'replay' => {'input', 'memory'},
    'rebuild' => {'input', 'memory', 'out'},
    _ => throw const FormatException(_usage),
  };
  final options = <String, String>{};
  for (final arg in args.skip(1)) {
    final m = RegExp(r'^--([a-z]+)(?:=(.+))?$').firstMatch(arg);
    if (m == null ||
        !allowed.contains(m[1]) ||
        options.containsKey(m[1]) ||
        (m[1] == 'history') != (m[2] == null)) {
      throw FormatException('Unexpected argument $arg\n$_usage');
    }
    options[m[1]!] = m[2] ?? 'true';
  }
  String need(String key) =>
      options[key] ?? (throw FormatException('Missing --$key'));
  final file = readObject(File(need('input')));
  if (file['schema_version'] != timelineVersion) {
    throw const FormatException('Expected a V4 timeline');
  }
  final chapters = rowsOf(file, 'chapters');
  if (chapters.isEmpty) throw const FormatException('Empty timeline');
  if (command == 'build') {
    if (file.length != 2) {
      throw const FormatException('Expected only schema_version and chapters');
    }
    final log = _build(chapters);
    final archive = {
      ...file,
      'sections': log,
      'snapshot_sha256': jsonHash(seriesSnapshot(log)),
    };
    writeArchive(File(need('out')), {...archive, 'sha256': jsonHash(archive)});
    return {'ok': true, 'sections': log.length, 'archive': need('out')};
  }
  final log = checkedSections(file);
  final memoryFile = options.containsKey('memory')
      ? readObject(File(need('memory')))
      : null;
  if (command == 'replay' || command == 'rebuild') {
    final (:report, :rebuilt) = replayTimeline(file, log, memoryFile);
    if (command == 'rebuild') {
      final output = <String, dynamic>{
        'schema_version': timelineVersion,
        'chapters': chapters,
        'sections': rebuilt,
        'snapshot_sha256': jsonHash(seriesSnapshot(rebuilt)),
      };
      writeArchive(File(need('out')), {...output, 'sha256': jsonHash(output)});
      report['archive'] = need('out');
    }
    return report;
  }
  final at = options['at'] ?? log.last['section_id'] as String;
  final parts = at.split(':');
  final id = parts.first;
  final chapter = chapters.where((c) => c['section_id'] == id).firstOrNull;
  if (chapter == null ||
      parts.length > 2 ||
      (parts.length == 2 && !chapter['paragraphs'].containsKey(parts.last))) {
    throw FormatException('Unknown reading position $at');
  }
  final view = seriesSnapshot(
    log,
    sectionId: id,
    paragraphId: parts.length == 2 ? parts.last : null,
  );
  final entity = options['entity'];
  final result = entity == null ? view : timelineCard(view, entity);
  if (memoryFile != null) {
    final handoffs = checkedHandoffs(memoryFile, file, log);
    final memory = memoryAt(
      view,
      log,
      handoffs,
      id,
      parts.length == 2 ? parts.last : null,
    );
    final index = StoryIndex(view);
    if (entity == null) result['effective_briefing'] = memory.effective;
    result['key_experiences'] = [
      for (final group in memory.experiences.entries)
        if (entity == null || group.key == index.canonical(entity))
          for (final pointer in group.value.values)
            {
              ...pointer,
              if (entity != null)
                'visible_from': experienceStart(
                  index,
                  entity,
                  pointer['entity_id'],
                  index.history[pointer['record_id']]!,
                  pointer['tagged_at'] ?? pointer['visible_from'],
                ),
              'record':
                  index.records[pointer['record_id']] ??
                  index.history[pointer['record_id']],
            },
    ];
  }
  if (!options.containsKey('history')) result.remove('history');
  return {
    'ok': true,
    'at': at,
    if (entity == null)
      ...result
    else ...{
      'era_id': view['era_id'],
      'eras': view['eras'],
      'card': result,
    },
  };
}

/// Re-merge the exact same in-memory prefix used by the read-only report.
({Json report, List<Json> rebuilt}) replayTimeline(
  Json file,
  List<Json> log,
  Json? memoryFile,
) {
  final rebuilt = _build(rowsOf(file, 'chapters'), replay: true);
  if (jsonEncode(log) != jsonEncode(rebuilt) ||
      file['snapshot_sha256'] != jsonHash(seriesSnapshot(rebuilt))) {
    throw const FormatException('Timeline replay mismatch');
  }
  final report = <String, dynamic>{
    'ok': true,
    'replayed_sections': rebuilt.length,
    if (memoryFile != null)
      'replayed_handoffs': checkedHandoffs(
        memoryFile,
        file,
        rebuilt,
        replay: true,
      ).length,
  };
  return (report: report, rebuilt: rebuilt);
}
