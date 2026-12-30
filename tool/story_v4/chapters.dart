import 'dart:convert';
import 'dart:io';

import 'package:loremark/story_update/story_book.dart';
import 'package:loremark/story_v3/series_inputs.dart';
import 'package:loremark/story_v4/series_files.dart';
import 'package:loremark/story_v4/series_model.dart';

const _usage = '''
dart tool/story_v4/chapters.dart --epub=BOOK.epub
dart tool/story_v4/chapters.dart --epub=BOOK.epub --volume=v1 --out=DIR [--sections=003,004]
''';

void main(List<String> args) {
  if (args.isEmpty || args.first == '--help') {
    stdout.write(_usage);
    return;
  }
  try {
    stdout.writeln(
      const JsonEncoder.withIndent('  ').convert(exportChapters(args)),
    );
  } on Object catch (e) {
    stderr.writeln(jsonEncode({'ok': false, 'error': e.toString()}));
    exitCode = 1;
  }
}

/// Cut V4 chapter inputs from a book with the V3 extractor. Without --out,
/// only list its sections. The default selection is the volume's main text.
Json exportChapters(List<String> args) {
  final options = <String, String>{};
  for (final arg in args) {
    final m = RegExp(r'^--(epub|volume|sections|out)=(.+)$').firstMatch(arg);
    if (m == null || options.containsKey(m[1])) {
      throw FormatException('Invalid argument $arg\n$_usage');
    }
    options[m[1]!] = m[2]!;
  }
  String need(String key) =>
      options[key] ?? (throw FormatException('Missing --$key\n$_usage'));
  final book = SeriesInputs(
    StoryBook.open(File(need('epub')).readAsBytesSync()),
  );
  if (options.length == 1) return {'ok': true, ...book.description};
  final out = need('out'), volume = need('volume');
  final plan = book.select(volume, sections: options['sections']?.split(','));
  final chapters = <Json>[];
  final files = <(File, Json)>[];
  for (final id in (plan['targets'] as List).cast<String>()) {
    compareSeriesSections(id, id);
    final source = book.chapters[id.substring(volume.length + 1)]!;
    final paragraphs = {
      for (final p in rowsOf(source, 'paragraphs'))
        p['id'] as String: p['text'] as String,
    };
    final file = File('$out/$id.json');
    final chapter = <String, dynamic>{
      'schema_version': timelineVersion,
      'section_id': id,
      'paragraphs': paragraphs,
    };
    // A batch pins its inputs by hash, so never replace different text.
    require(
      !file.existsSync() || file.readAsStringSync() == jsonEncode(chapter),
      'Different chapter already exists at ${file.path}',
    );
    files.add((file, chapter));
    chapters.add({
      'section_id': id,
      'title': source['title'],
      'path': file.path,
      'paragraphs': paragraphs.length,
      'bytes': [for (final text in paragraphs.values) utf8.encode(text).length]
          .fold<int>(0, (a, b) => a + b),
      if (source['omitted_image_count'] != 0)
        'omitted_images': source['omitted_image_count'],
      if (source['extraction_notes'].isNotEmpty)
        'notes': source['extraction_notes'],
    });
  }
  Directory(out).createSync(recursive: true);
  for (final (file, chapter) in files) {
    if (!file.existsSync()) publishArchive(file, chapter);
  }
  return {
    'ok': true,
    'title': plan['title'],
    'volume': volume,
    'chapters': chapters,
    'coverage': plan['coverage'],
  };
}
