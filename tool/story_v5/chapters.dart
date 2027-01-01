import 'dart:convert';
import 'dart:io';

import 'package:loremark/story_update/story_book.dart';
import 'package:loremark/story_update/story_section_kind.dart';
import 'package:loremark/story_v5/series_model.dart';

import 'files.dart';

// Existing batches pin the exact chapter bytes, including this input format
// marker. The story archive has its own version.
const _chapterVersion = '4.0';

const _usage = '''
dart tool/story_v5/chapters.dart --epub=BOOK.epub
dart tool/story_v5/chapters.dart --epub=BOOK.epub --volume=v1 --out=DIR [--sections=003,004]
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

/// List the original TOC or export the selected chapters for the V5 engine.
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
  final book = _BookInputs(
    StoryBook.open(File(need('epub')).readAsBytesSync()),
  );
  if (options.length == 1) return {'ok': true, ...book.description};
  final out = need('out'), volume = need('volume');
  final plan = book.select(volume, options['sections']?.split(','));
  final chapters = <Json>[];
  final files = <(File, Json)>[];
  for (final section in plan.targets) {
    final id = '$volume.$section';
    compareSeriesSections(id, id);
    final source = book.chapters[section]!;
    final paragraphs = {
      for (final p in rowsOf(source, 'paragraphs'))
        p['id'] as String: p['text'] as String,
    };
    final file = File('$out/$id.json');
    final chapter = <String, dynamic>{
      'schema_version': _chapterVersion,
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
    'title': book.description['title'],
    'volume': volume,
    'chapters': chapters,
    'coverage': plan.coverage,
  };
}

/// Mirror the offline reader's narrower default even for a book whose OPF
/// labels bonus stories as ordinary chapters.
final _bonus = RegExp(
  r'特典|^\s*(?:番外|bonus\b|extra (?:chapter|story)\b)',
  caseSensitive: false,
);

/// Keep the original TOC numbering, including unreadable/empty sections.
/// Never silently advance over a blocked main-text section.
class _BookInputs {
  _BookInputs(StoryBook book) {
    final sections = <Json>[];
    for (final section in book.sections) {
      Json? input;
      String? problem;
      var empty = false;
      try {
        input = book.extract(section);
        chapters[section.sectionId] = input;
      } on StorySectionEmptyError catch (error) {
        problem = error.message;
        empty = true;
      } on StoryEpubError catch (error) {
        problem = error.message;
      }
      final kind = book.kindOf(section, input);
      final bonus = _bonus.hasMatch(section.title);
      sections.add({
        'section_id': section.sectionId,
        'title': section.title,
        'kind': kind.name,
        'bonus': bonus,
        'main_text': kind == StorySectionKind.story && !bonus && !empty,
        'paragraph_count': (input?['paragraphs'] as List?)?.length ?? 0,
        if (empty) 'empty': true,
        'problem': ?problem,
      });
    }
    description = {
      'title': book.title,
      'epub_sha256': book.sha256Hash,
      'language': book.language,
      'warnings': book.warnings,
      'sections': sections,
    };
  }

  late final Json description;
  final chapters = <String, Json>{};

  ({List<String> targets, Json coverage}) select(
    String volumeId,
    List<String>? sections,
  ) {
    final toc = rowsOf(description, 'sections');
    final available = {for (final s in toc) s['section_id']};
    String resolve(String value) {
      final id = value
          .trim()
          .replaceFirst(RegExp(r'^section-'), '')
          .padLeft(3, '0');
      if (!available.contains('section-$id')) {
        throw FormatException('Unknown section "$value" in $volumeId');
      }
      return 'section-$id';
    }

    final exact = sections?.map(resolve).toList();
    final targets = <String>[];
    final omittedMain = <String>[];
    final omittedBonus = <String>[];
    for (final section in toc) {
      final id = section['section_id'] as String;
      final main = section['main_text'] == true;
      final bonus = section['bonus'] == true && section['empty'] != true;
      if (exact?.contains(id) ?? main) {
        if (!chapters.containsKey(id)) {
          throw FormatException('Cannot read $id: ${section["problem"]}');
        }
        targets.add(id);
      } else if (main) {
        omittedMain.add('$volumeId.$id');
      } else if (bonus) {
        omittedBonus.add('$volumeId.$id');
      }
    }
    if (targets.isEmpty) throw const FormatException('No target sections.');
    if (exact != null && targets.join(',') != exact.join(',')) {
      throw const FormatException('Use unique --sections in reading order.');
    }
    return (
      targets: targets,
      coverage: {
        'partial': omittedMain.isNotEmpty,
        'omitted_main': omittedMain,
        'omitted_bonus': omittedBonus,
      },
    );
  }
}
