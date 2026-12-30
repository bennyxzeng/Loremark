import 'dart:convert';
import 'dart:io';

import 'package:loremark/story_v4/answer_schema.dart';
import 'package:loremark/story_v4/briefing_store.dart';
import 'package:loremark/story_v4/briefing_validation.dart';
import 'package:loremark/story_v4/chapter_audit.dart';
import 'package:loremark/story_v4/chapter_memory.dart';
import 'package:loremark/story_v4/chapter_request.dart';
import 'package:loremark/story_v4/compact_codec.dart';
import 'package:loremark/story_v4/context_retriever.dart';
import 'package:loremark/story_v4/cost.dart';
import 'package:loremark/story_v4/era_timeline.dart';
import 'package:loremark/story_v4/request_window.dart';
import 'package:loremark/story_v4/series_files.dart';
import 'package:loremark/story_v4/series_model.dart';
import 'package:loremark/story_v4/series_snapshot.dart';
import 'package:loremark/story_v4/series_validation.dart';
import 'package:loremark/story_v4/story_matching.dart';

import 'timeline.dart' show replayTimeline;

part 'chapter_work.dart';
part 'volume_report.dart';

const _usage = '''
dart tool/story_v4/series_bundle.dart volume-report --archive=END.json --memory=HANDOFFS.json
  --volume=v1 --work=RUN [--briefing-dir=RUN/briefing] [--next-chapter=NEXT.json]
dart tool/story_v4/series_bundle.dart advance --out=DIR --chapter=NEXT.json --save=NEW.json
  [--archive=ARCHIVE.json] [--memory=HANDOFFS.json] [--soft-bytes=N] [--max-request-bytes=N]
  [--answer=DRAFT.json | --review=REVIEW.json] [--stage-sha256=HASH] [--pause-on-large-gap]
dart tool/story_v4/series_bundle.dart export|check --out=DIR
  (--archive=ARCHIVE.json --section=v2.section-001 | [--archive=ARCHIVE.json] --chapter=NEXT.json)
  [--memory=HANDOFFS.json] [--soft-bytes=45000] [--max-request-bytes=N]
  [--answer=DRAFT.json (check only)]
dart tool/story_v4/series_bundle.dart export-briefing|prepare-briefing|commit-briefing
  --archive=ARCHIVE.json --volume=v1 --out=DIR [--memory=PREVIOUS.json]
  [--backfill=f000001,f000002] [--answer=ANSWER.json --save=NEW.json (commit only)]
All stages: [--provider=NAME --model=ID --window-profiles=FILE] [--window-tokens=N --tokens-per-byte=0.60 --buffer-percent=15]
  [--draft-reserve=32000 --review-reserve=12000 --briefing-reserve=16000 --max-request-bytes=N]
  [--usage=COUNTS.json when submitting a draft, review or briefing]
''';

RequestWindow _window(Map<String, String> options) {
  const defaults = RequestWindow();
  if (options['window-profiles'] case final String path) {
    final profiles = _object(File(path).readAsBytesSync());
    final provider = profiles[options['provider']];
    final profile = provider is Json ? provider[options['model']] : null;
    if (profile is! Json || profile['window-tokens'] is! int) {
      throw const FormatException(
        'No usable window for the selected provider/model',
      );
    }
    checkFields(profile, [
      'window-tokens',
      'tokens-per-byte',
      'buffer-percent',
      'draft-reserve',
      'review-reserve',
      'briefing-reserve',
      'max-request-bytes',
    ]);
    final merged = {...options};
    for (final e in profile.entries) {
      require(
        e.value is num && !options.containsKey(e.key),
        'Invalid or duplicate window setting ${e.key}',
      );
      merged[e.key] = e.value.toString();
    }
    options = merged;
  }
  int number(String key, int fallback) =>
      options[key] == null ? fallback : int.parse(options[key]!);
  return RequestWindow(
    provider: options['provider'],
    model: options['model'],
    tokens: number('window-tokens', defaults.tokens),
    draftReserve: number('draft-reserve', defaults.draftReserve),
    reviewReserve: number('review-reserve', defaults.reviewReserve),
    briefingReserve: number('briefing-reserve', defaults.briefingReserve),
    tokensPerByte: options['tokens-per-byte'] == null
        ? defaults.tokensPerByte
        : double.parse(options['tokens-per-byte']!),
    bufferPercent: number('buffer-percent', defaults.bufferPercent),
    maxBytes: options['max-request-bytes'] == null
        ? null
        : int.parse(options['max-request-bytes']!),
  );
}

void main(List<String> args) {
  if (args.isEmpty || args.first == '--help') {
    stdout.write(_usage);
    return;
  }
  try {
    final result = runBundle(args);
    stdout.writeln(jsonEncode(result));
    if (result['ok'] == false) exitCode = 1;
  } on TimelineReview catch (e) {
    stdout.writeln(jsonEncode({'ok': false, 'review': e.issues}));
    exitCode = 2;
  } on Object catch (e) {
    stderr.writeln(jsonEncode({'ok': false, 'error': e.toString()}));
    exitCode = 1;
  }
}

