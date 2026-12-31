import 'dart:convert';
import 'dart:io';

import 'package:loremark/story_v4/series_files.dart';
import 'package:loremark/story_v4/series_model.dart';
import 'package:loremark/story_v5/ledger.dart';
import 'package:loremark/story_v5/memory.dart';

import 'archive.dart';

Json _card(ReadingView view, String option) {
  final match = RegExp(r'^--card=(E[1-9][0-9]*)(?::([0-9]+))?$')
      .firstMatch(option);
  require(match != null, 'Expected --card=ENTITY[:OFFSET]');
  return view.cardPage(match![1]!, offset: int.parse(match[2] ?? '0'));
}

void main(List<String> args) {
  try {
    require(
      args.length == 3 || args.length == 4,
      'Usage: inspect.dart STORY.json v1.section-002 p0010 '
      '[E1|--card=E1[:OFFSET]|--source|--window|--scene=SECTION/PARAGRAPH|--prefix=NEW_DIR]',
    );
    final archive = readArchive(File(args[0]));
    if (args.length == 4 && args.last.startsWith('--prefix=')) {
      final dir = Directory(args.last.substring('--prefix='.length));
      require(
        dir.path.isNotEmpty &&
            FileSystemEntity.typeSync(dir.path, followLinks: false) ==
                FileSystemEntityType.notFound,
        'Prefix destination must be a new directory',
      );
      final fork = readerPrefix(archive, args[1], args[2]);
      dir.createSync(recursive: true);
      final root = dir.path;
      if (fork.pending case final input?) {
        writeArchive(File('$root/base.json'), fork.base);
        writeArchive(File('$root/inputs/${input['section_id']}.json'), input);
        stdout.writeln('Partial passage · base.json and inputs ready');
      } else {
        writeArchive(File('$root/story.json'), fork.base);
        stdout.writeln(
          'At passage end · story.json ready without a model call',
        );
      }
      return;
    }
    final entries = rowsOf(archive, 'entries');
    final section = args[1], at = args[2];
    final option = args.length == 4 ? args.last : null;
    final result = switch (option) {
      '--source' => readSource(entries, section, at),
      '--window' => readingWindow(entries, section, at),
      String value when value.startsWith('--card=') => _card(
        ReadingView.at(entries, section, at),
        value,
      ),
      String value when value.startsWith('--scene=') => sceneSource(
        entries,
        section,
        at,
        value.substring('--scene='.length),
      ),
      _ when option == null || RegExp(r'^E[1-9][0-9]*$').hasMatch(option) =>
        ReadingView.at(entries, section, at).snapshot(entity: option),
      _ => throw const FormatException(
        'Expected an entity ID or reading option',
      ),
    };
    stdout.writeln(jsonEncode(result));
  } on Object catch (e) {
    stderr.writeln(e);
    exitCode = 1;
  }
}
