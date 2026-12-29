import 'dart:convert';
import 'dart:io';

import 'package:loremark/story_v4/chapter_request.dart';
import 'package:loremark/story_v4/compact_codec.dart';
import 'package:loremark/story_v4/context_retriever.dart';
import 'package:loremark/story_v4/era_timeline.dart';
import 'package:loremark/story_v4/series_files.dart';
import 'package:loremark/story_v4/series_model.dart';

const _usage = '''
dart tool/story_v4/series_bundle.dart export|check --out=DIR
  (--archive=ARCHIVE.json --section=v2.section-001 | [--archive=ARCHIVE.json] --chapter=NEXT.json)
  [--memory=HANDOFFS.json] [--soft-bytes=45000] [--max-request-bytes=N]
  [--answer=DRAFT.json (check only)]
''';

void main(List<String> args) {
  if (args.isEmpty || args.first == '--help') {
    stdout.write(_usage);
    return;
  }
  try {
    stdout.writeln(jsonEncode(runBundle(args)));
  } on TimelineReview catch (e) {
    stdout.writeln(jsonEncode({'ok': false, 'review': e.issues}));
    exitCode = 2;
  } on Object catch (e) {
    stderr.writeln(jsonEncode({'ok': false, 'error': e.toString()}));
    exitCode = 1;
  }
}

Json runBundle(List<String> args) {
  final check = args.first == 'check';
  require(check || args.first == 'export', _usage);
  final options = <String, String>{};
  for (final arg in args.skip(1)) {
    final m = RegExp(r'^--([a-z-]+)=(.+)$').firstMatch(arg);
    if (m == null ||
        !{
          'archive',
          'section',
          'chapter',
          'memory',
          'soft-bytes',
          'max-request-bytes',
          'out',
          if (check) 'answer',
        }.contains(m[1]) ||
        options.containsKey(m[1])) {
      throw FormatException('Invalid argument $arg\n$_usage');
    }
    options[m[1]!] = m[2]!;
  }
  String need(String key) =>
      options[key] ?? (throw FormatException('Missing --$key'));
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
  final dir = Directory(need('out'));
  final req = chapterRequest(
    sections: sections,
    sectionId: id,
    paragraphs: Map<String, String>.from(chapter['paragraphs']),
    handoffs: options.containsKey('memory')
        ? rowsOf(read('memory'), 'handoffs')
        : const [],
    softBytes: options.containsKey('soft-bytes')
        ? int.parse(need('soft-bytes'))
        : defaultSoftBytes,
    maxRequestBytes: options.containsKey('max-request-bytes')
        ? int.parse(need('max-request-bytes'))
        : null,
  );
  final manifest = {
    'schema_version': timelineVersion,
    'section_id': id,
    'visible_ids': req.context.visibleIds.toList()..sort(),
    'metrics': req.metrics,
  };
  final files = {
    'request.txt': req.request,
    'schema.json': jsonEncode(chapterSchema(id)),
    'manifest.json': jsonEncode(manifest),
  };
  if (check) {
    for (final entry in files.entries) {
      final file = File('${dir.path}/${entry.key}');
      require(
        file.existsSync() && file.readAsStringSync() == entry.value,
        'Missing, changed or stale ${entry.key}. Export again.',
      );
    }
    final merged = req.validate(readObject(File(need('answer'))));
    return {
      'ok': true,
      'section_id': id,
      'validated_section_sha256': jsonHash(merged.section),
    };
  }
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
  return {
    'ok': true,
    'section_id': id,
    'out': dir.path,
    'background_bytes': req.metrics['selected_bytes'],
    'request_bytes': req.metrics['request_bytes'],
  };
}