Json runBundle(List<String> args) {
  final advance = args.first == 'advance';
  final check = args.first == 'check';
  final commit = args.first == 'commit-briefing';
  final prepare = args.first == 'prepare-briefing';
  final briefing = commit || prepare || args.first == 'export-briefing';
  final report = args.first == 'volume-report';
  require(
    advance || check || args.first == 'export' || briefing || report,
    _usage,
  );
  final options = <String, String>{};
  for (final arg in args.skip(1)) {
    if (advance &&
        arg == '--pause-on-large-gap' &&
        !options.containsKey('pause-on-large-gap')) {
      options['pause-on-large-gap'] = 'true';
      continue;
    }
    final m = RegExp(r'^--([a-z0-9-]+)=(.+)$').firstMatch(arg);
    if (m == null ||
        !{
          'archive',
          'memory',
          if (!report) 'out',
          'provider',
          'model',
          'window-profiles',
          'window-tokens',
          'tokens-per-byte',
          'buffer-percent',
          'draft-reserve',
          'review-reserve',
          'briefing-reserve',
          'max-request-bytes',
          if (report) ...[
            'volume',
            'work',
            'briefing-dir',
            'next-chapter',
            'soft-bytes',
          ] else if (briefing) ...[
            'volume',
            'backfill',
          ] else ...[
            if (!advance) 'section',
            'chapter',
            'soft-bytes',
          ],
          if (check || commit || advance) 'answer',
          if (commit || advance) 'save',
          if (commit || advance) 'usage',
          if (advance || commit) 'stage-sha256',
          if (advance) 'review',
        }.contains(m[1]) ||
        options.containsKey(m[1])) {
      throw FormatException('Invalid argument $arg\n$_usage');
    }
    options[m[1]!] = m[2]!;
  }
  String need(String key) =>
      options[key] ?? (throw FormatException('Missing --$key'));
  if (report) {
    return _volumeReport(
      options,
      need('archive'),
      need('memory'),
      need('volume'),
      need('work'),
    );
  }
  final dir = Directory(need('out'));
  if (advance) {
    final save = File(need('save'));
    return withFileLock(
      File(dir.path),
      () => withFileLock(save, () => _advance(options, dir, save)),
    );
  }
  if (briefing) {
    final volume = need('volume');
    final archive = File(need('archive'));
    final save = commit ? File(need('save')) : null;
    final raw = commit ? File(need('answer')).readAsBytesSync() : null;
    try {
      final timeline = readObject(archive);
      final sections = checkedSections(timeline);
      final earlier = options.containsKey('memory')
          ? checkedHandoffs(
              readObject(File(need('memory'))),
              timeline,
              sections,
            )
          : <Json>[];
      final plan = HandoffPlan(
        archive: timeline,
        sections: sections,
        volume: volume,
        earlier: earlier,
        backfill: options['backfill']?.split(',') ?? [],
      );
      final window = _window(options)
          .check('briefing', byteCount(plan.request.request));
      final stage = _Stage(dir, plan.request.request, {
        ...plan.manifest,
        'window': window,
      }, briefingSchema);
      final files = {
        'request.txt': stage.request,
        'schema.json': jsonEncode(briefingSchema),
        'manifest.json': jsonEncode(stage.manifest),
      };
      if (raw == null) {
        if (prepare && dir.existsSync()) {
          _verifyBundle(dir, files);
        } else {
          _writeBundle(dir, files);
        }
        return {
          'ok': true,
          'out': dir.path,
          'coverage': plan.request.coverage,
          'window': window,
          'request_bytes': byteCount(plan.request.request),
          if (prepare) ...{
            ...stage.pending,
            'next': 'briefing',
            'section_id': plan.request.sectionId,
            'briefing_window': window,
            'section_bytes': 0,
            'background_bytes': byteCount(stage.request),
          },
        };
      }
      _verifyBundle(dir, files);
      final pin = options['stage-sha256'];
      require(pin == null || pin == stage.hash, 'Stale briefing stage');
      final answer = _object(raw);
      final memory = plan.commit(answer);
      final cost = _usageFor(
        options['usage'],
        raw,
        stage: stage.hash,
      )?.observed(background: byteCount(plan.request.request));
      final receipt = {
        'section_id': plan.request.sectionId,
        if (pin != null) 'stage_sha256': stage.hash,
        'answer_sha256': bytesHash(raw),
        'request_sha256': bytesHash(utf8.encode(plan.request.request)),
        'manifest_sha256': bytesHash(utf8.encode(files['manifest.json']!)),
        'memory_sha256': memory['sha256'],
        'tokens': ?cost,
      };
      withFileLock(save!, () {
        _verifyOrPublish(File('${dir.path}/receipt.json'), {
          ...receipt,
          'sha256': jsonHash(receipt),
        });
        publishArchive(save, memory);
      });
      return {
        'ok': true,
        'memory': save.path,
        'section_id': plan.request.sectionId,
        'stats': rowsOf(memory, 'handoffs').last['stats'],
        'tokens': ?cost,
      };
    } on Object catch (e) {
      if (raw == null || !dir.existsSync()) rethrow;
      // Keep the exact bytes even for malformed UTF-8/JSON. No retries,
      // no partial handoff and no replacement of a previous failure.
      final failure = dir.createTempSync('rejected-');
      File('${failure.path}/answer.raw').writeAsBytesSync(raw, flush: true);
      File('${failure.path}/error.json').writeAsStringSync(
        jsonEncode({'error': e.toString(), 'automatic_retries': 0}),
        flush: true,
      );
      throw FormatException('Stopped at ${failure.path}: $e');
    }
  }
  Json read(String key) {
    final value = readObject(File(need(key)));
    require(value['schema_version'] == timelineVersion, 'Expected V4 --$key');
    return value;
  }

  require(
    options.containsKey('chapter') != options.containsKey('section'),
    _usage,
  );
  final archive = options.containsKey('archive') ? read('archive') : null;
  final sections = archive == null ? <Json>[] : checkedSections(archive);
  final Json chapter;
  if (options.containsKey('chapter')) {
    chapter = read('chapter');
  } else {
    final section = need('section');
    if (archive == null) throw const FormatException('Missing --archive');
    chapter =
        rowsOf(
          archive,
          'chapters',
        ).where((c) => c['section_id'] == section).singleOrNull ??
        (throw FormatException('Unknown chapter $section'));
  }
  final id = textOf(chapter['section_id'], 'section_id');
  final req = chapterRequest(
    sections: sections,
    sectionId: id,
    paragraphs: Map<String, String>.from(chapter['paragraphs']),
    handoffs: options.containsKey('memory')
        ? _chapterMemory(read('memory'), archive, sections)
        : const [],
    softBytes: options.containsKey('soft-bytes')
        ? int.parse(need('soft-bytes'))
        : defaultSoftBytes,
    window: _window(options),
  );
  final manifest = {
    'schema_version': timelineVersion,
    'section_id': id,
    'visible_ids': req.context.visibleIds.toList()..sort(),
    'metrics': req.metrics,
  };
  final files = {
    'request.txt': req.request,
    'schema.json': jsonEncode(chapterSchema),
    'manifest.json': jsonEncode(manifest),
  };
  if (check) {
    _verifyBundle(dir, files);
    final merged = req.validate(readObject(File(need('answer'))));
    return {
      'ok': true,
      'section_id': id,
      'validated_section_sha256': jsonHash(merged.section),
    };
  }
  _writeBundle(dir, files);
  return {
    'ok': true,
    'section_id': id,
    'out': dir.path,
    'background_bytes': req.metrics['selected_bytes'],
    'section_bytes': req.metrics['section_bytes'],
    'window': req.metrics['window'],
    'request_bytes': req.metrics['request_bytes'],
  };
}

List<Json> _chapterMemory(Json file, Json? archive, List<Json> sections) {
  if (archive == null) throw const FormatException('Memory requires --archive');
  // Keep 10-2's hand-authored fixtures read-only. Never accept a stripped
  // checksum on a stored archive as a manual fixture.
  if (file.length == 2 && file.containsKey('handoffs')) {
    final handoffs = rowsOf(file, 'handoffs');
    for (final (i, entry) in handoffs.indexed) {
      final at = textOf(entry['section_id'], 'section_id');
      final plan = HandoffPlan(
        archive: archive,
        sections: sections,
        volume: at.split('.').first,
        earlier: handoffs.take(i).toList(),
      );
      plan.request.validate({'schema_version': timelineVersion, ...entry});
    }
    return handoffs;
  }
  return checkedHandoffs(file, archive, sections);
}

void _verifyBundle(Directory dir, Map<String, String> files) {
  for (final entry in files.entries) {
    final file = File('${dir.path}/${entry.key}');
    require(
      file.existsSync() && file.readAsStringSync() == entry.value,
      'Missing, changed or stale ${entry.key}. Export again.',
    );
  }
}

void _writeBundle(Directory dir, Map<String, String> files) {
  require(!dir.existsSync(), 'Use a fresh output directory');
  dir.parent.createSync(recursive: true);
  final tmp = dir.parent.createTempSync('.bundle-');
  try {
    for (final entry in files.entries) {
      File('${tmp.path}/${entry.key}')
          .writeAsStringSync(entry.value, flush: true);
    }
    tmp.renameSync(dir.path);
  } finally {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  }
}
